# shellcheck shell=bash

_normalize_db_connection() {
  local c="${1:-mysql}"
  case "$c" in
    postgres|postgresql|pgsql) printf 'pgsql' ;;
    mysql|mariadb) printf 'mysql' ;;
    *) die "无效 DB 类型: $c（mysql | pgsql）" ;;
  esac
}

_default_db_connection() {
  if container_ok "lnmp-mysql"; then printf 'mysql'; return 0; fi
  if container_ok "lnmp-postgres"; then printf 'pgsql'; return 0; fi
  printf 'mysql'
}

_default_db_host() {
  case "$(_normalize_db_connection "${1:-mysql}")" in
    pgsql) printf 'postgres' ;;
    *) printf 'mysql' ;;
  esac
}

_db_port_for_connection() {
  case "$(_normalize_db_connection "${1:-mysql}")" in
    pgsql) printf '5432' ;;
    *) printf '3306' ;;
  esac
}

_db_user_for_connection() {
  local name="${1:-}"
  if [[ -n "${DB_USERNAME:-}" && "${DB_USERNAME}" != "root" && "${DB_USERNAME}" != "postgres" ]]; then
    printf '%s' "$DB_USERNAME"
    return 0
  fi
  if [[ -n "$name" ]]; then
    printf 'u_%s' "${name:0:28}"
    return 0
  fi
  die "缺少站点数据库名，无法生成站点数据库用户"
}

_db_admin_password() {
  case "$(_normalize_db_connection "${1:-mysql}")" in
    pgsql) printf '%s' "${POSTGRES_PWD:-}" ;;
    *) printf '%s' "${MYSQL_ROOT_PWD:-}" ;;
  esac
}

_validate_db_name() {
  local name="$1"
  [[ "$name" =~ ^[a-zA-Z0-9_]+$ ]] || die "无效库名: ${name}（仅允许字母、数字、下划线）"
}

_sql_quote() {
  local s="${1//\'/\'\'}"
  printf '%s' "$s"
}

_mysql_quote() {
  local s="${1//\\/\\\\}"
  s="${s//\'/\\\'}"
  printf '%s' "$s"
}

_validate_db_user() {
  local name="$1"
  [[ "$name" =~ ^[a-zA-Z0-9_]+$ ]] || die "无效数据库用户: ${name}"
  [[ "$name" != "root" && "$name" != "postgres" ]] || die "站点数据库用户不能是超级用户 ${name}"
}

_validate_laravel_db_config() {
  local conn db_host db_name
  conn="$(_normalize_db_connection "${DB_CONNECTION:-mysql}")"
  db_host="${DB_HOST:-$(_default_db_host "$conn")}"
  db_name="${DB_NAME:-}"
  [[ -z "$db_name" ]] || _validate_db_name "$db_name"
  case "$conn" in
    mysql)
      [[ "$db_name" = "mysql" && "$db_host" = "mysql" ]] \
        && { menu_fail "DB_DATABASE 不能为 mysql（与 DB_HOST=mysql 同时出现时多为填反）。库名请用业务名如 payment" || return 1; }
      ;;
    pgsql)
      [[ "$db_name" = "postgres" && "$db_host" = "postgres" ]] \
        && { menu_fail "DB_DATABASE 不能为 postgres（与 DB_HOST=postgres 同时出现时多为填反）。库名请用业务名如 payment" || return 1; }
      ;;
  esac
}

_write_laravel_db_env() {
  local envfile="$1"
  local conn host port user
  conn="$(_normalize_db_connection "${DB_CONNECTION:-mysql}")"
  host="${DB_HOST:-$(_default_db_host "$conn")}"
  port="${DB_PORT:-$(_db_port_for_connection "$conn")}"
  user="${DB_USERNAME:-$(_db_user_for_connection "${DB_NAME:-}")}"

  env_set "DB_CONNECTION" "$conn" "$envfile"
  env_set "DB_HOST"       "$host" "$envfile"
  env_set "DB_PORT"       "$port" "$envfile"
  env_set "DB_DATABASE"   "${DB_NAME}" "$envfile"
  env_set "DB_USERNAME"   "$user" "$envfile"
  env_set "DB_PASSWORD"   "${DB_PWD}" "$envfile"
}

