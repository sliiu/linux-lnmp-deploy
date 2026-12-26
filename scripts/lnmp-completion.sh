# shellcheck shell=bash
# Bash / Zsh 命令行 Tab 自动补全（lnmp-init / init.sh / deploy-site / deploy-site.sh）
# 用法: source scripts/lnmp-completion.sh（或由 lnmp-init link 自动安装到 /etc/bash_completion.d/lnmp-cli）

if [[ -n "${ZSH_VERSION:-}" ]]; then
  autoload -U +X bashcompinit 2>/dev/null && bashcompinit 2>/dev/null || true
fi

_lnmp_comp_data_dir() {
  if [[ -n "${LNMP_DATA_DIR:-}" ]]; then
    printf '%s' "$LNMP_DATA_DIR"
    return 0
  fi
  local conf="${LNMP_CONF_FILE:-/etc/lnmp-env.conf}" line raw=""
  if [[ -f "$conf" && -r "$conf" ]]; then
    line="$(grep -E '^LNMP_DATA_DIR=' "$conf" 2>/dev/null | tail -n 1 || true)"
    if [[ -n "$line" ]]; then
      raw="${line#*=}"
      raw="${raw#\"}"
      raw="${raw%\"}"
      raw="${raw#\'}"
      raw="${raw%\'}"
    fi
  fi
  printf '%s' "${raw:-/data/docker-lnmp}"
}

