#!/bin/bash
# Sourced: newpart must update parent builder's partcount and nextpartstart.
# The builder also makes upstream partition creation fail closed.
newpart "$(cat bootsizereq)" fat ARCHR || exit 1
archr_boot_part=$partcount
archr_boot_dev=$LATEST_PART_DEV
newpart "$(cat sizereq)" ext4 ARCHR_ROOT || exit 1
archr_root_dev=$LATEST_PART_DEV
newpart "$(cat datasizereq)" ext4 STORAGE || exit 1
archr_storage_dev=$LATEST_PART_DEV
(
    set -euo pipefail
    src=''
    bm="$tmpmnts/archr-boot"
    rmnt="$tmpmnts/archr-root"
    sm="$tmpmnts/archr-storage"
    mkdir -p "$bm" "$rmnt" "$sm"
    cleanup_archr() {
        local rc=$? failed=0 m
        trap - EXIT
        for m in "$sm" "$rmnt" "$bm"; do
            if mountpoint -q "$m"; then sudo umount "$m" || failed=1; fi
        done
        if [[ -n "$src" ]]; then sudo losetup -d "$src" || failed=1; fi
        if (( rc != 0 || failed != 0 )); then exit 1; fi
    }
    trap cleanup_archr EXIT
    src=$(sudo losetup --find --show --read-only --partscan "$ThisImgName")
    sudo udevadm settle
    for i in {1..10}; do
        [[ -b ${src}p1 && -b ${src}p2 && -b ${src}p3 ]] && break
        sleep 1
    done
    # Explicitly accept ONLY the three-partition original v3.2.0 layout.
    [[ $(lsblk -nr -o TYPE "$src" | grep -c '^part$') -eq 3 ]]
    check_part() {
        [[ -b "$1" && $(sudo blkid -p -s TYPE -o value "$1") = "$2" && $(sudo blkid -p -s LABEL -o value "$1") = "$3" ]]
    }
    check_part "${src}p1" vfat ARCHR
    check_part "${src}p2" ext4 ARCHR_ROOT
    check_part "${src}p3" ext4 STORAGE
    copy_part() {
        local from=$1 to=$2 expected=$3 actual
        [[ "$to" = /dev/mapper/$(basename "$ImgLodev")p* && -b "$to" ]]
        [[ $(sudo blockdev --getsize64 "$to") -eq $((expected * 1024 * 1024)) ]]
        actual=$(sudo blockdev --getsize64 "$from")
        (( actual <= expected * 1024 * 1024 ))
        sudo dd if="$from" of="$to" bs=4M conv=fsync,notrunc status=progress
    }
    # Clone filesystem structures rather than reformatting root with host ext4 defaults.
    [[ $(sudo blockdev --getsize64 "${src}p1") -eq $((256*1024*1024)) ]]
    [[ $(sudo blockdev --getsize64 "${src}p2") -eq $((6144*1024*1024)) ]]
    copy_part "${src}p1" "$archr_boot_dev" 256
    copy_part "${src}p2" "$archr_root_dev" 6144
    copy_part "${src}p3" "$archr_storage_dev" 8192
    # The source boot/root sizes are exact; only STORAGE is grown offline.
    fsck_ext() { local rc=0; sudo e2fsck -f -p "$1" || rc=$?; (( rc <= 1 )); }
    fsck_ext "$archr_storage_dev"
    sudo resize2fs "$archr_storage_dev"
    sudo tune2fs -U random "$archr_root_dev"
    sudo tune2fs -U random "$archr_storage_dev"
    sudo fatlabel -i -r "$archr_boot_dev"
    fsck_ext "$archr_root_dev"
    fsck_ext "$archr_storage_dev"
    sudo mount "$archr_boot_dev" "$bm"
    sudo mount "$archr_root_dev" "$rmnt"
    sudo mount "$archr_storage_dev" "$sm"
    sudo test -f "$bm/KERNEL"
    sudo test -f "$bm/dtbs/rk3326-gameconsole-r36s.dtb"
    sudo test -f "$bm/extlinux/extlinux.conf"
    # booti expects a raw arm64 Image; stop if upstream changes format.
    sudo python3 - "$bm/KERNEL" <<'PY'
import sys
with open(sys.argv[1], 'rb') as f:
    f.seek(56)
    if f.read(4) != b'ARM\x64':
        sys.exit('Expected raw ARM64 Linux Image; refusing unknown KERNEL format')
PY
    sudo mkdir -p "$bm/overlays"
    sudo cp -- "$ARCHR_PANEL_DTBO" "$bm/overlays/mipi-panel.dtbo"
    sudo bash ./guard-storage.sh "$rmnt" "$sm"
    boot_uuid=$(sudo blkid -p -s UUID -o value "$archr_boot_dev")
    root_uuid=$(sudo blkid -p -s UUID -o value "$archr_root_dev")
    storage_uuid=$(sudo blkid -p -s UUID -o value "$archr_storage_dev")
    # Install persistent local pacman hooks and the initramfs legacy-update guard.
    localdir="$rmnt/usr/local/lib/r36s-multiboot"
    sudo install -d "$localdir" "$rmnt/etc/pacman.d/hooks"
    sudo install -m 0755 ./guard-storage.sh ./ota/ota-check.sh "$localdir/"
    sudo install -m 0644 ./ota/mount-storage.sh "$localdir/"
    sudo install -m 0644 ./ota/mount-storage.sh "$bm/mount-storage.sh"
    sudo install -m 0644 ./ota/98-multiboot-pre.hook ./ota/99-multiboot-post.hook "$rmnt/etc/pacman.d/hooks/"
    printf '%s\n' "$boot_uuid" "$root_uuid" "$storage_uuid" | sudo tee "$localdir/uuids" "$bm/.r36s-multiboot" >/dev/null
    # 165 is upstream's R36S ADC range midpoint; override with measured value if needed.
    python3 ./render-boot.py ./boot.archr.ini "$tmpmnts/boot.archr.ini" "$archr_boot_part" "$boot_uuid" "$root_uuid" "$storage_uuid" "${ARCHR_HWID_ADC:-165}"
    sudo cp -- "$tmpmnts/boot.archr.ini" "$ImgBootMnt/boot.archr.ini"
    sync
) || exit 1
