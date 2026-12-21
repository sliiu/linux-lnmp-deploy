# shellcheck shell=bash
_is_amazon_linux() {
  [[ -f /etc/os-release ]] && grep -qE '^ID="?amzn"?' /etc/os-release 2>/dev/null
}

_sha256_file() {
  local file="$1"
  if command -v sha256sum &>/dev/null; then
    sha256sum "$file" | awk '{print $1}'
  elif command -v shasum &>/dev/null; then
    shasum -a 256 "$file" | awk '{print $1}'
  else
    return 1
  fi
}

_verify_sha256() {
  local file="$1" expect="$2" got
  [[ -n "$expect" && -f "$file" ]] || return 1
  got="$(_sha256_file "$file")" || return 1
  [[ "$got" = "$expect" ]]
}

_aliyuncs_intranet_probe() {
  local url="${1:-http://mirrors.cloud.aliyuncs.com/docker-ce/linux/centos/docker-ce.repo}"
  local out="${2:-}"
  if command -v curl &>/dev/null; then
    if [[ -n "$out" ]]; then
      curl -fsSL --connect-timeout 3 --max-time 8 -o "$out" "$url" 2>/dev/null && return 0
    else
      curl -fsSI --connect-timeout 3 --max-time 6 "$url" >/dev/null 2>&1 && return 0
    fi
    return 1
  fi
  if command -v wget &>/dev/null; then
    if [[ -n "$out" ]]; then
      wget -q --timeout=5 -t 1 -O "$out" "$url" 2>/dev/null && return 0
    else
      wget -q --spider --timeout=5 -t 1 "$url" 2>/dev/null && return 0
    fi
  fi
  return 1
}

_validate_docker_mirror_url() {
  local u="${1:-}"
  [[ -n "$u" && "$u" != "-" ]] || return 1
  local _re='^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?(/[A-Za-z0-9._~:/?#@!$&()*+,;=%-]*)?$'
  [[ "$u" =~ $_re ]] || return 1
  return 0
}

install_docker() {
  hr; info "安装 Docker"; echo ""

  if is_docker_ok; then
    ok "Docker 已安装 ($(docker -v 2>/dev/null | head -1 || echo '?'))"
  else
    if [[ -f /etc/os-release ]] && grep -q "Alibaba Cloud Linux" /etc/os-release 2>/dev/null; then
      _install_docker_alinux
    elif _is_amazon_linux; then
      _install_docker_amazonlinux
    elif [[ -f /etc/redhat-release ]] || [[ -f /etc/centos-release ]]; then
      _install_docker_centos
    elif [[ -f /etc/debian_version ]]; then
      _install_docker_debian
    else
      die "不支持的发行版"
    fi

    systemctl enable docker 2>/dev/null || true
    systemctl start docker 2>/dev/null || true
    docker info &>/dev/null || die "Docker 安装失败"
  fi

  _ensure_compose
  _configure_docker_daemon
  _docker_add_users
  declare -F _firewall_apply_host_ports &>/dev/null && _firewall_apply_host_ports

  docker info &>/dev/null || die "Docker 守护进程不可用"
  ok "Docker 就绪"
}

_fix_alinux4_docker_repo() {
  [[ -f /etc/yum.repos.d/docker-ce.repo ]] || return 0
  if ! grep -q "Alibaba Cloud Linux 4" /etc/os-release 2>/dev/null; then
    return 0
  fi
  grep -q '\$releasever' /etc/yum.repos.d/docker-ce.repo 2>/dev/null \
    && sed -i 's|\$releasever|9|g' /etc/yum.repos.d/docker-ce.repo || true
}

_rewrite_docker_ce_repo_intranet() {
  [[ -f /etc/yum.repos.d/docker-ce.repo ]] || return 0
  sed -i 's|https://download.docker.com|http://mirrors.cloud.aliyuncs.com/docker-ce|g' /etc/yum.repos.d/docker-ce.repo
  sed -i 's|http://download.docker.com|http://mirrors.cloud.aliyuncs.com/docker-ce|g' /etc/yum.repos.d/docker-ce.repo
  sed -i 's|https://mirrors.aliyun.com|http://mirrors.cloud.aliyuncs.com|g' /etc/yum.repos.d/docker-ce.repo
  sed -i 's|http://mirrors.aliyun.com|http://mirrors.cloud.aliyuncs.com|g' /etc/yum.repos.d/docker-ce.repo
  sed -i 's|https://mirrors.cloud.aliyuncs.com|http://mirrors.cloud.aliyuncs.com|g' /etc/yum.repos.d/docker-ce.repo
}