_lnmp_comp_deployed_domains() {
  local dd f name seen=" "
  dd="$(_lnmp_comp_data_dir)"
  for f in "${dd}/caddy/sites"/*.caddy "${dd}/sites"/*.conf "${dd}/nginx/conf.d"/*.site-type; do
    [[ -f "$f" ]] || continue
    name="$(basename "$f")"
    name="${name%.caddy}"
    name="${name%.conf}"
    name="${name%.site-type}"
    [[ "$name" = "default" || "$name" = "000-placeholder" ]] && continue
    [[ "$name" == *.* ]] || continue
    case "$seen" in *" ${name} "*) continue ;; esac
    seen+=" ${name} "
    printf '%s\n' "$name"
  done
}

_lnmp_init_completions() {
  COMPREPLY=()
  local cur="${COMP_WORDS[COMP_CWORD]:-}"
  local prev=""
  (( COMP_CWORD > 0 )) && prev="${COMP_WORDS[COMP_CWORD-1]:-}"

  # 兼容 COMP_WORDBREAKS 包含 = 的场景（如 --php-version=<TAB>）
  if [[ "$prev" = "=" && $COMP_CWORD -ge 2 ]]; then
    prev="${COMP_WORDS[COMP_CWORD-2]:-}="
  elif [[ "$cur" = "=" && $COMP_CWORD -ge 1 ]]; then
    prev="${COMP_WORDS[COMP_CWORD-1]:-}="
    cur=""
  fi

  local sub="" i w
  for ((i = 1; i < COMP_CWORD; i++)); do
    w="${COMP_WORDS[i]}"
    [[ "$w" == -* || "$w" = "=" ]] && continue
    sub="$w"
    break
  done

  local comps="bbr firewall docker zsh ssh lnmp caddy php mysql postgres redis acme phpmyadmin node pm2 java wheel cyber devops saferm watchdog"
  local presets="preset:laravel preset:pm2 preset:spring"
  local cfg_keys="DEVOPS_USER PHP_VERSION EXTRA_PHP_VERSIONS PHP_IMAGE PHP_EXTENSIONS ALPINE_MIRROR CADDY_IMAGE MYSQL_IMAGE POSTGRES_IMAGE REDIS_IMAGE ACME_IMAGE ACME_EMAIL ACME_SSL_DNS_DEFAULT PHPMYADMIN_IMAGE PHPMYADMIN_BIND PHPMYADMIN_PORT NODE_VERSION FNM_NODE_DIST_MIRROR NPM_REGISTRY JAVA_IMAGE JAVA_JDK_IMAGE MAVEN_IMAGE GRADLE_IMAGE GH_PROXY DOCKER_MIRRORS_STR SSH_PORT ROOT_LOGIN WHEEL_USER"
  local flags="--yes --json --fix --no-pull --no-apply --remove --help --gh-proxy= --docker-mirrors= --alpine-mirror= --node-version= --node-mirror= --npm-registry= --java-image= --java-jdk-image= --maven-image= --gradle-image= --php-version= --extra-php-versions= --php-image= --php-ext= --caddy-image= --mysql-image= --postgres-image= --redis-image= --acme-image= --phpmyadmin-image= --phpmyadmin-bind= --phpmyadmin-port= --acme-email= --acme-dns-default= --ssh-port= --root-login= --devops-user= --wheel-user="

  case "$cur" in
    --php-version=*)
      local v="${cur#*=}"
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -P "--php-version=" -W "8.2 8.3 8.4 8.5" -- "$v" || true) )
      return 0
      ;;
    --root-login=*)
      local v="${cur#*=}"
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -P "--root-login=" -W "no key" -- "$v" || true) )
      return 0
      ;;
    --acme-dns-default=*)
      local v="${cur#*=}"
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -P "--acme-dns-default=" -W "webroot dns_cf dns_ali dns_dp dns_gd dns_aws dns_tencent" -- "$v" || true) )
      return 0
      ;;
    --*)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "$flags" -- "$cur" || true) )
      return 0
      ;;
  esac

  case "$prev" in
    --php-version|--php-version=)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "8.2 8.3 8.4 8.5" -- "$cur" || true) )
      return 0
      ;;
    --root-login|--root-login=)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "no key" -- "$cur" || true) )
      return 0
      ;;
    --acme-dns-default|--acme-dns-default=)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "webroot dns_cf dns_ali dns_dp dns_gd dns_aws dns_tencent" -- "$cur" || true) )
      return 0
      ;;
  esac

  if [[ -z "$sub" ]]; then
    # shellcheck disable=SC2207
    COMPREPLY=( $(compgen -W "status doctor config link install uninstall update watchdog account help" -- "$cur" || true) )
    return 0
  fi

  case "$sub" in
    install)
      if [[ "$cur" == *,* ]]; then
        local pfx="${cur%,*}," tail="${cur##*,}"
        # shellcheck disable=SC2207
        COMPREPLY=( $(compgen -P "$pfx" -W "$comps" -- "$tail" || true) )
      else
        # shellcheck disable=SC2207
        COMPREPLY=( $(compgen -W "${comps} ${presets}" -- "$cur" || true) )
      fi
      ;;
    uninstall)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "${comps} php-8.2 php-8.3 php-8.4 php-8.5" -- "$cur" || true) )
      ;;
    update)
      if [[ "$prev" = "lnmp" ]]; then
        # shellcheck disable=SC2207
        COMPREPLY=( $(compgen -W "caddy php mysql postgres redis acme phpmyadmin" -- "$cur" || true) )
      else
        # shellcheck disable=SC2207
        COMPREPLY=( $(compgen -W "lnmp java" -- "$cur" || true) )
      fi
      ;;
    watchdog)
      if [[ "$prev" = "mute" ]]; then
        # shellcheck disable=SC2207
        COMPREPLY=( $(compgen -W "15m 30m 1h 2h 1d" -- "$cur" || true) )
      else
        # shellcheck disable=SC2207
        COMPREPLY=( $(compgen -W "mute unmute status" -- "$cur" || true) )
      fi
      ;;
    config)
      if [[ "$prev" = "config" ]]; then
        # shellcheck disable=SC2207
        COMPREPLY=( $(compgen -W "list get set" -- "$cur" || true) )
      elif [[ "$prev" = "get" ]]; then
        # shellcheck disable=SC2207
        COMPREPLY=( $(compgen -W "$cfg_keys" -- "$cur" || true) )
      else
        local set_keys="" k
        for k in $cfg_keys; do set_keys+="${k}= "; done
        # shellcheck disable=SC2207
        COMPREPLY=( $(compgen -W "$set_keys" -- "$cur" || true) )
      fi
      ;;
    account)
      if [[ "$prev" = "account" ]]; then
        # shellcheck disable=SC2207
        COMPREPLY=( $(compgen -W "list add-user passwd ssh-key add-group group-add group-del allow-list allow-add allow-del resync-allow help" -- "$cur" || true) )
      fi
      ;;
    link)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "--remove" -- "$cur" || true) )
      ;;
  esac
  return 0
}

_deploy_site_completions() {
  COMPREPLY=()
  local cur="${COMP_WORDS[COMP_CWORD]:-}"
  local prev=""
  (( COMP_CWORD > 0 )) && prev="${COMP_WORDS[COMP_CWORD-1]:-}"

  if [[ "$prev" = "=" && $COMP_CWORD -ge 2 ]]; then
    prev="${COMP_WORDS[COMP_CWORD-2]:-}="
  elif [[ "$cur" = "=" && $COMP_CWORD -ge 1 ]]; then
    prev="${COMP_WORDS[COMP_CWORD-1]:-}="
    cur=""
  fi

  local sub="" i w
  for ((i = 1; i < COMP_CWORD; i++)); do
    w="${COMP_WORDS[i]}"
    [[ "$w" == -* || "$w" = "=" ]] && continue
    sub="$w"
    break
  done

  local flags="--domain= --type= --git= --git-branch= --git-ref= --php-version= --sse-prefixes= --mercure= --mercure-cors= --mercure-compat= --app-name= --redis-host= --redis-port= --need-db= --db-connection= --db-host= --db-port= --db-user= --db-name= --create-db= --run-migrate= --run-seed= --add-crontab= --need-horizon= --frontend-root= --frontend-build= --frontend-build-cmd= --pm2-port= --pm2-cmd= --pm2-build= --spring-port= --spring-jar= --spring-build= --spring-profiles= --spring-java-opts= --proxy-pass= --env= --unset-env= --from-file= --export --config-only --no-restart --auto-init --webhook= --webhook-only --webhook-release-name= --webhook-asset-name= --webhook-incremental= --webhook-proxy-domain= --webhook-public-mode= --webhook-bind= --webhook-port= --webhook-path= --webhook-notify-url= --dns= --force-ssl --ssl-staging --skip-dns-check --yes --all --json --fix --drop-db --purge-code --note= --source= --lines= --follow --help"

  case "$cur" in
    --domain=*|--webhook-proxy-domain=*)
      local opt="${cur%%=*}=" v="${cur#*=}" doms
      doms="$(_lnmp_comp_deployed_domains)"
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -P "$opt" -W "$doms" -- "$v" || true) )
      return 0
      ;;
    --type=*)
      local v="${cur#*=}"
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -P "--type=" -W "laravel frontend pm2 spring proxy" -- "$v" || true) )
      return 0
      ;;
    --dns=*)
      local v="${cur#*=}"
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -P "--dns=" -W "webroot dns_cf dns_ali dns_dp dns_gd dns_aws dns_tencent" -- "$v" || true) )
      return 0
      ;;
    --source=*)
      local v="${cur#*=}"
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -P "--source=" -W "all deploy caddy app webhook" -- "$v" || true) )
      return 0
      ;;
    --db-connection=*)
      local v="${cur#*=}"
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -P "--db-connection=" -W "mysql pgsql" -- "$v" || true) )
      return 0
      ;;
    --mercure=*|--add-crontab=*|--need-horizon=*|--need-db=*|--create-db=*|--run-migrate=*|--run-seed=*|--frontend-build=*|--pm2-build=*|--spring-build=*|--webhook-incremental=*)
      local opt="${cur%%=*}=" v="${cur#*=}"
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -P "$opt" -W "y n" -- "$v" || true) )
      return 0
      ;;
    --*)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "$flags" -- "$cur" || true) )
      return 0
      ;;
  esac

  case "$prev" in
    --domain|--domain=|--webhook-proxy-domain|--webhook-proxy-domain=)
      local doms
      doms="$(_lnmp_comp_deployed_domains)"
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "$doms" -- "$cur" || true) )
      return 0
      ;;
    --type|--type=)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "laravel frontend pm2 spring proxy" -- "$cur" || true) )
      return 0
      ;;
    --dns|--dns=)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "webroot dns_cf dns_ali dns_dp dns_gd dns_aws dns_tencent" -- "$cur" || true) )
      return 0
      ;;
    --source|--source=)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "all deploy caddy app webhook" -- "$cur" || true) )
      return 0
      ;;
    --mercure|--mercure=)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "y n" -- "$cur" || true) )
      return 0
      ;;
    --from-file|--from-file=)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -f -- "$cur" || true) )
      return 0
      ;;
  esac

  if [[ -z "$sub" ]]; then
    # shellcheck disable=SC2207
    COMPREPLY=( $(compgen -W "add update config edit rollback backup logs restart maintenance doctor webhook remove list status ssl" -- "$cur" || true) )
    return 0
  fi

  case "$sub" in
    maintenance)
      # shellcheck disable=SC2207
      COMPREPLY=( $(compgen -W "on off status" -- "$cur" || true) )
      ;;
    webhook)
      if [[ "$prev" = "webhook" ]]; then
        # shellcheck disable=SC2207
        COMPREPLY=( $(compgen -W "enable disable setup serve list" -- "$cur" || true) )
      fi
      ;;
  esac
  return 0
}

complete -F _lnmp_init_completions lnmp-init init.sh ./init.sh 2>/dev/null || true
complete -F _deploy_site_completions deploy-site deploy-site.sh ./deploy-site.sh 2>/dev/null || true
