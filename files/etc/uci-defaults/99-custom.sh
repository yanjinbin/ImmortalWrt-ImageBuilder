#!/bin/sh
# 99-custom.sh 就是immortalwrt固件首次启动时运行的脚本 位于固件内的/etc/uci-defaults/99-custom.sh
# Log file for debugging
LOGFILE="/etc/config/uci-defaults-log.txt"
echo "Starting 99-custom.sh at $(date)" >>$LOGFILE

# 给 nikki 插件设置 geox 数据集更新源 (ghproxy.net)
# 数据集文件已随固件内置在 /etc/nikki/run, 首次启动免下载; 自动更新开启时走以下地址
if uci -q get nikki.mixin >/dev/null; then
    uci set nikki.mixin.geosite_url='https://ghproxy.net/https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat'
    uci set nikki.mixin.geoip_mmdb_url='https://ghproxy.net/https://github.com/Loyalsoldier/geoip/releases/latest/download/Country.mmdb'
    uci set nikki.mixin.geoip_dat_url='https://ghproxy.net/https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat'
    uci set nikki.mixin.geoip_asn_url='https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/GeoLite2-ASN.mmdb'
    uci commit nikki
    echo "✅ 已设置 nikki geox 更新源 (ghproxy.net)" >>$LOGFILE
fi

# 防火墙 WAN 入站策略将在检测到网口数量后设置：单网口虚拟机设为 ACCEPT，多网口路由器设为 REJECT。

# 设置主机名映射，解决安卓原生 TV 无法联网的问题
uci add dhcp domain
uci set "dhcp.@domain[-1].name=time.android.com"
uci set "dhcp.@domain[-1].ip=203.107.6.88"

# 检查配置文件pppoe-settings是否存在 该文件由build.sh动态生成
SETTINGS_FILE="/etc/config/pppoe-settings"
if [ ! -f "$SETTINGS_FILE" ]; then
    echo "PPPoE settings file not found. Skipping." >>$LOGFILE
else
    # 读取pppoe信息($enable_pppoe、$pppoe_account、$pppoe_password)
    . "$SETTINGS_FILE"
fi

# 检查配置文件ipv6-settings是否存在 该文件由build.sh动态生成
IPV6_SETTINGS_FILE="/etc/config/ipv6-settings"
enable_ipv6="no"
if [ -f "$IPV6_SETTINGS_FILE" ]; then
    . "$IPV6_SETTINGS_FILE"
fi

