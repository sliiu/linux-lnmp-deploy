# shellcheck shell=bash

NODE_MARKER="/etc/node-init.done"
FNM_BIN_DIR="${FNM_BIN_DIR:-/usr/local/fnm}"
FNM_DATA_DIR_REL='${HOME}/.local/share/fnm'

is_fnm_ok() {
  [[ -x "${FNM_BIN_DIR}/fnm" ]] || [[ -x /usr/local/bin/fnm ]]
}

is_node_ok() {
  is_fnm_ok || return 1
  id "${DEVOPS_USER:-devops}" &>/dev/null || return 1
  devops_bash_c 'command -v node &>/dev/null'
}

_node_dist_mirror() {
  printf '%s' "${FNM_NODE_DIST_MIRROR:-${FNM_NODE_DIST_MIRROR_DEFAULT:-https://npmmirror.com/mirrors/node}}"
}

collect_node_version() {
  local idx
  menu_select "Node.js 主版本（当前: ${NODE_VERSION:-22}）" \
    "22 (推荐)" "20" "24" "18" "自定义"
  idx=$MENU_SELECT_RESULT
  case "$idx" in
    0) NODE_VERSION="22" ;;
    1) NODE_VERSION="20" ;;
    2) NODE_VERSION="24" ;;
    3) NODE_VERSION="18" ;;
    4)
      while true; do
        prompt "Node.js 主版本 (fnm)" "${NODE_VERSION:-22}"
        NODE_VERSION=$PROMPT_RESULT
        [[ "$NODE_VERSION" =~ ^[0-9]+(\.[0-9]+)?$ ]] && break
        warn "无效 Node 版本: ${NODE_VERSION}"
        interactive_tty_ok || die "无效 Node 版本: ${NODE_VERSION}"
      done
      ;;
  esac
}

_collect_npm_registry_custom() {
  while true; do
    prompt "npm registry（https://...；- 用官方）" "${NPM_REGISTRY:--}"
    NPM_REGISTRY=$PROMPT_RESULT
    if [[ "$NPM_REGISTRY" = "-" ]]; then NPM_REGISTRY=""; return 0; fi
    if [[ "$NPM_REGISTRY" =~ ^https?://[^[:space:]]+$ ]]; then
      NPM_REGISTRY="${NPM_REGISTRY%/}"; return 0
    fi
    warn "无效 URL，请重新输入（http/https 开头）"
    interactive_tty_ok || die "无效 npm registry: ${NPM_REGISTRY}"
  done
}

collect_npm_registry() {
  local idx
  menu_select "npm registry（当前: ${NPM_REGISTRY:-官方}）" \
    "npmmirror（推荐国内）" \
    "官方 registry.npmjs.org" \
    "自定义"
  idx=$MENU_SELECT_RESULT
  case "$idx" in
    0) NPM_REGISTRY="https://registry.npmmirror.com" ;;
    1) NPM_REGISTRY="" ;;
    2) _collect_npm_registry_custom ;;
  esac
}

apply_npm_registry() {
  local q
  if [[ -z "${NPM_REGISTRY:-}" ]]; then
    info "npm registry → 官方"
    devops_bash_c "npm config delete registry 2>/dev/null || true" || true
  else
    info "npm registry → ${NPM_REGISTRY}"
    q="$(printf '%q' "$NPM_REGISTRY")"
    _node_run_devops "npm config set registry ${q}"
  fi
}

_node_shell_block() {
  local shell="${1:-bash}" mirror_q
  mirror_q="$(printf '%q' "$(_node_dist_mirror)")"
  cat <<EOF
# >>> node init.sh >>>
export FNM_DIR="${FNM_DATA_DIR_REL}"
export FNM_NODE_DIST_MIRROR=${mirror_q}
export PATH="${FNM_BIN_DIR}:\${HOME}/.local/share/fnm/aliases/default/bin:\${PATH}"
case "\$-" in
  *i*)
    mkdir -p "\${HOME}/.local/share/fnm" "\${HOME}/.local/state/fnm_multishells" 2>/dev/null || true
    command -v fnm >/dev/null 2>&1 && eval "\$(fnm env --shell ${shell})"
    ;;
esac
# <<< node init.sh <<<
EOF
}

