#!/bin/sh
# Configure rtp2httpd IPTV proxy with LAN listener, WAN multicast interface, and built-in M3U.
LOGFILE="/etc/config/uci-defaults-log.txt"

[ -x /etc/init.d/rtp2httpd ] || exit 0

if [ ! -f /etc/config/rtp2httpd ]; then
	touch /etc/config/rtp2httpd
fi

if ! uci -q get rtp2httpd.@rtp2httpd[0] >/dev/null 2>&1; then
	uci add rtp2httpd rtp2httpd >/dev/null
fi

lan_ip="$(uci -q get network.lan.ipaddr 2>/dev/null || true)"
[ -n "$lan_ip" ] || lan_ip="192.168.1.1"

wan_dev="$(uci -q get network.wan.device 2>/dev/null || true)"
[ -n "$wan_dev" ] || wan_dev="eth1"

uci set rtp2httpd.@rtp2httpd[0].disabled='0'
uci set rtp2httpd.@rtp2httpd[0].respawn='1'
uci set rtp2httpd.@rtp2httpd[0].verbose='3'
uci -q delete rtp2httpd.@rtp2httpd[0].listen
uci add_list "rtp2httpd.@rtp2httpd[0].listen=${lan_ip}:5140"
uci set rtp2httpd.@rtp2httpd[0].advanced_interface_settings='1'
uci set "rtp2httpd.@rtp2httpd[0].upstream_interface_multicast=${wan_dev}"

if [ -f /etc/rtp2httpd/combined.m3u ]; then
	uci set rtp2httpd.@rtp2httpd[0].external_m3u='file:///etc/rtp2httpd/combined.m3u'
	uci set rtp2httpd.@rtp2httpd[0].external_m3u_update_interval='0'
fi

uci commit rtp2httpd
/etc/init.d/rtp2httpd enable >/dev/null 2>&1

echo "Configured rtp2httpd: listen=${lan_ip}:5140 multicast=${wan_dev}" >>"$LOGFILE"

exit 0
