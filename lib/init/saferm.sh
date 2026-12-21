# shellcheck shell=bash
# ═══════════════════════════════════════════════
#  saferm（合并自 saferm.sh，安装到 /usr/local/bin/saferm）
# ═══════════════════════════════════════════════
_install_saferm_rm_alias() {
  # 不把 rm 全局别名到 saferm：saferm 不是 GNU rm 的兼容替换。
  /bin/rm -f /etc/profile.d/saferm-rm.sh
  local f
  for f in /etc/bash.bashrc /etc/bashrc /etc/zshrc /etc/zsh/zshrc; do
    [[ -f "$f" ]] || continue
    sed -i '/# >>> saferm init.sh >>>/,/# <<< saferm init.sh <<</d' "$f" 2>/dev/null || true
  done
}

# 安装 saferm 后在本 bash 进程内启用 rm 别名（须配合全脚本使用 /bin/rm，避免误走 saferm）
_saferm_apply_to_current_shell() {
  [[ -f /etc/profile.d/saferm-rm.sh ]] || return 0
  shopt -s expand_aliases 2>/dev/null || true
  # shellcheck disable=SC1091
  source /etc/profile.d/saferm-rm.sh
}

_saferm_drop_current_shell_alias() {
  unalias rm 2>/dev/null || true
  shopt -u expand_aliases 2>/dev/null || true
}