_node_static_zshenv_block() {
  local fnm_dir="${FNM_BIN_DIR:-/usr/local/fnm}"
  cat <<EOF
# >>> node-path init.sh >>>
if [[ -d "\${HOME}/.local/share/fnm" ]]; then
  export FNM_DIR="\${HOME}/.local/share/fnm"
  export PATH="${fnm_dir}:\${HOME}/.local/share/fnm/aliases/default/bin:\${PATH}"
fi
# <<< node-path init.sh <<<
EOF
}

_node_strip_shell_block() {
  local f tmp
  for f in "$@"; do
    [[ -f "$f" ]] || continue
    tmp="$(mktemp)"
    awk '
      /^# >>> node init\.sh >>>$/ { skip = 1; next }
      /^# <<< node init\.sh <<<$/ { skip = 0; next }
      /^# >>> node-path init\.sh >>>$/ { skip = 1; next }
      /^# <<< node-path init\.sh <<<$/ { skip = 0; next }
      /^# >>> pm2 init\.sh >>>$/ { skip = 1; next }
      /^# <<< pm2 init\.sh <<<$/ { skip = 0; next }
      !skip { lines[++n] = $0 }
      END {
        start = 1
        while (start <= n && lines[start] == "") start++
        while (n >= start && lines[n] == "") n--
        for (i = start; i <= n; i++) print lines[i]
      }
    ' "$f" > "$tmp"
    cat "$tmp" > "$f"
    rm -f "$tmp"
  done
}

_node_sha256_file() {
  local file="$1"
  if command -v sha256sum &>/dev/null; then
    sha256sum "$file" | awk '{print $1}'
  elif command -v shasum &>/dev/null; then
    shasum -a 256 "$file" | awk '{print $1}'
  else
    return 1
  fi
}

_node_fnm_expected_sha256() {
  local ver="$1" asset="$2"
  case "${ver}:${asset}" in
    v1.39.0:fnm-linux.zip) printf '%s' "7807664f39d39fc518da1c35ba0181e4b3267603c4b1dedeb4b5fc6ae440a224" ;;
    v1.39.0:fnm-arm64.zip) printf '%s' "4eaff58b2c5bf30d0934027572dd0b5bbb60d2a1af309230b53662d4b1d45599" ;;
    v1.39.0:fnm-arm32.zip) printf '%s' "3d11d96a49d49cb3f11051a1aabf968fce30db665e79ee7d81851059731fa4ac" ;;
    *) return 1 ;;
  esac
}

# 确保解压 fnm (.zip) 与 Node 发行包 (.tar.xz) 所需工具已安装
_node_ensure_extract_tools() {
  local need_install=0
  local cmd
  for cmd in curl unzip tar xz; do
    command -v "$cmd" &>/dev/null || { need_install=1; break; }
  done
  if [[ "$need_install" -eq 1 ]]; then
    if command -v apt-get &>/dev/null; then
      run_pkg install -y curl unzip tar xz-utils 2>/dev/null || true
    else
      run_pkg install -y curl unzip tar xz 2>/dev/null || true
    fi
  fi
  command -v unzip &>/dev/null || die "缺少 unzip，无法解压 fnm"
  command -v tar &>/dev/null || die "缺少 tar，无法解压 Node.js 发行包"
  command -v xz &>/dev/null || die "缺少 xz（xz-utils），无法解压 Node.js .tar.xz 发行包"
}

