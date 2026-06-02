# Jetson Home Migration for JetPack 6

These scripts migrate `/home` data from one Jetson to another Jetson running
JetPack 6 / L4T R36. They are intended for moving user data from
`recomputer-orin-j401` to `recomputer-orin-super-j401` without carrying over
board-specific boot files, DTBs, pinmux, bootloader partitions, or kernel
modules.

Use the Super J401 BSP to flash the target first. Then restore this package on
top of the target `/home`.

## Files

- `backup_home_jp6.sh`: run on the source Jetson to create a migration package.
- `restore_home_on_super_jp6.sh`: run on the target Super J401 to overlay `/home`.
- `inspect_home_package.sh`: verify and inspect a package without restoring it.
- `common.sh`: shared shell helpers.

## Backup on the source J401

Copy this directory to the source Jetson and run:

```bash
cd jetson_home_migration_jp6
sudo ./backup_home_jp6.sh -o /path/to/output
```

The output is:

```text
jetson-home-jp6-<hostname>-<timestamp>.tar.gz
jetson-home-jp6-<hostname>-<timestamp>.tar.gz.sha256
```

By default, common cache directories are excluded:

```text
/home/*/.cache
/home/*/.ccache
/home/*/.nv/ComputeCache
/home/*/.npm/_cacache
/home/*/.local/share/Trash
```

Use `--include-caches` if you need an exact user cache copy.

## Inspect the package

```bash
./inspect_home_package.sh /path/to/jetson-home-jp6-xxx.tar.gz
```

## Restore on the target Super J401

Flash the Super J401 with the correct `recomputer-orin-super-j401` JetPack 6
BSP first. Then copy the migration package to the Super J401 and run:

```bash
cd jetson_home_migration_jp6
sudo ./restore_home_on_super_jp6.sh --create-users /path/to/jetson-home-jp6-xxx.tar.gz
```

The restore script verifies package checksums, optionally creates missing users
by UID/GID, creates a rollback archive of the current target `/home`, and then
overlays the package onto `/home`.

Dry run:

```bash
./restore_home_on_super_jp6.sh --dry-run /path/to/jetson-home-jp6-xxx.tar.gz
```

Skip rollback backup only when you already have another backup:

```bash
sudo ./restore_home_on_super_jp6.sh --no-backup /path/to/jetson-home-jp6-xxx.tar.gz
```

## Scope

This package only restores `/home`. It intentionally does not restore:

```text
/boot
/boot/dtb
/lib/modules
/usr/lib/modules
/etc/nv_boot_control.conf
/etc/fstab
```

That separation is what makes it suitable for moving data from J401 to Super
J401, where the device tree and board configuration differ.