install_saferm() {
  hr; info "安装 saferm（/var/trash 安全删除，不替换系统 rm）"; echo ""
  cat > /usr/local/bin/saferm <<'SAFEEOF'
#!/bin/bash
##
## saferm.sh
## A script to safely remove files by moving them to /var/trash instead of direct deletion.
## Created by Lucas Zhang
## Contact: <lucas@sliiu.com>
##
## Original author: Eemil Lagerspetz
##

version="1.2"

## Configuration (environment overrides supported for testing/customization)
cleanup_days="${SAFERM_CLEANUP_DAYS:-60}"         # Remove files from trash after specified days (0 to disable)
auto_cleanup="${SAFERM_AUTO_CLEANUP-true}"        # Enable automatic cleanup on each run (empty to disable)
max_trash_size="${SAFERM_MAX_TRASH_SIZE_MB:-1024}" # Maximum trash size in MB (0 for unlimited)

## trashbin definitions
trash_dir="${SAFERM_TRASH_DIR:-/var/trash}"

## flags (change these to change default behaviour)
recursive=""    # Recursive directory deletion (disabled by default)
verbose="true"  # Verbose output for better user experience
force=""        # Special file deletion protection (disabled by default)
unsafe=""       # Safe deletion mode by default
no_log=""       # Enable logging by default
cleanup_only="" # Normal operation mode by default
exit_status=0

## possible flags (recursive, verbose, force, unsafe)
flaglist="r v f u q n c a"

# Colors
blue='\e[1;34m'
red='\e[1;31m'
norm='\e[0m'

trash_dev() {
	if [[ "${SAFERM_TEST_CROSS_DEV:-0}" = "1" && "$1" != "${trash}" && "$1" != "${trash_dir}" ]]; then
		printf 'cross-dev-sim\n'
		return 0
	fi
	stat -c '%d' -- "$1" 2>/dev/null || stat -f '%d' -- "$1" 2>/dev/null || printf '\n'
}

ensure_trash_subdir() {
	local d="$1"
	if [[ ! -d "$d" ]]; then
		if mkdir -p "$d" 2>/dev/null; then
			chmod 1777 "$d" 2>/dev/null || true
		else
			sudo mkdir -p "$d"
			sudo chmod 1777 "$d"
		fi
	fi
}

ensure_trash_subdir "${trash_dir}"
ensure_trash_subdir "${trash_dir}/files"
ensure_trash_subdir "${trash_dir}/logs"
trash="${trash_dir}/files"

usagemessage() {
	echo -e "This is ${blue}saferm.sh$norm $version.
    Features:
    - Prompts for unsafe deletion when cross-filesystem moves are required
    - Supports unsafe deletion mode (regular rm) that bypasses trash
    - Automatically creates trash and trashinfo directories if they don't exist
    - Handles symbolic link deletion
    - NUL-safe automatic trash size and age cleanup\n"
	echo -e "Usage: ${blue}/path/to/saferm$norm [${blue}OPTIONS$norm] [$blue--$norm] ${blue}files and directories to remove safely$norm"
	echo -e "${blue}OPTIONS$norm:"
	echo -e "$blue-r$norm      Enable recursive directory removal"
	echo -e "$blue-f$norm      Enable deletion of special files (devices, etc.)"
	echo -e "$blue-u$norm      Enable unsafe mode (bypass trash and delete permanently)"
	echo -e "$blue-v$norm      Enable verbose mode (default in this version)"
	echo -e "$blue-q$norm      Enable quiet mode (opposite of verbose)"
	echo -e "$blue-n$norm      Disable logging to trashinfo"
	echo -e "$blue-a$norm      Enable automatic trash cleanup"
	echo -e "$blue-c$norm      Run trash cleanup only (no file deletion)"
}

trashinfo() {
	local bname fname
	bname="${3:-$(basename -- "$2")}"
	[[ "$bname" != *"/"* && "$bname" != "." && "$bname" != ".." ]] || return 0
	fname="${trash_dir}/logs/${bname}.trashinfo"
	cat <<EOF >"${fname}"
[Trash Info]
Path=$1
DeletionDate=$(date +%Y-%m-%dT%H:%M:%S)
EOF
}

setflags() {
	local flags_set="" k
	for k in $flaglist; do
		if [[ "$1" =~ $k ]]; then
			flags_set="$flags_set $k"
		fi
	done

	for k in $flags_set; do
		if [[ "$k" = "v" ]]; then
			verbose="true"
		elif [[ "$k" = "r" ]]; then
			recursive="true"
		elif [[ "$k" = "f" ]]; then
			force="true"
		elif [[ "$k" = "u" ]]; then
			unsafe="true"
		elif [[ "$k" = "q" ]]; then
			verbose=""
		elif [[ "$k" = "n" ]]; then
			no_log="true"
		elif [[ "$k" = "c" ]]; then
			cleanup_only="true"
			auto_cleanup="true"
		elif [[ "$k" = "a" ]]; then
			auto_cleanup="true"
		fi
	done
}

performdelete() {
	if [[ -n "$unsafe" ]]; then
		if [[ -n "$verbose" ]]; then echo -e "Deleting $red$1$norm"; fi
		/bin/rm -rf -- "$1"
	else
		if [[ -n "$verbose" ]]; then echo -e "Moving $blue$1$norm to $red${trash}$norm"; fi
		local filename timestamp
		filename="$(basename -- "$1")"
		timestamp="$(date +%Y%m%d_%H%M%S)"
		dest_name="${filename}_${timestamp}_$$"
		mv -- "$1" "${trash}/${dest_name}"
	fi
}

skip_current=""
answer=""

askfs() {
	[[ ! -e "$1" && ! -L "$1" ]] && return 0
	if [[ "$(trash_dev "$1")" != "$(trash_dev "${trash}")" ]]; then
		answer=""
		while true; do
			echo -e "Warning: $blue$1$norm is on a different device than trash. Proceed with unsafe deletion (y/n)?"
			if ! read -r -n 1 answer; then
				echo
				echo "Error: Non-interactive input reached EOF; skipping cross-device deletion of $1." >&2
				skip_current="yes"
				exit_status=1
				return 1
			fi
			echo
			case "$answer" in
			[Yy]*)
				unsafe="yes"
				return 0
				;;
			[Nn]*)
				skip_current="yes"
				return 0
				;;
			*)
				echo "Please enter 'y' for yes or 'n' for no."
				;;
			esac
		done
	fi
	return 0
}

msg=""

complain() {
	msg=""
	if [[ ! -e "$1" && ! -L "$1" ]]; then
		msg="File does not exist:"
	elif [[ ! -w "$1" && ! -L "$1" ]]; then
		msg="File is not writable:"
	elif [[ ! -f "$1" && ! -d "$1" && -z "$force" ]]; then
		msg="Is not a regular file or directory (and -f not specified):"
	elif [[ -f "$1" ]]; then
		:
	elif [[ -d "$1" && -n "$recursive" ]]; then
		:
	elif [[ -d "$1" && -z "$recursive" ]]; then
		msg="Is a directory (and -r not specified):"
	else
		msg="No such file or directory:"
	fi
}

