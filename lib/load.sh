# shellcheck shell=bash

_lib_sha256_file() {
  local file="$1"
  if command -v sha256sum &>/dev/null; then
    sha256sum "$file" | awk '{print tolower($1)}'
  elif command -v shasum &>/dev/null; then
    shasum -a 256 "$file" | awk '{print tolower($1)}'
  else
    echo "✗ 缺少 sha256sum/shasum，无法校验模块: ${file}" >&2
    exit 1
  fi
}

_lib_expected_sha256() {
  local manifest="$1" rel="$2"
  awk -v f="$rel" '
    {
      sub(/\r$/, "")
      if ($0 ~ /^[[:space:]]*(#|$)/) next
      p = $2
      sub(/^\*/, "", p)
      sub(/^\.\//, "", p)
      if (p == f) {
        print tolower($1)
        exit
      }
    }
  ' "$manifest"
}

_source_lib() {
  local rel="$1"
  [[ -n "$rel" && "$rel" != /* && "$rel" != *".."* && "$rel" =~ ^lib/[A-Za-z0-9._/-]+\.sh$ ]] || {
    echo "✗ 非法模块路径: ${rel}" >&2
    exit 1
  }
  local path="${SCRIPT_DIR}/${rel}"
  if [[ ! -f "$path" ]]; then
    if [[ -z "${_LIB_TMPDIR:-}" ]]; then
      _LIB_TMPDIR="$(mktemp -d)"
      # shellcheck disable=SC2034
      _LIB_TMP_FOR_CLEANUP="$_LIB_TMPDIR"
      if [[ "${_LIB_CLEANUP_REGISTERED:-0}" != "1" ]]; then
        trap 'rm -rf "${_LIB_TMPDIR}"' EXIT
      fi
    fi
    path="${_LIB_TMPDIR}/${rel}"
    mkdir -p "$(dirname "$path")"
    if [[ "${ALLOW_REMOTE_LIB:-0}" != "1" ]]; then
      echo "✗ 缺少本地模块 ${rel}。请使用完整仓库，或设置 ALLOW_REMOTE_LIB=1 后再下载" >&2
      exit 1
    fi
    if [[ -z "${_LIB_RAW_BASE:-}" ]]; then
      _lib_raw_base_from_checkout
    fi
    [[ -n "${_LIB_RAW_BASE:-}" ]] || { echo "✗ 远程下载模块需要显式设置 _LIB_RAW_BASE" >&2; exit 1; }
    echo "  ↓ 下载依赖 ${rel} ..." >&2
    [[ -n "${_LIB_SHA256_FILE:-}" && -f "${_LIB_SHA256_FILE}" ]] || { echo "✗ 远程下载模块需要 _LIB_SHA256_FILE 校验清单" >&2; exit 1; }
    local url="${_LIB_RAW_BASE%/}/${rel}"
    if command -v curl &>/dev/null; then
      curl -fsSL --connect-timeout 10 --max-time 60 "$url" -o "$path" || { echo "✗ 下载失败: ${url}" >&2; exit 1; }
    elif command -v wget &>/dev/null; then
      wget -q --timeout=30 -O "$path" "$url" || { echo "✗ 下载失败: ${url}" >&2; exit 1; }
    else
      echo "✗ 缺少 curl/wget，无法下载依赖: ${rel}" >&2; exit 1
    fi
    local expect got
    expect="$(_lib_expected_sha256 "${_LIB_SHA256_FILE}" "$rel")"
    got="$(_lib_sha256_file "$path")"
    [[ -n "$expect" && "$expect" = "$got" ]] || { echo "✗ 模块校验失败: ${rel}" >&2; exit 1; }
  fi
  # shellcheck disable=SC1090
  . "$path"
}

_lib_raw_base_from_checkout() {
  _LIB_RAW_BASE="${_LIB_RAW_BASE:-}"
  if [[ -n "$_LIB_RAW_BASE" ]]; then
    _LIB_RAW_BASE="${_LIB_RAW_BASE%/}"
    return 0
  fi
  if [[ -n "${SCRIPT_DIR:-}" && -d "${SCRIPT_DIR}/.git" ]] && command -v git &>/dev/null; then
    local _lib_branch _lib_origin
    # devops 读取 root 仓库前需要 safe.directory，否则 git 会因 dubious ownership 失败。
    _lib_branch="$(git -c "safe.directory=${SCRIPT_DIR}" -C "$SCRIPT_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    if [[ "$_lib_branch" = "HEAD" ]]; then
      _lib_branch="$(git -c "safe.directory=${SCRIPT_DIR}" -C "$SCRIPT_DIR" rev-parse HEAD 2>/dev/null || true)"
    fi
    _lib_origin="$(git -c "safe.directory=${SCRIPT_DIR}" -C "$SCRIPT_DIR" remote get-url origin 2>/dev/null || true)"
    if [[ -n "$_lib_branch" ]]; then
      if [[ "$_lib_origin" == *github.com*sliiu/linux-lnmp-deploy* ]]; then
        _LIB_RAW_BASE="https://raw.githubusercontent.com/sliiu/linux-lnmp-deploy/${_lib_branch}"
      else
        _LIB_RAW_BASE="https://gitee.com/sliiu/alibaba-cloud-ecs-deployment/raw/${_lib_branch}"
      fi
    fi
  fi
  if [[ -z "$_LIB_RAW_BASE" ]]; then
    _LIB_RAW_BASE="https://gitee.com/sliiu/alibaba-cloud-ecs-deployment/raw/${REPO_BRANCH:-main}"
  fi
  # git 失败时上面的探测必须保持成功，否则 set -e 会让 webhook serve 静默退出。
  return 0
}
