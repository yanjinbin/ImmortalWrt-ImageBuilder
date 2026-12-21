#!/bin/sh
# Initialize default LuCI FlClash dashboard configuration (aligned with R5C).

[ -f /www/luci-static/resources/view/flclash/dashboard.js ] || exit 0

if [ ! -f /etc/config/flclash ]; then
	touch /etc/config/flclash
fi

if ! uci -q get flclash.global >/dev/null 2>&1; then
	uci set flclash.global='flclash'
fi

uci -q get flclash.global.default_home >/dev/null 2>&1 || uci set flclash.global.default_home='flclash'
uci -q get flclash.global.preset >/dev/null 2>&1 || uci set flclash.global.preset='overview'
uci -q get flclash.global.poll_interval >/dev/null 2>&1 || uci set flclash.global.poll_interval='1'
uci -q get flclash.global.show_services >/dev/null 2>&1 || uci set flclash.global.show_services='1'

if ! uci -q get flclash.global.card_order >/dev/null 2>&1; then
	for card in health throughput topology ports_services clients; do
		uci add_list "flclash.global.card_order=${card}"
	done
fi

uci commit flclash
rm -f /tmp/luci-indexcache*

exit 0
