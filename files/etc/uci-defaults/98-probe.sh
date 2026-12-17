#!/bin/sh
# Initialize default LuCI probe monitor configuration (if missing).

if [ ! -f /etc/config/probe ]; then
	touch /etc/config/probe
fi

if ! uci -q get probe.global >/dev/null 2>&1; then
	uci set probe.global='probe'
fi

uci -q get probe.global.url >/dev/null 2>&1 || uci set probe.global.url='https://cf-server-monitor.yanjinbin.workers.dev/'
uci -q get probe.global.open_mode >/dev/null 2>&1 || uci set probe.global.open_mode='embed'
uci -q get probe.global.strict_sandbox >/dev/null 2>&1 || uci set probe.global.strict_sandbox='0'
uci -q get probe.global.height >/dev/null 2>&1 || uci set probe.global.height='calc(100vh - 150px)'
uci -q get probe.global.hide_bar >/dev/null 2>&1 || uci set probe.global.hide_bar='0'
uci commit probe

rm -f /tmp/luci-indexcache*

exit 0
