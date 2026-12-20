# shellcheck shell=bash

_build_git_ssh_cmd() {
  # 不传 -i：命令行指定的钥匙会盖过 ~/.ssh/config 里 Host 别名的 IdentityFile。
  # 多仓库部署靠 github-backend 这类别名选用各自的 deploy key。
  printf '%s' "ssh -o StrictHostKeyChecking=accept-new -o BatchMode=yes"
}

_devops_home() {
  local home
  home="$(getent passwd "${DEVOPS_USER}" | cut -d: -f6 || true)"
  [[ -n "$home" ]] || return 1
  printf '%s' "$home"
}

_devops_git() {
  local site_dir="$1"; shift
  local git_ssh home
  git_ssh="$(_build_git_ssh_cmd)"
  git config --global --replace-all safe.directory "${site_dir}" 2>/dev/null || true
  if [[ "$(id -un)" = "${DEVOPS_USER}" ]]; then
    home="$(_devops_home)" || return 1
    env GIT_SSH_COMMAND="$git_ssh" HOME="$home" \
      git -C "$site_dir" "$@"
  elif command -v setpriv >/dev/null 2>&1; then
    home="$(_devops_home)" || return 1
    setpriv --reuid="$(id -u "${DEVOPS_USER}")" --regid="$(id -g "${DEVOPS_USER}")" --init-groups -- \
      env GIT_SSH_COMMAND="$git_ssh" HOME="$home" \
      git -C "$site_dir" "$@"
  else
    runuser -u "${DEVOPS_USER}" -- env GIT_SSH_COMMAND="$git_ssh" git -C "$site_dir" "$@"
  fi
}

_git_branch_file() {
  printf '%s/%s.git-branch' "$NGINX_CONF" "$(basename "$1")"
}

_git_record_branch() {
  local site_dir="$1" branch="$2"
  [[ -n "$branch" ]] || return 0
  _validate_git_ref "$branch" || return 0
  mkdir -p "$NGINX_CONF"
  printf '%s\n' "$branch" > "$(_git_branch_file "$site_dir")"
}

_git_recorded_branch() {
  local f
  f="$(_git_branch_file "$1")"
  [[ -f "$f" ]] || return 1
  head -n1 "$f" | tr -d '[:space:]' || true
}

_git_fetch_checkout() {
  local site_dir="$1" ref="$2" cur=""
  _validate_git_ref "$ref" || die "无效 git ref: ${ref}"
  info "git fetch 并 checkout ${ref}..."
  _devops_git "$site_dir" fetch --all --tags || die "git fetch 失败"
  cur="$(_devops_git "$site_dir" symbolic-ref --short -q HEAD 2>/dev/null || true)"
  [[ -n "$cur" ]] && _git_record_branch "$site_dir" "$cur"
  if _devops_git "$site_dir" rev-parse --verify --quiet "refs/remotes/origin/${ref}" >/dev/null; then
    _devops_git "$site_dir" checkout -B "$ref" "origin/${ref}" -- || die "git checkout ${ref} 失败"
    _git_record_branch "$site_dir" "$ref"
  else
    _devops_git "$site_dir" checkout "$ref" -- || die "git checkout ${ref} 失败"
  fi
}

