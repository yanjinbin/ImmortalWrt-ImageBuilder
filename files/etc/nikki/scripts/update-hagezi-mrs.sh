#!/bin/sh
set -eu

OUT_DIR="/etc/nikki/run/ruleset"
TMP_DIR="/tmp/hagezi-mrs-build"
MIHOMO="/usr/bin/mihomo"
API_URL="http://127.0.0.1:9090"
API_SECRET="$(uci -q get nikki.mixin.api_secret || true)"

mkdir -p "$OUT_DIR" "$TMP_DIR"
trap 'rm -rf "$TMP_DIR"' EXIT

build_one() {
	name="$1"
	url="$2"
	raw="$TMP_DIR/${name}.raw"
	txt="$TMP_DIR/${name}.txt"
	mrs="$TMP_DIR/${name}.mrs"

	curl -fsSL --retry 3 --max-time 60 "$url" -o "$raw"
	awk '!/^#/ && !/^[[:space:]]*$/ { sub(/\r$/, ""); print "+." $0 }' "$raw" > "$txt"
	count=$(wc -l < "$txt")
	[ "$count" -gt 10000 ] || { echo "ERROR: $name entry count too small: $count" >&2; return 1; }

	"$MIHOMO" convert-ruleset domain text "$txt" "$mrs"
	mv -f "$mrs" "$OUT_DIR/${name}.mrs"
	echo "Built $OUT_DIR/${name}.mrs ($count domains, $(wc -c < "$OUT_DIR/${name}.mrs") bytes)"

	if [ -n "$API_SECRET" ]; then
		curl -fsS -X PUT -H "Authorization: Bearer $API_SECRET" "$API_URL/providers/rules/$name" >/dev/null 2>&1 || true
	fi
}

build_one "hagezi-pro-mini" "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/pro.mini-onlydomains.txt"
build_one "hagezi-tif-mini" "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/tif.mini-onlydomains.txt"
