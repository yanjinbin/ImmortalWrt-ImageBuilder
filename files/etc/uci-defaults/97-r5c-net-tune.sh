#!/bin/sh
# Enable multi-core NIC IRQ affinity + full-CPU RPS on Rockchip dual-NIC boards (e.g. R5C).

target=$(awk -F"'" '/^DISTRIB_TARGET=/{print $2}' /etc/openwrt_release 2>/dev/null)
case "$target" in
	rockchip/*) ;;
	*) exit 0 ;;
esac

if uci -q get network.globals >/dev/null 2>&1; then
	uci set network.globals.packet_steering='2'
	uci set network.globals.steering_flows='32768'
	uci commit network
fi

if [ -x /etc/init.d/r5c-net-tune ]; then
	/etc/init.d/r5c-net-tune enable
	/etc/init.d/r5c-net-tune start 2>/dev/null || true
fi

exit 0