asknobackup() {
	answer=""
	while true; do
		echo -e "Error: Unable to move $blue$1$norm to trash. Proceed with unsafe deletion (y/n)?"
		if ! read -r -n 1 answer; then
			echo
			echo "Error: Non-interactive input reached EOF; skipping unsafe deletion of $1." >&2
			exit_status=1
			break
		fi
		echo
		case "$answer" in
		[Yy]*)
			unsafe="yes"
			performdelete "$1"
			ret=$?
			break
			;;
		[Nn]*)
			exit_status=1
			break
			;;
		*)
			echo "Please enter 'y' for yes or 'n' for no."
			;;
		esac
	done
	unsafe=""
}

deletefiles() {
	local k fdesc orig_path do_unsafe
	for k in "$@"; do
		fdesc="$blue$k$norm"
		complain "${k}"
		if [[ -n "$msg" ]]; then
			echo -e "$msg $fdesc."
			exit_status=1
		else
			orig_path="$(readlink -f -- "$k" 2>/dev/null || realpath -- "$k" 2>/dev/null || echo "${PWD}/${k#./}")"
			skip_current=""
			answer=""
			if [[ -z "$unsafe" ]]; then
				askfs "${k}" || true
			fi
			if [[ -n "$skip_current" ]]; then
				if [[ -n "$verbose" ]]; then
					echo -e "Skipped $fdesc."
				fi
				continue
			fi
			do_unsafe=""
			dest_name=""
			[[ -n "$unsafe" ]] && do_unsafe=1
			performdelete "${k}"
			ret=$?
			if [[ "$answer" == [yY]* ]]; then
				unsafe=""
				answer=""
			fi
			if [[ "$ret" -ne 0 ]]; then
				asknobackup "${k}"
			fi
			if [[ -z "$no_log" && "$ret" -eq 0 && -z "$do_unsafe" ]]; then
				trashinfo "${orig_path}" "${k}" "${dest_name:-$(basename -- "$k")}"
			fi
		fi
	done
}

get_folder_size() {
	local folder="$1" size
	size="$(du -sm "$folder" 2>/dev/null | cut -f1 || true)"
	echo "${size:-0}"
}

list_trash_entries_nul() {
	if find "${trash}" -maxdepth 0 -printf '' >/dev/null 2>&1; then
		find "${trash}" -mindepth 1 -maxdepth 1 -printf '%T@\t%f\0' 2>/dev/null
	else
		local entry fname mtime
		while IFS= read -r -d '' entry; do
			fname="${entry#"${trash}/"}"
			[[ -n "$fname" && "$fname" != "$entry" ]] || continue
			mtime="$(stat -c '%Y' -- "$entry" 2>/dev/null || stat -f '%m' -- "$entry" 2>/dev/null || echo 0)"
			printf '%s\t%s\0' "$mtime" "$fname"
		done < <(find "${trash}" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
	fi
}

is_safe_trash_basename() {
	local n="$1"
	[[ -n "$n" && "$n" != "." && "$n" != ".." && "$n" != *"/"* ]]
}

cleanup_trash() {
	if { [[ "$cleanup_days" -eq 0 ]] && [[ "$max_trash_size" -eq 0 ]]; } || [[ -z "$auto_cleanup" ]]; then
		return 0
	fi
	if [[ -n "$verbose" ]]; then
		echo -e "Starting trash cleanup..."
	fi

	local current_time expire_time entry fname file trashinfo_file file_time current_size _ts filepath

	# Time-based cleanup (NUL-delimited, restricted strictly to direct children of $trash)
	if [[ "$cleanup_days" -gt 0 ]]; then
		current_time="$(date +%s)"
		expire_time=$((current_time - cleanup_days * 86400))

		while IFS= read -r -d '' entry; do
			fname="${entry#"${trash}/"}"
			is_safe_trash_basename "$fname" || continue
			file="${trash}/${fname}"
			[[ "$(id -u)" -eq 0 || -O "$file" ]] || continue
			trashinfo_file="${trash_dir}/logs/${fname}.trashinfo"
			file_time="$(stat -c '%Y' -- "$file" 2>/dev/null || stat -f '%m' -- "$file" 2>/dev/null || echo "")"
			[[ "$file_time" =~ ^[0-9]+$ ]] || continue

			if [[ "$file_time" -lt "$expire_time" ]]; then
				if [[ -n "$verbose" ]]; then
					echo -e "Deleting expired file: ${blue}${fname}${norm}"
				fi
				/bin/rm -rf -- "$file" 2>/dev/null || continue
				[[ -f "$trashinfo_file" ]] && /bin/rm -f -- "$trashinfo_file" 2>/dev/null || true
			fi
		done < <(find "${trash}" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
	fi

	# Size-based cleanup (NUL-delimited sort -zn, restricted strictly to $trash/$fname)
	if [[ "$max_trash_size" -gt 0 ]]; then
		current_size="$(get_folder_size "${trash}")"
		if [[ "$current_size" -gt "$max_trash_size" ]]; then
			if [[ -n "$verbose" ]]; then
				echo -e "Current trash size: ${blue}${current_size}MB${norm} exceeds limit of ${blue}${max_trash_size}MB${norm}"
				echo -e "Removing oldest files to free up space..."
			fi

			while IFS=$'\t' read -r -d '' _ts fname; do
				is_safe_trash_basename "$fname" || continue
				filepath="${trash}/${fname}"
				[[ "$(id -u)" -eq 0 || -O "$filepath" ]] || continue
				trashinfo_file="${trash_dir}/logs/${fname}.trashinfo"

				if [[ -n "$verbose" ]]; then
					echo -e "Deleting old file: ${blue}${fname}${norm}"
				fi

				/bin/rm -rf -- "$filepath" 2>/dev/null || continue
				[[ -f "$trashinfo_file" ]] && /bin/rm -f -- "$trashinfo_file" 2>/dev/null || true

				current_size="$(get_folder_size "${trash}")"
				if [[ "$current_size" -le "$max_trash_size" ]]; then
					if [[ -n "$verbose" ]]; then
						echo -e "Cleanup complete: Current size ${blue}${current_size}MB${norm} is within limit"
					fi
					break
				fi
			done < <(list_trash_entries_nul | sort -zn)
		fi
	fi
	if [[ -n "$verbose" ]]; then
		echo -e "Cleanup process completed"
	fi
}

afteropts=""
files=()
for k in "$@"; do
	if [[ "${k:0:1}" = "-" && -z "$afteropts" ]]; then
		if [[ "$k" = "--" ]]; then
			afteropts="true"
		else
			setflags "$k"
		fi
	else
		files+=("$k")
	fi
done

cleanup_trash

if [[ -n "$cleanup_only" ]]; then
	exit 0
fi

if [[ "${#files[@]}" -eq 0 ]]; then
	usagemessage
	exit 0
fi

deletefiles "${files[@]}"
exit "$exit_status"
SAFEEOF
  chmod 755 /usr/local/bin/saferm
  mkdir -p /var/trash/files /var/trash/logs
  chmod 1777 /var/trash /var/trash/files /var/trash/logs
  _install_saferm_rm_alias
  _saferm_drop_current_shell_alias
  ok "已写入 /usr/local/bin/saferm，已创建 /var/trash。请显式调用 saferm，系统 rm 保持不变"
}

uninstall_saferm() {
  hr; info "卸载 saferm"; echo ""
  _saferm_drop_current_shell_alias
  /bin/rm -f /usr/local/bin/saferm
  /bin/rm -f /etc/profile.d/saferm-rm.sh
  local f
  for f in /etc/zshrc /etc/zsh/zshrc /etc/bash.bashrc /etc/bashrc; do
    [[ -f "$f" ]] || continue
    sed -i '/# >>> saferm init.sh >>>/,/# <<< saferm init.sh <<</d' "$f" 2>/dev/null || true
  done
  ok "已移除 /usr/local/bin/saferm 与 rm 别名配置"
}
