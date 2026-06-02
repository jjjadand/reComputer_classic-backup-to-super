#!/usr/bin/env bash
set -euo pipefail

log() {
	printf '[INFO] %s\n' "$*"
}

warn() {
	printf '[WARN] %s\n' "$*" >&2
}

die() {
	printf '[ERROR] %s\n' "$*" >&2
	exit 1
}

need_cmd() {
	command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

require_root() {
	if [ "$(id -u)" -ne 0 ]; then
		die "Run this script as root to preserve ownership, ACLs, and xattrs."
	fi
}

timestamp_utc() {
	date -u +%Y%m%dT%H%M%SZ
}

sanitize_name() {
	printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_'
}

make_tmp_dir() {
	mktemp -d "${TMPDIR:-/tmp}/jetson-home-migration.XXXXXX"
}

detect_l4t_release() {
	if [ -f /etc/nv_tegra_release ]; then
		cat /etc/nv_tegra_release
	else
		printf 'unknown: /etc/nv_tegra_release not found\n'
	fi
}

warn_if_not_jetpack6() {
	if [ -f /etc/nv_tegra_release ] && ! grep -q 'R36' /etc/nv_tegra_release; then
		warn "This system does not look like JetPack 6 / L4T R36: $(cat /etc/nv_tegra_release)"
	fi
}

run_tar_accepting_live_changes() {
	set +e
	tar "$@"
	local status=$?
	set -e
	if [ "${status}" -gt 1 ]; then
		return "${status}"
	fi
	if [ "${status}" -eq 1 ]; then
		warn "tar returned 1, usually because some live files changed during backup."
	fi
	return 0
}