# 1. 先获取所有物理接口列表
ifnames=""
for iface in /sys/class/net/*; do
    iface_name=$(basename "$iface")
    if [ -e "$iface/device" ] && echo "$iface_name" | grep -Eq '^eth|^en'; then
        ifnames="$ifnames $iface_name"
    fi
done
ifnames=$(echo "$ifnames" | awk '{$1=$1};1')

count=$(echo "$ifnames" | wc -w)
echo "Detected physical interfaces: $ifnames" >>$LOGFILE
echo "Interface count: $count" >>$LOGFILE

# 2. 根据板子型号映射WAN和LAN接口
board_name=$(cat /tmp/sysinfo/board_name 2>/dev/null || echo "unknown")
echo "Board detected: $board_name" >>$LOGFILE

# 2.1 设置默认主机名: ImmortalWrt-<软路由型号>-Gateway
model_name=""
case "$board_name" in
    "radxa,e20c") model_name="E20C" ;;
    "friendlyarm,nanopi-r2s") model_name="NanoPi-R2S" ;;
    "friendlyarm,nanopi-r2c") model_name="NanoPi-R2C" ;;
    "friendlyarm,nanopi-r2c-plus") model_name="NanoPi-R2C-Plus" ;;
    "friendlyarm,nanopi-r3s") model_name="NanoPi-R3S" ;;
    "friendlyarm,nanopi-r4s") model_name="NanoPi-R4S" ;;
    "friendlyarm,nanopi-r4se") model_name="NanoPi-R4SE" ;;
    "friendlyarm,nanopi-r5c") model_name="NanoPi-R5C" ;;
    "friendlyarm,nanopi-r5s") model_name="NanoPi-R5S" ;;
    "friendlyarm,nanopi-r6c") model_name="NanoPi-R6C" ;;
    "friendlyarm,nanopi-r6s") model_name="NanoPi-R6S" ;;
    "friendlyarm,nanopi-r76s") model_name="NanoPi-R76S" ;;
    "friendlyarm,nanopc-t4") model_name="NanoPC-T4" ;;
    "friendlyarm,nanopc-t6") model_name="NanoPC-T6" ;;
    *)
        model_name=$(echo "$board_name" | sed 's/^[^,]*,\?//' | tr 'a-z' 'A-Z')
        ;;
esac
[ -z "$model_name" ] || [ "$model_name" = "UNKNOWN" ] && model_name="Router"
uci set system.@system[0].hostname="ImmortalWrt-${model_name}-Gateway"
uci commit system
echo "Hostname set to: ImmortalWrt-${model_name}-Gateway" >>"$LOGFILE"

wan_ifname=""
lan_ifnames=""
# 此处特殊处理个别开发板网口顺序问题
case "$board_name" in
    "radxa,e20c"|"friendlyarm,nanopi-r5c")
        wan_ifname="eth1"
        lan_ifnames="eth0"
        echo "Using $board_name mapping: WAN=$wan_ifname LAN=$lan_ifnames" >>"$LOGFILE"
        ;;
    *)
        # 默认第一个接口为WAN，其余为LAN
        wan_ifname=$(echo "$ifnames" | awk '{print $1}')
        lan_ifnames=$(echo "$ifnames" | cut -d ' ' -f2-)
        echo "Using default mapping: WAN=$wan_ifname LAN=$lan_ifnames" >>"$LOGFILE"
        ;;
esac

# E20C 的 PCIe RTL8168H/8111H WAN 口会暴露 3 路 PHY LED，但当前固件未给它们
# 设置默认触发器，导致 RJ45 网口灯不亮。动态读取 eth1 下的 LED 名称，避免依赖
# enp1s0 等可能随内核变化的前缀；机身 green:wan/green:lan 指示灯保持原配置。
configure_e20c_wan_phy_leds() {
    [ "$board_name" = "radxa,e20c" ] || return 0

    led_index=0
    for led_path in "/sys/class/net/$wan_ifname"/*::lan; do
        [ -e "$led_path/trigger" ] || continue

        led_sysfs=${led_path##*/}
        section="wan_phy_led$led_index"
        uci -q delete "system.$section"
        uci set "system.$section=led"
        uci set "system.$section.name=WAN PHY LED $led_index"
        uci set "system.$section.sysfs=$led_sysfs"
        uci set "system.$section.trigger=netdev"
        uci set "system.$section.dev=$wan_ifname"
        uci set "system.$section.mode=link_10 link_100 link_1000 rx tx"

        echo "Configured E20C WAN PHY LED $led_index: $led_sysfs -> $wan_ifname" >>"$LOGFILE"
        led_index=$((led_index + 1))
    done

    if [ "$led_index" -eq 0 ]; then
        echo "E20C WAN PHY LEDs not found under /sys/class/net/$wan_ifname" >>"$LOGFILE"
        return 0
    fi

    uci commit system
    echo "Configured $led_index E20C WAN PHY LEDs" >>"$LOGFILE"
}

configure_e20c_wan_phy_leds

# 3. 配置网络与 WAN 防火墙策略
if [ "$count" -eq 1 ]; then
    # 单网口设备，DHCP模式，放行 WAN 入站方便首次访问 WebUI
    uci set firewall.@zone[1].input='ACCEPT'
    uci commit firewall
    uci set network.lan.proto='dhcp'
    uci delete network.lan.ipaddr
    uci delete network.lan.netmask
    uci delete network.lan.gateway
    uci delete network.lan.dns
    uci commit network
elif [ "$count" -gt 1 ]; then
    # 多网口路由器设备：WAN 入站默认拒绝，保障安全
    uci set firewall.@zone[1].input='REJECT'
    uci commit firewall
    # 多网口设备配置
    # 配置WAN
    uci set network.wan=interface
    uci set network.wan.device="$wan_ifname"
    uci set network.wan.proto='dhcp'

    # 配置WAN6
    uci set network.wan6=interface
    uci set network.wan6.device="$wan_ifname"
    uci set network.wan6.proto='dhcpv6'

    # 查找 br-lan 设备 section
    section=$(uci show network | awk -F '[.=]' '/\.@?device\[\d+\]\.name=.br-lan.$/ {print $2; exit}')
    if [ -z "$section" ]; then
        echo "error：cannot find device 'br-lan'." >>$LOGFILE
    else
        # 删除原有ports
        uci -q delete "network.$section.ports"
        # 添加LAN接口端口
        for port in $lan_ifnames; do
            uci add_list "network.$section.ports"="$port"
        done
        echo "Updated br-lan ports: $lan_ifnames" >>$LOGFILE
    fi

    # LAN口设置静态IP
    uci set network.lan.proto='static'
    # 多网口设备 支持修改为别的管理后台地址 在Github Action 的UI上自行输入即可 
    uci set network.lan.netmask='255.255.255.0'
    # 设置路由器管理后台地址
    IP_VALUE_FILE="/etc/config/custom_router_ip.txt"
    # 兜底校验: 构建期已校验一次, 但 keep-config 刷机或手工投放的文件可能绕过它。
    # 非法地址直接回退默认值, 避免刷完无法访问后台。
    valid_lan_ip() {
        case "$1" in
            *[!0-9.]*|.*|*.|*..*|*.*.*.*.*) return 1 ;;
        esac
        IFS=. read -r l1 l2 l3 l4 <<EOF
