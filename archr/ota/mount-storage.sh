# Sourced by Arch R initramfs v3.2.0 after /flash and root are mounted.
# Keep native pacman/offline package bundles; disable the legacy image updater.
# It checks UPDATE_DIR before it can write raw bootloader sectors.
UPDATE_DIR=/dev/null
UPDATE_DISABLED=yes
mount_part "$disk" /storage "rw,noatime"
# A failed mount must never result in marker removal on an unrelated volume.
if ! grep -q ' /storage ' /proc/mounts; then
    echo 'multiboot: cannot mount private storage' >/dev/console
    exit 1
fi
# The initramfs selects the maintenance target based on these marker files.
# Remove them before switch_root, even if an update recreated one.
rm -f /storage/.please_resize_me /storage/.roms-migrate
