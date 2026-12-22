#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Require bash 4+ so =~, ${var,,}, and {fd}>> parse the same way as Linux ECS / CI.
BASH_BIN=""
for candidate in "${CHECK_SHELL_BASH:-}" /opt/homebrew/bin/bash /usr/local/bin/bash /usr/bin/bash /bin/bash bash; do
  [[ -n "$candidate" ]] || continue
  if [[ -x "$candidate" ]] || command -v "$candidate" >/dev/null 2>&1; then
    # shellcheck disable=SC2016
    ver="$("$candidate" -c 'printf %s "${BASH_VERSINFO[0]}"' 2>/dev/null || echo 0)"
    if [[ "$ver" =~ ^[0-9]+$ && "$ver" -ge 4 ]]; then
      BASH_BIN="$candidate"
      break
    fi
  fi
done

if [[ -z "$BASH_BIN" ]]; then
  echo "✗ check-shell.sh requires Bash >= 4" >&2
  exit 1
fi

TMP_EXTRACTED_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_EXTRACTED_DIR"
}
trap cleanup EXIT

extract_embedded_saferm() {
  local src="$1" out="$2"
  awk '
    /^[[:space:]]*cat[[:space:]]*>[[:space:]]*\/usr\/local\/bin\/saferm[[:space:]]*<<'\''SAFEEOF'\''[[:space:]]*$/ { inside = 1; next }
    inside && /^SAFEEOF[[:space:]]*$/ { inside = 0; exit }
    inside { print }
  ' "$src" > "$out"
}

collect_default_scripts() {
  find . \
    \( -path './node_modules' -o -path './.git' -o -path './.claude' -o -path './.pnpm-store' -o -path './.config/husky/_' \) -prune -o \
    -type f \( -name '*.sh' -o -name 'lnmp-docker' -o -name 'lnmp-horizon' -o -path './scripts/lnmp-*' -o -path './.config/husky/*' \) -print0 \
    | LC_ALL=C sort -z
}

declare -a FILES=()
declare -a LABELS=()

if [[ $# -gt 0 ]]; then
  for arg in "$@"; do
    FILES+=("$arg")
    LABELS+=("$arg")
  done
else
  while IFS= read -r -d '' file; do
    FILES+=("$file")
    LABELS+=("$file")
  done < <(collect_default_scripts)

  # Guard: ensure split modules lib/init/*.sh, lib/deploy/*.sh, completion & opt-features tests are all covered
  declare -A _seen_default=()
  for _f in "${FILES[@]}"; do
    _seen_default["${_f#./}"]=1
  done
  for _req in lib/init/*.sh lib/deploy/*.sh scripts/lnmp-completion.sh tests/test-opt-features.sh; do
    [[ -f "$_req" ]] || continue
    if [[ -z "${_seen_default[$_req]:-}" ]]; then
      echo "✗ check-shell.sh missed required script: ${_req}" >&2
      exit 1
    fi
  done
fi

fail=0

# Also extract and check embedded /usr/local/bin/saferm heredoc whenever lib/init/saferm.sh is in scope
saferm_target=""
if [[ $# -eq 0 && -f "./lib/init/saferm.sh" ]]; then
  saferm_target="./lib/init/saferm.sh"
else
  for arg in "$@"; do
    case "$arg" in
      lib/init/saferm.sh|./lib/init/saferm.sh|*/lib/init/saferm.sh)
        [[ -f "$arg" ]] && saferm_target="$arg"
        ;;
    esac
  done
fi

if [[ -n "$saferm_target" ]]; then
  saferm_extracted="${TMP_EXTRACTED_DIR}/saferm.sh"
  extract_embedded_saferm "$saferm_target" "$saferm_extracted"
  if [[ ! -s "$saferm_extracted" ]]; then
    echo "✗ failed to extract embedded saferm heredoc from ${saferm_target}" >&2
    fail=1
  else
    FILES+=("$saferm_extracted")
    LABELS+=("${saferm_target} (embedded /usr/local/bin/saferm)")
  fi
fi

count="${#FILES[@]}"
if [[ "$count" -eq 0 ]]; then
  echo "✗ no shell scripts found" >&2
  exit 1
fi

for i in "${!FILES[@]}"; do
  file="${FILES[$i]}"
  label="${LABELS[$i]}"
  if ! "$BASH_BIN" -n "$file"; then
    echo "bash -n failed: ${label}" >&2
    fail=1
  fi
done

if command -v shellcheck >/dev/null 2>&1; then
  for i in "${!FILES[@]}"; do
    file="${FILES[$i]}"
    label="${LABELS[$i]}"
    if ! shellcheck -x -S warning "$file"; then
      echo "shellcheck failed: ${label}" >&2
      fail=1
    fi
  done
elif [[ "${ALLOW_NO_SHELLCHECK:-0}" = "1" ]]; then
  echo "shellcheck not installed; skipped (ALLOW_NO_SHELLCHECK=1)" >&2
else
  echo "✗ shellcheck not installed (install shellcheck or set ALLOW_NO_SHELLCHECK=1)" >&2
  exit 1
fi

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi

echo "checked ${count} shell scripts"
