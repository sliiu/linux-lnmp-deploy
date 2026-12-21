# shellcheck shell=bash
_zsh_static_fnm_block() {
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

_zsh_write_global_files() {
  local zshrc_path="$1" zshenv_path="$2"
  local dir
  dir="$(dirname "$zshrc_path")"
  mkdir -p "$dir"
  [[ -f "$zshrc_path" && ! -f "${zshrc_path}.bak" ]] && mv "$zshrc_path" "${zshrc_path}.bak"
  [[ -f "$zshenv_path" && ! -f "${zshenv_path}.bak" ]] && cp "$zshenv_path" "${zshenv_path}.bak"

  cat > "$zshrc_path" <<'ZEOF'
export ZSH="/usr/local/share/ohmyzsh"
export ZSH_DISABLE_COMPFIX="true"
plugins=(git zsh-autosuggestions zsh-syntax-highlighting)
ZSH_THEME="powerlevel10k/powerlevel10k"
source $ZSH/oh-my-zsh.sh
[[ -f /etc/p10k.zsh ]] && source /etc/p10k.zsh
alias ll="ls -l"
alias la="ls -la"
ZEOF

  # 全局 zshenv 仅对已存在 ~/.local/share/fnm 的账户做静态 PATH 注入，
  # 绝不在非交互 zsh -c 中为任意用户创建目录或调用 fnm env 泄漏 fnm_multishells
  {
    printf 'zsh-newuser-install() { return 0 }\n'
    _zsh_static_fnm_block
  } > "$zshenv_path"

  chmod 644 "$zshrc_path" "$zshenv_path"
}

_zsh_sync_devops_zshenv() {
  local u="${DEVOPS_USER:-devops}" home zenv tmp
  id "$u" &>/dev/null || return 0
  home="$(getent passwd "$u" | cut -d: -f6 || true)"
  [[ -n "$home" && -d "$home" ]] || return 0
  zenv="${home}/.zshenv"
  if [[ -f "$zenv" ]]; then
    tmp="$(mktemp)"
    awk '
      /^# >>> node-path init\.sh >>>$/ { skip = 1; next }
      /^# <<< node-path init\.sh <<<$/ { skip = 0; next }
      /^# >>> node init\.sh >>>$/ { skip = 1; next }
      /^# <<< node init\.sh <<<$/ { skip = 0; next }
      !skip { print }
    ' "$zenv" > "$tmp"
    cat "$tmp" > "$zenv"
    rm -f "$tmp"
  fi
  if [[ -d "${home}/.local/share/fnm" ]] || { declare -F is_fnm_ok &>/dev/null && is_fnm_ok; }; then
    _zsh_static_fnm_block >> "$zenv"
    chown "${u}:$(id -gn "$u" 2>/dev/null || printf '%s' "$u")" "$zenv" 2>/dev/null || true
    chmod 644 "$zenv" 2>/dev/null || true
  fi
}

install_zsh() {
  hr; info "安装 Oh-My-Zsh"; echo ""
  run_pkg install -y zsh git

  local gh_prefix="${GH_PROXY%/}"
  local gh_url="${gh_prefix:+${gh_prefix}/}https://github.com"
  local _omz_stage
  _omz_stage="$(mktemp -d /tmp/ohmyzsh.XXXXXX)"
  local -a _omz_repos=(
    "ohmyzsh/ohmyzsh|${_omz_stage}/ohmyzsh|00c141115932577ef6b619e18e9238bf3ffdb283"
    "zsh-users/zsh-autosuggestions|${_omz_stage}/ohmyzsh/plugins/zsh-autosuggestions|e52ee8ca55bcc56a17c828767a3f98f22a68d4eb"
    "zsh-users/zsh-syntax-highlighting|${_omz_stage}/ohmyzsh/plugins/zsh-syntax-highlighting|db085e4661f6aafd24e5acb5b2e17e4dd5dddf3e"
    "romkatv/powerlevel10k|${_omz_stage}/ohmyzsh/themes/powerlevel10k|9f33d6567bf835c84b717f3c3251ef576e61b065"
  )
  local _entry _repo _rest _dir _sha
  for _entry in "${_omz_repos[@]}"; do
    _repo="${_entry%%|*}"
    _rest="${_entry#*|}"
    _dir="${_rest%%|*}"
    _sha="${_rest#*|}"
    _git_clone_pinned "${gh_url}/${_repo}.git" "$_dir" "$_sha" \
      || { /bin/rm -rf "$_omz_stage"; die "clone ${_repo##*/} 失败（可重试或在向导中选择 GitHub 代理）"; }
  done
  /bin/rm -rf /usr/local/share/ohmyzsh
  mkdir -p /usr/local/share
  mv "${_omz_stage}/ohmyzsh" /usr/local/share/ohmyzsh
  /bin/rm -rf "$_omz_stage"

  # 同时兼容 RHEL/ALinux (/etc/zshrc, /etc/zshenv) 与 Debian/Ubuntu (/etc/zsh/zshrc, /etc/zsh/zshenv)
  _zsh_write_global_files /etc/zshrc /etc/zshenv
  if [[ -d /etc/zsh || -f /etc/debian_version ]]; then
    _zsh_write_global_files /etc/zsh/zshrc /etc/zsh/zshenv
  fi
  _zsh_sync_devops_zshenv

  _write_p10k_config

  chmod 755 /usr/local /usr/local/share 2>/dev/null || true
  chown -R root:root /usr/local/share/ohmyzsh
  chmod -R 755 /usr/local/share/ohmyzsh
  chmod 644 /etc/p10k.zsh

  # 移除旧版劫持显式 bash -l 的 /etc/profile.d/lnmp-zsh.sh，仅通过账户默认登录 shell 切换
  /bin/rm -f /etc/profile.d/lnmp-zsh.sh

  local zsh_bin=""
  for z in /usr/bin/zsh /usr/local/bin/zsh /bin/zsh; do
    if [[ -x "$z" ]]; then zsh_bin="$z"; break; fi
  done
  if [[ -n "$zsh_bin" ]]; then
    grep -qxF "$zsh_bin" /etc/shells 2>/dev/null || echo "$zsh_bin" >> /etc/shells
    for u in root "${WHEEL_USER:-}" "${DEVOPS_USER:-}" "${CYBER_ORDINARY:-}" "${CYBER_AUDIT:-}" "${CYBER_SAFE:-}"; do
      if [[ -n "$u" ]] && id "$u" &>/dev/null; then
        usermod -s "$zsh_bin" "$u" 2>/dev/null || chsh -s "$zsh_bin" "$u" 2>/dev/null || true
      fi
    done
  fi
  ok "Oh-My-Zsh 已安装"
}

_write_p10k_config() {
  cat > /etc/p10k.zsh <<'PEOF'
'builtin' 'local' '-a' 'p10k_config_opts'
[[ ! -o 'aliases'         ]] || p10k_config_opts+=('aliases')
[[ ! -o 'sh_glob'         ]] || p10k_config_opts+=('sh_glob')
[[ ! -o 'no_brace_expand' ]] || p10k_config_opts+=('no_brace_expand')
'builtin' 'setopt' 'no_aliases' 'no_sh_glob' 'brace_expand'

() {
  emulate -L zsh -o extended_glob
  unset -m '(POWERLEVEL9K_*|DEFAULT_USER)~POWERLEVEL9K_GITSTATUS_DIR'
  [[ $ZSH_VERSION == (5.<1->*|<6->.*) ]] || return

  typeset -g POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=(dir vcs newline prompt_char)
  typeset -g POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS=(status command_execution_time background_jobs direnv asdf virtualenv anaconda pyenv goenv nodenv nvm nodeenv rbenv rvm fvm luaenv jenv plenv perlbrew phpenv scalaenv haskell_stack kubecontext terraform aws aws_eb_env azure gcloud google_app_cred toolbox context nordvpn ranger yazi nnn lf xplr vim_shell midnight_commander nix_shell chezmoi_shell todo timewarrior taskwarrior per_directory_history newline)

  typeset -g POWERLEVEL9K_MODE=ascii
  typeset -g POWERLEVEL9K_ICON_PADDING=none
  typeset -g POWERLEVEL9K_BACKGROUND=
  typeset -g POWERLEVEL9K_{LEFT,RIGHT}_{LEFT,RIGHT}_WHITESPACE=
  typeset -g POWERLEVEL9K_{LEFT,RIGHT}_SUBSEGMENT_SEPARATOR=' '
  typeset -g POWERLEVEL9K_{LEFT,RIGHT}_SEGMENT_SEPARATOR=
  typeset -g POWERLEVEL9K_ICON_BEFORE_CONTENT=true
  typeset -g POWERLEVEL9K_PROMPT_ADD_NEWLINE=true

  typeset -g POWERLEVEL9K_PROMPT_CHAR_OK_{VIINS,VICMD,VIVIS,VIOWR}_FOREGROUND=76
  typeset -g POWERLEVEL9K_PROMPT_CHAR_ERROR_{VIINS,VICMD,VIVIS,VIOWR}_FOREGROUND=196
  typeset -g POWERLEVEL9K_PROMPT_CHAR_{OK,ERROR}_VIINS_CONTENT_EXPANSION='>'
  typeset -g POWERLEVEL9K_PROMPT_CHAR_{OK,ERROR}_VICMD_CONTENT_EXPANSION='<'
  typeset -g POWERLEVEL9K_PROMPT_CHAR_{OK,ERROR}_VIVIS_CONTENT_EXPANSION='V'
  typeset -g POWERLEVEL9K_PROMPT_CHAR_{OK,ERROR}_VIOWR_CONTENT_EXPANSION='^'
  typeset -g POWERLEVEL9K_PROMPT_CHAR_OVERWRITE_STATE=true

  typeset -g POWERLEVEL9K_DIR_FOREGROUND=31
  typeset -g POWERLEVEL9K_SHORTEN_STRATEGY=truncate_to_unique
  typeset -g POWERLEVEL9K_DIR_SHORTENED_FOREGROUND=103
  typeset -g POWERLEVEL9K_DIR_ANCHOR_FOREGROUND=39
  typeset -g POWERLEVEL9K_DIR_ANCHOR_BOLD=true
  typeset -g POWERLEVEL9K_SHORTEN_FOLDER_MARKER='(.bzr|.citc|.git|.hg|.node-version|.python-version|.go-version|.ruby-version|.lua-version|.java-version|.perl-version|.php-version|.tool-versions|.mise.toml|.shorten_folder_marker|.svn|.terraform|CVS|Cargo.toml|composer.json|go.mod|package.json|stack.yaml)'
  typeset -g POWERLEVEL9K_SHORTEN_DIR_LENGTH=1
  typeset -g POWERLEVEL9K_DIR_MAX_LENGTH=80
  typeset -g POWERLEVEL9K_DIR_MIN_COMMAND_COLUMNS=40
  typeset -g POWERLEVEL9K_DIR_MIN_COMMAND_COLUMNS_PCT=50
  typeset -g POWERLEVEL9K_DIR_SHOW_WRITABLE=v3

  typeset -g POWERLEVEL9K_VCS_BRANCH_ICON=
  typeset -g POWERLEVEL9K_VCS_UNTRACKED_ICON='?'

  function my_git_formatter() {
    emulate -L zsh
    [[ -n $P9K_CONTENT ]] && { typeset -g my_git_format=$P9K_CONTENT; return }
    local meta clean modified untracked conflicted
    if (( $1 )); then
      meta='%f' clean='%76F' modified='%178F' untracked='%39F' conflicted='%196F'
    else
      meta='%244F' clean='%244F' modified='%244F' untracked='%244F' conflicted='%196F'
    fi
    local res branch tag
    [[ -n $VCS_STATUS_LOCAL_BRANCH ]] && {
      branch=${(V)VCS_STATUS_LOCAL_BRANCH}
      (( $#branch > 32 )) && branch[13,-13]=".."
      res+=${clean}${branch//\%/%%}
    }
    [[ -n $VCS_STATUS_TAG && -z $VCS_STATUS_LOCAL_BRANCH ]] && {
      tag=${(V)VCS_STATUS_TAG}
      (( $#tag > 32 )) && tag[13,-13]=".."
      res+=${meta}#${clean}${tag//\%/%%}
    }
    [[ -z $VCS_STATUS_LOCAL_BRANCH && -z $VCS_STATUS_TAG ]] && res+=${meta}@${clean}${VCS_STATUS_COMMIT[1,8]}
    [[ -n ${VCS_STATUS_REMOTE_BRANCH:#$VCS_STATUS_LOCAL_BRANCH} ]] && res+=${meta}:${clean}${(V)VCS_STATUS_REMOTE_BRANCH//\%/%%}
    [[ $VCS_STATUS_COMMIT_SUMMARY == (|*[^[:alnum:]])(wip|WIP)(|[^[:alnum:]]*) ]] && res+=" ${modified}wip"
    (( VCS_STATUS_COMMITS_BEHIND )) && res+=" ${clean}<${VCS_STATUS_COMMITS_BEHIND}"
    (( VCS_STATUS_COMMITS_AHEAD )) && res+="${clean}>${VCS_STATUS_COMMITS_AHEAD}"
    (( VCS_STATUS_PUSH_COMMITS_BEHIND )) && res+=" ${clean}<-${VCS_STATUS_PUSH_COMMITS_BEHIND}"
    (( VCS_STATUS_PUSH_COMMITS_AHEAD )) && res+="${clean}->${VCS_STATUS_PUSH_COMMITS_AHEAD}"
    (( VCS_STATUS_STASHES )) && res+=" ${clean}*${VCS_STATUS_STASHES}"
    [[ -n $VCS_STATUS_ACTION ]] && res+=" ${conflicted}${VCS_STATUS_ACTION}"
    (( VCS_STATUS_NUM_CONFLICTED )) && res+=" ${conflicted}~${VCS_STATUS_NUM_CONFLICTED}"
    (( VCS_STATUS_NUM_STAGED )) && res+=" ${modified}+${VCS_STATUS_NUM_STAGED}"
    (( VCS_STATUS_NUM_UNSTAGED )) && res+=" ${modified}!${VCS_STATUS_NUM_UNSTAGED}"
    (( VCS_STATUS_NUM_UNTRACKED )) && res+=" ${untracked}?${VCS_STATUS_NUM_UNTRACKED}"
    (( VCS_STATUS_HAS_UNSTAGED == -1 )) && res+=" ${modified}-"
    typeset -g my_git_format=$res
  }
  functions -M my_git_formatter 2>/dev/null

  typeset -g POWERLEVEL9K_VCS_MAX_INDEX_SIZE_DIRTY=-1
  typeset -g POWERLEVEL9K_VCS_DISABLED_WORKDIR_PATTERN='~'
  typeset -g POWERLEVEL9K_VCS_DISABLE_GITSTATUS_FORMATTING=true
  typeset -g POWERLEVEL9K_VCS_CONTENT_EXPANSION='${$((my_git_formatter(1)))+${my_git_format}}'
  typeset -g POWERLEVEL9K_VCS_LOADING_CONTENT_EXPANSION='${$((my_git_formatter(0)))+${my_git_format}}'
  typeset -g POWERLEVEL9K_VCS_{STAGED,UNSTAGED,UNTRACKED,CONFLICTED,COMMITS_AHEAD,COMMITS_BEHIND}_MAX_NUM=-1
  typeset -g POWERLEVEL9K_VCS_VISUAL_IDENTIFIER_COLOR=76
  typeset -g POWERLEVEL9K_VCS_PREFIX='%fon '
  typeset -g POWERLEVEL9K_VCS_BACKENDS=(git)
  typeset -g POWERLEVEL9K_VCS_CLEAN_FOREGROUND=76
  typeset -g POWERLEVEL9K_VCS_UNTRACKED_FOREGROUND=76
  typeset -g POWERLEVEL9K_VCS_MODIFIED_FOREGROUND=178

  typeset -g POWERLEVEL9K_STATUS_EXTENDED_STATES=true
  typeset -g POWERLEVEL9K_STATUS_OK=false
  typeset -g POWERLEVEL9K_STATUS_OK_FOREGROUND=70
  typeset -g POWERLEVEL9K_STATUS_OK_VISUAL_IDENTIFIER_EXPANSION='ok'
  typeset -g POWERLEVEL9K_STATUS_OK_PIPE=true
  typeset -g POWERLEVEL9K_STATUS_OK_PIPE_FOREGROUND=70
  typeset -g POWERLEVEL9K_STATUS_ERROR=false
  typeset -g POWERLEVEL9K_STATUS_ERROR_FOREGROUND=160
  typeset -g POWERLEVEL9K_STATUS_ERROR_VISUAL_IDENTIFIER_EXPANSION='err'
  typeset -g POWERLEVEL9K_STATUS_ERROR_SIGNAL=true
  typeset -g POWERLEVEL9K_STATUS_ERROR_SIGNAL_FOREGROUND=160
  typeset -g POWERLEVEL9K_STATUS_VERBOSE_SIGNAME=false
  typeset -g POWERLEVEL9K_STATUS_ERROR_PIPE=true
  typeset -g POWERLEVEL9K_STATUS_ERROR_PIPE_FOREGROUND=160

  typeset -g POWERLEVEL9K_COMMAND_EXECUTION_TIME_THRESHOLD=3
  typeset -g POWERLEVEL9K_COMMAND_EXECUTION_TIME_PRECISION=0
  typeset -g POWERLEVEL9K_COMMAND_EXECUTION_TIME_FOREGROUND=101
  typeset -g POWERLEVEL9K_COMMAND_EXECUTION_TIME_PREFIX='%ftook '

  typeset -g POWERLEVEL9K_BACKGROUND_JOBS_VERBOSE=false
  typeset -g POWERLEVEL9K_BACKGROUND_JOBS_FOREGROUND=70
  typeset -g POWERLEVEL9K_DIRENV_FOREGROUND=178

  typeset -g POWERLEVEL9K_CONTEXT_ROOT_FOREGROUND=178
  typeset -g POWERLEVEL9K_CONTEXT_{REMOTE,REMOTE_SUDO}_FOREGROUND=180
  typeset -g POWERLEVEL9K_CONTEXT_FOREGROUND=180
  typeset -g POWERLEVEL9K_CONTEXT_ROOT_TEMPLATE='%B%n@%m'
  typeset -g POWERLEVEL9K_CONTEXT_{REMOTE,REMOTE_SUDO}_TEMPLATE='%n@%m'
  typeset -g POWERLEVEL9K_CONTEXT_TEMPLATE='%n@%m'
  typeset -g POWERLEVEL9K_CONTEXT_PREFIX='%fwith '

  typeset -g POWERLEVEL9K_VIRTUALENV_FOREGROUND=37
  typeset -g POWERLEVEL9K_VIRTUALENV_SHOW_PYTHON_VERSION=false
  typeset -g POWERLEVEL9K_PYENV_FOREGROUND=37
  typeset -g POWERLEVEL9K_NODENV_FOREGROUND=70
  typeset -g POWERLEVEL9K_NVM_FOREGROUND=70
  typeset -g POWERLEVEL9K_KUBECONTEXT_SHOW_ON_COMMAND='kubectl|helm|kubens|kubectx|oc|istioctl|k9s'
  typeset -g POWERLEVEL9K_KUBECONTEXT_DEFAULT_FOREGROUND=134
  typeset -g POWERLEVEL9K_KUBECONTEXT_PREFIX='%fat '

  typeset -g POWERLEVEL9K_TIME_FOREGROUND=66
  typeset -g POWERLEVEL9K_TIME_FORMAT='%D{%H:%M:%S}'
  typeset -g POWERLEVEL9K_TRANSIENT_PROMPT=always
  typeset -g POWERLEVEL9K_INSTANT_PROMPT=verbose
  typeset -g POWERLEVEL9K_DISABLE_HOT_RELOAD=true

  (( ! $+functions[p10k] )) || p10k reload
}

typeset -g POWERLEVEL9K_CONFIG_FILE=${${(%):-%x}:a}
(( ${#p10k_config_opts} )) && setopt ${p10k_config_opts[@]}
'builtin' 'unset' 'p10k_config_opts'
PEOF
}

uninstall_zsh() {
  hr; info "卸载 Oh-My-Zsh"; echo ""
  /bin/rm -rf /usr/local/share/ohmyzsh
  /bin/rm -f /etc/profile.d/lnmp-zsh.sh
  local f
  for f in /etc/zshrc /etc/zshenv /etc/zsh/zshrc /etc/zsh/zshenv; do
    if [[ -f "${f}.bak" ]]; then
      mv -f "${f}.bak" "$f"
    else
      /bin/rm -f "$f"
    fi
  done
  /bin/rm -f /etc/p10k.zsh
  if declare -F is_fnm_ok &>/dev/null && is_fnm_ok; then
    declare -F _node_write_devops_shell &>/dev/null && _node_write_devops_shell
    _zsh_sync_devops_zshenv
  fi
  local bash_bin="/bin/bash"
  for u in root "${WHEEL_USER:-}" "${DEVOPS_USER:-}" "${CYBER_ORDINARY:-}" "${CYBER_AUDIT:-}" "${CYBER_SAFE:-}"; do
    if [[ -n "$u" ]] && id "$u" &>/dev/null; then
      usermod -s "$bash_bin" "$u" 2>/dev/null || chsh -s "$bash_bin" "$u" 2>/dev/null || true
    fi
  done
  ok "Oh-My-Zsh 已卸载"
}
