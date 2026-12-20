#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Prefer bash 4+ so =~ and other modern syntax parse the same way as Linux CI.
BASH_BIN="bash"
for candidate in /opt/homebrew/bin/bash /usr/local/bin/bash /usr/bin/bash bash; do
  if [[ -x "$candidate" ]] || command -v "$candidate" >/dev/null 2>&1; then
    # shellcheck disable=SC2016
    ver="$("$candidate" -c 'printf %s "${BASH_VERSINFO[0]}"' 2>/dev/null || echo 0)"
    if [[ "$ver" -ge 4 ]]; then
      BASH_BIN="$candidate"
      break
    fi
  fi
done

collect_scripts() {
  find . \
    \( -path './node_modules' -o -path './.git' -o -path './.claude' -o -path './.pnpm-store' -o -path './.config/husky/_' \) -prune -o \
    -type f \( -name '*.sh' -o -name 'lnmp-docker' -o -name 'lnmp-horizon' \) -print0
}

fail=0
count=0

while IFS= read -r -d '' file; do
  count=$((count + 1))
  if ! "$BASH_BIN" -n "$file"; then
    echo "bash -n failed: $file" >&2
    fail=1
  fi
done < <(collect_scripts)

if [[ "$count" -eq 0 ]]; then
  echo "no *.sh files found" >&2
  exit 1
fi

if command -v shellcheck >/dev/null 2>&1; then
  while IFS= read -r -d '' file; do
    if ! shellcheck -x -S error "$file"; then
      echo "shellcheck failed: $file" >&2
      fail=1
    fi
  done < <(collect_scripts)
else
  echo "shellcheck not installed; skipped"
fi

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi

echo "checked ${count} shell scripts"
