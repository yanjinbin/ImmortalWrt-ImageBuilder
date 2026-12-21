#!/bin/bash
# Pre-compile HaGeZi Multi PRO mini + TIF Mini domain rulesets (.mrs) at build time
# so mihomo can load /etc/nikki/mixin.yaml immediately on first boot without network.
#
# Usage: bash shell/nikki-hagezi.sh <host-mihomo-bin> <files-dir>

set -euo pipefail

MIHOMO_BIN="${1:-}"
FILES_DIR="${2:-}"

if [ -z "$MIHOMO_BIN" ] || [ -z "$FILES_DIR" ]; then
    echo "Usage: $0 <host-mihomo-bin> <files-dir>" >&2
    exit 2
fi

if [ ! -x "$MIHOMO_BIN" ]; then
    echo "Error: host mihomo binary not executable: $MIHOMO_BIN" >&2
    exit 1
fi

OUT_DIR="$FILES_DIR/etc/nikki/run/ruleset"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
mkdir -p "$OUT_DIR"

build_one() {
    local name="$1"
    local url="$2"
    local raw="$TMP_DIR/${name}.raw"
    local txt="$TMP_DIR/${name}.txt"
    local mrs="$TMP_DIR/${name}.mrs"
    local count size

    echo "Downloading HaGeZi ruleset: $name ($url)"
    curl -fsSL --retry 3 --retry-all-errors --connect-timeout 20 --max-time 90 "$url" -o "$raw"
    awk '!/^#/ && !/^[[:space:]]*$/ { sub(/\r$/, ""); print "+." $0 }' "$raw" > "$txt"
    count=$(wc -l < "$txt" | tr -d ' ')
    if [ "$count" -le 10000 ]; then
        echo "Error: $name entry count too small: $count" >&2
        return 1
    fi

    "$MIHOMO_BIN" convert-ruleset domain text "$txt" "$mrs"
    if [ ! -s "$mrs" ]; then
        echo "Error: failed to compile $mrs" >&2
        return 1
    fi
    mv -f "$mrs" "$OUT_DIR/${name}.mrs"
    size=$(wc -c < "$OUT_DIR/${name}.mrs" | tr -d ' ')
    echo "Built $OUT_DIR/${name}.mrs ($count domains, $size bytes)"
}

build_one "hagezi-pro-mini" "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/pro.mini-onlydomains.txt"
build_one "hagezi-tif-mini" "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/tif.mini-onlydomains.txt"
