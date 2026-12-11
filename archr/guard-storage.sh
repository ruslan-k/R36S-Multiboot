#!/bin/bash
# Run on the mounted destination filesystems only, never on the source image.
set -euo pipefail
[[ $# = 2 ]] || exit 2
root=$1
storage=$2
[[ -d "$root/usr/lib/archr" && -d "$root/etc/systemd/system" && -d "$storage" ]]
[[ -f "$root/usr/lib/archr/fs-resize" ]] || { echo 'Unexpected root layout: no fs-resize' >&2; exit 1; }
rm -f -- "$storage/.please_resize_me" "$storage/.roms-migrate"
# Systemd must not start either destructive maintenance path.
for unit in fs-resize.service fs-resize.target archr-roms-migrate.service archr-roms-migrate.target archr-roms-migrate-screen.service; do
    ln -sfn /dev/null "$root/etc/systemd/system/$unit"
done
# The resize script can also be called directly, bypassing systemd masks.
if ! grep -qF 'Filesystem resizing disabled in R36S multiboot' "$root/usr/lib/archr/fs-resize"; then
    mv -f -- "$root/usr/lib/archr/fs-resize" "$root/usr/lib/archr/fs-resize.multiboot-disabled"
fi
chmod a-x "$root/usr/lib/archr/fs-resize.multiboot-disabled"
cat > "$root/usr/lib/archr/fs-resize" <<'GUARD'
#!/bin/sh
echo 'Filesystem resizing disabled in R36S multiboot' >&2
exit 1
GUARD
chmod 0755 "$root/usr/lib/archr/fs-resize"
# Also guard direct invocation from UI/CLI (including attempts to arm a migration).
if [[ -f "$root/usr/bin/archr-roms-migrate" ]]; then
    if ! grep -qF 'ROMs migration disabled in R36S multiboot' "$root/usr/bin/archr-roms-migrate"; then
        mv -f -- "$root/usr/bin/archr-roms-migrate" "$root/usr/bin/archr-roms-migrate.multiboot-disabled"
    fi
    chmod a-x "$root/usr/bin/archr-roms-migrate.multiboot-disabled"
    cat > "$root/usr/bin/archr-roms-migrate" <<'GUARD'
#!/bin/sh
case "$1" in
  status) printf 'LAYOUT=ext4\nRESULT=unsupported\n'; exit 0 ;;
  check) printf 'LAYOUT=ext4\nRESULT=unsupported\n'; exit 2 ;;
  *) echo 'ROMs migration disabled in R36S multiboot' >&2; exit 1 ;;
esac
GUARD
    chmod 0755 "$root/usr/bin/archr-roms-migrate"
fi
printf '%s\n' 'Fixed partitions: do not use native OTA, resize or ROMs migration.' > "$storage/.archr-multiboot"
mkdir -p "$storage/roms"
