#!/bin/bash
set -euo pipefail
base=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
root="$tmp/root"
storage="$tmp/storage"
mkdir -p "$root/usr/lib/archr" "$root/usr/bin" "$root/etc/systemd/system" "$storage"
for pass in 1 2 3; do
    if [[ "$pass" != 2 ]]; then
        printf '#!/bin/sh\nexit 99\n' > "$root/usr/lib/archr/fs-resize"
        printf '#!/bin/sh\nexit 99\n' > "$root/usr/bin/archr-roms-migrate"
    fi
    touch "$storage/.please_resize_me" "$storage/.roms-migrate"
    bash "$base/archr/guard-storage.sh" "$root" "$storage"
    [[ ! -e "$storage/.please_resize_me" && ! -e "$storage/.roms-migrate" ]]
    grep -q 'exit 99' "$root/usr/lib/archr/fs-resize.multiboot-disabled"
    grep -q 'exit 99' "$root/usr/bin/archr-roms-migrate.multiboot-disabled"
    if "$root/usr/lib/archr/fs-resize"; then exit 1; fi
    if "$root/usr/bin/archr-roms-migrate" start; then exit 1; fi
done
grep -qx 'AbortOnFail' "$base/archr/ota/98-multiboot-pre.hook"
grep -qx 'When = PostTransaction' "$base/archr/ota/99-multiboot-post.hook"
grep -qx 'UPDATE_DIR=/dev/null' "$base/archr/ota/mount-storage.sh"
grep -qx 'UPDATE_DISABLED=yes' "$base/archr/ota/mount-storage.sh"
for f in "$base"/archr/ota/*.sh; do bash -n "$f"; done
echo 'PASS: repeated guards, simulated package replacement, legacy path and hook declarations'
