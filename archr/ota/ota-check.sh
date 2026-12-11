#!/bin/bash
# Native Arch R pacman updates only. Never writes a partition table or raw disk.
set -euo pipefail
base=/usr/local/lib/r36s-multiboot
fail() { echo "multiboot OTA: $*" >&2; exit 1; }
[[ $# = 1 ]] || fail "expected pre or post"
case "$1" in pre|post) ;; *) fail "unknown mode";; esac
# The manifest is generated from the destination filesystem UUIDs at build time.
# Do not source it: treat it as data, not executable shell.
[[ -f "$base/uuids" && -f /flash/.r36s-multiboot && -f /storage/.archr-multiboot ]] || fail "missing multiboot markers"
cmp -s "$base/uuids" /flash/.r36s-multiboot || fail "boot manifest differs"
mapfile -t ids < "$base/uuids"
[[ ${#ids[@]} = 3 ]] || fail "invalid manifest"
for i in 0 1 2; do
    case "$i" in 0) m=/flash;; 1) m=/;; 2) m=/storage;; esac
    actual=$(findmnt -n -o UUID --mountpoint "$m")
    [[ -n "$actual" && "${actual,,}" = "${ids[i],,}" ]] || fail "wrong filesystem at $m"
done
[[ ${ids[1],,} != "${ids[2],,}" ]] || fail "duplicate root/storage"
cmp -s "$base/mount-storage.sh" /flash/mount-storage.sh || fail "legacy update guard missing or changed"
if [[ "$1" = pre ]]; then
    [[ ! -e /storage/.please_resize_me && ! -e /storage/.roms-migrate ]] || fail "maintenance marker present"
    [[ -f /flash/overlays/mipi-panel.dtbo && -f /flash/dtbs/rk3326-gameconsole-r36s.dtb && -f /flash/KERNEL ]] || fail "boot assets missing"
    exit 0
fi
# Packages can replace the original scripts; reapply after upstream hooks.
bash "$base/guard-storage.sh" / /storage
# Upstream 90-archr-flash-sync copies Image and DTBs into private /flash.
# It may report success even when copying failed: independently verify.
for pair in 'Image:KERNEL' 'device_trees/rk3326-gameconsole-r36s.dtb:dtbs/rk3326-gameconsole-r36s.dtb'; do
    src="/usr/share/bootloader/${pair%%:*}"
    dst="/flash/${pair#*:}"
    if [[ -f "$src" ]]; then
        cmp -s "$src" "$dst" || fail "boot sync mismatch: $dst; do not reboot"
    fi
done
sync
echo 'multiboot OTA: private mounts, guards and available boot assets verified'
