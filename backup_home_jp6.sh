#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

OUT_DIR="${PWD}"
PACKAGE_NAME=""
INCLUDE_CACHES=0
EXCLUDE_FILE=""

usage() {
	cat <<'USAGE'
Usage:
  sudo ./backup_home_jp6.sh [options]

Create a portable JetPack 6 /home migration package on the source Jetson.

Options:
  -o, --output-dir DIR     Directory for the generated package. Default: current dir
  -n, --name NAME          Package filename. Default: jetson-home-jp6-<host>-<time>.tar.gz
      --include-caches     Include common user cache directories
      --exclude-file FILE  Additional tar exclude patterns, one per line
  -h, --help               Show this help

The package contains only /home plus metadata. It does not contain /boot,
kernel modules, DTBs, bootloader partitions, or board-specific BSP files.
USAGE
}

while [ "$#" -gt 0 ]; do
	case "$1" in
		-o|--output-dir)
			[ "$#" -ge 2 ] || die "Missing value for $1"
			OUT_DIR="$2"
			shift 2
			;;
		-n|--name)
			[ "$#" -ge 2 ] || die "Missing value for $1"
			PACKAGE_NAME="$2"
			shift 2
			;;
		--include-caches)
			INCLUDE_CACHES=1
			shift
			;;
		--exclude-file)
			[ "$#" -ge 2 ] || die "Missing value for $1"
			EXCLUDE_FILE="$2"
			shift 2
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			die "Unknown argument: $1"
			;;
	esac
done

need_cmd tar
need_cmd sha256sum
need_cmd awk
need_cmd find
require_root
warn_if_not_jetpack6

[ -d /home ] || die "/home does not exist"
[ -z "${EXCLUDE_FILE}" ] || [ -f "${EXCLUDE_FILE}" ] || die "Exclude file not found: ${EXCLUDE_FILE}"

mkdir -p "${OUT_DIR}"
TMP_DIR="$(make_tmp_dir)"
cleanup() {
	rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

HOST="$(sanitize_name "$(hostname 2>/dev/null || printf jetson)")"
STAMP="$(timestamp_utc)"
if [ -z "${PACKAGE_NAME}" ]; then
	PACKAGE_NAME="jetson-home-jp6-${HOST}-${STAMP}.tar.gz"
fi
case "${PACKAGE_NAME}" in
	*.tar.gz) ;;
	*) PACKAGE_NAME="${PACKAGE_NAME}.tar.gz" ;;
esac

PACKAGE_PATH="${OUT_DIR%/}/${PACKAGE_NAME}"
mkdir -p "${TMP_DIR}/metadata"

cat > "${TMP_DIR}/FORMAT_VERSION" <<'EOF'
jetson-home-migration-v1
EOF

{
	printf 'created_utc=%s\n' "${STAMP}"
	printf 'hostname=%s\n' "$(hostname 2>/dev/null || true)"
	printf 'uname=%s\n' "$(uname -a)"
	printf 'l4t_release=%s\n' "$(detect_l4t_release)"
	if [ -f /etc/os-release ]; then
		sed 's/^/os_release: /' /etc/os-release
	fi
} > "${TMP_DIR}/metadata/source-system.txt"

awk -F: '$6 ~ "^/home(/|$)" {print $1 "\t" $3 "\t" $4 "\t" $6 "\t" $7}' \
	/etc/passwd > "${TMP_DIR}/metadata/home-users.tsv"
awk -F: '{print $1 "\t" $3 "\t" $4}' /etc/group > "${TMP_DIR}/metadata/groups.tsv"

if command -v apt-mark >/dev/null 2>&1; then
	apt-mark showmanual > "${TMP_DIR}/metadata/apt-manual.txt" 2>/dev/null || true
fi
if command -v dpkg-query >/dev/null 2>&1; then
	dpkg-query -W -f='${binary:Package}\t${Version}\t${Architecture}\n' \
		> "${TMP_DIR}/metadata/dpkg-packages.tsv" 2>/dev/null || true
fi

du -sh /home > "${TMP_DIR}/metadata/home-size.txt" 2>/dev/null || true
find /home -xdev -mindepth 1 -maxdepth 2 -printf '%M\t%u\t%g\t%s\t%p\n' \
	> "${TMP_DIR}/metadata/home-top-level.txt" 2>/dev/null || true

EXCLUDES=()
if [ "${INCLUDE_CACHES}" -eq 0 ]; then
	EXCLUDES+=(
		"--exclude=home/*/.cache"
		"--exclude=home/*/.ccache"
		"--exclude=home/*/.nv/ComputeCache"
		"--exclude=home/*/.npm/_cacache"
		"--exclude=home/*/.local/share/Trash"
		"--exclude=home/*/.local/share/gvfs-metadata"
	)
fi
if [ -n "${EXCLUDE_FILE}" ]; then
	EXCLUDES+=("--exclude-from=${EXCLUDE_FILE}")
fi

{
	if [ "${#EXCLUDES[@]}" -eq 0 ]; then
		printf 'none\n'
	else
		printf '%s\n' "${EXCLUDES[@]}"
	fi
} > "${TMP_DIR}/metadata/exclude-patterns.txt"

log "Creating /home archive..."
run_tar_accepting_live_changes \
	--create \
	--gzip \
	--file "${TMP_DIR}/home.tar.gz" \
	--directory / \
	--preserve-permissions \
	--acls \
	--xattrs \
	--xattrs-include='*' \
	--numeric-owner \
	--one-file-system \
	--ignore-failed-read \
	--warning=no-file-changed \
	"${EXCLUDES[@]}" \
	home

(
	cd "${TMP_DIR}"
	sha256sum FORMAT_VERSION home.tar.gz metadata/* > SHA256SUMS
	tar --create --gzip --file "${PACKAGE_PATH}" FORMAT_VERSION home.tar.gz metadata SHA256SUMS
)
sha256sum "${PACKAGE_PATH}" > "${PACKAGE_PATH}.sha256"

log "Package created: ${PACKAGE_PATH}"
log "Checksum: ${PACKAGE_PATH}.sha256"
log "Copy both files to the Super J401 target, then run restore_home_on_super_jp6.sh."
