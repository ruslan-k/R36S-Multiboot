#!/bin/bash
# Sourced by buildimg.sh, from archr/.
# Pin the first supported layout; never silently upgrade to a new layout.
(
    set -euo pipefail
    asset=ArchR-R36S.aarch64-20261207-original.img.gz
    base=https://github.com/archr-linux/Arch-R/releases/download/v3.2.0
    : "${ARCHR_PANEL_DTBO:?Set ARCHR_PANEL_DTBO to an absolute path to your working Arch R mipi-panel.dtbo}"
    [[ "$ARCHR_PANEL_DTBO" = /* && -f "$ARCHR_PANEL_DTBO" ]] || { echo 'Invalid panel overlay path' >&2; exit 1; }
    python3 - "$ARCHR_PANEL_DTBO" <<'PY'
import sys, struct
with open(sys.argv[1], 'rb') as f:
    header = f.read(40)
    f.seek(0, 2)
    size = f.tell()
if len(header) != 40 or struct.unpack_from('>I', header)[0] != 0xd00dfeed or not 40 <= struct.unpack_from('>I', header, 4)[0] <= size:
    sys.exit('Invalid DTBO header')
PY
    if [[ -n ${ARCHR_IMAGE:-} ]]; then
        [[ "$ARCHR_IMAGE" = /* && -f "$ARCHR_IMAGE" && "$ARCHR_IMAGE" != *gz ]] || { echo 'ARCHR_IMAGE must be an absolute path to an uncompressed image' >&2; exit 1; }
        : "${ARCHR_IMAGE_SHA256:?Provide SHA-256 of the local uncompressed image}"
        [[ $ARCHR_IMAGE_SHA256 =~ ^[0-9a-fA-F]{64}$ ]]
        printf '%s  %s\n' "$ARCHR_IMAGE_SHA256" "$ARCHR_IMAGE" | sha256sum -c -
        cp --reflink=auto --sparse=always -- "$ARCHR_IMAGE" "${ThisImgName}.partial"
    else
        # Always verify the compressed source before unpacking; an existing raw image is not trusted.
        curl --fail --location --retry 3 -o SHA256SUMS.partial "$base/SHA256SUMS"
        mv SHA256SUMS.partial SHA256SUMS
        awk -v n="$asset" '$2 == n || $2 == "*" n {print}' SHA256SUMS > "$asset.sha256"
        [[ $(wc -l < "$asset.sha256") -eq 1 ]]
        if ! sha256sum -c "$asset.sha256"; then
            curl --fail --location --retry 3 -o "$asset.partial" "$base/$asset"
            mv "$asset.partial" "$asset"
            sha256sum -c "$asset.sha256"
        fi
        gzip -dc -- "$asset" > "${ThisImgName}.partial"
    fi
    mv -- "${ThisImgName}.partial" "$ThisImgName"
) || exit 1
