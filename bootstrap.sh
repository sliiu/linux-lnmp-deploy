#!/bin/bash
# 推荐：先 clone 仓库再执行，不要把远程脚本直接 pipe 进 bash。
# 若下载单个 bootstrap.sh，请设置 BOOTSTRAP_SHA256 核对后再运行。
set -euo pipefail

# 从管道或进程替换执行时 BASH_SOURCE 为空、stdin 或 /dev/fd/* FIFO（非普通文件）；拒绝无完整性校验的在线直跑
if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" = "bash" || "${BASH_SOURCE[0]}" = "-" \
  || "${BASH_SOURCE[0]}" = "/dev/stdin" || "${BASH_SOURCE[0]}" = /dev/fd/* \
  || "${BASH_SOURCE[0]}" = /proc/*/fd/* || ! -f "${BASH_SOURCE[0]}" ]]; then
  echo "✗ 拒绝从管道或进程替换（如 curl | bash 或 bash <(curl ...)）执行 bootstrap。请先下载脚本文件到本地并校验 SHA-256 后再运行" >&2
  exit 1
fi

if [[ "${_BOOTSTRAP_SOURCE_ONLY:-0}" != "1" && "$(id -u)" -ne 0 ]]; then
  echo "✗ 请使用 root 执行" >&2
  exit 1
fi

_boot_sha256_file() {
  local file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file" | awk '{print tolower($1)}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$file" | awk '{print tolower($1)}'
  else
    echo "✗ 缺少 sha256sum/shasum，无法校验 bootstrap.sh" >&2
    exit 1
  fi
}

_boot_ensure_git() {
  command -v git >/dev/null 2>&1 && return 0
  if   command -v dnf      >/dev/null 2>&1; then dnf install -y git
  elif command -v yum      >/dev/null 2>&1; then yum install -y git
  elif command -v apt-get  >/dev/null 2>&1; then DEBIAN_FRONTEND=noninteractive apt-get update -y && DEBIAN_FRONTEND=noninteractive apt-get install -y git
  else echo "✗ 请先安装 git" >&2; exit 1
  fi
}

_boot_norm_url() {
  local u="$1"
  u="${u%/}"
  u="${u%.git}"
  printf '%s' "$u"
}

_boot_origin_allowed() {
  local got want
  got="$(_boot_norm_url "$1")"
  want="$(_boot_norm_url "${REPO_URL:-https://gitee.com/sliiu/alibaba-cloud-ecs-deployment.git}")"
  [[ "$got" = "$want" ]] && return 0
  case "$got" in
    https://gitee.com/sliiu/alibaba-cloud-ecs-deployment|git@gitee.com:sliiu/alibaba-cloud-ecs-deployment|ssh://git@gitee.com/sliiu/alibaba-cloud-ecs-deployment) return 0 ;;
    https://github.com/sliiu/linux-lnmp-deploy|git@github.com:sliiu/linux-lnmp-deploy|ssh://git@github.com/sliiu/linux-lnmp-deploy) return 0 ;;
  esac
  return 1
}

_boot_mode_only_change() {
  local dir="$1" f="$2" added deleted
  git -C "$dir" diff --cached --quiet -- "$f" || return 1
  [[ -n "$(git -C "$dir" status --porcelain -- "$f" 2>/dev/null)" ]] || return 1
  while IFS=$'\t' read -r added deleted _; do
    [[ -n "${added:-}" ]] || continue
    [[ "$added" = "0" && "$deleted" = "0" ]] || return 1
  done < <(git -C "$dir" diff --numstat -- "$f")
  return 0
}

_boot_restore_mode_only() {
  local dir="$1" path rel
  for path in "${dir}/bootstrap.sh" "${dir}/init.sh" "${dir}/deploy-site.sh" "${dir}/scripts/"*; do
    [[ -f "$path" ]] || continue
    rel="${path#"${dir}/"}"
    if _boot_mode_only_change "$dir" "$rel"; then
      git -C "$dir" checkout -- "$rel"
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
  local dir="$1" refspec
  refspec="+refs/heads/${REPO_BRANCH}:refs/remotes/origin/${REPO_BRANCH}"
  git -C "$dir" config remote.origin.fetch "+refs/heads/*:refs/remotes/origin/*" 2>/dev/null || true
  if [[ "$(git -C "$dir" rev-parse --is-shallow-repository 2>/dev/null || true)" = "true" ]]; then
    git -C "$dir" fetch --unshallow origin "$refspec" || git -C "$dir" fetch origin "$refspec"
  else
    git -C "$dir" fetch origin "$refspec"
  fi
}

# 仓库内运行：只做快进更新，不 reset --hard，也不切换到其他分支；若之前处于游离提交且可快进，则落回跟踪分支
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
  if [[ "$head" = "HEAD" ]]; then
    if ! git -C "$dir" merge-base --is-ancestor HEAD "refs/remotes/origin/${REPO_BRANCH}" 2>/dev/null; then
      echo "✗ ${dir} 游离 HEAD 无法快进到 origin/${REPO_BRANCH}" >&2
      exit 1
    fi
    git -C "$dir" checkout -B "$REPO_BRANCH" "refs/remotes/origin/${REPO_BRANCH}"
    git -C "$dir" branch --set-upstream-to="origin/${REPO_BRANCH}" "$REPO_BRANCH" >/dev/null 2>&1 || true
  else
    git -C "$dir" merge --ff-only "refs/remotes/origin/${REPO_BRANCH}" || {
      echo "✗ ${dir} 无法快进到 origin/${REPO_BRANCH}" >&2
      exit 1
    }
    git -C "$dir" branch --set-upstream-to="origin/${REPO_BRANCH}" "$REPO_BRANCH" >/dev/null 2>&1 || true
  fi
}

