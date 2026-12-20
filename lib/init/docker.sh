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
  if ! grep -q "Alibaba Cloud Linux 4" /etc/os-release 2>/dev/null \
     && ! _is_amazon_linux; then
    return 0
  fi
  grep -q '\$releasever' /etc/yum.repos.d/docker-ce.repo 2>/dev/null \
    && sed -i 's|\$releasever|9|g' /etc/yum.repos.d/docker-ce.repo || true
}

_rewrite_docker_ce_repo_aliyun() {
  [[ -f /etc/yum.repos.d/docker-ce.repo ]] || return 0
  sed -i 's|https://download.docker.com|https://mirrors.aliyun.com/docker-ce|g' /etc/yum.repos.d/docker-ce.repo
  sed -i 's|http://download.docker.com|https://mirrors.aliyun.com/docker-ce|g' /etc/yum.repos.d/docker-ce.repo
  sed -i 's|http://mirrors.aliyun.com|https://mirrors.aliyun.com|g' /etc/yum.repos.d/docker-ce.repo
  sed -i 's|http://mirrors.cloud.aliyuncs.com|https://mirrors.cloud.aliyuncs.com|g' /etc/yum.repos.d/docker-ce.repo
}

_install_docker_alinux() {
  dnf update dnf -y 2>/dev/null || true
  dnf clean packages 2>/dev/null || true
  /bin/rm -f /etc/yum.repos.d/docker*.repo

  if fetch_url "https://mirrors.cloud.aliyuncs.com/docker-ce/linux/centos/docker-ce.repo" "/tmp/docker-ce.repo"; then
    cp /tmp/docker-ce.repo /etc/yum.repos.d/docker-ce.repo
    sed -i 's|https://mirrors.aliyun.com|https://mirrors.cloud.aliyuncs.com|g' /etc/yum.repos.d/docker-ce.repo
    sed -i 's|http://mirrors.aliyun.com|https://mirrors.cloud.aliyuncs.com|g' /etc/yum.repos.d/docker-ce.repo
    sed -i 's|http://mirrors.cloud.aliyuncs.com|https://mirrors.cloud.aliyuncs.com|g' /etc/yum.repos.d/docker-ce.repo
  else
    fetch_url "https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo" "/etc/yum.repos.d/docker-ce.repo" \
      || die "无法下载 Docker CE 仓库配置"
    _rewrite_docker_ce_repo_aliyun
  fi
  /bin/rm -f /tmp/docker-ce.repo
  _rewrite_docker_ce_repo_aliyun

  if grep -q "Alibaba Cloud Linux 3" /etc/os-release 2>/dev/null; then
    dnf -y install dnf-plugin-releasever-adapter --repo alinux3-plus 2>/dev/null || true
  else
    _fix_alinux4_docker_repo
  fi

  dnf -y install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

_install_docker_rhel_aliyun() {
  /bin/rm -f /etc/yum.repos.d/docker*.repo
  if command -v dnf &>/dev/null; then
    dnf config-manager --add-repo https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo
  else
    yum-config-manager --add-repo https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo
  fi
  _rewrite_docker_ce_repo_aliyun
  _fix_alinux4_docker_repo
}

_install_docker_amazonlinux() {
  run_pkg clean all 2>/dev/null || true
  dnf remove -y docker docker-client docker-client-latest docker-common \
    docker-latest docker-latest-logrotate docker-logrotate docker-engine 2>/dev/null || true
  run_pkg install -y dnf-plugins-core 2>/dev/null || true

  _install_docker_rhel_aliyun
  dnf -y install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

_install_docker_centos() {
  run_pkg clean all 2>/dev/null || true
  run_pkg install -y yum-utils 2>/dev/null || true

  _install_docker_rhel_aliyun
  run_pkg install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

_install_docker_debian() {
  DEBIAN_FRONTEND=noninteractive apt-get update -y
  DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl gnupg lsb-release
  install -m 0755 -d /etc/apt/keyrings
  local distro gpg_tmp
  distro="$(. /etc/os-release && echo "$ID")"
  gpg_tmp="$(mktemp)"
  if ! fetch_url "https://mirrors.aliyun.com/docker-ce/linux/${distro}/gpg" "$gpg_tmp"; then
    fetch_url "https://download.docker.com/linux/${distro}/gpg" "$gpg_tmp" \
      || { rm -f "$gpg_tmp"; die "下载 Docker GPG 密钥失败"; }
  fi
  gpg --dearmor -o /etc/apt/keyrings/docker.gpg "$gpg_tmp" \
    || { rm -f "$gpg_tmp"; die "导入 Docker GPG 密钥失败"; }
  rm -f "$gpg_tmp"
  chmod a+r /etc/apt/keyrings/docker.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
    https://mirrors.aliyun.com/docker-ce/linux/${distro} \
    $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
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

_ensure_compose() {
  if docker compose version &>/dev/null || command -v docker-compose &>/dev/null; then
    return 0
  fi
  local carch asset url sum_url tmp tmp_sum expect
  carch="$(_compose_linux_arch)" || die "不支持的架构，无法安装 docker-compose: $(uname -m)"
  asset="docker-compose-linux-${carch}"
  url="${GH_PROXY:+${GH_PROXY}/}https://github.com/docker/compose/releases/download/v2.29.2/${asset}"
  sum_url="${GH_PROXY:+${GH_PROXY}/}https://github.com/docker/compose/releases/download/v2.29.2/${asset}.sha256"
  tmp="$(mktemp)"
  tmp_sum="$(mktemp)"
  fetch_url "$url" "$tmp" || { rm -f "$tmp" "$tmp_sum"; die "下载 docker-compose 失败"; }
  fetch_url "$sum_url" "$tmp_sum" || { rm -f "$tmp" "$tmp_sum"; die "下载 docker-compose 校验和失败"; }
  expect="$(awk '{print $1}' "$tmp_sum" | tr -d '[:space:]' || true)"
  _verify_sha256 "$tmp" "$expect" || { rm -f "$tmp" "$tmp_sum"; die "docker-compose 校验和不匹配"; }
  mv "$tmp" /usr/local/bin/docker-compose
  chmod +x /usr/local/bin/docker-compose
  rm -f "$tmp_sum"
}

_docker_daemon_desired_json() {
  local mirrors_json=""
  if [[ -n "${DOCKER_MIRRORS_STR:-}" ]]; then
    IFS=',' read -ra _ms <<< "$DOCKER_MIRRORS_STR"
    local first=1 m
    for m in "${_ms[@]}"; do
      m="${m//[[:space:]]/}"
      [[ -z "$m" ]] && continue
      [[ $first -eq 1 ]] && first=0 || mirrors_json+=", "
      mirrors_json+="\"${m}\""
    done
  fi
  if [[ -n "$mirrors_json" ]]; then
    printf '{"registry-mirrors":[%s],"live-restore":true,"log-driver":"json-file","log-opts":{"max-size":"20m","max-file":"5"}}' "$mirrors_json"
  else
    printf '{"live-restore":true,"log-driver":"json-file","log-opts":{"max-size":"20m","max-file":"5"}}'
  fi
}

_merge_docker_daemon_json() {
  local dest="$1" desired="$2"
  if command -v python3 &>/dev/null; then
    python3 - "$dest" "$desired" <<'PY'
import json, os, sys
dest, desired_raw = sys.argv[1], sys.argv[2]
desired = json.loads(desired_raw)
data = {}
if os.path.exists(dest):
    try:
        with open(dest, "r", encoding="utf-8") as f:
            loaded = json.load(f)
        if isinstance(loaded, dict):
            data = loaded
    except Exception:
        data = {}
data.update(desired)
if "registry-mirrors" not in desired:
    data.pop("registry-mirrors", None)
tmp = dest + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, sort_keys=True)
    f.write("\n")
os.replace(tmp, dest)
PY
    return $?
  fi
  if command -v python &>/dev/null; then
    python - "$dest" "$desired" <<'PY'
import json, os, sys
dest, desired_raw = sys.argv[1], sys.argv[2]
desired = json.loads(desired_raw)
data = {}
if os.path.exists(dest):
    try:
        with open(dest, "r") as f:
            loaded = json.load(f)
        if isinstance(loaded, dict):
            data = loaded
    except Exception:
        data = {}
data.update(desired)
if "registry-mirrors" not in desired:
    data.pop("registry-mirrors", None)
tmp = dest + ".tmp"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2, sort_keys=True)
    f.write("\n")
os.replace(tmp, dest)
PY
    return $?
  fi
  if command -v jq &>/dev/null && [[ -f "$dest" ]]; then
    jq --argjson add "$desired" '. + $add' "$dest" > "${dest}.tmp" && mv "${dest}.tmp" "$dest"
    return $?
  fi
  printf '%s\n' "$desired" > "$dest"
}

_configure_docker_daemon() {
  mkdir -p /etc/docker
  local dest="/etc/docker/daemon.json" desired before="" after=""
  desired="$(_docker_daemon_desired_json)"
  [[ -f "$dest" ]] && before="$(cat "$dest")"
  _merge_docker_daemon_json "$dest" "$desired" || die "写入 Docker daemon.json 失败"
  after="$(cat "$dest")"
  if [[ "$before" != "$after" ]]; then
    systemctl daemon-reload 2>/dev/null || true
    systemctl restart docker 2>/dev/null || true
    docker info &>/dev/null || die "Docker 在更新 daemon.json 后未能启动"
  fi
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
  /bin/rm -f /usr/local/bin/docker-compose
  ok "Docker 已卸载"
}
