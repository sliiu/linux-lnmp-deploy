# shellcheck shell=bash

ensure_placeholder_cert() {
  local domain="$1"
  mkdir -p "${SSL_DIR}/${domain}"
  if [[ ! -f "${SSL_DIR}/${domain}/fullchain.cer" || ! -f "${SSL_DIR}/${domain}/${domain}.key" ]]; then
    openssl req -x509 -nodes -days 1 -newkey rsa:2048 \
      -keyout "${SSL_DIR}/${domain}/${domain}.key" \
      -out    "${SSL_DIR}/${domain}/fullchain.cer" \
      -subj   "/CN=placeholder" 2>/dev/null
  fi
  fix_nginx_ssl_domain "$domain"
}

check_cert_expiry() {
  local cert="$1" domain="${2:-unknown}"
  if [[ ! -f "$cert" ]]; then
    echo "missing"
    return 1
  fi
  if ! command -v openssl &>/dev/null; then
    echo "no_openssl"
    return 1
  fi
  local notafter enddate_epoch now_epoch
  notafter="$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null | sed 's/notAfter=//' || true)"
  enddate_epoch="$(date -d "$notafter" +%s 2>/dev/null || date -j -f "%b %d %T %Y %Z" "$notafter" +%s 2>/dev/null || echo 0)"
  now_epoch="$(date +%s)"
  if [[ "$enddate_epoch" -le 0 ]]; then
    echo "parse_error"
    return 1
  fi
  if [[ "$now_epoch" -gt "$enddate_epoch" ]]; then
    echo "expired"
    return 2
  fi
  local days_left=$(( (enddate_epoch - now_epoch) / 86400 ))
  if [[ "$days_left" -le 7 ]]; then
    echo "expiring_soon:${days_left}"
    return 3
  fi
  echo "valid:${days_left}"
  return 0
}

_is_dns_mode() {
  case "$1" in dns_cf|dns_ali|dns_dp|dns_gd|dns_aws|dns_tencent) return 0 ;; *) return 1 ;; esac
}

_acme_ssl_validate_dns_creds() {
  local m="$1"
  case "$m" in
    dns_cf)      [[ -n "${CF_TOKEN:-}" ]] || die "dns_cf 需要 Cloudflare API Token（--cf-token 或交互）" ;;
    dns_ali)     [[ -n "${ALI_KEY:-}" && -n "${ALI_SECRET:-}" ]] || die "dns_ali 需要 Ali_Key / Ali_Secret（--ali-key / --ali-secret）" ;;
    dns_dp)      [[ -n "${DP_ID:-}" && -n "${DP_KEY:-}" ]] || die "dns_dp 需要 DNSPod API（--dp-id / --dp-key）" ;;
    dns_gd)      [[ -n "${GD_KEY:-}" && -n "${GD_SECRET:-}" ]] || die "dns_gd 需要 GoDaddy API（--gd-key / --gd-secret）" ;;
    dns_aws)     [[ -n "${AWS_ACCESS_KEY_ID:-}" && -n "${AWS_SECRET_ACCESS_KEY:-}" ]] || die "dns_aws 需要 AWS 密钥（--aws-access-key / --aws-secret-key）" ;;
    dns_tencent) [[ -n "${TENCENT_SECRET_ID:-}" && -n "${TENCENT_SECRET_KEY:-}" ]] || die "dns_tencent 需要腾讯云密钥（--tencent-secret-id / --tencent-secret-key）" ;;
    *)           die "未知 DNS 模式: $m（支持 webroot / dns_cf / dns_ali / dns_dp / dns_gd / dns_aws / dns_tencent）" ;;
  esac
}