_rewrite_docker_ce_repo_aliyun() {
  [[ -f /etc/yum.repos.d/docker-ce.repo ]] || return 0
  sed -i 's|https://download.docker.com|https://mirrors.aliyun.com/docker-ce|g' /etc/yum.repos.d/docker-ce.repo
  sed -i 's|http://download.docker.com|https://mirrors.aliyun.com/docker-ce|g' /etc/yum.repos.d/docker-ce.repo
  sed -i 's|http://mirrors.aliyun.com|https://mirrors.aliyun.com|g' /etc/yum.repos.d/docker-ce.repo
}

_install_docker_alinux() {
  run_pkg clean packages 2>/dev/null || true
  /bin/rm -f /etc/yum.repos.d/docker*.repo

  local tmp_repo
  tmp_repo="$(mktemp)"
  if _aliyuncs_intranet_probe "http://mirrors.cloud.aliyuncs.com/docker-ce/linux/centos/docker-ce.repo" "$tmp_repo" && [[ -s "$tmp_repo" ]]; then
    cp "$tmp_repo" /etc/yum.repos.d/docker-ce.repo
    chmod 0644 /etc/yum.repos.d/docker-ce.repo
    _rewrite_docker_ce_repo_intranet
    info "Docker CE 软件源使用阿里云内网 HTTP 源 (http://mirrors.cloud.aliyuncs.com)"
  else
    fetch_url "https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo" "/etc/yum.repos.d/docker-ce.repo" \
      || { rm -f "$tmp_repo"; die "无法下载 Docker CE 仓库配置"; }
    chmod 0644 /etc/yum.repos.d/docker-ce.repo
    _rewrite_docker_ce_repo_aliyun
    info "Docker CE 软件源已回退至公网阿里云 HTTPS 源 (https://mirrors.aliyun.com)"
  fi
  rm -f "$tmp_repo"

  if grep -q "Alibaba Cloud Linux 3" /etc/os-release 2>/dev/null; then
    run_pkg -y install dnf-plugin-releasever-adapter --repo alinux3-plus 2>/dev/null || true
  else
    _fix_alinux4_docker_repo
  fi

  run_pkg -y install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

_install_docker_rhel_aliyun() {
  /bin/rm -f /etc/yum.repos.d/docker*.repo
  local tmp_repo
  tmp_repo="$(mktemp)"
  if _aliyuncs_intranet_probe "http://mirrors.cloud.aliyuncs.com/docker-ce/linux/centos/docker-ce.repo" "$tmp_repo" && [[ -s "$tmp_repo" ]]; then
    cp "$tmp_repo" /etc/yum.repos.d/docker-ce.repo
    chmod 0644 /etc/yum.repos.d/docker-ce.repo
    _rewrite_docker_ce_repo_intranet
  elif fetch_url "https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo" "$tmp_repo" && [[ -s "$tmp_repo" ]]; then
    cp "$tmp_repo" /etc/yum.repos.d/docker-ce.repo
    chmod 0644 /etc/yum.repos.d/docker-ce.repo
    _rewrite_docker_ce_repo_aliyun
  elif command -v dnf &>/dev/null; then
    dnf config-manager --add-repo https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo \
      || dnf config-manager addrepo --from-repofile=https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo
    _rewrite_docker_ce_repo_aliyun
  else
    yum-config-manager --add-repo https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo
    _rewrite_docker_ce_repo_aliyun
  fi
  rm -f "$tmp_repo"
  _fix_alinux4_docker_repo
}

_install_docker_amazonlinux() {
  run_pkg clean all 2>/dev/null || true
  if run_pkg install -y docker; then
    return 0
  fi
  run_pkg remove -y docker docker-client docker-client-latest docker-common \
    docker-latest docker-latest-logrotate docker-logrotate docker-engine 2>/dev/null || true
  if command -v dnf &>/dev/null; then
    run_pkg install -y dnf-plugins-core 2>/dev/null || true
  else
    run_pkg install -y yum-utils 2>/dev/null || true
  fi
  _install_docker_rhel_aliyun
  run_pkg install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

_install_docker_centos() {
  run_pkg clean all 2>/dev/null || true
  if command -v dnf &>/dev/null; then
    run_pkg install -y dnf-plugins-core 2>/dev/null || run_pkg install -y yum-utils 2>/dev/null || true
  else
    run_pkg install -y yum-utils 2>/dev/null || true
  fi

  _install_docker_rhel_aliyun
  run_pkg install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

_install_docker_debian() {
  DEBIAN_FRONTEND=noninteractive apt-get update -y
  DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl gnupg lsb-release
  install -m 0755 -d /etc/apt/keyrings
  local distro codename gpg_tmp repo_base
  distro="$(. /etc/os-release && echo "${ID:-debian}")"
  codename="$(. /etc/os-release && echo "${VERSION_CODENAME:-}")"
  if [[ "$distro" != "debian" && "$distro" != "ubuntu" ]]; then
    local id_like
    id_like="$(. /etc/os-release && echo "${ID_LIKE:-}")"
    if [[ "$id_like" == *ubuntu* ]]; then
      distro="ubuntu"
      codename="$(. /etc/os-release && echo "${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}")"
    else
      distro="debian"
    fi
  fi
  [[ -n "$codename" ]] || codename="$(lsb_release -cs 2>/dev/null || echo bookworm)"

  gpg_tmp="$(mktemp)"
  if _aliyuncs_intranet_probe "http://mirrors.cloud.aliyuncs.com/docker-ce/linux/${distro}/gpg" "$gpg_tmp" && [[ -s "$gpg_tmp" ]]; then
    repo_base="http://mirrors.cloud.aliyuncs.com/docker-ce/linux/${distro}"
  else
    repo_base="https://mirrors.aliyun.com/docker-ce/linux/${distro}"
    if ! fetch_url "${repo_base}/gpg" "$gpg_tmp"; then
      fetch_url "https://download.docker.com/linux/${distro}/gpg" "$gpg_tmp" \
        || { rm -f "$gpg_tmp"; die "下载 Docker GPG 密钥失败"; }
    fi
  fi
  gpg --batch --yes --dearmor -o /etc/apt/keyrings/docker.gpg "$gpg_tmp" \
    || { rm -f "$gpg_tmp"; die "导入 Docker GPG 密钥失败"; }
  rm -f "$gpg_tmp"
  chmod a+r /etc/apt/keyrings/docker.gpg
  printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.gpg] %s %s stable\n' \
    "$(dpkg --print-architecture)" "$repo_base" "$codename" > /etc/apt/sources.list.d/docker.list
  chmod 0644 /etc/apt/sources.list.d/docker.list
  DEBIAN_FRONTEND=noninteractive apt-get update -y
  DEBIAN_FRONTEND=noninteractive apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

_compose_linux_arch() {
  case "$(uname -m)" in
    x86_64|amd64) printf 'x86_64' ;;
    aarch64|arm64) printf 'aarch64' ;;
    armv7l) printf 'armv7' ;;
    armv6l) printf 'armv6' ;;
    ppc64le) printf 'ppc64le' ;;
    s390x) printf 's390x' ;;
    riscv64) printf 'riscv64' ;;
    *) return 1 ;;
  esac
}