_boot_normalize_commit() {
  printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]'
}

_boot_require_commit() {
  REPO_COMMIT="$(_boot_normalize_commit "${REPO_COMMIT:-}")"
  [[ "$REPO_COMMIT" =~ ^[0-9a-f]{40}$ ]] || {
    echo "✗ 从远程 clone/更新必须设置 REPO_COMMIT 为 40 位提交 SHA" >&2
    exit 1
  }
}

_boot_checkout_target() {
  local dir="$1" got branch_tip refspec
  refspec="+refs/heads/${REPO_BRANCH}:refs/remotes/origin/${REPO_BRANCH}"
  git -C "$dir" config remote.origin.fetch "+refs/heads/*:refs/remotes/origin/*" 2>/dev/null || true
  git -C "$dir" fetch --depth=1 origin "$refspec" || git -C "$dir" fetch origin "$refspec"
  branch_tip="$(git -C "$dir" rev-parse "refs/remotes/origin/${REPO_BRANCH}" 2>/dev/null || true)"

  if [[ -z "${REPO_COMMIT:-}" || "$REPO_COMMIT" = "$branch_tip" ]]; then
    git -C "$dir" checkout -B "$REPO_BRANCH" "refs/remotes/origin/${REPO_BRANCH}"
    git -C "$dir" branch --set-upstream-to="origin/${REPO_BRANCH}" "$REPO_BRANCH" >/dev/null 2>&1 || true
  else
    if ! git -C "$dir" cat-file -e "${REPO_COMMIT}^{commit}" 2>/dev/null; then
      git -C "$dir" fetch --depth=1 origin "$REPO_COMMIT" \
        || git -C "$dir" fetch origin "$REPO_COMMIT"
    fi
    git -C "$dir" checkout --detach "$REPO_COMMIT"
  fi

  if [[ -n "${REPO_COMMIT:-}" ]]; then
    got="$(git -C "$dir" rev-parse HEAD)"
    [[ "$got" = "$REPO_COMMIT" ]] || {
      echo "✗ ${dir} HEAD (${got}) 与 REPO_COMMIT (${REPO_COMMIT}) 不一致" >&2
      exit 1
    }
  fi
}

_boot_sync_cli_links() {
  local dir="$1" bin_dir="${LNMP_BIN_DIR:-/usr/local/bin}" helper dst
  [[ "${BOOTSTRAP_NO_LINK:-0}" != "1" ]] || return 0
  if [[ "$(id -u)" -ne 0 && -z "${LNMP_BIN_DIR:-}" ]]; then
    return 0
  fi
  [[ -n "$dir" && -d "$dir" && -f "${dir}/init.sh" && -f "${dir}/deploy-site.sh" ]] || return 0
  dir="$(cd -P "$dir" && pwd)"
  chmod 0755 "${dir}/init.sh" "${dir}/deploy-site.sh" 2>/dev/null || true
  [[ -f "${dir}/bootstrap.sh" ]] && { chmod 0755 "${dir}/bootstrap.sh" 2>/dev/null || true; }
  for helper in "${dir}/scripts/lnmp-"*; do
    [[ -f "$helper" ]] && { chmod 0755 "$helper" 2>/dev/null || true; }
  done
  mkdir -p "$bin_dir" 2>/dev/null || {
    echo "! 无法创建全局命令目录 ${bin_dir}，跳过软链同步" >&2
    return 0
  }
  bin_dir="$(cd -P "$bin_dir" && pwd)"
  for dst in "${bin_dir}/lnmp-init" "${bin_dir}/deploy-site.sh" "${bin_dir}/deploy-site"; do
    if [[ -d "$dst" && ! -L "$dst" ]]; then
      echo "! 目标路径 ${dst} 已存在且为目录，跳过覆盖软链接" >&2
      return 0
    fi
  done
  ln -sfn "${dir}/init.sh" "${bin_dir}/lnmp-init"
  ln -sfn "${dir}/deploy-site.sh" "${bin_dir}/deploy-site.sh"
  ln -sfn "${dir}/deploy-site.sh" "${bin_dir}/deploy-site"
  if [[ "$bin_dir" != "$dir" && -d "${bin_dir}/lib" && ! -L "${bin_dir}/lib" ]] \
    && [[ -f "${bin_dir}/lib/common.sh" || -f "${bin_dir}/lib/load.sh" ]]; then
    echo "! 检测到 ${bin_dir}/lib 存在旧版拷贝残留，建议清理过时副本" >&2
  fi
}

