#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

PACKAGE=""
BACKUP_DIR="/var/backups/jetson_home_migration"
CREATE_USERS=0
NO_BACKUP=0
DRY_RUN=0
VERIFY_ONLY=0
KEEP_TMP=0

usage() {
	cat <<'USAGE'
Usage:
  sudo ./restore_home_on_super_jp6.sh [options] PACKAGE.tar.gz

Overlay a Jetson /home migration package onto the target Super J401.

Options:
      --create-users       Create missing source users/groups by UID/GID before restore
      --backup-dir DIR     Where to save the target /home rollback archive
      --no-backup          Do not create a target /home rollback archive
      --dry-run            Verify and summarize package, but do not restore
      --verify-only        Verify checksums only
      --keep-tmp           Keep extracted temporary package directory
  -h, --help               Show this help

Default behavior overlays package contents onto /home. It overwrites matching
files but does not delete target-only files.
USAGE
}

while [ "$#" -gt 0 ]; do
	case "$1" in
		--create-users)
			CREATE_USERS=1
			shift
			;;
		--backup-dir)
			[ "$#" -ge 2 ] || die "Missing value for $1"
			BACKUP_DIR="$2"
			shift 2
			;;
		--no-backup)
			NO_BACKUP=1
			shift
			;;
		--dry-run)
			DRY_RUN=1
			shift
			;;
		--verify-only)
			VERIFY_ONLY=1
			shift
			;;
		--keep-tmp)
			KEEP_TMP=1
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		-*)
			die "Unknown argument: $1"
			;;
		*)
			[ -z "${PACKAGE}" ] || die "Only one package path is allowed"
			PACKAGE="$1"
			shift
			;;
	esac
done

[ -n "${PACKAGE}" ] || die "Missing package path"
[ -f "${PACKAGE}" ] || die "Package not found: ${PACKAGE}"

need_cmd tar
need_cmd sha256sum
need_cmd awk
need_cmd getent
if [ "${CREATE_USERS}" -eq 1 ]; then
	need_cmd groupadd
	need_cmd useradd
fi
if [ "${DRY_RUN}" -eq 0 ] && [ "${VERIFY_ONLY}" -eq 0 ]; then
	require_root
fi
warn_if_not_jetpack6

TMP_DIR="$(make_tmp_dir)"
cleanup() {
	if [ "${KEEP_TMP}" -eq 1 ]; then
		warn "Keeping temporary directory: ${TMP_DIR}"
	else
		rm -rf "${TMP_DIR}"
	fi
}
trap cleanup EXIT

log "Extracting package for verification..."
tar --extract --gzip --file "${PACKAGE}" --directory "${TMP_DIR}"
[ -f "${TMP_DIR}/FORMAT_VERSION" ] || die "Invalid package: FORMAT_VERSION missing"
[ -f "${TMP_DIR}/home.tar.gz" ] || die "Invalid package: home.tar.gz missing"
[ -f "${TMP_DIR}/SHA256SUMS" ] || die "Invalid package: SHA256SUMS missing"

if ! grep -qx 'jetson-home-migration-v1' "${TMP_DIR}/FORMAT_VERSION"; then
	die "Unsupported package format: $(cat "${TMP_DIR}/FORMAT_VERSION")"
fi

(
	cd "${TMP_DIR}"
	sha256sum -c SHA256SUMS
)
log "Package checksum verification passed."

ENTRY_COUNT="$(tar --list --gzip --file "${TMP_DIR}/home.tar.gz" | wc -l)"
log "Package home entry count: ${ENTRY_COUNT}"
if [ -f "${TMP_DIR}/metadata/source-system.txt" ]; then
	log "Source metadata:"
	sed -n '1,12p' "${TMP_DIR}/metadata/source-system.txt"
fi

if [ "${VERIFY_ONLY}" -eq 1 ] || [ "${DRY_RUN}" -eq 1 ]; then
	log "No restore was performed."
	exit 0