$1
EOF
        for o in "$l1" "$l2" "$l3" "$l4"; do
            case "$o" in
                ''|*[!0-9]*) return 1 ;;
            esac
            [ "$o" -le 255 ] || return 1
            [ "${#o}" -le 1 ] || [ "${o#0}" = "$o" ] || return 1
        done
        [ "$l4" -ne 0 ] && [ "$l4" -ne 255 ] || return 1
        if [ "$l1" -eq 10 ]; then return 0; fi
        if [ "$l1" -eq 172 ] && [ "$l2" -ge 16 ] && [ "$l2" -le 31 ]; then return 0; fi
        if [ "$l1" -eq 192 ] && [ "$l2" -eq 168 ]; then return 0; fi
        return 1
    }
    CUSTOM_IP=""
    if [ -f "$IP_VALUE_FILE" ]; then
        CUSTOM_IP=$(cat "$IP_VALUE_FILE")
    fi
    if [ -n "$CUSTOM_IP" ] && valid_lan_ip "$CUSTOM_IP"; then
        # 用户在UI上设置的路由器后台管理地址
        uci set network.lan.ipaddr=$CUSTOM_IP
        echo "custom router ip is $CUSTOM_IP" >> $LOGFILE
    else
        [ -n "$CUSTOM_IP" ] && echo "invalid custom router ip '$CUSTOM_IP', fallback to 192.168.1.1" >> $LOGFILE
        uci set network.lan.ipaddr='192.168.1.1'
        echo "default router ip is 192.168.1.1" >> $LOGFILE
    fi

    # PPPoE设置
    echo "enable_pppoe value: $enable_pppoe" >>$LOGFILE
    if [ "$enable_pppoe" = "yes" ]; then
        echo "PPPoE enabled, configuring..." >>$LOGFILE
        uci set network.wan.proto='pppoe'
        if [ -n "$pppoe_account" ] && [ -n "$pppoe_password" ]; then
            uci set network.wan.username="$pppoe_account"
            uci set network.wan.password="$pppoe_password"
        fi
        uci set network.wan.peerdns='1'
        uci set network.wan.auto='1'
        uci set network.wan6.proto='none'
        echo "PPPoE config done." >>$LOGFILE
    else
        echo "PPPoE not enabled." >>$LOGFILE
    fi

    uci commit network
fi

# 4. 是否关闭 IPv6 (由工作流 enable_ipv6 控制, 默认关闭)
echo "enable_ipv6 value: $enable_ipv6" >>$LOGFILE
if [ "$enable_ipv6" = "no" ]; then
    # 关闭 WAN6 / LAN6 接口
    if uci -q get network.wan6 >/dev/null; then
        uci set network.wan6.proto='none'
    fi
    uci -q delete network.lan6
    uci -q delete network.lan.ip6assign
    uci -q delete network.lan.ip6hint
    uci -q delete network.lan.ip6ifaceid
    uci -q delete network.lan.ip6class
    # 关闭 LAN 的 IPv6 RA/DHCPv6 (odhcpd)
    if uci -q get dhcp.lan >/dev/null; then
        uci set dhcp.lan.ra='disabled'
        uci set dhcp.lan.dhcpv6='disabled'
        uci -q delete dhcp.lan.ra_management
        uci -q delete dhcp.lan.ndp
        uci -q delete dhcp.lan.ra_slaac
    fi
    # 禁用 odhcpd 服务 (若存在)
    if [ -x /etc/init.d/odhcpd ]; then
        /etc/init.d/odhcpd disable
    fi
    # 防火墙关闭 IPv6 处理
    if uci -q get firewall.@defaults[0] >/dev/null; then
        uci set firewall.@defaults[0].disable_ipv6='1'
    fi
    uci commit network
    uci commit dhcp
    uci commit firewall
    echo "IPv6 已关闭 (WAN6=none, RA/DHCPv6 禁用, fw4 disable_ipv6=1)" >>$LOGFILE
else
    echo "IPv6 保持开启" >>$LOGFILE
