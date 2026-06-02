#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

if [ "$#" -ne 1 ]; then
	printf 'Usage: %s PACKAGE.tar.gz\n' "$(basename "$0")" >&2
	exit 1
fi

PACKAGE="$1"
[ -f "${PACKAGE}" ] || die "Package not found: ${PACKAGE}"
need_cmd tar
need_cmd sha256sum

TMP_DIR="$(make_tmp_dir)"
cleanup() {
	rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

tar --extract --gzip --file "${PACKAGE}" --directory "${TMP_DIR}"
[ -f "${TMP_DIR}/SHA256SUMS" ] || die "Invalid package: SHA256SUMS missing"

(
	cd "${TMP_DIR}"
	sha256sum -c SHA256SUMS
)

printf '\n== Format ==\n'
cat "${TMP_DIR}/FORMAT_VERSION"

printf '\n== Source system ==\n'
sed -n '1,40p' "${TMP_DIR}/metadata/source-system.txt" 2>/dev/null || true

printf '\n== Source /home users ==\n'
sed -n '1,80p' "${TMP_DIR}/metadata/home-users.tsv" 2>/dev/null || true

printf '\n== Home archive summary ==\n'
printf 'entries: '
tar --list --gzip --file "${TMP_DIR}/home.tar.gz" | wc -l
printf 'first entries:\n'
tar --list --gzip --file "${TMP_DIR}/home.tar.gz" | sed -n '1,40p'
