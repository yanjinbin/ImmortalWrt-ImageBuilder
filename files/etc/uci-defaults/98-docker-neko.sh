#!/bin/sh
# Configure dockerd (iptables=0 to avoid colliding with fw4/nikki TPROXY) and enable Neko Master.
LOGFILE="/etc/config/uci-defaults-log.txt"

if ! command -v dockerd >/dev/null 2>&1; then
	[ -x /etc/init.d/neko-master ] && /etc/init.d/neko-master disable >/dev/null 2>&1
	exit 0
fi

if [ ! -f /etc/config/dockerd ]; then
	touch /etc/config/dockerd
fi

if ! uci -q get dockerd.globals >/dev/null 2>&1; then
	uci set dockerd.globals='globals'
fi

current_root="$(uci -q get dockerd.globals.data_root 2>/dev/null || true)"
if grep -q '[[:space:]]/mnt/mmcblk1p3[[:space:]]' /proc/mounts 2>/dev/null; then
	data_root='/mnt/mmcblk1p3/docker/'
	if [ -z "$current_root" ] || [ "$current_root" = "/opt/docker/" ] || [ "$current_root" = "/opt/docker" ]; then
		uci set "dockerd.globals.data_root=${data_root}"
	fi
elif grep -q '[[:space:]]/overlay[[:space:]]' /proc/mounts 2>/dev/null; then
	# Use the backing filesystem under /overlay instead of /opt/docker on overlayfs
	# to avoid nested overlayfs mount errors when starting containers.
	data_root='/overlay/docker/'
	if [ -z "$current_root" ] || [ "$current_root" = "/opt/docker/" ] || [ "$current_root" = "/opt/docker" ]; then
		uci set "dockerd.globals.data_root=${data_root}"
	fi
else
	data_root='/opt/docker/'
	[ -n "$current_root" ] || uci set "dockerd.globals.data_root=${data_root}"
fi
uci set dockerd.globals.log_level='warn'
uci set dockerd.globals.log_driver='local'
uci set dockerd.globals.iptables='0'

uci commit dockerd
[ -x /etc/init.d/dockerd ] && /etc/init.d/dockerd enable >/dev/null 2>&1
[ -x /etc/init.d/neko-master ] && /etc/init.d/neko-master enable >/dev/null 2>&1

echo "Configured dockerd (data_root=${data_root}, iptables=0) and enabled neko-master" >>"$LOGFILE"

exit 0