fi

# 设置所有网口可访问网页终端
uci delete ttyd.@ttyd[0].interface

# 设置所有网口可连接 SSH
uci set dropbear.@dropbear[0].Interface=''
uci commit

# 适配 Bandix Plus 流量监控 (针对 E20C / R5C 等多网口软路由，自动配置同时监控 LAN 与 WAN)
configure_bandix_plus() {
    [ -x /etc/init.d/bandix-plus ] || [ -f /etc/config/bandix_plus ] || return 0

    if [ -f /etc/config/bandix_plus ]; then
        uci -q delete bandix_plus.general.iface
        uci add_list bandix_plus.general.iface='br-lan'
        if [ -n "$wan_ifname" ]; then
            uci add_list bandix_plus.general.iface="$wan_ifname"
            echo "Bandix Plus configured interfaces: br-lan, $wan_ifname" >>"$LOGFILE"
        else
            echo "Bandix Plus configured interface: br-lan" >>"$LOGFILE"
        fi
        uci commit bandix_plus
    fi

    if [ -x /etc/init.d/bandix-plus ]; then
        /etc/init.d/bandix-plus enable
        echo "Bandix Plus service enabled" >>"$LOGFILE"
    fi
}

configure_bandix_plus

# 设置编译作者信息
FILE_PATH="/etc/openwrt_release"
NEW_DESCRIPTION="Packaged by wukongdaily"
sed -i "s/DISTRIB_DESCRIPTION='[^']*'/DISTRIB_DESCRIPTION='$NEW_DESCRIPTION'/" "$FILE_PATH"

# 若luci-app-advancedplus (进阶设置)已安装 则去除zsh的调用 防止命令行报 /usb/bin/zsh: not found的提示
if [ -f /usr/lib/lua/luci/controller/advancedplus.lua ]; then
    sed -i '/\/usr\/bin\/zsh/d' /etc/profile
    sed -i '/\/bin\/zsh/d' /etc/init.d/advancedplus
    sed -i '/\/usr\/bin\/zsh/d' /etc/init.d/advancedplus
    echo "fix ttyd show msg: /usb/bin/zsh: not found" >>$LOGFILE
fi

# 只有安装了 luci-app-quickfile 才执行
if [ -f /usr/bin/quickfile ]; then
    uci set nginx.global.uci_enable='true'
    uci del nginx._lan 2>/dev/null
    uci del nginx._redirect2ssl 2>/dev/null

    uci add nginx server
    uci rename nginx.@server[-1]='_lan'

    uci set nginx._lan.server_name='_lan'
    uci add_list nginx._lan.listen='80 default_server'
    uci add_list nginx._lan.listen='[::]:80 default_server'
    uci add_list nginx._lan.include='conf.d/*.locations'
    uci set nginx._lan.access_log='off; # logd openwrt'

    uci commit nginx
    echo "fix quickfile nginx config" >>$LOGFILE
fi

# 若安装了dockerd 则设置docker的防火墙规则
# 扩大docker涵盖的子网范围 '172.16.0.0/12'
# 方便各类docker容器的端口顺利通过防火墙 
if command -v dockerd >/dev/null 2>&1; then
    echo "检测到 Docker，正在配置防火墙规则..."
    FW_FILE="/etc/config/firewall"

    # 删除所有名为 docker 的 zone
    uci delete firewall.docker

    # 先获取所有 forwarding 索引，倒序排列删除
    for idx in $(uci show firewall | grep "=forwarding" | cut -d[ -f2 | cut -d] -f1 | sort -rn); do
        src=$(uci get firewall.@forwarding[$idx].src 2>/dev/null)
        dest=$(uci get firewall.@forwarding[$idx].dest 2>/dev/null)
        echo "Checking forwarding index $idx: src=$src dest=$dest"
        if [ "$src" = "docker" ] || [ "$dest" = "docker" ]; then
            echo "Deleting forwarding @forwarding[$idx]"
            uci delete firewall.@forwarding[$idx]
        fi
    done
    # 提交删除
    uci commit firewall

# 追加新的 zone + forwarding 配置
cat <<EOF >>"$FW_FILE"

config zone 'docker'
  option input 'ACCEPT'
  option output 'ACCEPT'
  option forward 'ACCEPT'
  option name 'docker'
  list subnet '172.16.0.0/12'

config forwarding
  option src 'docker'
  option dest 'lan'

config forwarding
  option src 'docker'
  option dest 'wan'

config forwarding
  option src 'lan'
  option dest 'docker'
EOF

else
    echo "未检测到 Docker，跳过防火墙配置。"
fi

exit 0
