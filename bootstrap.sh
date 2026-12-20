#!/bin/bash
# 推荐：先 clone 仓库再执行，不要把远程脚本直接 pipe 进 bash。
# 若下载单个 bootstrap.sh，请设置 BOOTSTRAP_SHA256 核对后再运行。
set -euo pipefail

if [[ "$(id -u)" -ne 0 ]]; then
  echo "✗ 请使用 root 执行" >&2
  exit 1
fi

# 从管道执行时 BASH_SOURCE 为空或为 bash/stdin；拒绝无完整性校验的 pipe install
if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" = "bash" || "${BASH_SOURCE[0]}" = "-" || "${BASH_SOURCE[0]}" = "/dev/stdin" ]]; then
  echo "✗ 拒绝从管道执行 bootstrap。请先下载脚本再运行" >&2
  exit 1
fi

_boot_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if git -C "$_boot_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  :
else
  [[ -n "${BOOTSTRAP_SHA256:-}" ]] || {
    echo "✗ 从仓库外运行 bootstrap.sh 必须设置 BOOTSTRAP_SHA256" >&2
    exit 1
  }
  _boot_got="$(sha256sum "${BASH_SOURCE[0]}" | awk '{print $1}')"
  if [[ "${_boot_got}" != "${BOOTSTRAP_SHA256}" ]]; then
    echo "✗ bootstrap.sh SHA-256 与 BOOTSTRAP_SHA256 不一致" >&2
    exit 1
  fi
fi

REPO_URL="${REPO_URL:-https://gitee.com/sliiu/alibaba-cloud-ecs-deployment.git}"
REPO_BRANCH="${REPO_BRANCH:-main}"
REPO_COMMIT="${REPO_COMMIT:-}"
INSTALL_DIR="${INSTALL_DIR:-/opt/alibaba-cloud-ecs-deployment}"

TARGET="${1:-init.sh}"; shift || true
case "$TARGET" in
  init.sh|deploy-site.sh) ;;
  *) echo "✗ 未知目标脚本: ${TARGET}（仅支持 init.sh / deploy-site.sh）" >&2; exit 1 ;;
esac

case "$INSTALL_DIR" in
  /opt/alibaba-cloud-ecs-deployment|/opt/linux-lnmp-deploy) ;;
  *)
    if [[ "${ALLOW_CUSTOM_INSTALL_DIR:-0}" != "1" ]]; then
      echo "✗ INSTALL_DIR 必须是 /opt/alibaba-cloud-ecs-deployment（或设置 ALLOW_CUSTOM_INSTALL_DIR=1）" >&2
      exit 1
    fi
    ;;
esac
[[ "$INSTALL_DIR" != "/" && "$INSTALL_DIR" != "/opt" && "$INSTALL_DIR" != "/usr" ]] || {
  echo "✗ 拒绝危险的 INSTALL_DIR: ${INSTALL_DIR}" >&2
  exit 1
}

if ! command -v git >/dev/null 2>&1; then
  if   command -v dnf      >/dev/null 2>&1; then dnf install -y git
  elif command -v yum      >/dev/null 2>&1; then yum install -y git
  elif command -v apt-get  >/dev/null 2>&1; then DEBIAN_FRONTEND=noninteractive apt-get update -y && DEBIAN_FRONTEND=noninteractive apt-get install -y git
  else echo "✗ 请先安装 git" >&2; exit 1
  fi
fi

_boot_norm_url() {
  local u="$1"
  u="${u%/}"
  u="${u%.git}"
  printf '%s' "$u"
}

_boot_origin_allowed() {
  local got want
  got="$(_boot_norm_url "$1")"
  want="$(_boot_norm_url "$REPO_URL")"
  [[ "$got" = "$want" ]] && return 0
  case "$got" in
    https://gitee.com/sliiu/alibaba-cloud-ecs-deployment|git@gitee.com:sliiu/alibaba-cloud-ecs-deployment|ssh://git@gitee.com/sliiu/alibaba-cloud-ecs-deployment) return 0 ;;
    https://github.com/sliiu/linux-lnmp-deploy|git@github.com:sliiu/linux-lnmp-deploy|ssh://git@github.com/sliiu/linux-lnmp-deploy) return 0 ;;
  esac
  return 1
}