_node_install_fnm_binary() {
  local arch fnm_ver="${FNM_VERSION:-v1.39.0}" asset ghp url tmpzip expect got api_json
  arch="$(uname -m)"
  case "$arch" in
    x86_64)        asset="fnm-linux.zip" ;;
    aarch64|arm64) asset="fnm-arm64.zip" ;;
    armv7l|armv6l) asset="fnm-arm32.zip" ;;
    *) die "不支持的架构: ${arch}" ;;
  esac
  ghp="${GH_PROXY:-}"
  ghp="${ghp%/}"
  url="${ghp:+${ghp}/}https://github.com/Schniz/fnm/releases/download/${fnm_ver}/${asset}"
  mkdir -p "${FNM_BIN_DIR}"
  chmod 0755 "${FNM_BIN_DIR}"
  tmpzip="$(mktemp)"
  info "下载 fnm ${fnm_ver} ..."
  fetch_url "$url" "$tmpzip" || { rm -f "$tmpzip"; die "下载 fnm 失败（可配置 --gh-proxy 或 GitHub 代理）"; }
  expect="$(_node_fnm_expected_sha256 "$fnm_ver" "$asset" || true)"
  if [[ -z "$expect" ]]; then
    api_json="$(mktemp)"
    if fetch_url "https://api.github.com/repos/Schniz/fnm/releases/tags/${fnm_ver}" "$api_json"; then
      expect="$(awk -v a="$asset" '
        $0 ~ "\"name\": \"" a "\"" { hit=1 }
        hit && $0 ~ "\"digest\": \"sha256:" {
          gsub(/.*sha256:/, ""); gsub(/".*/, ""); print; exit
        }
      ' "$api_json")"
    fi
    rm -f "$api_json"
  fi
  [[ -n "$expect" ]] || { rm -f "$tmpzip"; die "无法获取 fnm ${fnm_ver} ${asset} 的校验和"; }
  got="$(_node_sha256_file "$tmpzip")" || { rm -f "$tmpzip"; die "缺少 sha256sum/shasum，无法校验 fnm"; }
  [[ "$got" = "$expect" ]] || { rm -f "$tmpzip"; die "fnm 校验和不匹配"; }
  _node_ensure_extract_tools
  unzip -oq "$tmpzip" -d "${FNM_BIN_DIR}"
  chmod 0755 "${FNM_BIN_DIR}" "${FNM_BIN_DIR}/fnm"
  mkdir -p /usr/local/bin
  chmod 0755 /usr/local/bin 2>/dev/null || true
  ln -sf "${FNM_BIN_DIR}/fnm" /usr/local/bin/fnm 2>/dev/null || true
  rm -f "$tmpzip"
  ok "fnm 已安装: ${FNM_BIN_DIR}/fnm"
}

_node_write_devops_shell() {
  local home grp rc profile zshrc zshenv tmp_rc etc_dir="${LNMP_ETC_DIR:-/etc}"
  home="$(_lookup_user_home "${DEVOPS_USER}" 2>/dev/null || getent passwd "${DEVOPS_USER}" 2>/dev/null | cut -d: -f6 || true)"
  [[ -n "$home" && -d "$home" ]] || die "devops 家目录不存在: ${DEVOPS_USER}"
  grp="$(id -gn "${DEVOPS_USER}" 2>/dev/null || printf '%s' "${DEVOPS_USER}")"
  rc="${home}/.bashrc"
  profile="${home}/.bash_profile"
  zshrc="${home}/.zshrc"
  zshenv="${home}/.zshenv"
  touch "$rc" "$profile" "$zshrc" "$zshenv"
  _node_strip_shell_block "$rc" "$zshrc" "$zshenv"

  # 置于 ~/.bashrc 顶部，避免 Debian/Ubuntu 默认 .bashrc 顶部非交互 return 跳过 PATH 设置
  tmp_rc="$(mktemp)"
  {
    _node_shell_block bash
    if [[ -s "$rc" ]]; then
      printf '\n'
      cat "$rc"
    fi
  } > "$tmp_rc"
  mv "$tmp_rc" "$rc"

  {
    [[ -s "$zshrc" ]] && printf '\n'
    _node_shell_block zsh
  } >> "$zshrc"

  # zshenv（用户与全局）统一仅注入静态 PATH 块，幂等替换且绝不追加交互 fnm env 块
  {
    [[ -s "$zshenv" ]] && printf '\n'
    _node_static_zshenv_block
  } >> "$zshenv"

  if ! grep -q 'source ~/.bashrc' "$profile" 2>/dev/null \
    && ! grep -q '\. ~/.bashrc' "$profile" 2>/dev/null; then
    cat >> "$profile" <<'EOF'

[[ -f ~/.bashrc ]] && . ~/.bashrc
EOF
  fi

  chmod 0644 "$rc" "$profile" "$zshrc" "$zshenv" 2>/dev/null || true
  chown "${DEVOPS_USER}:${grp}" "$rc" "$profile" "$zshrc" "$zshenv" 2>/dev/null || true

  if [[ -f "${etc_dir}/zshenv" ]]; then
    _node_strip_shell_block "${etc_dir}/zshenv"
    {
      [[ -s "${etc_dir}/zshenv" ]] && printf '\n'
      _node_static_zshenv_block
    } >> "${etc_dir}/zshenv"
    chmod 0644 "${etc_dir}/zshenv" 2>/dev/null || true
  fi
  if [[ -d "${etc_dir}/zsh" ]]; then
    touch "${etc_dir}/zsh/zshenv"
    _node_strip_shell_block "${etc_dir}/zsh/zshenv"
    {
      [[ -s "${etc_dir}/zsh/zshenv" ]] && printf '\n'
      _node_static_zshenv_block
    } >> "${etc_dir}/zsh/zshenv"
    chmod 0644 "${etc_dir}/zsh/zshenv" 2>/dev/null || true
  fi
  ok "已写入 ${DEVOPS_USER} shell 配置（fnm PATH / ~/.zshenv）"
}

