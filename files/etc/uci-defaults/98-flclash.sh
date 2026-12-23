#!/bin/sh
# Initialize default LuCI FlClash dashboard configuration (aligned with R5C).

[ -f /www/luci-static/resources/view/flclash/dashboard.js ] || exit 0

if [ ! -f /etc/config/flclash ]; then
	touch /etc/config/flclash
fi

if ! uci -q get flclash.global >/dev/null 2>&1; then
	uci set flclash.global='flclash'
fi

# Override luci-app-flclash package defaults (vantage / 3s) on first boot so login
# lands directly on /cgi-bin/luci/admin/flclash.
uci set flclash.global.default_home='flclash'
uci -q get flclash.global.preset >/dev/null 2>&1 || uci set flclash.global.preset='overview'
uci set flclash.global.poll_interval='1'
uci -q get flclash.global.show_services >/dev/null 2>&1 || uci set flclash.global.show_services='1'

if ! uci -q get flclash.global.card_order >/dev/null 2>&1; then
	for card in health throughput topology ports_services clients; do
		uci add_list "flclash.global.card_order=${card}"
	done
fi

uci commit flclash

# Sync LuCI menu order so default_home='flclash' lands on /cgi-bin/luci/admin/flclash
# ahead of Vantage Dashboard (order=1) immediately after login.
MENU_FILE="/usr/share/luci/menu.d/luci-app-flclash.json"
if [ -f "$MENU_FILE" ]; then
	home="$(uci -q get flclash.global.default_home 2>/dev/null || echo flclash)"
	if [ "$home" = "flclash" ]; then
		target_order=0
	else
		target_order=2
	fi

	if command -v ucode >/dev/null 2>&1; then
		ucode -e "
			import { readfile, writefile } from 'fs';
			let data = json(readfile('$MENU_FILE'));
			if (data && data['admin/flclash']) {
				data['admin/flclash'].order = $target_order;
				writefile('$MENU_FILE', sprintf('%.J\n', data));
			}
		"
	else
		awk -v order="$target_order" '
			/"admin\/flclash"[[:space:]]*:/ { in_block = 1 }
			in_block && /"order"[[:space:]]*:/ {
				sub(/"order"[[:space:]]*:[[:space:]]*[0-9]+/, "\"order\": " order)
				in_block = 0
			}
			{ print }
		' "$MENU_FILE" > "${MENU_FILE}.tmp" && mv "${MENU_FILE}.tmp" "$MENU_FILE"
	fi
fi

rm -f /tmp/luci-indexcache*

exit 0
