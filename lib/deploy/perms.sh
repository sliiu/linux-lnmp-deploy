# shellcheck shell=bash

if [[ "${DEPLOY_HELP_ONLY:-0}" -ne 1 && "${DEPLOY_NONROOT_READONLY:-0}" -ne 1 ]]; then
  DEVOPS_USER=${DEVOPS_USER:-devops}
  if [[ "${DEPLOY_WEBHOOK_SERVE:-0}" -eq 1 || "${DEPLOY_WEBHOOK_HANDLE:-0}" -eq 1 ]]; then
    if [[ "$(id -u)" -ne 0 && "$(id -un)" != "${DEVOPS_USER}" ]]; then
      die "webhook serve/handle 只能由 root 或 ${DEVOPS_USER} 执行"
    fi
  else
    [[ "$(id -u)" -ne 0 ]] && die "请用 root 执行"
  fi
  id "${DEVOPS_USER}" &>/dev/null || die "用户 ${DEVOPS_USER} 不存在，请先运行 init.sh"
else
  DEVOPS_USER=${DEVOPS_USER:-devops}
fi