_collect_db_connection_interactive() {
  if [[ -n "${DB_CONNECTION:-}" ]]; then
    DB_CONNECTION="$(_normalize_db_connection "$DB_CONNECTION")"
    return 0
  fi
  local _mysql_ok=0 _pg_ok=0 _i
  container_ok "lnmp-mysql" && _mysql_ok=1
  container_ok "lnmp-postgres" && _pg_ok=1
  if [[ $_mysql_ok -eq 1 && $_pg_ok -eq 1 ]]; then
    menu_select "数据库类型" "MySQL (lnmp-mysql)" "PostgreSQL (lnmp-postgres)"
    _i=$MENU_SELECT_RESULT
    case "$_i" in
      0) DB_CONNECTION=mysql ;;
      1) DB_CONNECTION=pgsql ;;
      *) menu_fail "无效数据库类型选项" || return 1 ;;
    esac
  elif [[ $_pg_ok -eq 1 ]]; then
    DB_CONNECTION=pgsql
    info "检测到 lnmp-postgres，使用 PostgreSQL"
  else
    DB_CONNECTION=mysql
  fi
  DB_CONNECTION="$(_normalize_db_connection "$DB_CONNECTION")"
}

create_database() {
  local db_name="$1" db_pwd="$2" db_host="${3:-}" db_conn="${4:-mysql}"
  local conn admin user
  conn="$(_normalize_db_connection "$db_conn")"
  db_host="${db_host:-$(_default_db_host "$conn")}"
  _validate_db_name "$db_name"
  user="${DB_USERNAME:-$(_db_user_for_connection "$db_name")}"
  _validate_db_user "$user"
  admin="$(_db_admin_password "$conn")"
  [[ -n "$admin" ]] || die "缺少数据库管理员密码，请确认 /etc/lnmp-secrets.conf 或重新安装数据库并设置密码"
  [[ -n "$db_pwd" ]] || die "站点数据库密码不能为空"

  case "$conn" in
    pgsql)
      if [[ "$db_host" = "postgres" ]] && container_ok "lnmp-postgres"; then
        docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -tc "SELECT 1 FROM pg_database WHERE datname = '${db_name}'" \
          | grep -q 1 \
          || docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
            psql -U postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE \"${db_name}\" ENCODING 'UTF8'" \
          || die "PostgreSQL 建库失败"
        docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -c "DO \$\$ BEGIN IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${user}') THEN CREATE ROLE \"${user}\" LOGIN PASSWORD '$(_sql_quote "$db_pwd")'; ELSE ALTER ROLE \"${user}\" LOGIN PASSWORD '$(_sql_quote "$db_pwd")'; END IF; END \$\$;" \
          || die "PostgreSQL 创建站点用户失败"
        docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -c "GRANT ALL PRIVILEGES ON DATABASE \"${db_name}\" TO \"${user}\";" \
          || die "PostgreSQL 授权失败"
        docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -d "$db_name" -c "ALTER SCHEMA public OWNER TO \"${user}\"; GRANT ALL ON SCHEMA public TO \"${user}\";" \
          || die "PostgreSQL schema 授权失败"
        DB_USERNAME="$user"
        ok "数据库 ${db_name} 已就绪（用户 ${user}）"
      else
        die "lnmp-postgres 未运行或 DB_HOST=${db_host}，无法建库"
      fi
      ;;
    mysql)
      if [[ "$db_host" = "mysql" ]] && container_ok "lnmp-mysql"; then
        docker exec -e MYSQL_PWD="${admin}" lnmp-mysql mysql -uroot \
          -e "CREATE DATABASE IF NOT EXISTS \`${db_name}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${user}'@'%' IDENTIFIED BY '$(_mysql_quote "$db_pwd")';