_boot_mode_only_change() {
  local dir="$1" f="$2" added deleted name
  git -C "$dir" diff --cached --quiet -- "$f" || return 1
  [[ -n "$(git -C "$dir" status --porcelain -- "$f" 2>/dev/null)" ]] || return 1
  while IFS=$'\t' read -r added deleted name; do
    [[ -n "${added:-}" ]] || continue
    [[ "$added" = "0" && "$deleted" = "0" ]] || return 1
  done < <(git -C "$dir" diff --numstat -- "$f")
  return 0
}

_boot_restore_mode_only() {
  local dir="$1" f
  for f in bootstrap.sh init.sh deploy-site.sh; do
    [[ -f "${dir}/${f}" ]] || continue
    if _boot_mode_only_change "$dir" "$f"; then
      git -C "$dir" checkout -- "$f"
    fi
  done
}

_boot_require_clean() {
  local dir="$1"
  _boot_restore_mode_only "$dir"
  if [[ -n "$(git -C "$dir" status --porcelain 2>/dev/null)" ]]; then
    echo "✗ ${dir} 有未提交改动，拒绝更新" >&2
    exit 1
  fi
}

_boot_require_origin() {
  local dir="$1" current_url
  current_url="$(git -C "$dir" remote get-url origin 2>/dev/null || true)"
  if [[ -z "$current_url" ]]; then
    echo "✗ ${dir} 缺少 origin，拒绝更新" >&2
    exit 1
  fi
  if ! _boot_origin_allowed "$current_url"; then
    echo "✗ ${dir} 的 origin (${current_url}) 不是允许的仓库地址" >&2
    exit 1
  fi
}

_boot_fetch_branch() {
  local dir="$1"
  if [[ "$(git -C "$dir" rev-parse --is-shallow-repository 2>/dev/null || true)" = "true" ]]; then
    git -C "$dir" fetch --unshallow origin || git -C "$dir" fetch origin
  fi
  git -C "$dir" fetch origin "$REPO_BRANCH"
}

# 仓库内运行：只做快进更新，不 reset --hard，也不切换到其他分支
_boot_ff_update() {
  local dir="$1" head
  _boot_require_origin "$dir"
  _boot_require_clean "$dir"
  head="$(git -C "$dir" rev-parse --abbrev-ref HEAD)"
  if [[ "$head" != "HEAD" && "$head" != "$REPO_BRANCH" ]]; then
    echo "✗ ${dir} 当前分支是 ${head}，拒绝自动更新到 ${REPO_BRANCH}" >&2
    exit 1
  fi
  _boot_fetch_branch "$dir"
  git -C "$dir" merge --ff-only "origin/${REPO_BRANCH}" || {
    echo "✗ ${dir} 无法快进到 origin/${REPO_BRANCH}" >&2
    exit 1
  }
}

_boot_require_commit() {
  [[ "$REPO_COMMIT" =~ ^[0-9a-fA-F]{40}$ ]] || {
    echo "✗ 从远程 clone/更新必须设置 REPO_COMMIT 为 40 位提交 SHA" >&2
    exit 1
  }
}

_boot_checkout_commit() {
  local dir="$1" got
  git -C "$dir" fetch --depth=1 origin "$REPO_COMMIT" \
    || git -C "$dir" fetch origin "$REPO_COMMIT"
  git -C "$dir" checkout --detach "$REPO_COMMIT"
  got="$(git -C "$dir" rev-parse HEAD)"
  [[ "$got" = "$REPO_COMMIT" ]] || {
    echo "✗ ${dir} HEAD (${got}) 与 REPO_COMMIT (${REPO_COMMIT}) 不一致" >&2
    exit 1
  }
}

if git -C "$_boot_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  _boot_ff_update "$_boot_dir"
  exec bash "${_boot_dir}/${TARGET}" "$@"
fi

_boot_require_commit

if [[ -d "$INSTALL_DIR/.git" ]]; then
  _boot_require_origin "$INSTALL_DIR"
  _boot_require_clean "$INSTALL_DIR"
  _boot_checkout_commit "$INSTALL_DIR"
elif [[ -e "$INSTALL_DIR" ]]; then
  echo "✗ ${INSTALL_DIR} 已存在但不是 git 仓库，拒绝删除" >&2
  exit 1
else
  git clone --depth=1 --branch "$REPO_BRANCH" "$REPO_URL" "$INSTALL_DIR"
  _boot_checkout_commit "$INSTALL_DIR"
fi

exec bash "$INSTALL_DIR/${TARGET}" "$@"
