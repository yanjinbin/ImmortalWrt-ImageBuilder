#!/bin/sh
# Initialize Tailscale defaults (nftables mode) and enable service on boot.
LOGFILE="/etc/config/uci-defaults-log.txt"

[ -x /etc/init.d/tailscale ] || exit 0

if [ ! -f /etc/config/tailscale ]; then
	touch /etc/config/tailscale
fi

if ! uci -q get tailscale.settings >/dev/null 2>&1; then
	uci set tailscale.settings='settings'
fi

uci -q get tailscale.settings.log_stderr >/dev/null 2>&1 || uci set tailscale.settings.log_stderr='1'
uci -q get tailscale.settings.log_stdout >/dev/null 2>&1 || uci set tailscale.settings.log_stdout='1'
uci -q get tailscale.settings.port >/dev/null 2>&1 || uci set tailscale.settings.port='41641'
uci -q get tailscale.settings.state_file >/dev/null 2>&1 || uci set tailscale.settings.state_file='/etc/tailscale/tailscaled.state'
uci -q get tailscale.settings.fw_mode >/dev/null 2>&1 || uci set tailscale.settings.fw_mode='nftables'

uci commit tailscale
/etc/init.d/tailscale enable >/dev/null 2>&1

echo "Configured and enabled tailscale (fw_mode=nftables)" >>"$LOGFILE"

exit 0