_compose_version_is_v2_output() {
  local out="${1:-}" major
  major="$(printf '%s\n' "$out" | awk '
    match($0, /v?[0-9]+\.[0-9]+(\.[0-9]+)?/) {
      v = substr($0, RSTART, RLENGTH)
      sub(/^v/, "", v)
      sub(/\..*/, "", v)
      print v
      exit
    }
  ')"
  [[ "$major" =~ ^[0-9]+$ ]] && (( major >= 2 ))
}

_is_docker_compose_v2() {
  local out
  if out="$(docker compose version 2>/dev/null)" && _compose_version_is_v2_output "$out"; then
    return 0
  fi
  if command -v docker-compose &>/dev/null; then
    if out="$(docker-compose version 2>/dev/null)" && _compose_version_is_v2_output "$out"; then
      return 0
    fi
  fi
  return 1
}

_ensure_compose() {
  if _is_docker_compose_v2; then
    return 0
  fi
  local carch asset ghp url sum_url tmp tmp_sum expect
  carch="$(_compose_linux_arch)" || die "不支持的架构，无法安装 Docker Compose v2: $(uname -m)"
  asset="docker-compose-linux-${carch}"
  ghp="${GH_PROXY:-}"
  ghp="${ghp%/}"
  url="${ghp:+${ghp}/}https://github.com/docker/compose/releases/download/v2.29.2/${asset}"
  sum_url="${ghp:+${ghp}/}https://github.com/docker/compose/releases/download/v2.29.2/${asset}.sha256"
  tmp="$(mktemp)"
  tmp_sum="$(mktemp)"
  fetch_url "$url" "$tmp" || { rm -f "$tmp" "$tmp_sum"; die "下载 Docker Compose v2 失败"; }
  fetch_url "$sum_url" "$tmp_sum" || { rm -f "$tmp" "$tmp_sum"; die "下载 Docker Compose v2 校验和失败"; }
  expect="$(awk '{print $1}' "$tmp_sum" | tr -d '[:space:]' || true)"
  _verify_sha256 "$tmp" "$expect" || { rm -f "$tmp" "$tmp_sum"; die "Docker Compose v2 校验和不匹配"; }
  chmod 0755 "$tmp"
  mkdir -p /usr/local/libexec/docker/cli-plugins /usr/local/bin
  cp "$tmp" /usr/local/libexec/docker/cli-plugins/docker-compose
  chmod 0755 /usr/local/libexec/docker/cli-plugins/docker-compose
  if [[ -d /usr/libexec/docker/cli-plugins ]]; then
    cp "$tmp" /usr/libexec/docker/cli-plugins/docker-compose
    chmod 0755 /usr/libexec/docker/cli-plugins/docker-compose
  fi
  mv "$tmp" /usr/local/bin/docker-compose
  chmod 0755 /usr/local/bin/docker-compose
  rm -f "$tmp_sum"
  _is_docker_compose_v2 || die "Docker Compose v2 安装后校验失败（拒绝使用旧版 v1）"
}

