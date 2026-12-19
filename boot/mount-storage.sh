#!/bin/sh
# Arch-R initramfs hook (/flash/mount-storage.sh) for R36S GPT Multiboot.
#
# In our GPT layout (compatible with andr36oid prepared-1 layout_audit),
# Arch-R lives on GPT partition 14 (PARTLABEL=LINUX, FS LABEL=ARCHR_ROOT).
# Instead of a separate STORAGE partition, /storage is bind-mounted from
# /sysroot/archr-storage on that same ext4 filesystem.
#
# If the shared EASYROMS exFAT partition (p7) exists on the same disk, it is
# mounted onto /storage/roms with the same exFAT safety check Arch-R uses for
# ARCHR_ROMS, so both Arch-R and andr36oid share one ROM library on TF1 while
# TF2 continues to auto-mount at /storage/games-external.

mkdir -p /sysroot/archr-storage
mount --bind /sysroot/archr-storage /storage

# Locate the disk holding /sysroot so we only match EASYROMS on TF1
_mb_rootdev=$(awk '$2 == "/sysroot" { d = $1 } END { print d }' /proc/mounts)
_mb_disk="${_mb_rootdev%p[0-9]*}"
_mb_roms="${_mb_disk}p7"

if [ -n "${_mb_disk}" ] && [ -b "${_mb_roms}" ]; then
  if [ "$(/usr/sbin/blkid -o value -s TYPE "${_mb_roms}" 2>/dev/null)" = "exfat" ] &&
     [ "$(/usr/sbin/blkid -o value -s LABEL "${_mb_roms}" 2>/dev/null)" = "EASYROMS" ]; then
    _mb_opts="${ROMS_MOUNT_OPTS:-uid=0,gid=0,fmask=0022,dmask=0022,iocharset=utf8,noatime,errors=remount-ro}"
    _mb_flags=$(dd if="${_mb_roms}" bs=1 skip=106 count=1 2>/dev/null | tr '\000\001\004\005' 'CCCC')
    _mb_state=clean
    if [ "${_mb_flags}" != "C" ]; then
      /usr/sbin/fsck.exfat -p "${_mb_roms}" >>/dev/fsck.log 2>&1
      case $? in
        0) _mb_state=checked ;;
        1|2) _mb_state=repaired ;;
        *) _mb_state=errors; _mb_opts="${_mb_opts},ro" ;;
      esac
    fi
    mkdir -p /storage/roms
    if mount -t exfat -o "${_mb_opts}" "${_mb_roms}" /storage/roms 2>/dev/null; then
      mkdir -p /run/archr
      echo "${_mb_state}" >/run/archr/roms-fs
      # Keep PortMaster directories on ext4 so symlinks (e.g. to TF2
      # /storage/games-external/ports) and POSIX permissions work natively.
      mkdir -p /sysroot/archr-storage/.ports /storage/roms/ports
      mount --bind /sysroot/archr-storage/.ports /storage/roms/ports
      if [ -d /sysroot/archr-storage/.tools-portmaster ]; then
        mkdir -p /storage/roms/tools/PortMaster
        mount --bind /sysroot/archr-storage/.tools-portmaster /storage/roms/tools/PortMaster
      fi
    fi
  fi
fi