_node_prepare_devops_fnm_data() {
  local home grp
  home="$(getent passwd "${DEVOPS_USER}" | cut -d: -f6 || true)"
  [[ -n "$home" && -d "$home" ]] || die "devops 家目录不存在: ${DEVOPS_USER}"
  grp="$(id -gn "${DEVOPS_USER}" 2>/dev/null || printf '%s' "${DEVOPS_USER}")"
  mkdir -p "${home}/.local/share/fnm" "${home}/.local/state/fnm_multishells"
  chown -R "${DEVOPS_USER}:${grp}" "${home}/.local"
}

_node_run_devops() {
  devops_bash_c "$1" || die "devops 命令失败: $1"
}

_node_linux_arch() {
  case "$(uname -m)" in
    x86_64|amd64) printf 'x64' ;;
    aarch64|arm64) printf 'arm64' ;;
    armv7l) printf 'armv7l' ;;
    *) return 1 ;;
  esac
}

# 按 JSON 对象分隔符 RS="{" 解析版本，同时兼容多行与单行压缩版 index.json
_node_parse_index_version() {
  local major="$1" idx_file="$2"
  [[ -f "$idx_file" ]] || return 1
  major="${major#v}"
  awk -v RS='{' -v m="v${major}." -v exact="v${major}" '
    match($0, /"version"[[:space:]]*:[[:space:]]*"v[0-9]+\.[0-9]+\.[0-9]+"/) {
      v = substr($0, RSTART, RLENGTH)
      sub(/.*"v/, "v", v)
      sub(/".*/, "", v)
      if (v == exact || index(v, m) == 1) {
        print v
        exit
      }
    }
  ' "$idx_file"
}

_NODE_VERIFIED_FULL=""

_node_verify_dist_checksum() {
  local major="${1:-${NODE_VERSION:-22}}" mirror arch full idx sums tar expect got tmpd
  _NODE_VERIFIED_FULL=""
  mirror="$(_node_dist_mirror)"
  mirror="${mirror%/}"
  arch="$(_node_linux_arch)" || { warn "当前架构无 Node 官方校验文件，跳过 Node 发行包校验"; return 0; }
  tmpd="$(mktemp -d)"
  idx="${tmpd}/index.json"
  sums="${tmpd}/SHASUMS256.txt"
  if ! fetch_url "${mirror}/index.json" "$idx"; then
    rm -rf "$tmpd"
    die "下载 Node index.json 失败"
  fi
  full="$(_node_parse_index_version "$major" "$idx")"
  [[ -n "$full" ]] || { rm -rf "$tmpd"; die "无法解析 Node ${major} 的完整版本号"; }
  fetch_url "${mirror}/${full}/SHASUMS256.txt" "$sums" || { rm -rf "$tmpd"; die "下载 Node SHASUMS256.txt 失败"; }
  tar="node-${full}-linux-${arch}.tar.xz"
  expect="$(awk -v f="$tar" '$2==f {print $1; exit}' "$sums")"
  [[ -n "$expect" ]] || { rm -rf "$tmpd"; die "SHASUMS256.txt 中没有 ${tar}"; }
  fetch_url "${mirror}/${full}/${tar}" "${tmpd}/${tar}" || { rm -rf "$tmpd"; die "下载 Node 发行包失败: ${tar}"; }
  got="$(_node_sha256_file "${tmpd}/${tar}")" || { rm -rf "$tmpd"; die "缺少 sha256sum/shasum，无法校验 Node 发行包"; }
  [[ "$got" = "$expect" ]] || { rm -rf "$tmpd"; die "Node 发行包校验和不匹配: ${tar}"; }
  rm -rf "$tmpd"
  _NODE_VERIFIED_FULL="$full"
  ok "Node ${full} 发行包校验通过"
}

_node_enable_corepack() {
  local reg_env=""
  if [[ -n "${NPM_REGISTRY:-}" ]]; then
    reg_env="COREPACK_NPM_REGISTRY=$(printf '%q' "${NPM_REGISTRY}") "
  fi
  info "启用 corepack（pnpm / yarn）..."
  if ! devops_bash_c "${reg_env}COREPACK_DEFAULT_TO_LATEST=0 corepack enable" >/dev/null 2>&1; then
    _node_run_devops "npm install -g corepack && ${reg_env}COREPACK_DEFAULT_TO_LATEST=0 corepack enable"
  fi
  if ! devops_bash_c 'command -v pnpm >/dev/null 2>&1 && command -v yarn >/dev/null 2>&1'; then
    _node_run_devops "npm install -g pnpm yarn"
  fi
  ok "包管理器已就绪: npm / pnpm / yarn"
}

install_node() {
  hr; info "安装 Node.js（fnm）"; echo ""

  NODE_VERSION="${NODE_VERSION:-22}"
  [[ "$NODE_VERSION" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "无效 Node 版本: ${NODE_VERSION}"
  FNM_NODE_DIST_MIRROR="$(_node_dist_mirror)"

  if ! id "${DEVOPS_USER}" &>/dev/null; then
    warn "用户 ${DEVOPS_USER} 不存在，先创建 devops 用户"
    setup_devops_user
  fi

  _node_ensure_extract_tools

  if ! is_fnm_ok; then
    _node_install_fnm_binary
  else
    [[ -d "${FNM_BIN_DIR}" ]] && chmod 0755 "${FNM_BIN_DIR}" 2>/dev/null || true
    [[ -f "${FNM_BIN_DIR}/fnm" ]] && chmod 0755 "${FNM_BIN_DIR}/fnm" 2>/dev/null || true
    ok "fnm 已存在: $(command -v fnm 2>/dev/null || echo "${FNM_BIN_DIR}/fnm")"
  fi

  _node_write_devops_shell
  _node_prepare_devops_fnm_data

  info "安装 Node.js ${NODE_VERSION}（用户 ${DEVOPS_USER}）..."
  _node_verify_dist_checksum "$NODE_VERSION"
  local target_ver="${_NODE_VERIFIED_FULL:-${NODE_VERSION}}"
  _node_run_devops "fnm install $(printf '%q' "$target_ver") && fnm default $(printf '%q' "$target_ver")"
  apply_npm_registry
  _node_enable_corepack

  # 若已标记安装过 PM2 但切换新 Node 版本后新环境无 pm2，自动迁移补装并刷新 systemd 自启单元
  if [[ -f "${PM2_MARKER:-/etc/pm2-init.done}" ]] && ! devops_bash_c 'command -v pm2 >/dev/null 2>&1'; then
    info "检测到新 Node 版本尚未安装 PM2，自动补装..."
    _node_run_devops "npm install -g pm2@6.0.8"
    if declare -F _pm2_setup_startup >/dev/null 2>&1; then
      _pm2_setup_startup || warn "PM2 systemd 单元刷新失败，请重新执行 init.sh install pm2"
    fi
  fi

  ok "Node.js: $(devops_bash_c 'node -v' 2>/dev/null || echo '?')"

  : > "$NODE_MARKER"
  chmod 0644 "$NODE_MARKER" 2>/dev/null || true
  ok "Node.js 就绪"
}

uninstall_node() {
  hr; info "卸载 Node.js / fnm"; echo ""

  if is_pm2_ok || [[ -f "${PM2_MARKER:-/etc/pm2-init.done}" ]]; then
    info "PM2 依赖 Node.js，先卸载 PM2"
    uninstall_pm2
  fi

  if id "${DEVOPS_USER}" &>/dev/null; then
    local home
    home="$(getent passwd "${DEVOPS_USER}" | cut -d: -f6 || true)"
    _node_strip_shell_block "${home}/.bashrc" "${home}/.zshrc" "${home}/.zshenv" /etc/zshenv /etc/zsh/zshenv
    rm -rf "${home}/.local/share/fnm" "${home}/.local/state/fnm_multishells" "${home}/.fnm" 2>/dev/null || true
  else
    _node_strip_shell_block /etc/zshenv /etc/zsh/zshenv
  fi

  rm -rf "${FNM_BIN_DIR}" /usr/local/bin/fnm "$NODE_MARKER" 2>/dev/null || true
  ok "Node.js / fnm 已卸载"
}
