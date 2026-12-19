#!/usr/bin/env bash
# ==============================================================================
# R36S GPT Multiboot Builder & SD Flasher (Arch-R + andr36oid Season 4)
#
# Creates an official andr36oid prepared-1 GPT layout on an SD card or raw .img
# combining:
#   - andr36oid Season 4 (U-Boot 2026.10 mainline, Linux 5.10 Vulkan, p1..p13)
#   - Arch-R / ArcherOS (Linux 6.12, shared BOOT p1 + root/storage on LINUX p14)
#   - Shared EASYROMS exFAT partition (p7), readable from PC, Android, and Arch-R
#
# Every written card is audited against andr36oid's exact layout_audit() and
# prepared_layout_valid() rules and verified with fdtoverlay before completion.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TARGET=""
IMG_GIB=""
ANDR_IMG=""
ARCHR_IMG=""
UBOOT_DIR=""
CLASSIC_UBOOT=0
DOWNLOAD=0
WORK_DIR=""
PROFILE="Experimental/R36S-V21"
PANEL_DTBO="${SCRIPT_DIR}/panels/r36s-v21/mipi-panel.dtbo"
NO_PANEL_DTBO=0
ARCHR_DTB="rk3326-gameconsole-r36s.dtb"
ARCHR_GIB=20
ANDROID_GIB=20
DEFAULT_OS="archr"
NO_ROMS=0
DRY_RUN=0
ASSUME_YES=0
FORCE_DISK=0

usage() {
    cat <<'EOF'
Usage: build-multiboot.sh --target <device-or-img> [options]

Required:
  --target <path>           Target SD block device (e.g. /dev/sdb) or output .img file

Image sources (provide local files or --download):
  --andr36oid-img <path>    andr36oid Season 4 image (.img or .img.xz)
  --archr-img <path>        Arch-R / ArcherOS image (.img or .img.gz)
  --uboot-dir <dir>         Directory with andr36oid/uboot-mainline idbloader.img + u-boot.itb
  --classic-uboot           Keep stock andr36oid classic bootloader (not recommended for Arch-R)
  --download                Download latest official releases + mainline U-Boot via gh CLI
  --work-dir <dir>          Working/cache directory for unpacked images (default: /tmp/r36s-mb-work)

Hardware / Panel options:
  --profile <id>            andr36oid device profile inside BOOT
                            (default: Experimental/R36S-V21; e.g. Panels/Panel4)
  --panel-dtbo <path>       Arch-R panel overlay .dtbo
                            (default: panels/r36s-v21/mipi-panel.dtbo)
  --no-panel-dtbo           Keep stock Arch-R overlays/mipi-panel.dtbo untouched
  --archr-dtb <file>        Base Arch-R DTB under dtbs/
                            (default: rk3326-gameconsole-r36s.dtb)

Partitioning & Boot options:
  --img-gib <N>             Output image size in GiB (required if --target is a file)
  --archr-gib <N>           Size of Arch-R p14 (LINUX) partition in GiB (default: 20, min: 8)
  --android-gib <N>         Total Android userdata+AUTOAPK size in GiB (default: 20, min: 8)
  --no-roms                 Do not create p7 EASYROMS; give remaining space to Android
  --default-os <os>         Initial default OS: archr (default) or android

Safety / Misc:
  --dry-run                 Validate inputs and print planned GPT geometry without writing
  --yes                     Skip interactive confirmation before writing a block device
  --force-disk              Allow non-USB/non-removable block device (DANGEROUS)
  -h, --help                Show this help
EOF
}

