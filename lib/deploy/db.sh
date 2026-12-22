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

_db_short_hash() {
  local s="$1" h=""
  if command -v sha256sum >/dev/null 2>&1; then
    h="$(printf '%s' "$s" | sha256sum | awk '{print substr($1,1,6)}')"
  elif command -v shasum >/dev/null 2>&1; then
    h="$(printf '%s' "$s" | shasum -a 256 | awk '{print substr($1,1,6)}')"
  elif command -v python3 >/dev/null 2>&1; then
    h="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:6])' "$s")"
  else
    h="$(printf '%s' "$s" | cksum | awk '{printf "%06x", $1 % 16777216}')"
  fi
  printf '%s' "${h:-000000}"
}

_default_db_name_for_domain() {
  local d="${1:-}" slug=""
  slug="$(printf '%s' "$d" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/_/g; s/^_+//; s/_+$//')"
  if [[ -z "$slug" || "$slug" =~ ^[0-9] || "$slug" = "mysql" || "$slug" = "postgres" ]]; then
    slug="db_${slug:-app}"
  fi
  if [[ ${#slug} -gt 48 ]]; then
    slug="${slug:0:40}_$(_db_short_hash "$d")"
  fi
  printf '%s' "$slug"
}

_generate_random_secret() {
  local len="${1:-24}" raw=""
  [[ "$len" =~ ^[0-9]+$ && "$len" -ge 8 ]] || len=24
  if command -v python3 >/dev/null 2>&1; then
    raw="$(python3 -c 'import secrets, string, sys
n = int(sys.argv[1])
alphabet = string.ascii_letters + string.digits
print("".join(secrets.choice(alphabet) for _ in range(n)), end="")
' "$len" 2>/dev/null || true)"
  fi
  while [[ ${#raw} -lt $len ]]; do
    if command -v openssl >/dev/null 2>&1; then
      raw+="$(openssl rand -base64 48 2>/dev/null | LC_ALL=C tr -dc 'A-Za-z0-9' || true)"
    else
      raw+="$(dd if=/dev/urandom bs=128 count=1 2>/dev/null | LC_ALL=C tr -dc 'A-Za-z0-9' || true)"
    fi
  done
  printf '%s' "${raw:0:$len}"
}

_db_user_for_connection() {
  local name="${1:-}" h
  if [[ -n "${DB_USERNAME:-}" && "${DB_USERNAME}" != "root" && "${DB_USERNAME}" != "postgres" ]]; then
    printf '%s' "$DB_USERNAME"
    return 0
  fi
  if [[ -n "$name" ]]; then
    if [[ ${#name} -le 28 ]]; then
      printf 'u_%s' "$name"
    else
      h="$(_db_short_hash "$name")"
      printf 'u_%s_%s' "${name:0:21}" "$h"
    fi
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
  _validate_db_user "$user"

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
        docker exec -i -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -v target_user="$user" -v target_pwd="$db_pwd" <<'SQL' >/dev/null \
          || die "PostgreSQL 创建站点用户失败"
SELECT CASE
  WHEN EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'target_user')
  THEN format('ALTER ROLE %I WITH LOGIN PASSWORD %L', :'target_user', :'target_pwd')
  ELSE format('CREATE ROLE %I WITH LOGIN PASSWORD %L', :'target_user', :'target_pwd')
END \gexec
SQL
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
  v="${v#"${v%%[![:space:]]*}"}"
  if [[ "$v" == \'*\' && ${#v} -ge 2 ]]; then
    v="${v#\'}"
    v="${v%\'}"
    printf '%s' "$v"
    return 0
  fi
  if [[ "$v" == \"*\" && ${#v} -ge 2 ]]; then
    v="${v#\"}"
    v="${v%\"}"
    local out="" i=0 n=${#v} ch nxt
    while (( i < n )); do
      ch="${v:i:1}"
      if [[ "$ch" = "\\" && $((i + 1)) -lt $n ]]; then
        nxt="${v:i+1:1}"
        case "$nxt" in
          \"|\\|\$) out+="$nxt"; i=$((i + 2)); continue ;;
        esac
      fi
      out+="$ch"
      i=$((i + 1))
    done
    printf '%s' "$out"
    return 0
  fi
  # 未加引号的 .env 值剥离行内注释与首尾空白
  v="${v%%[[:space:]]#*}"
  v="${v%"${v##*[![:space:]]}"}"
  printf '%s' "$v"
}

_env_get_key() {
  local envf="$1" key="$2" raw=""
  [[ -f "$envf" ]] || return 0
  raw="$(awk -v k="$key" '
    $0 ~ "^[[:space:]]*" k "[[:space:]]*=" {
      line = $0
      sub("^[[:space:]]*" k "[[:space:]]*=", "", line)
      val = line
    }
    END { printf "%s", val }
  ' "$envf" 2>/dev/null || true)"
  _env_unquote "$raw"
}

_db_shared_by_other_site() {
  local domain="$1" conn="$2" db_name="$3" user="${4:-}"
  local other_env other_dir other_dom o_conn o_db o_user
  local shared_db="" shared_user=""
  shopt -s nullglob
  for other_env in "${WWW_ROOT}"/*/.env; do
    [[ -f "$other_env" ]] || continue
    other_dir="$(dirname "$other_env")"
    other_dom="$(basename "$other_dir")"
    [[ "$other_dom" = "$domain" ]] && continue
    o_db="$(_env_get_key "$other_env" "DB_DATABASE")"
    [[ -n "$o_db" ]] || continue
    o_conn="$(_env_get_key "$other_env" "DB_CONNECTION")"
    o_conn="$(_normalize_db_connection "${o_conn:-mysql}")"
    [[ "$o_conn" = "$conn" ]] || continue
    o_user="$(_env_get_key "$other_env" "DB_USERNAME")"
    if [[ "$o_db" = "$db_name" ]]; then
      shared_db="$other_dom"
      break
    fi
    if [[ -n "$user" && "$o_user" = "$user" ]]; then
      shared_user="$other_dom"
    fi
  done
  shopt -u nullglob
  if [[ -n "$shared_db" ]]; then
    printf 'db:%s' "$shared_db"
    return 0
  fi
  if [[ -n "$shared_user" ]]; then
    printf 'user:%s' "$shared_user"
    return 0
  fi
  return 1
}

_db_host_is_local() {
  local conn="$1" host="${2:-}"
  host="$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')"
  [[ -z "$host" ]] && return 0
  case "$host" in
    localhost|127.0.0.1|::1) return 0 ;;
  esac
  case "$conn" in
    pgsql) [[ "$host" = "postgres" || "$host" = "lnmp-postgres" ]] && return 0 ;;
    mysql) [[ "$host" = "mysql" || "$host" = "lnmp-mysql" ]] && return 0 ;;
  esac
  return 1
}

drop_site_database() {
  local domain="$1"
  local envf="${WWW_ROOT}/${domain}/.env"
  local conn db_host db_name user admin shared_info="" drop_user=1
  [[ -f "$envf" ]] || { info "无 .env，跳过删库"; return 0; }
  conn="$(_env_get_key "$envf" "DB_CONNECTION")"
  [[ "${conn,,}" = "sqlite" ]] && { info "SQLite 站点，跳过本机容器删库"; return 0; }
  db_host="$(_env_get_key "$envf" "DB_HOST")"
  db_name="$(_env_get_key "$envf" "DB_DATABASE")"
  user="$(_env_get_key "$envf" "DB_USERNAME")"
  [[ -n "$db_name" ]] || { info "站点未配置数据库，跳过删库"; return 0; }
  conn="$(_normalize_db_connection "${conn:-mysql}")"
  if ! _db_host_is_local "$conn" "$db_host"; then
    info "站点 ${domain} 使用外部数据库（${conn}://${db_host}），跳过本机容器删库"
    return 0
  fi
  _validate_db_name "$db_name"
  [[ -n "$user" ]] && _validate_db_user "$user"
  if shared_info="$(_db_shared_by_other_site "$domain" "$conn" "$db_name" "$user")"; then
    case "$shared_info" in
      db:*)
        warn "数据库 ${db_name} 仍被站点 ${shared_info#db:} 共享使用，已跳过删库"
        return 0
        ;;
      user:*)
        warn "数据库用户 ${user} 仍被站点 ${shared_info#user:} 共享使用，仅删库保留该用户"
        drop_user=0
        ;;
    esac
  fi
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
      if [[ -n "$user" && "$drop_user" -eq 1 ]]; then
        docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -c "DROP ROLE IF EXISTS \"${user}\";" \
          || die "PostgreSQL 删除站点用户失败"
      fi
      ;;
    mysql)
      container_ok "lnmp-mysql" || die "lnmp-mysql 未运行，无法删库"
      docker exec -e MYSQL_PWD="${admin}" lnmp-mysql mysql -uroot \
        -e "DROP DATABASE IF EXISTS \`${db_name}\`;
$( [[ -n "$user" && "$drop_user" -eq 1 ]] && printf "DROP USER IF EXISTS '%s'@'%%';" "$user" )
FLUSH PRIVILEGES;" \
        || die "MySQL 删库失败"
      ;;
  esac
  if [[ -n "$user" && "$drop_user" -eq 1 ]]; then
    ok "已删除站点数据库 ${db_name} / 用户 ${user}"
  else
    ok "已删除站点数据库 ${db_name}"
  fi
}

_site_db_identity() {
  local domain="$1"
  local envf="${WWW_ROOT}/${domain}/.env"
  local conn db_name
  [[ -f "$envf" ]] || return 1
  conn="$(_env_get_key "$envf" "DB_CONNECTION")"
  [[ "${conn,,}" = "sqlite" ]] && return 1
  db_name="$(_env_get_key "$envf" "DB_DATABASE")"
  [[ -n "$db_name" ]] || return 1
  conn="$(_normalize_db_connection "${conn:-mysql}")"
  _validate_db_name "$db_name"
  printf '%s %s\n' "$conn" "$db_name"
}

dump_site_database() {
  local domain="$1" dest="$2" ident conn db_name admin envf db_host site_user site_pwd db_port
  ident="$(_site_db_identity "$domain")" || return 0
  conn="${ident%% *}"
  db_name="${ident#* }"
  envf="${WWW_ROOT}/${domain}/.env"
  db_host="$(_env_get_key "$envf" "DB_HOST")"
  if ! _db_host_is_local "$conn" "$db_host"; then
    info "站点 ${domain} 使用外部数据库（${conn}://${db_host}），跳过本机容器数据库备份"
    return 0
  fi
  site_user="$(_env_get_key "$envf" "DB_USERNAME")"
  site_pwd="$(_env_get_key "$envf" "DB_PASSWORD")"
  db_port="$(_env_get_key "$envf" "DB_PORT")"
  [[ -z "$site_user" ]] || _validate_db_user "$site_user"
  [[ -z "$db_port" ]] || _validate_port "$db_port" || db_port=""
  admin=""
  if [[ "$(id -u)" -eq 0 ]]; then
    admin="$(_db_admin_password "$conn")"
  fi
  if [[ -z "$admin" && ( -z "$site_user" || -z "$site_pwd" ) ]]; then
    die "缺少数据库备份凭据（无管理员密码且站点 .env 未配置 DB_USERNAME/DB_PASSWORD）"
  fi
  mkdir -p "$(dirname "$dest")"
  (
    umask 077
    case "$conn" in
      pgsql)
        container_ok "lnmp-postgres" || die "lnmp-postgres 未运行，无法备份站点库"
        if [[ -n "$admin" ]]; then
          docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
            pg_dump -U postgres --no-owner --no-acl "$db_name" > "$dest" \
            || die "PostgreSQL 备份失败"
        else
          docker exec -e PGPASSWORD="${site_pwd}" lnmp-postgres \
            pg_dump -h 127.0.0.1 -p "${db_port:-5432}" -U "$site_user" --no-owner --no-acl "$db_name" > "$dest" \
            || die "PostgreSQL 站点账号备份失败"
        fi
        ;;
      mysql)
        container_ok "lnmp-mysql" || die "lnmp-mysql 未运行，无法备份站点库"
        if [[ -n "$admin" ]]; then
          docker exec -e MYSQL_PWD="${admin}" lnmp-mysql \
            mysqldump -uroot --single-transaction --no-tablespaces --routines --triggers "$db_name" > "$dest" \
            || die "MySQL 备份失败"
        else
          docker exec -e MYSQL_PWD="${site_pwd}" lnmp-mysql \
            mysqldump -h 127.0.0.1 -P "${db_port:-3306}" -u "${site_user}" --single-transaction --no-tablespaces --routines --triggers "$db_name" > "$dest" \
            || die "MySQL 站点账号备份失败"
        fi
        ;;
    esac
    chmod 600 "$dest" 2>/dev/null || true
  )
}

restore_site_database() {
  local domain="$1" src="$2" ident conn db_name admin envf db_host user site_pwd db_port
  [[ -f "$src" ]] || return 0
  ident="$(_site_db_identity "$domain")" || return 1
  conn="${ident%% *}"
  db_name="${ident#* }"
  envf="${WWW_ROOT}/${domain}/.env"
  db_host="$(_env_get_key "$envf" "DB_HOST")"
  if ! _db_host_is_local "$conn" "$db_host"; then
    warn "站点 ${domain} 使用外部数据库（${conn}://${db_host}），跳过本机容器数据库恢复"
    return 0
  fi
  user="$(_env_get_key "$envf" "DB_USERNAME")"
  site_pwd="$(_env_get_key "$envf" "DB_PASSWORD")"
  db_port="$(_env_get_key "$envf" "DB_PORT")"
  [[ -n "$user" ]] || return 1
  _validate_db_user "$user"
  [[ -z "$db_port" ]] || _validate_port "$db_port" || db_port=""
  admin=""
  if [[ "$(id -u)" -eq 0 ]]; then
    admin="$(_db_admin_password "$conn")"
  fi
  case "$conn" in
    pgsql)
      container_ok "lnmp-postgres" || return 1
      if [[ -n "$admin" ]]; then
        docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${db_name}' AND pid <> pg_backend_pid();" \
          >/dev/null || true
        docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS \"${db_name}\";" || return 1
        docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE \"${db_name}\" ENCODING 'UTF8'" || return 1
        docker exec -i -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -d "$db_name" < "$src" || return 1
        docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -c "GRANT ALL PRIVILEGES ON DATABASE \"${db_name}\" TO \"${user}\";" \
          || return 1
        docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -d "$db_name" -c "ALTER SCHEMA public OWNER TO \"${user}\"; GRANT ALL ON SCHEMA public TO \"${user}\"; GRANT ALL ON ALL TABLES IN SCHEMA public TO \"${user}\"; GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO \"${user}\"; ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO \"${user}\"; ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO \"${user}\";" \
          || return 1
        docker exec -e PGPASSWORD="${admin}" lnmp-postgres \
          psql -U postgres -v ON_ERROR_STOP=1 -d "$db_name" -c "DO \$\$ DECLARE r record; BEGIN FOR r IN SELECT c.relname, c.relkind FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'public' AND c.relkind IN ('r','p','S','v','m','f') LOOP CASE r.relkind WHEN 'S' THEN EXECUTE format('ALTER SEQUENCE public.%I OWNER TO %I', r.relname, '${user}'); WHEN 'v' THEN EXECUTE format('ALTER VIEW public.%I OWNER TO %I', r.relname, '${user}'); WHEN 'm' THEN EXECUTE format('ALTER MATERIALIZED VIEW public.%I OWNER TO %I', r.relname, '${user}'); ELSE EXECUTE format('ALTER TABLE public.%I OWNER TO %I', r.relname, '${user}'); END CASE; END LOOP; END \$\$;" \
          || return 1
      else
        [[ -n "$site_pwd" ]] || return 1
        docker exec -e PGPASSWORD="${site_pwd}" lnmp-postgres \
          psql -h 127.0.0.1 -p "${db_port:-5432}" -U "${user}" -v ON_ERROR_STOP=1 -d "$db_name" \
          -c "DROP SCHEMA IF EXISTS public CASCADE; CREATE SCHEMA public AUTHORIZATION \"${user}\"; GRANT ALL ON SCHEMA public TO \"${user}\";" \
          || return 1
        docker exec -i -e PGPASSWORD="${site_pwd}" lnmp-postgres \
          psql -h 127.0.0.1 -p "${db_port:-5432}" -U "${user}" -v ON_ERROR_STOP=1 -d "$db_name" < "$src" \
          || return 1
      fi
      ;;
    mysql)
      container_ok "lnmp-mysql" || return 1
      if [[ -n "$admin" ]]; then
        docker exec -e MYSQL_PWD="${admin}" lnmp-mysql mysql -uroot \
          -e "DROP DATABASE IF EXISTS \`${db_name}\`; CREATE DATABASE \`${db_name}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;" \
          || return 1
        docker exec -i -e MYSQL_PWD="${admin}" lnmp-mysql mysql -uroot "$db_name" < "$src" || return 1
        docker exec -e MYSQL_PWD="${admin}" lnmp-mysql mysql -uroot \
          -e "GRANT ALL PRIVILEGES ON \`${db_name}\`.* TO '${user}'@'%'; FLUSH PRIVILEGES;" \
          || return 1
      else
        [[ -n "$site_pwd" ]] || return 1
        local drop_sql=""
        drop_sql="$(docker exec -e MYSQL_PWD="${site_pwd}" lnmp-mysql mysql -N -B \
          -h 127.0.0.1 -P "${db_port:-3306}" -u "${user}" "$db_name" \
          -e "SELECT CONCAT('DROP ', IF(TABLE_TYPE='VIEW','VIEW','TABLE'), ' IF EXISTS \`', REPLACE(TABLE_NAME,'\`','\`\`'), '\`;') FROM information_schema.TABLES WHERE TABLE_SCHEMA='${db_name}';" 2>/dev/null || true)"
        if [[ -n "$drop_sql" ]]; then
          printf 'SET FOREIGN_KEY_CHECKS=0;\n%s\nSET FOREIGN_KEY_CHECKS=1;\n' "$drop_sql" \
            | docker exec -i -e MYSQL_PWD="${site_pwd}" lnmp-mysql mysql \
              -h 127.0.0.1 -P "${db_port:-3306}" -u "${user}" "$db_name" || return 1
        fi
        docker exec -i -e MYSQL_PWD="${site_pwd}" lnmp-mysql mysql \
          -h 127.0.0.1 -P "${db_port:-3306}" -u "${user}" "$db_name" < "$src" || return 1
      fi
      ;;
  esac
}