fi

create_missing_users() {
	[ -f "${TMP_DIR}/metadata/home-users.tsv" ] || return 0

	while IFS=$'\t' read -r user uid gid home shell; do
		[ -n "${user}" ] || continue
		case "${home}" in
			/home/*) ;;
			*) warn "Skipping non-/home user from metadata: ${user} ${home}"; continue ;;
		esac

		uid_entry="$(getent passwd "${uid}" || true)"
		if [ -n "${uid_entry}" ]; then
			existing_user="${uid_entry%%:*}"
			if [ "${existing_user}" != "${user}" ] && ! getent passwd "${user}" >/dev/null; then
				warn "UID ${uid} already belongs to ${existing_user}; not creating source user ${user}."
			fi
			continue
		fi
		if getent passwd "${user}" >/dev/null; then
			warn "User name exists with a different UID, not changing it: ${user}"
			continue
		fi

		if ! getent group "${gid}" >/dev/null; then
			group_name="$(awk -F '\t' -v gid="${gid}" '$2 == gid {print $1; exit}' "${TMP_DIR}/metadata/groups.tsv" 2>/dev/null || true)"
			[ -n "${group_name}" ] || group_name="srcgroup_${gid}"
			if getent group "${group_name}" >/dev/null; then
				group_name="srcgroup_${gid}"
			fi
			log "Creating group ${group_name} with GID ${gid}"
			groupadd -g "${gid}" "${group_name}"
		fi

		log "Creating user ${user} with UID ${uid}, GID ${gid}, home ${home}"
		useradd -m -u "${uid}" -g "${gid}" -d "${home}" -s "${shell:-/bin/bash}" "${user}"
	done < "${TMP_DIR}/metadata/home-users.tsv"
}

warn_missing_users() {
	[ -f "${TMP_DIR}/metadata/home-users.tsv" ] || return 0

	while IFS=$'\t' read -r user uid gid home shell; do
		[ -n "${user}" ] || continue
		uid_entry="$(getent passwd "${uid}" || true)"
		if [ -z "${uid_entry}" ]; then
			warn "No target user has source UID ${uid} (${user}). Ownership will remain numeric unless --create-users is used."
			continue
		fi
		existing_user="${uid_entry%%:*}"
		if [ "${existing_user}" != "${user}" ] && ! getent passwd "${user}" >/dev/null; then
			warn "Source user ${user} is absent, but UID ${uid} maps to target user ${existing_user}."
		fi
	done < "${TMP_DIR}/metadata/home-users.tsv"
}

if [ "${CREATE_USERS}" -eq 1 ]; then
	create_missing_users
else
	warn_missing_users
fi

if [ "${NO_BACKUP}" -eq 0 ] && [ -d /home ]; then
	mkdir -p "${BACKUP_DIR}"
	ROLLBACK="${BACKUP_DIR%/}/super-home-before-restore-$(timestamp_utc).tar.gz"
	log "Creating rollback archive of current target /home: ${ROLLBACK}"
	run_tar_accepting_live_changes \
		--create \
		--gzip \
		--file "${ROLLBACK}" \
		--directory / \
		--preserve-permissions \
		--acls \
		--xattrs \
		--xattrs-include='*' \
		--numeric-owner \
		--one-file-system \
		--ignore-failed-read \
		--warning=no-file-changed \
		home
	sha256sum "${ROLLBACK}" > "${ROLLBACK}.sha256"
fi

log "Overlaying package onto /home..."
tar --extract \
	--gzip \
	--file "${TMP_DIR}/home.tar.gz" \
	--directory / \
	--preserve-permissions \
	--same-owner \
	--acls \
	--xattrs \
	--xattrs-include='*' \
	--numeric-owner \
	--delay-directory-restore \
	--overwrite

sync
log "Restore finished. Reboot or restart user services if needed."