log()  { printf '\n\033[1;36m==>\033[0m %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --target)        TARGET="$2"; shift 2 ;;
        --img-gib)       IMG_GIB="$2"; shift 2 ;;
        --andr36oid-img) ANDR_IMG="$2"; shift 2 ;;
        --archr-img)     ARCHR_IMG="$2"; shift 2 ;;
        --uboot-dir)     UBOOT_DIR="$2"; shift 2 ;;
        --classic-uboot) CLASSIC_UBOOT=1; shift ;;
        --download)      DOWNLOAD=1; shift ;;
        --work-dir)      WORK_DIR="$2"; shift 2 ;;
        --profile)       PROFILE="$2"; shift 2 ;;
        --panel-dtbo)    PANEL_DTBO="$2"; NO_PANEL_DTBO=0; shift 2 ;;
        --no-panel-dtbo) NO_PANEL_DTBO=1; shift ;;
        --archr-dtb)     ARCHR_DTB="$2"; shift 2 ;;
        --archr-gib)     ARCHR_GIB="$2"; shift 2 ;;
        --android-gib)   ANDROID_GIB="$2"; shift 2 ;;
        --default-os)    DEFAULT_OS="$2"; shift 2 ;;
        --no-roms)       NO_ROMS=1; shift ;;
        --dry-run)       DRY_RUN=1; shift ;;
        --yes|-y)        ASSUME_YES=1; shift ;;
        --force-disk)    FORCE_DISK=1; shift ;;
        -h|--help)       usage; exit 0 ;;
        *)               die "Unknown argument: $1" ;;
    esac
done

[[ -n "$TARGET" ]] || { usage; die "--target is required"; }
[[ "$DEFAULT_OS" == "archr" || "$DEFAULT_OS" == "android" ]] || die "--default-os must be archr or android"

for tool in python3 sudo losetup mount umount rsync mkfs.ext4 mkfs.exfat fdtoverlay partprobe dd blockdev; do
    command -v "$tool" >/dev/null 2>&1 || die "Required tool not found: $tool"
done

WORK_DIR="${WORK_DIR:-/tmp/r36s-mb-work}"
mkdir -p "$WORK_DIR"