_collect_ssl_dns_creds_interactive() {
  case "${SSL_DNS}" in
    dns_cf)
      if [[ -z "${CF_TOKEN:-}" ]]; then
        prompt_secret_into "Cloudflare API Token" CF_TOKEN
      fi
      ;;
    dns_ali)
      if [[ -z "${ALI_KEY:-}" ]]; then
        prompt_required "阿里云 DNS AccessKey Id (Ali_Key)"
        ALI_KEY=$PROMPT_RESULT
      fi
      if [[ -z "${ALI_SECRET:-}" ]]; then
        prompt_secret_into "阿里云 DNS AccessKey Secret (Ali_Secret)" ALI_SECRET
      fi
      ;;
    dns_dp)
      if [[ -z "${DP_ID:-}" ]]; then
        prompt_required "DNSPod API ID (DP_Id)"
        DP_ID=$PROMPT_RESULT
      fi
      if [[ -z "${DP_KEY:-}" ]]; then
        prompt_secret_into "DNSPod API Token (DP_Key)" DP_KEY
      fi
      ;;
    dns_gd)
      if [[ -z "${GD_KEY:-}" ]]; then
        prompt_required "GoDaddy API Key (GD_Key)"
        GD_KEY=$PROMPT_RESULT
      fi
      if [[ -z "${GD_SECRET:-}" ]]; then
        prompt_secret_into "GoDaddy API Secret (GD_Secret)" GD_SECRET
      fi
      ;;
    dns_aws)
      if [[ -z "${AWS_ACCESS_KEY_ID:-}" ]]; then
        prompt_required "AWS Access Key ID"
        AWS_ACCESS_KEY_ID=$PROMPT_RESULT
      fi
      if [[ -z "${AWS_SECRET_ACCESS_KEY:-}" ]]; then
        prompt_secret_into "AWS Secret Access Key" AWS_SECRET_ACCESS_KEY
      fi
      ;;
    dns_tencent)
      if [[ -z "${TENCENT_SECRET_ID:-}" ]]; then
        prompt_required "腾讯云 SecretId"
        TENCENT_SECRET_ID=$PROMPT_RESULT
      fi
      if [[ -z "${TENCENT_SECRET_KEY:-}" ]]; then
        prompt_secret_into "腾讯云 SecretKey" TENCENT_SECRET_KEY
      fi
      ;;
  esac
}

_host_local_addrs() {
  {
    ip -4 -o addr show 2>/dev/null | awk '{print $4}' | cut -d/ -f1 || true
    ip -6 -o addr show 2>/dev/null | awk '{print $4}' | cut -d/ -f1 || true
    hostname -I 2>/dev/null | tr ' ' '\n' || true
  } | sed '/^$/d' | grep -vE '^(127\.|::1$)' | sort -u || true
}

_dns_lookup_addrs() {
  local domain="$1"
  if command -v dig &>/dev/null; then
    {
      dig +short "$domain" A 2>/dev/null || true
      dig +short "$domain" AAAA 2>/dev/null || true
    } | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$|^[0-9A-Fa-f:]+$' || true
  else
    {
      nslookup "$domain" 2>/dev/null | awk '/^Address: / { print $2 }' | grep -v '#' || true
      getent ahosts "$domain" 2>/dev/null | awk '{print $1}' || true
    } | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$|^[0-9A-Fa-f:]+$' || true
  fi
}

_normalize_ip() {
  local ip="$1"
  if command -v python3 &>/dev/null; then
    python3 -c 'import ipaddress,sys
try:
    print(ipaddress.ip_address(sys.argv[1]).compressed)
except Exception:
    print(sys.argv[1])
' "$ip" 2>/dev/null && return 0
  fi
  printf '%s' "$ip" | tr 'A-F' 'a-f'
}

_addr_on_host() {
  local want="$1" a
  want="$(_normalize_ip "$want")"
  while IFS= read -r a || [[ -n "$a" ]]; do
    a="$(_normalize_ip "$a")"
    [[ "$a" = "$want" ]] && return 0
  done < <(_host_local_addrs)
  return 1
}

_ssl_validate_dns_ready() {
  local domain="$1" mode="$2"
  # DNS-01 用 DNS API 写 _acme-challenge TXT，不要求站点主机名已有 A/AAAA。
  # 本地 dig 得到 NXDOMAIN / 空结果是常态（记录可以签发后再加），不能在这里中止。
  if _is_dns_mode "$mode"; then
    if [[ "$mode" = "dns_cf" ]]; then
      info "dns_cf：${domain} 没有 A 记录也不阻断签发。acme.sh 会用 Cloudflare API（CF_Token）写入 _acme-challenge.${domain} 的 TXT。"
    else
      info "DNS-01（${mode}）：${domain} 没有 A/AAAA 记录也不阻断签发。挑战 TXT 由 DNS API 写入。"
    fi
    return 0
  fi

  info "检查域名 ${domain} 的 DNS 解析（HTTP-01 / webroot）..."
  local resolved matched="" rec
  resolved="$(_dns_lookup_addrs "$domain")"
  if [[ -z "$resolved" ]]; then
    die "DNS 解析失败（NXDOMAIN）：域名 ${domain} 未解析到本机。HTTP-01 / webroot 需要域名指向本机且 80 端口公网可达。请添加 A/AAAA 记录并等待生效，或改用 DNS-01（如 --dns=dns_cf；TXT 由 DNS API 写入，不要求 A 记录）。"
  fi
  while IFS= read -r rec || [[ -n "$rec" ]]; do
    [[ -z "$rec" ]] && continue
    if _addr_on_host "$rec"; then
      matched="$rec"
      break
    fi
  done <<< "$resolved"
  if [[ -z "$matched" ]]; then
    die "域名 ${domain} 的 A/AAAA（$(printf '%s' "$resolved" | tr '\n' ' ')）未指向本机地址。HTTP-01 / webroot 需要解析到本机且 80 端口公网可达。请修正 DNS，或改用 DNS-01。"
  fi
  ok "域名 ${domain} 解析到本机: ${matched}"
}

