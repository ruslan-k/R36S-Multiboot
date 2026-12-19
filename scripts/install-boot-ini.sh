#!/usr/bin/env bash
# Generate or re-apply multiboot BOOT/boot.ini on an existing mounted BOOT partition.
# Useful after an andr36oid OTA update overwrites BOOT/boot.ini.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

BOOT_DIR="${1:-}"
ARCHR_DTB="${2:-rk3326-gameconsole-r36s.dtb}"
DEFAULT_OS="${3:-archr}"

if [[ -z "$BOOT_DIR" || ! -d "$BOOT_DIR" ]]; then
    echo "Usage: $0 <mounted-BOOT-dir> [archr-dtb-filename] [default-os: archr|android]" >&2
    exit 1
fi

if [[ "$DEFAULT_OS" != "archr" && "$DEFAULT_OS" != "android" ]]; then
    echo "ERROR: default-os must be 'archr' or 'android' (got '$DEFAULT_OS')" >&2
    exit 1
fi

ANDROID_INI="${BOOT_DIR}/boot.ini-android"
if [[ ! -f "$ANDROID_INI" ]]; then
    if [[ -f "${BOOT_DIR}/boot.ini" ]] && ! grep -q "R36S GPT Multiboot Dispatcher" "${BOOT_DIR}/boot.ini"; then
        cp "${BOOT_DIR}/boot.ini" "$ANDROID_INI"
    else
        echo "ERROR: ${ANDROID_INI} not found in ${BOOT_DIR}" >&2
        exit 1
    fi
fi

HEADER="${REPO_DIR}/boot/multiboot-header.ini"
OUT_TMP="$(mktemp)"
trap 'rm -f "$OUT_TMP"' EXIT

sed \
    -e "s|@@ARCHR_DTB@@|${ARCHR_DTB}|g" \
    -e "s|@@DEFAULT_OS@@|${DEFAULT_OS}|g" \
    "$HEADER" > "$OUT_TMP"

# Append unmodified boot.ini-android without its first line (odroidgoa-uboot-config)
# Strip any CR characters so U-Boot hush parsing stays clean.
awk 'NR==1 && tolower($0) ~ /^odroidgoa-uboot-config/ { next } { sub(/\r$/, ""); print }' "$ANDROID_INI" >> "$OUT_TMP"

# Sanity checks
head -n 1 "$OUT_TMP" | grep -qx "odroidgoa-uboot-config" || {
    echo "ERROR: generated boot.ini missing odroidgoa-uboot-config header" >&2
    exit 1
}
if grep -q '@@' "$OUT_TMP"; then
    echo "ERROR: unexpanded template placeholder in generated boot.ini" >&2
    exit 1
fi

# Verify if/fi balance in the generated U-Boot script
python3 - "$OUT_TMP" <<'PY'
import re, sys
text = open(sys.argv[1], "r", encoding="utf-8").read()
# Remove comments and single-quoted multi-line strings (like setenv a36_load_kernel '...')
# Actually check both outer and inner blocks by stripping comments only.
depth = 0
for lineno, raw in enumerate(text.splitlines(), 1):
    line = raw.strip()
    if not line or line.startswith("#"):
        continue
    # Strip quotes content that could contain words in echo/putstr
    clean = re.sub(r'"[^"]*"', '""', line)
    # Count `if ` at statement start (or after ; / && / ||) and `fi` tokens
    ifs = len(re.findall(r'(?:^|[;&|]\s*)if\s+', clean))
    fis = len(re.findall(r'(?:^|[;\s])fi(?:$|[;\s])', clean))
    depth += ifs - fis
    if depth < 0:
        raise SystemExit(f"ERROR: negative if/fi depth at line {lineno}: {raw}")
if depth != 0:
    raise SystemExit(f"ERROR: unbalanced if/fi in boot.ini (final depth={depth})")
print("boot.ini syntax/balance check OK")
PY

chmod 0644 "$OUT_TMP"
cp "$OUT_TMP" "${BOOT_DIR}/boot.ini"

if [[ ! -f "${BOOT_DIR}/multiboot-default.txt" ]]; then
    printf 'mb_default=%s\n' "$DEFAULT_OS" > "${BOOT_DIR}/multiboot-default.txt"
fi

echo "Installed multiboot boot.ini into ${BOOT_DIR} (default=${DEFAULT_OS}, dtb=${ARCHR_DTB})"