# 解析 DOCKER_MIRRORS_STR 并校验每个镜像源 URL：
# - 返回码 1：存在非法 URL（如 "-"、缺协议头、注入字符等），拒绝写崩 daemon.json
# - 设置 _DOCKER_MIRRORS_MODE = "set" | "clear" | "preserve"
_prepare_docker_daemon_desired() {
  local raw="${DOCKER_MIRRORS_STR:-}"
  local trimmed="${raw//[[:space:]]/}"
  _DOCKER_MIRRORS_MODE="preserve"
  _DOCKER_DESIRED_JSON=""

  if [[ "$trimmed" = "-" || "$trimmed" = "none" || "${DOCKER_MIRRORS_CLEAR:-0}" = "1" ]]; then
    _DOCKER_MIRRORS_MODE="clear"
    DOCKER_MIRRORS_STR=""
  elif [[ -z "$trimmed" ]]; then
    if [[ "${DOCKER_MIRRORS_EXPLICIT:-0}" = "1" || " ${FUNCNAME[*]} " == *" _interactive_config "* ]]; then
      _DOCKER_MIRRORS_MODE="clear"
    else
      _DOCKER_MIRRORS_MODE="preserve"
    fi
  else
    local -a _ms=()
    local first=1 m mirrors_json=""
    IFS=',' read -ra _ms <<< "$raw"
    for m in "${_ms[@]}"; do
      m="${m//[[:space:]]/}"
      [[ -z "$m" ]] && continue
      if ! _validate_docker_mirror_url "$m"; then
        warn "无效 Docker 镜像源地址: ${m}（须为有效 http:// 或 https:// URL）"
        return 1
      fi
      # 官方源不需要写入 registry-mirrors
      if [[ "${m%/}" = "https://registry-1.docker.io" || "${m%/}" = "https://index.docker.io" ]]; then
        continue
      fi
      [[ $first -eq 1 ]] && first=0 || mirrors_json+=", "
      mirrors_json+="\"${m%/}\""
    done
    if [[ -n "$mirrors_json" ]]; then
      _DOCKER_MIRRORS_MODE="set"
      _DOCKER_DESIRED_JSON="$(printf '{"registry-mirrors":[%s],"live-restore":true,"log-driver":"json-file","log-opts":{"max-size":"20m","max-file":"5"}}' "$mirrors_json")"
      return 0
    else
      _DOCKER_MIRRORS_MODE="clear"
    fi
  fi

  _DOCKER_DESIRED_JSON='{"live-restore":true,"log-driver":"json-file","log-opts":{"max-size":"20m","max-file":"5"}}'
  return 0
}