_ssl_dns_env_reject_newlines() {
  local k="$1" v="$2"
  [[ "$v" != *$'\n'* && "$v" != *$'\r'* ]] || die "DNS 凭证 ${k} 不能含换行"
}

_ssl_write_dns_env_file() {
  local mode="$1" dest="$2" old_umask
  case "$mode" in
    dns_cf)
      _ssl_dns_env_reject_newlines CF_Token "${CF_TOKEN}"
      ;;
    dns_ali)
      _ssl_dns_env_reject_newlines Ali_Key "${ALI_KEY}"
      _ssl_dns_env_reject_newlines Ali_Secret "${ALI_SECRET}"
      ;;
    dns_dp)
      _ssl_dns_env_reject_newlines DP_Id "${DP_ID}"
      _ssl_dns_env_reject_newlines DP_Key "${DP_KEY}"
      ;;
    dns_gd)
      _ssl_dns_env_reject_newlines GD_Key "${GD_KEY}"
      _ssl_dns_env_reject_newlines GD_Secret "${GD_SECRET}"
      ;;
    dns_aws)
      _ssl_dns_env_reject_newlines AWS_ACCESS_KEY_ID "${AWS_ACCESS_KEY_ID}"
      _ssl_dns_env_reject_newlines AWS_SECRET_ACCESS_KEY "${AWS_SECRET_ACCESS_KEY}"
      ;;
    dns_tencent)
      _ssl_dns_env_reject_newlines Tencent_SecretId "${TENCENT_SECRET_ID}"
      _ssl_dns_env_reject_newlines Tencent_SecretKey "${TENCENT_SECRET_KEY}"
      ;;
  esac
  old_umask="$(umask)"
  umask 077
  : > "$dest"
  chmod 600 "$dest"
  case "$mode" in
    dns_cf)
      printf 'CF_Token=%s\n' "${CF_TOKEN}" >> "$dest"
      ;;
    dns_ali)
      printf 'Ali_Key=%s\nAli_Secret=%s\n' "${ALI_KEY}" "${ALI_SECRET}" >> "$dest"
      ;;
    dns_dp)
      printf 'DP_Id=%s\nDP_Key=%s\n' "${DP_ID}" "${DP_KEY}" >> "$dest"
      ;;
    dns_gd)
      printf 'GD_Key=%s\nGD_Secret=%s\n' "${GD_KEY}" "${GD_SECRET}" >> "$dest"
      ;;
    dns_aws)
      printf 'AWS_ACCESS_KEY_ID=%s\nAWS_SECRET_ACCESS_KEY=%s\n' "${AWS_ACCESS_KEY_ID}" "${AWS_SECRET_ACCESS_KEY}" >> "$dest"
      ;;
    dns_tencent)
      printf 'Tencent_SecretId=%s\nTencent_SecretKey=%s\n' "${TENCENT_SECRET_ID}" "${TENCENT_SECRET_KEY}" >> "$dest"
      ;;
  esac
  chown root:root "$dest" 2>/dev/null || chown root "$dest" 2>/dev/null || true
  chmod 600 "$dest"
  umask "$old_umask"
}

# DNS-01 凭证写入 root-only env 文件，避免出现在 docker exec argv。
_acme_issue_with_dns_env() {
  local domain="$1" ssl_dns="$2" acme_ca="$3" force="${4:-}"
  local envf rc=0
  envf="$(mktemp "${TMPDIR:-/tmp}/lnmp-acme-dns.XXXXXX")"
  chmod 600 "$envf"
  _ssl_write_dns_env_file "$ssl_dns" "$envf"
  docker exec --env-file "$envf" lnmp-acme \
    acme.sh --issue -d "${domain}" \
    --config-home /acme.sh \
    --dns "$ssl_dns" --keylength ec-256 --server "${acme_ca}" \
    ${force} || rc=$?
  rm -f "$envf"
  return "$rc"
}