_git_pull_or_clone() {
  local site_dir="$1" git_repo="${2:-}" git_branch="${3:-}" cur="" home=""
  _validate_git_repo "$git_repo" || die "无效 Git 仓库地址"
  [[ -z "$git_branch" ]] || _validate_git_ref "$git_branch" || die "无效分支名: ${git_branch}"

  if [[ -d "${site_dir}/.git" ]]; then
    if [[ -z "$git_branch" ]] && ! _devops_git "$site_dir" symbolic-ref -q HEAD >/dev/null; then
      git_branch="$(_git_recorded_branch "$site_dir" || true)"
    fi
    if [[ -n "$git_branch" ]]; then
      info "已有仓库，切换到分支 ${git_branch} 并拉取"
      _devops_git "$site_dir" fetch origin "$git_branch" || die "git fetch 失败，请检查分支名与 SSH Key"
      _devops_git "$site_dir" checkout "$git_branch" -- || die "git checkout 失败"
      _devops_git "$site_dir" pull --ff-only || die "git pull 失败，请检查 SSH Key"
      _git_record_branch "$site_dir" "$git_branch"
    else
      info "已有仓库，执行 git pull"
      if _devops_git "$site_dir" symbolic-ref -q HEAD >/dev/null; then
        _devops_git "$site_dir" pull --ff-only || die "git pull 失败，请检查 SSH Key"
        cur="$(_devops_git "$site_dir" symbolic-ref --short -q HEAD 2>/dev/null || true)"
        [[ -n "$cur" ]] && _git_record_branch "$site_dir" "$cur"
      else
        die "当前是 detached HEAD，请指定 --git-branch 后再更新"
      fi
    fi
  elif [[ -n "$git_repo" ]]; then
    local git_ssh
    git_ssh="$(_build_git_ssh_cmd)"
    if [[ -n "$git_branch" ]]; then
      info "首次 clone（分支: ${git_branch}）..."
      if command -v setpriv >/dev/null 2>&1; then
        home="$(_devops_home)" || die "无法读取 ${DEVOPS_USER} 家目录"
        setpriv --reuid="$(id -u "${DEVOPS_USER}")" --regid="$(id -g "${DEVOPS_USER}")" --init-groups -- \
          env GIT_SSH_COMMAND="$git_ssh" HOME="$home" \
          git clone -b "$git_branch" -- "$git_repo" "$site_dir" \
          || die "git clone 失败，请检查分支名与 SSH Key"
      else
        runuser -u "${DEVOPS_USER}" -- env GIT_SSH_COMMAND="$git_ssh" \
          git clone -b "$git_branch" -- "$git_repo" "$site_dir" \
          || die "git clone 失败，请检查分支名与 SSH Key"
      fi
    else
      info "首次 clone..."
      if command -v setpriv >/dev/null 2>&1; then
        home="$(_devops_home)" || die "无法读取 ${DEVOPS_USER} 家目录"
        setpriv --reuid="$(id -u "${DEVOPS_USER}")" --regid="$(id -g "${DEVOPS_USER}")" --init-groups -- \
          env GIT_SSH_COMMAND="$git_ssh" HOME="$home" \
          git clone -- "$git_repo" "$site_dir" \
          || die "git clone 失败，请检查 SSH Key"
      else
        runuser -u "${DEVOPS_USER}" -- env GIT_SSH_COMMAND="$git_ssh" \
          git clone -- "$git_repo" "$site_dir" \
          || die "git clone 失败，请检查 SSH Key"
      fi
    fi
    cur="$(_devops_git "$site_dir" symbolic-ref --short -q HEAD 2>/dev/null || true)"
    [[ -n "$git_branch" ]] && cur="$git_branch"
    [[ -n "$cur" ]] && _git_record_branch "$site_dir" "$cur"
  else
    return 1
  fi
}

deploy_code() {
  local domain="$1" git_repo="$2" git_branch="${3:-}"
  require_domain "$domain"
  local site_dir="${WWW_ROOT}/${domain}"

  chmod 755 /data 2>/dev/null || true
  local _dg
  _dg=$(id -gn "${DEVOPS_USER}" 2>/dev/null || echo "${DEVOPS_USER}")
  chown root:"${_dg}" "${DATA_DIR}" 2>/dev/null || true
  chmod 771 "${DATA_DIR}"
  mkdir -p "${WWW_ROOT}"
  chown "${DEVOPS_USER}:${DEVOPS_USER}" "${WWW_ROOT}"
  chmod a+rx "${WWW_ROOT}" 2>/dev/null || true

  if [[ -z "$git_repo" ]]; then
    mkdir -p "${site_dir}"
    info "Git 地址为空，已跳过 clone/pull；请确保代码已在 ${site_dir}"
  else
    _git_pull_or_clone "${site_dir}" "${git_repo}" "${git_branch}"
  fi

  chown -R "${DEVOPS_USER}:${DEVOPS_USER}" "${site_dir}"
  local _dc_st="${SITE_TYPE:-}"
  if [[ -z "$_dc_st" ]]; then
    _dc_st="$(_site_type_for_domain "$domain")"
  fi
  local _dc_fe=""
  [[ "$_dc_st" = "frontend" ]] && _dc_fe=$(effective_frontend_subdir "$domain")
  if [[ "$_dc_st" != "pm2" && "$_dc_st" != "spring" ]]; then
    fix_site_readable_for_nginx "$domain" "$_dc_st" "$_dc_fe"
  fi
}