# P2-22：加固镜像（umask 077）下 clone 的仓库对 devops 不可读，sudo deploy-site 也会因祖先目录缺 o+x 失败
_boot_repo_readable() {
  local dir="$1" d f p uid mode
  [[ -n "$dir" && -d "$dir" ]] || return 0
  [[ "$(id -u)" -eq 0 || "${BOOTSTRAP_TEST_REPO_PERMS:-0}" = "1" ]] || return 0
  dir="$(cd -P "$dir" && pwd)"
  chmod a+rX "$dir" 2>/dev/null || true
  for d in lib scripts; do
    [[ -d "${dir}/${d}" && ! -L "${dir}/${d}" ]] && { chmod -R a+rX "${dir}/${d}" 2>/dev/null || true; }
  done
  for f in "${dir}"/*.sh; do
    [[ -f "$f" && ! -L "$f" ]] && { chmod a+r "$f" 2>/dev/null || true; }
  done
  p="$dir"
  while [[ -n "$p" && "$p" != "/" ]]; do
    p="${p%/*}"
    [[ -z "$p" ]] && p="/"
    if [[ -d "$p" && ! -L "$p" ]]; then
      uid="$(stat -c '%u' "$p" 2>/dev/null || stat -f '%u' "$p" 2>/dev/null || echo x)"
      mode="$(stat -c '%a' "$p" 2>/dev/null || stat -f '%Lp' "$p" 2>/dev/null || echo 755)"
      [[ "$mode" =~ ^[0-7]+$ ]] || mode=755
      if [[ "$uid" = "${BOOTSTRAP_TRAVERSE_OWNER_UID:-0}" ]] && (( (8#$mode & 8#0001) == 0 )); then
        chmod o+x "$p" 2>/dev/null || true
      fi
    fi
    [[ "$p" = "/" ]] && break
  done
  return 0
}

if [[ "${_BOOTSTRAP_SOURCE_ONLY:-0}" = "1" ]]; then
  return 0 2>/dev/null || exit 0
fi

# 先确保安装 git，再执行 git rev-parse 判断是否在仓库工作树内
_boot_ensure_git

_boot_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if git -C "$_boot_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  :
else
  [[ -n "${BOOTSTRAP_SHA256:-}" ]] || {
    echo "✗ 从仓库外运行 bootstrap.sh 必须设置 BOOTSTRAP_SHA256" >&2
    exit 1
  }
  _boot_got="$(_boot_sha256_file "${BASH_SOURCE[0]}")"
  _boot_want="$(printf '%s' "${BOOTSTRAP_SHA256}" | tr '[:upper:]' '[:lower:]')"
  if [[ "${_boot_got}" != "${_boot_want}" ]]; then
    echo "✗ bootstrap.sh SHA-256 与 BOOTSTRAP_SHA256 不一致" >&2
    exit 1
  fi
fi

REPO_URL="${REPO_URL:-https://gitee.com/sliiu/alibaba-cloud-ecs-deployment.git}"
REPO_BRANCH="${REPO_BRANCH:-main}"
REPO_COMMIT="$(_boot_normalize_commit "${REPO_COMMIT:-}")"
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

if git -C "$_boot_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  _boot_ff_update "$_boot_dir"
  _boot_repo_readable "$_boot_dir"
  _boot_sync_cli_links "$_boot_dir"
  exec bash "${_boot_dir}/${TARGET}" "$@"
fi

_boot_require_commit

if [[ -d "$INSTALL_DIR/.git" ]]; then
  _boot_require_origin "$INSTALL_DIR"
  _boot_require_clean "$INSTALL_DIR"
  _boot_checkout_target "$INSTALL_DIR"
elif [[ -e "$INSTALL_DIR" ]]; then
  echo "✗ ${INSTALL_DIR} 已存在但不是 git 仓库，拒绝删除" >&2
  exit 1
else
  git clone --depth=1 --branch "$REPO_BRANCH" "$REPO_URL" "$INSTALL_DIR"
  _boot_checkout_target "$INSTALL_DIR"
fi

_boot_repo_readable "$INSTALL_DIR"
_boot_sync_cli_links "$INSTALL_DIR"
exec bash "$INSTALL_DIR/${TARGET}" "$@"