issue_ssl() {
  local domain="$1" site_type="$2" ssl_dns="$3" force="${4:-}" frontend_root="${5:-dist}"

  mkdir -p "${SSL_DIR}/${domain}"

  _ssl_validate_dns_ready "$domain" "$ssl_dns"

  local acme_ca="letsencrypt"
  if [[ "${SSL_STAGING:-0}" = "1" ]]; then
    acme_ca="letsencrypt_test"
    warn "使用 Let's Encrypt 测试 CA（浏览器不信任），仅用于调试或规避正式环境限流"
  fi

  local acme_exit=0
  if _is_dns_mode "$ssl_dns"; then
    _acme_ssl_validate_dns_creds "$ssl_dns"
    local acme_output acme_tmpfile
    acme_tmpfile="$(mktemp)"
    _acme_issue_with_dns_env "$domain" "$ssl_dns" "$acme_ca" "${force}" 2>&1 | tee "$acme_tmpfile" || acme_exit=$?
    acme_output="$(cat "$acme_tmpfile")"
    rm -f "$acme_tmpfile"
    
    if [[ $acme_exit -ne 0 && $acme_exit -ne 2 ]]; then
      local err_hint=""
      if echo "$acme_output" | grep -qi "NXDOMAIN"; then
        err_hint="ACME 未查到挑战 TXT（NXDOMAIN）。DNS-01 不要求 ${domain} 有 A 记录；请确认区域托管在该 DNS 服务商、API 凭证可写 _acme-challenge.${domain}，并等待 TXT 生效后重试。dns_cf 的 TXT 由 Cloudflare API 写入。"
      elif echo "$acme_output" | grep -qi "rate limit\|too many\|429"; then
        err_hint="触发 Let's Encrypt 速率限制（同一域名 7 天内正式证书约 5 张上限）。请等到日志中 'retry after' 时间后再试，或临时使用 --ssl-staging 测试。https://letsencrypt.org/docs/rate-limits/"
      elif echo "$acme_output" | grep -qi "timeout\|timed out"; then
        err_hint="ACME 验证超时。DNS-01 需确保 DNS API 凭证正确且域名托管在对应服务商。webroot 需确保本机 80 端口可从公网访问"
      elif echo "$acme_output" | grep -qi "invalid.*credentials\|authentication.*failed\|unauthorized"; then
        err_hint="DNS API 凭证无效或权限不足（${ssl_dns}）。请检查 API key/token 是否正确且有 DNS 修改权限"
      fi
      local fail_msg="SSL 签发失败 (exit=${acme_exit})${err_hint:+。${err_hint}}"
      [[ -n "${LOG_FILE:-}" && -f "$LOG_FILE" ]] && printf '%s\n' "$acme_output" >> "$LOG_FILE"
      ops_notify_exception "SSL 签发失败" "$fail_msg"
      if [[ "${SSL_SOFT_FAIL:-0}" = "1" ]]; then
        warn "SSL 签发失败 (exit=${acme_exit})${err_hint:+: ${err_hint}}，站点 webhook 已注册，可稍后 deploy-site update 或手动签发"
        return 1
      fi
      die "$fail_msg"
    fi
    if [[ $acme_exit -eq 2 ]]; then
      info "证书已存在且未过期，跳过签发 (使用 --force-ssl 强制)"
    fi
    if ! docker exec lnmp-acme \
      acme.sh --install-cert -d "${domain}" \
      --config-home /acme.sh \
      --server "${acme_ca}" \
      --ecc \
      --key-file       "/acme.sh/${domain}/${domain}.key" \
      --fullchain-file "/acme.sh/${domain}/fullchain.cer" \
      --reloadcmd "true"; then
      ops_notify_exception "acme.sh --install-cert 失败" "acme.sh --install-cert 失败"
      if [[ "${SSL_SOFT_FAIL:-0}" = "1" ]]; then
        warn "acme.sh --install-cert 失败，站点 webhook 已注册，可稍后重试 SSL"
        return 1
      fi
      die "acme.sh --install-cert 失败。排查: docker exec lnmp-acme acme.sh --list --config-home /acme.sh"
    fi
    printf 'file\n' > "${NGINX_CONF}/${domain}.tls-mode"
    fix_nginx_ssl_domain "$domain"
  else
    info "Caddy 自动 HTTPS（HTTP-01）"
    printf 'auto\n' > "${NGINX_CONF}/${domain}.tls-mode"
  fi
  case "${site_type:-$(_site_type_for_domain "$domain")}" in
    laravel) gen_caddy_laravel "$domain" ;;
    pm2) gen_caddy_pm2 "$domain" ;;
    spring) gen_caddy_spring "$domain" ;;
    proxy) gen_caddy_proxy "$domain" ;;
    *) gen_caddy_frontend "$domain" "${frontend_root:-}" ;;
  esac

  wait_container_running "$(_web_container)" 30
  if ! caddy_validate; then
    if [[ "${SSL_SOFT_FAIL:-0}" = "1" ]]; then
      warn "Caddy 配置校验失败，未 reload；站点 webhook 已注册"
      return 1
    fi
    die "Caddy 配置校验失败（请检查站点 Caddyfile）"
  fi
  if ! caddy_reload; then
    if [[ "${SSL_SOFT_FAIL:-0}" = "1" ]]; then
      warn "Caddy reload 失败（证书可能未就绪），站点 webhook 已注册"
      return 1
    fi
    die "Caddy reload 失败（请检查证书路径与权限）"
  fi
  ok "SSL 证书已安装"
}