# Track mounts and loop devices for guaranteed cleanup
CLEANUP_MOUNTS=()
CLEANUP_LOOPS=()
cleanup() {
    set +e
    local i
    for ((i=${#CLEANUP_MOUNTS[@]}-1; i>=0; i--)); do
        sudo umount "${CLEANUP_MOUNTS[$i]}" 2>/dev/null || true
    done
    for ((i=${#CLEANUP_LOOPS[@]}-1; i>=0; i--)); do
        sudo losetup -d "${CLEANUP_LOOPS[$i]}" 2>/dev/null || true
    done
}
trap cleanup EXIT

# ------------------------------------------------------------------------------
# 1. Obtain / unpack source images
# ------------------------------------------------------------------------------
if [[ "$DOWNLOAD" -eq 1 ]]; then
    command -v gh >/dev/null 2>&1 || die "--download requires GitHub CLI (gh)"
    mkdir -p "${WORK_DIR}/dl"
    if [[ -z "$ANDR_IMG" ]]; then
        log "Downloading latest andr36oid release..."
        (cd "${WORK_DIR}/dl" && gh release download -R andr36oid/releases --pattern '*.img.xz' --pattern '*.sha256' --clobber)
        ANDR_IMG="$(ls -1 "${WORK_DIR}/dl/"andr36oid-*.img.xz | head -n 1)"
        (cd "${WORK_DIR}/dl" && sha256sum -c "$(basename "$ANDR_IMG").sha256")
    fi
    if [[ -z "$ARCHR_IMG" ]]; then
        log "Downloading latest Arch-R original release..."
        (cd "${WORK_DIR}/dl" && gh release download -R archr-linux/Arch-R --pattern 'ArchR-R36S.aarch64-*-original.img.gz' --pattern 'SHA256SUMS' --clobber)
        ARCHR_IMG="$(ls -1 "${WORK_DIR}/dl/"ArchR-R36S.aarch64-*-original.img.gz | head -n 1)"
        (cd "${WORK_DIR}/dl" && grep "$(basename "$ARCHR_IMG")" SHA256SUMS | sha256sum -c -)
    fi
    if [[ "$CLASSIC_UBOOT" -eq 0 && -z "$UBOOT_DIR" ]]; then
        UBOOT_DIR="${WORK_DIR}/dl/uboot-mainline"
        mkdir -p "$UBOOT_DIR"
        log "Downloading latest andr36oid/uboot-mainline (U-Boot 2026.10 + BL31 v1.34)..."
        (cd "$UBOOT_DIR" && gh release download -R andr36oid/uboot-mainline --pattern 'idbloader.img' --pattern 'u-boot.itb' --pattern 'SHA256SUMS' --clobber)
        (cd "$UBOOT_DIR" && grep -E '  (idbloader\.img|u-boot\.itb)$' SHA256SUMS | sha256sum -c -)
    fi
fi

[[ -n "$ANDR_IMG" && -f "$ANDR_IMG" ]] || die "andr36oid image not found: '${ANDR_IMG}' (pass --andr36oid-img or --download)"
[[ -n "$ARCHR_IMG" && -f "$ARCHR_IMG" ]] || die "Arch-R image not found: '${ARCHR_IMG}' (pass --archr-img or --download)"

if [[ "$CLASSIC_UBOOT" -eq 0 ]]; then
    [[ -n "$UBOOT_DIR" && -f "${UBOOT_DIR}/idbloader.img" && -f "${UBOOT_DIR}/u-boot.itb" ]] \
        || die "Mainline U-Boot artifacts (idbloader.img + u-boot.itb) not found in '${UBOOT_DIR}' (pass --uboot-dir, --download, or --classic-uboot)"
    IDB_BYTES="$(stat -c%s "${UBOOT_DIR}/idbloader.img")"
    ITB_BYTES="$(stat -c%s "${UBOOT_DIR}/u-boot.itb")"
    (( IDB_BYTES > 0 && IDB_BYTES <= (16384 - 64) * 512 )) || die "idbloader.img size (${IDB_BYTES}) exceeds p3 window"
    (( ITB_BYTES > 0 && ITB_BYTES <= 8192 * 512 )) || die "u-boot.itb size (${ITB_BYTES}) exceeds p4 window"
fi

if [[ "$NO_PANEL_DTBO" -eq 0 ]]; then
    [[ -f "$PANEL_DTBO" ]] || die "Panel DTBO not found: $PANEL_DTBO"
fi

unpack_if_needed() {
    local src="$1" out="$2"
    case "$src" in
        *.img)
            echo "$src"
            ;;
        *.img.xz)
            if [[ ! -s "$out" || "$src" -nt "$out" ]]; then
                log "Decompressing $(basename "$src") -> $out" >&2
                xz -dc -T0 "$src" > "${out}.tmp"
                mv "${out}.tmp" "$out"
            fi
            echo "$out"
            ;;
        *.img.gz)
            if [[ ! -s "$out" || "$src" -nt "$out" ]]; then
                log "Decompressing $(basename "$src") -> $out" >&2
                gzip -dc "$src" > "${out}.tmp"
                mv "${out}.tmp" "$out"
            fi
            echo "$out"
            ;;
        *)
            die "Unsupported image extension: $src"
            ;;
    esac
}

ANDR_RAW="$(unpack_if_needed "$ANDR_IMG" "${WORK_DIR}/andr36oid.img")"
ARCHR_RAW="$(unpack_if_needed "$ARCHR_IMG" "${WORK_DIR}/archr.img")"

# ------------------------------------------------------------------------------
# 2. Target validation & size detection
# ------------------------------------------------------------------------------
IS_BLOCK=0
if [[ -b "$TARGET" ]]; then
    IS_BLOCK=1
    TARGET_REAL="$(readlink -f "$TARGET")"
    DEV_NAME="$(basename "$TARGET_REAL")"
    # Must be a whole disk, not a partition
    DEV_TYPE="$(lsblk -dn -o TYPE "$TARGET_REAL")"
    [[ "$DEV_TYPE" == "disk" ]] || die "$TARGET_REAL is type '$DEV_TYPE', expected whole 'disk'"

    # Protect system disks
    if [[ "$FORCE_DISK" -eq 0 ]]; then
        TRAN="$(lsblk -dn -o TRAN "$TARGET_REAL" | tr -d '[:space:]')"
        RM="$(cat "/sys/block/${DEV_NAME}/removable" 2>/dev/null || echo 0)"
        if [[ "$TRAN" != "usb" && "$TRAN" != "mmc" && "$RM" != "1" ]]; then
            die "Refusing to write non-removable disk $TARGET_REAL (TRAN=$TRAN, RM=$RM). Pass --force-disk to override."
        fi
        if lsblk -rn -o MOUNTPOINT "$TARGET_REAL" | grep -qE '^(/|/boot|/boot/efi|/var|/home|/var/home)$'; then
            die "Refusing to write disk containing a system mountpoint: $TARGET_REAL"
        fi
    fi

    TARGET_BYTES="$(sudo blockdev --getsize64 "$TARGET_REAL")"
else
    [[ -n "$IMG_GIB" ]] || die "Target '$TARGET' is not a block device; pass --img-gib <N> to create a raw image"
    TARGET_BYTES=$(( IMG_GIB * 1024 * 1024 * 1024 ))
fi

# ------------------------------------------------------------------------------
# 3. Compute & verify GPT plan BEFORE touching target
# ------------------------------------------------------------------------------
log "Planning GPT layout for $TARGET ($(( TARGET_BYTES / 1024 / 1024 )) MiB)"
PLAN_ARGS=(--src "$ANDR_RAW" --target-bytes "$TARGET_BYTES" --archr-gib "$ARCHR_GIB" --android-gib "$ANDROID_GIB")
[[ "$NO_ROMS" -eq 1 ]] && PLAN_ARGS+=(--no-roms)

PLAN_JSON="$(python3 "${SCRIPT_DIR}/scripts/gpt_layout.py" plan "${PLAN_ARGS[@]}")"

python3 - "$PLAN_JSON" <<'PY'
import json, sys
p = json.loads(sys.argv[1])
print(f"    Disk size:      {p['total_sectors']} sectors ({p['target_bytes'] / (1024**3):.2f} GiB)")
print(f"    Prefix copy:    0..{p['copy_prefix_bytes']//512 - 1}s ({p['copy_prefix_bytes'] / (1024**3):.2f} GiB: uboot + BOOT + system/vendor/...)")
for k in ("userdata", "AUTOAPK", "EASYROMS", "LINUX"):
    if k in p["partitions"]:
        part = p["partitions"][k]
        gib = part["size"] * 512 / (1024**3)
        print(f"    p{part['number']:2d} {k:10s}  {part['start']:10d}..{part['end']:10d}  ({gib:6.2f} GiB)")
PY

# ------------------------------------------------------------------------------
# 4. Pre-flight validate profile & fdtoverlay on source images
# ------------------------------------------------------------------------------
log "Pre-flight checking andr36oid profile (${PROFILE}) and Arch-R DTB/overlay"
MNT_SRC_ABOOT="${WORK_DIR}/mnt-src-aboot"
MNT_SRC_RBOOT="${WORK_DIR}/mnt-src-rboot"
MNT_SRC_RROOT="${WORK_DIR}/mnt-src-rroot"
mkdir -p "$MNT_SRC_ABOOT" "$MNT_SRC_RBOOT" "$MNT_SRC_RROOT"

LA_SRC="$(sudo losetup -f --show -P -r "$ANDR_RAW")"
CLEANUP_LOOPS+=("$LA_SRC")
LR_SRC="$(sudo losetup -f --show -P -r "$ARCHR_RAW")"
CLEANUP_LOOPS+=("$LR_SRC")

sudo mount -o ro "${LA_SRC}p1" "$MNT_SRC_ABOOT"
CLEANUP_MOUNTS+=("$MNT_SRC_ABOOT")
sudo mount -o ro "${LR_SRC}p1" "$MNT_SRC_RBOOT"
CLEANUP_MOUNTS+=("$MNT_SRC_RBOOT")
sudo mount -o ro "${LR_SRC}p2" "$MNT_SRC_RROOT"
CLEANUP_MOUNTS+=("$MNT_SRC_RROOT")

PROFILE_DIR="${MNT_SRC_ABOOT}/${PROFILE}"
[[ -d "$PROFILE_DIR" ]] || die "andr36oid profile '${PROFILE}' not found in source BOOT"
[[ -f "${PROFILE_DIR}/rk3326-r36s-android.dtb" ]] || die "Profile '${PROFILE}' missing rk3326-r36s-android.dtb"
[[ -f "${MNT_SRC_RBOOT}/dtbs/${ARCHR_DTB}" ]] || die "Arch-R base DTB not found: dtbs/${ARCHR_DTB}"

if [[ "$NO_PANEL_DTBO" -eq 0 ]]; then
    fdtoverlay -i "${MNT_SRC_RBOOT}/dtbs/${ARCHR_DTB}" -o "${WORK_DIR}/preflight-merged.dtb" "$PANEL_DTBO"
    rm -f "${WORK_DIR}/preflight-merged.dtb"
    info "fdtoverlay dry-run OK: ${ARCHR_DTB} + $(basename "$PANEL_DTBO")"
fi

if [[ "$DRY_RUN" -eq 1 ]]; then
    log "Dry-run complete — nothing was written."
    exit 0
fi

# ------------------------------------------------------------------------------
# 5. Confirm destructive write on block devices
# ------------------------------------------------------------------------------
if [[ "$IS_BLOCK" -eq 1 ]]; then
    MODEL="$(lsblk -dn -o VENDOR,MODEL,SIZE "$TARGET_REAL" | tr -s ' ')"
    log "Target block device: ${TARGET_REAL} (${MODEL})"
    if [[ "$ASSUME_YES" -eq 0 ]]; then
        printf "ALL DATA ON %s WILL BE ERASED. Type YES to continue: " "$TARGET_REAL"
        read -r ans
        [[ "$ans" == "YES" ]] || die "Aborted by user."
    fi

    log "Unmounting any mounted partitions on ${TARGET_REAL}"
    for mp in $(lsblk -rn -o MOUNTPOINT "$TARGET_REAL" | grep -v '^$' | sort -r); do
        info "umount $mp"
        sudo umount "$mp"
    done
    DEST_DEV="$TARGET_REAL"
else
    log "Allocating output image file ${TARGET} (${IMG_GIB} GiB)"
    mkdir -p "$(dirname "$(readlink -f "$TARGET")")"
    rm -f "$TARGET"
    truncate -s "$TARGET_BYTES" "$TARGET"
    DEST_DEV="$(sudo losetup -f --show -P "$TARGET")"
    CLEANUP_LOOPS+=("$DEST_DEV")
fi

part_dev() {
    local dev="$1" num="$2"
    if [[ "$dev" =~ [0-9]$ ]]; then
        echo "${dev}p${num}"
    else
        echo "${dev}${num}"
    fi
}

# ------------------------------------------------------------------------------
# 6. Write andr36oid base prefix + GPT + AUTOAPK + zeroed userdata
# ------------------------------------------------------------------------------
eval "$(python3 - "$PLAN_JSON" <<'PY'
import json, sys
p = json.loads(sys.argv[1])
print(f"COPY_PREFIX_BYTES={p['copy_prefix_bytes']}")
print(f"APPS_SRC_OFFSET={p['apps_src_offset']}")
print(f"APPS_SIZE_BYTES={p['apps_size_bytes']}")
print(f"P6_START={p['partitions']['userdata']['start']}")
print(f"P13_START={p['partitions']['AUTOAPK']['start']}")
print(f"HAS_P7={'1' if 'EASYROMS' in p['partitions'] else '0'}")
PY
)"

# Copy sectors 34..(USERDATA_START-1) from andr36oid.img (idbloader, uboot, trust, BOOT, vendor, metadata, misc, cache, system)
# Start at sector 34 (17408 bytes) so we don't copy the source's small-image GPT.
# Copy the unaligned first MiB (sectors 34..2047) with bs=512, then the rest with bs=1M for speed.
COPY_MIB=$(( COPY_PREFIX_BYTES / 1048576 ))
log "Writing andr36oid bootloader + system/vendor/BOOT prefix (${COPY_MIB} MiB)..."
sudo dd if="$ANDR_RAW" of="$DEST_DEV" bs=512 skip=34 seek=34 count=$(( 2048 - 34 )) conv=fsync status=none
sudo dd if="$ANDR_RAW" of="$DEST_DEV" bs=1M skip=1 seek=1 count=$(( COPY_MIB - 1 )) conv=fsync status=progress

log "Writing prepared-1 GPT table (primary + backup)..."
GPT_WRITE_ARGS=(--src "$ANDR_RAW" --target "$DEST_DEV" --archr-gib "$ARCHR_GIB" --android-gib "$ANDROID_GIB")
[[ "$NO_ROMS" -eq 1 ]] && GPT_WRITE_ARGS+=(--no-roms)
sudo python3 "${SCRIPT_DIR}/scripts/gpt_layout.py" write "${GPT_WRITE_ARGS[@]}" >/dev/null

if [[ "$CLASSIC_UBOOT" -eq 0 ]]; then
    log "Flashing andr36oid/uboot-mainline boot chain (p3 idbloader @ 64s, p4 u-boot.itb @ 16384s)..."
    sudo dd if="${UBOOT_DIR}/idbloader.img" of="$DEST_DEV" bs=512 seek=64 conv=fsync status=none
    sudo dd if="${UBOOT_DIR}/u-boot.itb" of="$DEST_DEV" bs=512 seek=16384 conv=fsync status=none
    info "Flashed idbloader.img (${IDB_BYTES} B) and u-boot.itb (${ITB_BYTES} B)"
else
    info "WARNING: keeping stock classic bootloader (--classic-uboot); Arch-R Linux 6.12 requires mainline U-Boot + BL31 v1.34."
fi

log "Copying AUTOAPK (p12 -> p13, $(( APPS_SIZE_BYTES / 1024 / 1024 )) MiB)..."
sudo dd if="$ANDR_RAW" of="$DEST_DEV" bs=1M \
    skip=$(( APPS_SRC_OFFSET / 1048576 )) \
    seek=$(( P13_START * 512 / 1048576 )) \
    count=$(( APPS_SIZE_BYTES / 1048576 )) \
    conv=fsync status=progress

log "Zeroing first 1 MiB of p6 (userdata) so Android formats compressed f2fs on first boot..."
sudo dd if=/dev/zero of="$DEST_DEV" bs=1M seek=$(( P6_START * 512 / 1048576 )) count=1 conv=fsync status=none

log "Reloading kernel partition table on ${DEST_DEV}..."
sudo partprobe "$DEST_DEV" 2>/dev/null || sudo blockdev --rereadpt "$DEST_DEV"
sudo udevadm settle --timeout=10 2>/dev/null || sleep 2

P1_DEV="$(part_dev "$DEST_DEV" 1)"
P7_DEV="$(part_dev "$DEST_DEV" 7)"
P14_DEV="$(part_dev "$DEST_DEV" 14)"

for d in "$P1_DEV" "$P14_DEV"; do
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        [[ -b "$d" ]] && break
        sleep 0.5
    done
    [[ -b "$d" ]] || die "Partition device did not appear: $d"
done

# ------------------------------------------------------------------------------
# 7. Format p7 (EASYROMS) and p14 (LINUX / ARCHR_ROOT)
# ------------------------------------------------------------------------------
if [[ "$HAS_P7" -eq 1 ]]; then
    [[ -b "$P7_DEV" ]] || die "Partition device did not appear: $P7_DEV"
    log "Formatting p7 (EASYROMS) as exFAT..."
    sudo mkfs.exfat -L EASYROMS "$P7_DEV"
fi

log "Formatting p14 (LINUX / ARCHR_ROOT) as ext4..."
sudo mkfs.ext4 -F -q -L ARCHR_ROOT "$P14_DEV"

# ------------------------------------------------------------------------------
# 8. Populate Arch-R rootfs & /archr-storage on p14
# ------------------------------------------------------------------------------
MNT_DST_ROOT="${WORK_DIR}/mnt-dst-root"
mkdir -p "$MNT_DST_ROOT"
sudo mount "$P14_DEV" "$MNT_DST_ROOT"
CLEANUP_MOUNTS+=("$MNT_DST_ROOT")

log "Copying Arch-R rootfs to p14 (LINUX / ARCHR_ROOT)..."
sudo rsync -aHAX --info=progress2 "${MNT_SRC_RROOT}/" "${MNT_DST_ROOT}/"

# Create persistent /storage directory inside p14 (bind-mounted by /flash/mount-storage.sh)
# Deliberately NO .please_resize_me so Arch-R fs-resize never touches the GPT table.
sudo mkdir -p "${MNT_DST_ROOT}/archr-storage"
sudo mkdir -p "${MNT_DST_ROOT}/usr/local/bin"
sudo install -m 0755 "${SCRIPT_DIR}/scripts/multiboot-select" "${MNT_DST_ROOT}/usr/local/bin/multiboot-select"

# Optional Switch-to-Android script inside EASYROMS/tools (or /archr-storage/roms/tools)
if [[ "$HAS_P7" -eq 1 ]]; then
    MNT_DST_ROMS="${WORK_DIR}/mnt-dst-roms"
    mkdir -p "$MNT_DST_ROMS"
    sudo mount "$P7_DEV" "$MNT_DST_ROMS"
    CLEANUP_MOUNTS+=("$MNT_DST_ROMS")
    sudo mkdir -p "${MNT_DST_ROMS}/tools"
    sudo tee "${MNT_DST_ROMS}/tools/Switch to andr36oid.sh" >/dev/null <<'SH'
#!/bin/sh
exec /usr/local/bin/multiboot-select android --reboot
SH
    sudo chmod 0755 "${MNT_DST_ROMS}/tools/Switch to andr36oid.sh" 2>/dev/null || true
    sync
    sudo umount "$MNT_DST_ROMS"
    unset 'CLEANUP_MOUNTS[-1]'
else
    sudo mkdir -p "${MNT_DST_ROOT}/archr-storage/roms/tools"
    sudo tee "${MNT_DST_ROOT}/archr-storage/roms/tools/Switch to andr36oid.sh" >/dev/null <<'SH'
#!/bin/sh
exec /usr/local/bin/multiboot-select android --reboot
SH
    sudo chmod 0755 "${MNT_DST_ROOT}/archr-storage/roms/tools/Switch to andr36oid.sh"
fi

# ------------------------------------------------------------------------------
# 9. Configure shared p1 (BOOT) partition
# ------------------------------------------------------------------------------
MNT_DST_BOOT="${WORK_DIR}/mnt-dst-boot"
mkdir -p "$MNT_DST_BOOT"
sudo mount "$P1_DEV" "$MNT_DST_BOOT"
CLEANUP_MOUNTS+=("$MNT_DST_BOOT")

log "Applying andr36oid device profile: ${PROFILE}"
sudo cp -f "${PROFILE_DIR}/rk3326-r36s-android.dtb" "${MNT_DST_BOOT}/rk3326-r36s-android.dtb"
for dtb in rg351mp-uboot.dtb rg351mp-kernel.dtb rg351p-uboot.dtb rg351p-kernel.dtb rg351v-uboot.dtb rg351v-kernel.dtb; do
    if [[ -f "${PROFILE_DIR}/${dtb}" ]]; then
        sudo cp -f "${PROFILE_DIR}/${dtb}" "${MNT_DST_BOOT}/${dtb}"
    fi
done
if [[ -f "${PROFILE_DIR}/pictures.txt" ]]; then
    PIC_RES="$(tr -d ' \t\r\n' < "${PROFILE_DIR}/pictures.txt")"
    if [[ -n "$PIC_RES" && -d "${MNT_DST_BOOT}/Pictures/${PIC_RES}" ]]; then
        sudo cp -f "${MNT_DST_BOOT}/Pictures/${PIC_RES}/"*.bmp "${MNT_DST_BOOT}/"
        info "Applied boot logos for resolution ${PIC_RES}"
    fi
fi
if [[ -f "${PROFILE_DIR}/boot.ini-android" ]]; then
    sudo cp -f "${PROFILE_DIR}/boot.ini-android" "${MNT_DST_BOOT}/boot.ini-android"
    info "Applied profile-specific boot.ini-android from ${PROFILE}"
elif [[ -f "${PROFILE_DIR}/boot.ini" ]]; then
    sudo cp -f "${PROFILE_DIR}/boot.ini" "${MNT_DST_BOOT}/boot.ini-android"
    info "Applied profile-specific boot.ini as boot.ini-android from ${PROFILE}"
fi

# Write official andr36oid profile & prepared-1 layout markers
printf '%s\n' "$PROFILE" | sudo tee "${MNT_DST_BOOT}/andr36oid-profile.txt" >/dev/null
python3 - "$PLAN_JSON" <<'PY' | sudo tee "${MNT_DST_BOOT}/andr36oid-layout.txt" >/dev/null
import json, sys
sys.stdout.write(json.loads(sys.argv[1])["layout_txt"])
PY
# Ensure no stray subsystem manifest exists so Android never treats p14 as EROFS
sudo rm -f "${MNT_DST_BOOT}/andr36oid-darkosen.json" "${MNT_DST_BOOT}/resize-pending" "${MNT_DST_BOOT}/reclaim-pending"

log "Installing Arch-R boot files (KERNEL, dtbs/, overlays/, extlinux/, mount-storage.sh) onto shared BOOT..."
sudo cp -f "${MNT_SRC_RBOOT}/KERNEL" "${MNT_DST_BOOT}/KERNEL"
[[ -f "${MNT_SRC_RBOOT}/KERNEL.md5" ]] && sudo cp -f "${MNT_SRC_RBOOT}/KERNEL.md5" "${MNT_DST_BOOT}/KERNEL.md5"
sudo rsync -a --delete "${MNT_SRC_RBOOT}/dtbs/" "${MNT_DST_BOOT}/dtbs/"
sudo rsync -a --delete "${MNT_SRC_RBOOT}/overlays/" "${MNT_DST_BOOT}/overlays/"
sudo rsync -a --delete "${MNT_SRC_RBOOT}/extlinux/" "${MNT_DST_BOOT}/extlinux/"

if [[ "$NO_PANEL_DTBO" -eq 0 ]]; then
    sudo cp -f "$PANEL_DTBO" "${MNT_DST_BOOT}/overlays/mipi-panel.dtbo"
    info "Installed panel overlay: ${PANEL_DTBO} -> BOOT/overlays/mipi-panel.dtbo"
fi

sudo cp -f "${SCRIPT_DIR}/boot/mount-storage.sh" "${MNT_DST_BOOT}/mount-storage.sh"
printf 'mb_default=%s\n' "$DEFAULT_OS" | sudo tee "${MNT_DST_BOOT}/multiboot-default.txt" >/dev/null

log "Generating multiboot BOOT/boot.ini..."
sudo "${SCRIPT_DIR}/scripts/install-boot-ini.sh" "$MNT_DST_BOOT" "$ARCHR_DTB" "$DEFAULT_OS"

# ------------------------------------------------------------------------------
# 10. Post-write audit & verification on the ACTUAL target
# ------------------------------------------------------------------------------
log "Running post-write verification & andr36oid layout audit..."
sync

# Verify fdtoverlay on actual written files in BOOT
if [[ -s "${MNT_DST_BOOT}/overlays/mipi-panel.dtbo" ]]; then
    fdtoverlay -i "${MNT_DST_BOOT}/dtbs/${ARCHR_DTB}" -o "${WORK_DIR}/verify-merged.dtb" "${MNT_DST_BOOT}/overlays/mipi-panel.dtbo"
    rm -f "${WORK_DIR}/verify-merged.dtb"
    info "Verified fdtoverlay on written BOOT files OK"
fi

# Verify systemd exists in Arch-R rootfs on p14
[[ -x "${MNT_DST_ROOT}/usr/lib/systemd/systemd" ]] || die "Arch-R systemd missing on p14!"
[[ -d "${MNT_DST_ROOT}/archr-storage" ]] || die "/archr-storage missing on p14!"
[[ ! -e "${MNT_DST_ROOT}/archr-storage/.please_resize_me" ]] || die ".please_resize_me must not exist!"

# Full GPT + prepared-1 + andr36oid-layout.txt audit
sudo python3 "${SCRIPT_DIR}/scripts/gpt_layout.py" audit --target "$DEST_DEV" --boot-dir "$MNT_DST_BOOT"

info "BOOT usage: $(df -h "$MNT_DST_BOOT" | awk 'NR==2 {print $3 " used / " $2 " total (" $4 " free)"}')"
info "ARCHR_ROOT usage: $(df -h "$MNT_DST_ROOT" | awk 'NR==2 {print $3 " used / " $2 " total (" $4 " free)"}')"

log "Syncing and cleanly unmounting..."
sync
sudo umount "$MNT_DST_BOOT"
unset 'CLEANUP_MOUNTS[-1]'
sudo umount "$MNT_DST_ROOT"
unset 'CLEANUP_MOUNTS[-1]'
sync
sudo blockdev --flushbufs "$DEST_DEV" 2>/dev/null || true

log "DONE! R36S GPT Multiboot is ready on ${TARGET}."
cat <<EOF

Controls on R36S boot (5-second interactive window):
  (no button)         -> Boot saved default OS (currently: ${DEFAULT_OS})
  Hold A or L1        -> Boot andr36oid (one-time)
  Hold B or R1        -> Boot Arch-R (one-time)
  Hold X or R2 + key  -> Boot selected OS and save as default
EOF