_docker_daemon_desired_json() {
  _prepare_docker_daemon_desired || return 1
  printf '%s' "$_DOCKER_DESIRED_JSON"
}

_merge_docker_daemon_json() {
  local dest="$1" desired="${2:-}" mode="${3:-}"
  if [[ -z "$desired" || -z "$mode" ]]; then
    _prepare_docker_daemon_desired || return 1
    [[ -n "$desired" ]] || desired="$_DOCKER_DESIRED_JSON"
    [[ -n "$mode" ]] || mode="$_DOCKER_MIRRORS_MODE"
  else
    # 调用方直传 desired JSON 时，校验其中每个 registry-mirror URL 合法性并自动判断模式
    if command -v python3 &>/dev/null; then
      python3 - "$desired" <<'PY' || return 1
import json, re, sys
d = json.loads(sys.argv[1])
re_url = re.compile(r"^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?(/[A-Za-z0-9._~:/?#@!$&()*+,;=%-]*)?$")
for m in d.get("registry-mirrors", []):
    if not isinstance(m, str) or m == "-" or not re_url.match(m):
        sys.exit(1)
PY
    fi
    if [[ "$desired" == *'"registry-mirrors"'* ]]; then
      mode="set"
    elif [[ "${DOCKER_MIRRORS_CLEAR:-0}" = "1" || "${DOCKER_MIRRORS_EXPLICIT:-0}" = "1" ]]; then
      mode="clear"
    else
      mode="preserve"
    fi
  fi

  local py_bin=""
  if command -v python3 &>/dev/null; then
    py_bin="python3"
  elif command -v python &>/dev/null; then
    py_bin="python"
  fi

  if [[ -n "$py_bin" ]]; then
    "$py_bin" - "$dest" "$desired" "$mode" <<'PY'
import json, os, re, sys
dest, desired_raw, mode = sys.argv[1], sys.argv[2], sys.argv[3]
desired = json.loads(desired_raw)
re_url = re.compile(r"^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?(/[A-Za-z0-9._~:/?#@!$&()*+,;=%-]*)?$")
for m in desired.get("registry-mirrors", []):
    if not isinstance(m, str) or m == "-" or not re_url.match(m):
        sys.stderr.write("Invalid registry-mirror URL: %r\n" % (m,))
        sys.exit(1)
data = {}
if os.path.exists(dest):
    try:
        with open(dest, "r") as f:
            loaded = json.load(f)
        if isinstance(loaded, dict):
            data = loaded
    except Exception:
        data = {}
existing_mirrors = data.get("registry-mirrors")
data.update(desired)
if mode == "clear":
    data.pop("registry-mirrors", None)
elif mode == "preserve":
    if isinstance(existing_mirrors, list) and existing_mirrors:
        valid_existing = [m for m in existing_mirrors if isinstance(m, str) and re_url.match(m)]
        if valid_existing:
            data["registry-mirrors"] = valid_existing
        else:
            data.pop("registry-mirrors", None)
    else:
        data.pop("registry-mirrors", None)
tmp = dest + ".tmp"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2, sort_keys=True)
    f.write("\n")
os.chmod(tmp, 0o644)
os.replace(tmp, dest)
PY
    return $?
  fi

  if command -v jq &>/dev/null && [[ -f "$dest" ]]; then
    if [[ "$mode" = "clear" ]]; then
      jq --argjson add "$desired" '(. + $add) | del(.["registry-mirrors"])' "$dest" > "${dest}.tmp"
    else
      jq --argjson add "$desired" '. + $add' "$dest" > "${dest}.tmp"
    fi
    chmod 0644 "${dest}.tmp"
    mv "${dest}.tmp" "$dest"
    return $?
  fi

  printf '%s\n' "$desired" > "$dest"
  chmod 0644 "$dest"
}