ALTER USER '${user}'@'%' IDENTIFIED BY '$(_mysql_quote "$db_pwd")';
GRANT ALL PRIVILEGES ON \`${db_name}\`.* TO '${user}'@'%';
FLUSH PRIVILEGES;" \
          || die "MySQL 建库或创建站点用户失败"
        DB_USERNAME="$user"
        ok "数据库 ${db_name} 已就绪（用户 ${user}）"
      else
        die "lnmp-mysql 未运行或 DB_HOST=${db_host}，无法建库"
      fi
      ;;
  esac
}

_env_unquote() {
  local v="$1"
  v="${v%$'\r'}"
  if [[ "$v" == \"*\" && ${#v} -ge 2 ]]; then
    v="${v#\"}"
    v="${v%\"}"
  elif [[ "$v" == \'*\' && ${#v} -ge 2 ]]; then
    v="${v#\'}"
    v="${v%\'}"
  fi
  printf '%s' "$v"
}

drop_site_database() {
  local domain="$1"
  local envf="${WWW_ROOT}/${domain}/.env"
  local conn db_name user admin
  [[ -f "$envf" ]] || { info "无 .env，跳过删库"; return 0; }
  conn="$(_env_unquote "$(grep -E '^DB_CONNECTION=' "$envf" 2>/dev/null | tail -1 | cut -d= -f2- || true)")"
  db_name="$(_env_unquote "$(grep -E '^DB_DATABASE=' "$envf" 2>/dev/null | tail -1 | cut -d= -f2- || true)")"
  user="$(_env_unquote "$(grep -E '^DB_USERNAME=' "$envf" 2>/dev/null | tail -1 | cut -d= -f2- || true)")"
  [[ -n "$db_name" ]] || { info "站点未配置数据库，跳过删库"; return 0; }
  conn="$(_normalize_db_connection "${conn:-mysql}")"
  _validate_db_name "$db_name"
  [[ -n "$user" ]] && _validate_db_user "$user"
  admin="$(_db_admin_password "$conn")"
  [[ -n "$admin" ]] || die "缺少数据库管理员密码，无法删除站点库"
  case "$conn" in
    pgsql)
      container_ok "lnmp-postgres" || die "lnmp-postgres 未运行，无法删库"
      docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
        psql -U postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${db_name}' AND pid <> pg_backend_pid();" \
        >/dev/null || true
      docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
        psql -U postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS \"${db_name}\";" \
        || die "PostgreSQL 删库失败"
      if [[ -n "$user" ]]; then
        docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -c "DROP ROLE IF EXISTS \"${user}\";" \
          || die "PostgreSQL 删除站点用户失败"
      fi
      ;;
    mysql)
      container_ok "lnmp-mysql" || die "lnmp-mysql 未运行，无法删库"
      docker exec -e MYSQL_PWD="${admin}" lnmp-mysql mysql -uroot \
        -e "DROP DATABASE IF EXISTS \`${db_name}\`;
$( [[ -n "$user" ]] && printf "DROP USER IF EXISTS '%s'@'%%';" "$user" )
FLUSH PRIVILEGES;" \
        || die "MySQL 删库失败"
      ;;
  esac
  ok "已删除站点数据库 ${db_name}${user:+ / 用户 ${user}}"
}

_site_db_identity() {
  local domain="$1" envf="${WWW_ROOT}/${1}/.env"
  local conn db_name
  [[ -f "$envf" ]] || return 1
  conn="$(_env_unquote "$(grep -E '^DB_CONNECTION=' "$envf" 2>/dev/null | tail -1 | cut -d= -f2- || true)")"
  db_name="$(_env_unquote "$(grep -E '^DB_DATABASE=' "$envf" 2>/dev/null | tail -1 | cut -d= -f2- || true)")"
  [[ -n "$db_name" ]] || return 1
  conn="$(_normalize_db_connection "${conn:-mysql}")"
  _validate_db_name "$db_name"
  printf '%s %s\n' "$conn" "$db_name"
}

dump_site_database() {
  local domain="$1" dest="$2" ident conn db_name admin
  ident="$(_site_db_identity "$domain")" || return 0
  conn="${ident%% *}"
  db_name="${ident#* }"
  admin="$(_db_admin_password "$conn")"
  [[ -n "$admin" ]] || die "缺少数据库管理员密码，无法备份站点库"
  mkdir -p "$(dirname "$dest")"
  local _old_umask
  _old_umask="$(umask)"
  umask 077
  case "$conn" in
    pgsql)
      container_ok "lnmp-postgres" || die "lnmp-postgres 未运行，无法备份站点库"
      docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
        pg_dump -U postgres --no-owner --no-acl "$db_name" > "$dest" \
        || die "PostgreSQL 备份失败"
      ;;
    mysql)
      container_ok "lnmp-mysql" || die "lnmp-mysql 未运行，无法备份站点库"
      docker exec -e MYSQL_PWD="${admin}" lnmp-mysql \
        mysqldump -uroot --single-transaction --routines --triggers --databases "$db_name" > "$dest" \
        || die "MySQL 备份失败"
      ;;
  esac
  chmod 600 "$dest" 2>/dev/null || true
  umask "$_old_umask"
}

restore_site_database() {
  local domain="$1" src="$2" ident conn db_name admin
  [[ -f "$src" ]] || return 0
  ident="$(_site_db_identity "$domain")" || return 1
  conn="${ident%% *}"
  db_name="${ident#* }"
  admin="$(_db_admin_password "$conn")"
  [[ -n "$admin" ]] || return 1
  case "$conn" in
    pgsql)
      container_ok "lnmp-postgres" || return 1
      docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
        psql -U postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${db_name}' AND pid <> pg_backend_pid();" \
        >/dev/null || true
      docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
        psql -U postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS \"${db_name}\";" || return 1
      docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
        psql -U postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE \"${db_name}\" ENCODING 'UTF8'" || return 1
      docker exec -i -e PGPASSWORD="${admin}" lnmp-postgres \
        psql -U postgres -v ON_ERROR_STOP=1 -d "$db_name" < "$src" || return 1
      local user envf
      envf="${WWW_ROOT}/${domain}/.env"
      user="$(_env_unquote "$(grep -E '^DB_USERNAME=' "$envf" 2>/dev/null | tail -1 | cut -d= -f2- || true)")"
      [[ -n "$user" ]] || return 1
      _validate_db_user "$user"
      docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
        psql -U postgres -v ON_ERROR_STOP=1 -c "GRANT ALL PRIVILEGES ON DATABASE \"${db_name}\" TO \"${user}\";" \
        || return 1
      docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
        psql -U postgres -v ON_ERROR_STOP=1 -d "$db_name" -c "ALTER SCHEMA public OWNER TO \"${user}\"; GRANT ALL ON SCHEMA public TO \"${user}\"; GRANT ALL ON ALL TABLES IN SCHEMA public TO \"${user}\"; GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO \"${user}\"; ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO \"${user}\"; ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO \"${user}\";" \
        || return 1
      docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
        psql -U postgres -v ON_ERROR_STOP=1 -d "$db_name" -c "DO \$\$ DECLARE r record; BEGIN FOR r IN SELECT c.relname, c.relkind FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'public' AND c.relkind IN ('r','p','S','v','m','f') LOOP CASE r.relkind WHEN 'S' THEN EXECUTE format('ALTER SEQUENCE public.%I OWNER TO %I', r.relname, '${user}'); WHEN 'v' THEN EXECUTE format('ALTER VIEW public.%I OWNER TO %I', r.relname, '${user}'); WHEN 'm' THEN EXECUTE format('ALTER MATERIALIZED VIEW public.%I OWNER TO %I', r.relname, '${user}'); ELSE EXECUTE format('ALTER TABLE public.%I OWNER TO %I', r.relname, '${user}'); END CASE; END LOOP; END \$\$;" \
        || return 1
      ;;
    mysql)
      container_ok "lnmp-mysql" || return 1
      docker exec -e MYSQL_PWD="${admin}" lnmp-mysql mysql -uroot \
        -e "DROP DATABASE IF EXISTS \`${db_name}\`; CREATE DATABASE \`${db_name}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;" \
        || return 1
      docker exec -i -e MYSQL_PWD="${admin}" lnmp-mysql mysql -uroot < "$src" || return 1
      local user envf
      envf="${WWW_ROOT}/${domain}/.env"
      user="$(_env_unquote "$(grep -E '^DB_USERNAME=' "$envf" 2>/dev/null | tail -1 | cut -d= -f2- || true)")"
      [[ -n "$user" ]] || return 1
      _validate_db_user "$user"
      docker exec -e MYSQL_PWD="${admin}" lnmp-mysql mysql -uroot \
        -e "GRANT ALL PRIVILEGES ON \`${db_name}\`.* TO '${user}'@'%'; FLUSH PRIVILEGES;" \
        || return 1
      ;;
  esac
}
