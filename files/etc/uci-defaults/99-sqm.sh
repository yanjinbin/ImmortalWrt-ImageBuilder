#!/bin/sh
# Configure SQM (CAKE + layer_cake.qos) from build-time nominal bandwidth settings.
# Nominal Mbps is scaled to 90% in kbps (mbps * 900) to avoid ISP queue bloat.
LOGFILE="/etc/config/uci-defaults-log.txt"

[ -x /etc/init.d/sqm ] || exit 0

SETTINGS_FILE="/etc/config/sqm-settings"
sqm_download_mbps=500
sqm_upload_mbps=60
if [ -f "$SETTINGS_FILE" ]; then
	. "$SETTINGS_FILE"
fi

case "$sqm_download_mbps" in ''|*[!0-9]*) sqm_download_mbps=0 ;; esac
case "$sqm_upload_mbps" in ''|*[!0-9]*) sqm_upload_mbps=0 ;; esac

dl_kbps=$((sqm_download_mbps * 900))
ul_kbps=$((sqm_upload_mbps * 900))

if [ ! -f /etc/config/sqm ]; then
	touch /etc/config/sqm
fi

if [ "$dl_kbps" -le 0 ] && [ "$ul_kbps" -le 0 ]; then
	uci set sqm.eth1='queue'
	uci set sqm.eth1.enabled='0'
	uci commit sqm
	/etc/init.d/sqm disable >/dev/null 2>&1
	echo "SQM disabled (nominal bandwidth 0/0 Mbps)" >>"$LOGFILE"
	exit 0
fi

wan_proto="$(uci -q get network.wan.proto 2>/dev/null || true)"
wan_dev="$(uci -q get network.wan.device 2>/dev/null || true)"
[ -n "$wan_dev" ] || wan_dev="eth1"

if [ "$wan_proto" = "pppoe" ]; then
	sqm_iface="pppoe-wan"
	# Ethernet (14) + VLAN (4) + PPPoE (8) = 26 bytes
	sqm_overhead="26"
	sqm_tcmtu="1534"
else
	sqm_iface="$wan_dev"
	sqm_overhead="18"
	sqm_tcmtu="1514"
fi

uci set sqm.eth1='queue'
uci set sqm.eth1.enabled='1'
uci set "sqm.eth1.interface=${sqm_iface}"
uci set "sqm.eth1.download=${dl_kbps}"
uci set "sqm.eth1.upload=${ul_kbps}"
uci set sqm.eth1.qdisc='cake'
uci set sqm.eth1.script='layer_cake.qos'
uci set sqm.eth1.qdisc_advanced='1'
uci set sqm.eth1.ingress_ecn='ECN'
uci set sqm.eth1.egress_ecn='ECN'
uci set sqm.eth1.qdisc_really_really_advanced='1'
uci set sqm.eth1.itarget='auto'
uci set sqm.eth1.etarget='auto'
uci set sqm.eth1.linklayer='ethernet'
uci set sqm.eth1.use_mq='0'
uci set "sqm.eth1.overhead=${sqm_overhead}"
uci set sqm.eth1.squash_dscp='1'
uci set sqm.eth1.squash_ingress='1'
# Ingress uses besteffort+ingress so ISP CS1/LE DSCP marks cannot trap downloads in Bulk tin.
uci set sqm.eth1.iqdisc_opts='besteffort dual-dsthost nat ingress'
uci set sqm.eth1.eqdisc_opts='diffserv4 dual-srchost nat ack-filter'
uci set sqm.eth1.linklayer_advanced='1'
uci set "sqm.eth1.tcMTU=${sqm_tcmtu}"
uci set sqm.eth1.tcMPU='64'

uci commit sqm
/etc/init.d/sqm enable >/dev/null 2>&1

echo "Configured SQM CAKE on ${sqm_iface}: ${dl_kbps}/${ul_kbps} kbps (from ${sqm_download_mbps}/${sqm_upload_mbps} Mbps, overhead=${sqm_overhead})" >>"$LOGFILE"

exit 0