_configure_docker_daemon() {
  mkdir -p /etc/docker
  chmod 0755 /etc/docker 2>/dev/null || true
  local dest="/etc/docker/daemon.json" before="" after=""
  _prepare_docker_daemon_desired || die "Docker 镜像源配置包含无效 URL，已拒绝写入 ${dest}"
  [[ -f "$dest" ]] && before="$(cat "$dest")"
  _merge_docker_daemon_json "$dest" "$_DOCKER_DESIRED_JSON" "$_DOCKER_MIRRORS_MODE" || die "写入 Docker daemon.json 失败"
  after="$(cat "$dest")"
  if [[ "$before" != "$after" ]]; then
    systemctl daemon-reload 2>/dev/null || true
    systemctl restart docker 2>/dev/null || true
    docker info &>/dev/null || die "Docker 在更新 daemon.json 后未能启动"
  fi
}

_docker_diagnose_mirror_pull_failure() {
  local img="${1:-}" dj="${LNMP_DOCKER_DAEMON_JSON:-/etc/docker/daemon.json}" has_mirrors=0
  [[ -f "$dj" && -r "$dj" ]] || return 0
  if command -v python3 &>/dev/null; then
    python3 - "$dj" <<'PY' >/dev/null 2>&1 && has_mirrors=1 || has_mirrors=0
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    d = json.load(f)
ms = d.get("registry-mirrors") if isinstance(d, dict) else None
sys.exit(0 if isinstance(ms, list) and any(isinstance(x, str) and x.strip() for x in ms) else 1)
PY
  elif grep -q '"registry-mirrors"' "$dj" 2>/dev/null && grep -qE 'https?://' "$dj" 2>/dev/null; then
    has_mirrors=1
  fi
  [[ "$has_mirrors" -eq 1 ]] || return 0
  warn "检测到 ${dj} 配有 registry-mirrors：旧源 1hdd0hae.mirror.aliyuncs.com(已返回 403)、非腾讯云环境下的 ccr.ccs.tencentyun.com(对 dunglas/* 返回 404 not found) 或白名单源会导致拉取第三方镜像报 not found；可清理失效源(lnmp-init install docker --docker-mirrors=-)、配置代理，或通过 --php-image=<自建ACR镜像> / lnmp-init update lnmp --no-pull 升级（目标镜像: ${img}）"
}

_docker_pull() {
  local img="$1" force="${2:-}"
  [[ -n "$img" ]] || return 1
  if [[ -z "$force" ]] && docker image inspect "$img" &>/dev/null; then
    return 0
  fi
  info "拉取 ${img} ..."
  # daemon.json 的 registry-mirrors 会作用于官方名拉取；不再把第三方镜像 tag 成官方名
  if docker pull "$img"; then
    ok "已拉取 ${img}"
    return 0
  fi
  _docker_diagnose_mirror_pull_failure "$img"
  return 1
}

_docker_add_users() {
  # deploy-site.sh 以 root 运行，默认不把 wheel/devops 加入 docker 组
  if declare -F _drop_devops_docker_group >/dev/null 2>&1; then
    _drop_devops_docker_group
    return 0
  fi
  local u
  getent group docker >/dev/null 2>&1 || return 0
  for u in "${DEVOPS_USER:-devops}" "${WHEEL_USER:-}"; do
    [[ -n "$u" ]] || continue
    gpasswd -d "$u" docker >/dev/null 2>&1 || true
  done
}

_lnmp_containers_exist() {
  local names name
  names="$(docker ps -a --format '{{.Names}}' 2>/dev/null || true)"
  while IFS= read -r name; do
    [[ "$name" == lnmp-* ]] && return 0
  done <<< "$names"
  return 1
}

uninstall_docker() {
  hr; info "卸载 Docker"; echo ""

  if [[ -f "$COMPOSE_FILE" ]] || _lnmp_containers_exist; then
    info "LNMP 依赖 Docker，先卸载 LNMP"
    uninstall_lnmp "all"
  fi

  systemctl stop docker 2>/dev/null || true
  systemctl disable docker 2>/dev/null || true

  if command -v dnf &>/dev/null || command -v yum &>/dev/null; then
    run_pkg remove -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin 2>/dev/null || true
  elif command -v apt-get &>/dev/null; then
    DEBIAN_FRONTEND=noninteractive apt-get remove -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin 2>/dev/null || true
  fi
  /bin/rm -f /usr/local/bin/docker-compose \
    /usr/local/libexec/docker/cli-plugins/docker-compose \
    /usr/libexec/docker/cli-plugins/docker-compose
  ok "Docker 已卸载"
}
