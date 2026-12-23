#!/bin/sh
# Inject custom sidebar SVG icons for FlClash (/admin/flclash) and Cloudflare Probe (/admin/probe)
# into Vantage and FlClash theme menu scripts. Idempotent and safe across theme upgrades.

FLCLASH_ICON="flclash:[['path',{d:'M6 10.1L18 3.2'}],['path',{d:'M9.1 15.4L15.1 12'}],['circle',{cx:'12.1',cy:'20.2',r:'1.1'}]]"
PROBE_ICON="probe:[['path',{d:'M16.5 17.5H5.5a2.9 2.9 0 0 1-.3-5.78A4.7 4.7 0 0 1 14.3 10.2a3.9 3.9 0 0 1 2.2 7.3Z'}],['path',{d:'M16.8 17.5h2.7a2.1 2.1 0 0 0 .2-4.18 2.7 2.7 0 0 0-2.5-1.42'}]]"
ICON_PATCH="${FLCLASH_ICON},${PROBE_ICON},"
MATCH_PATCH="if(name==='flclash')return'flclash';if(name==='probe')return'probe';"

changed=0

patch_menu_js() {
	file="$1"
	[ -f "$file" ] || return 0
	grep -q 'const ICONS={' "$file" || return 0
	grep -q 'function iconFor(name){' "$file" || return 0

	need_icons=1
	grep -q "flclash:\[\['path'" "$file" && grep -q "probe:\[\['path'" "$file" && need_icons=0

	need_match=1
	grep -q "if(name==='flclash')return'flclash';if(name==='probe')return'probe';" "$file" && need_match=0

	[ "$need_icons" -eq 0 ] && [ "$need_match" -eq 0 ] && return 0

	awk \
		-v need_icons="$need_icons" \
		-v need_match="$need_match" \
		-v icon_patch="$ICON_PATCH" \
		-v match_patch="$MATCH_PATCH" '
	{
		line = $0
		if (need_icons == 1) {
			idx = index(line, ",generic:[")
			if (idx > 0) {
				line = substr(line, 1, idx) icon_patch substr(line, idx + 1)
				need_icons = 0
			}
		}
		if (need_match == 1) {
			needle = "function iconFor(name){"
			idx = index(line, needle)
			if (idx > 0) {
				pos = idx + length(needle) - 1
				line = substr(line, 1, pos) match_patch substr(line, pos + 1)
				need_match = 0
			}
		}
		print line
	}' "$file" > "${file}.tmp" && mv "${file}.tmp" "$file"

	changed=1
}

patch_menu_js "/www/luci-static/resources/menu-vantage.js"
patch_menu_js "/www/luci-static/resources/menu-flclash.js"

if [ "$changed" -eq 1 ]; then
	touch /lib/apk/db/installed 2>/dev/null || touch /usr/lib/opkg/status 2>/dev/null || true
fi

exit 0
