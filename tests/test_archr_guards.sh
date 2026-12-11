#!/bin/bash
set -euo pipefail
base=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
root="$tmp/root"
storage="$tmp/storage"
mkdir -p "$root/usr/lib/archr" "$root/etc/systemd/system" "$root/usr/bin" "$storage"
printf '#!/bin/sh\nexit 99\n' > "$root/usr/lib/archr/fs-resize"
printf '#!/bin/sh\nexit 99\n' > "$root/usr/bin/archr-roms-migrate"
chmod +x "$root/usr/bin/archr-roms-migrate"
touch "$storage/.please_resize_me" "$storage/.roms-migrate"
bash "$base/archr/guard-storage.sh" "$root" "$storage"
[[ ! -e "$storage/.please_resize_me" && ! -e "$storage/.roms-migrate" ]]
for unit in fs-resize.service fs-resize.target archr-roms-migrate.service archr-roms-migrate.target archr-roms-migrate-screen.service; do
  [[ $(readlink "$root/etc/systemd/system/$unit") = /dev/null ]]
done
[[ ! -x "$root/usr/bin/archr-roms-migrate.multiboot-disabled" ]]
[[ ! -x "$root/usr/lib/archr/fs-resize.multiboot-disabled" ]]
if "$root/usr/lib/archr/fs-resize"; then exit 1; fi
[[ -f "$storage/.archr-multiboot" && -d "$storage/roms" ]]
for verb in start run retry; do
  if "$root/usr/bin/archr-roms-migrate" "$verb"; then exit 1; fi
done
rc=0
"$root/usr/bin/archr-roms-migrate" check || rc=$?
[[ $rc -eq 2 ]]
"$root/usr/bin/archr-roms-migrate" status | grep -q '^RESULT=unsupported$'
if bash "$base/archr/guard-storage.sh" "$tmp/unknown" "$storage"; then exit 1; fi
printf 'PASS: resize markers, five unit masks, direct migration guard, unknown root rejection\n'
