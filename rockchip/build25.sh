#!/bin/bash
# Log file for debugging
source shell/apk-custom-packages.sh
echo "第三方APK软件包: $CUSTOM_PACKAGES"
LOGFILE="/tmp/uci-defaults-log.txt"
echo "Starting 99-custom.sh at $(date)" >> $LOGFILE
# yml 传入的路由器型号 PROFILE
echo "Building for profile: $PROFILE"
# yml 传入的固件大小 ROOTFS_PARTSIZE
echo "Building for ROOTFS_PARTSIZE: $ROOTFS_PARTSIZE"

# 编译时预置 LuCI 登录 Cookie/localStorage 时长；files/etc/uci-defaults/98-luci-sauth.sh
# 会把 rpcd sessiontime 同步设为 login_days * 86400，两者必须对齐。
LOGIN_DAYS="${LOGIN_DAYS:-365}"
case "$LOGIN_DAYS" in
    ''|*[!0-9]*)
        echo "错误: LOGIN_DAYS 必须是正整数 (1-3650), 当前: $LOGIN_DAYS"
        exit 1
        ;;
esac
if (( LOGIN_DAYS < 1 || LOGIN_DAYS > 3650 )); then
    echo "错误: LOGIN_DAYS 必须在 1-3650 之间, 当前: $LOGIN_DAYS"
    exit 1
fi
mkdir -p /home/build/immortalwrt/files/etc
printf '%s\n' "$LOGIN_DAYS" > /home/build/immortalwrt/files/etc/luci-login-days
echo "LuCI 登录时长预置为 ${LOGIN_DAYS} 天"

# 默认主题：由 files/etc/uci-defaults/97-luci-theme.sh 在首启读取该文件后写入 luci.main。
# 预置主题必须在固件里真的存在，否则首启会回退到 Bootstrap。
# 它同时盖掉 Carbon 等上游主题 uci-defaults 自行设置的默认主题。
DEFAULT_THEME="${DEFAULT_THEME:-vantage}"
case "$DEFAULT_THEME" in
    vantage|carbon|flclash|bootstrap) ;;
    *)
        echo "错误: DEFAULT_THEME 只支持 vantage/carbon/flclash/bootstrap, 当前: $DEFAULT_THEME"
        exit 1
        ;;
esac
printf '%s\n' "$DEFAULT_THEME" > /home/build/immortalwrt/files/etc/luci-default-theme
echo "默认主题预置为 ${DEFAULT_THEME}"

# nikki 默认订阅: 地址来自 workflow 的 secrets.NIKKI_SUBSCRIPTION_URL (不写入仓库)。
# 首启由 files/etc/uci-defaults/98-nikki.sh 建好订阅段并选中 profile; 未提供时
# 只启用服务, 刷机后再由运维脚本或 LuCI 添加 (见 docs/rockchip-network-baseline.md)。
if [ -n "${NIKKI_SUBSCRIPTION_URL:-}" ]; then
    printf '%s\n' "$NIKKI_SUBSCRIPTION_URL" > /home/build/immortalwrt/files/etc/nikki-subscription-url
    chmod 600 /home/build/immortalwrt/files/etc/nikki-subscription-url
    echo "已预置 nikki 默认订阅地址 (${#NIKKI_SUBSCRIPTION_URL} 字符)"
else
    echo "⚪️ 未提供 NIKKI_SUBSCRIPTION_URL, 固件只启用 nikki、不预置订阅"
fi

# ============= SSH 公钥预置 (root, 对应 LuCI: 系统 -> 管理权 -> SSH-Keys) =============
# workflow 把 secrets.SSH_PUBKEY 写到 custom/ssh_authorized_keys (custom 目录被挂载到
# files/etc/config), 这里校验格式后写入固件, 首启再由 98-sshkeys.sh 合并/修权限。
# 支持多行、多把公钥; 空行和 # 注释会被忽略。
SSH_KEYS_SRC="/home/build/immortalwrt/files/etc/config/ssh_authorized_keys"
SSH_DROPBEAR_DIR="/home/build/immortalwrt/files/etc/dropbear"
SSH_KEYS_BAKED="$SSH_DROPBEAR_DIR/authorized_keys.baked"

if [ -s "$SSH_KEYS_SRC" ]; then
    mkdir -p "$SSH_DROPBEAR_DIR"
    : > "$SSH_KEYS_BAKED.tmp"
    while IFS= read -r ssh_key || [ -n "$ssh_key" ]; do
        # 去掉 CRLF / 行尾空白, 跳过空行和注释
        ssh_key=$(printf '%s' "$ssh_key" | tr -d '\r')
        ssh_key=$(printf '%s' "$ssh_key" | sed 's/[[:space:]]*$//')
        case "$ssh_key" in
            ''|\#*) continue ;;
        esac
        case "$ssh_key" in
            ssh-rsa\ *|ssh-ed25519\ *|ssh-dss\ *|ecdsa-sha2-*\ *|\
            sk-ssh-ed25519@openssh.com\ *|sk-ecdsa-sha2-nistp256@openssh.com\ *)
                ;;
            *)
                echo "错误: SSH 公钥格式无法识别 (应以 ssh-ed25519 / ssh-rsa / ecdsa-sha2- 等开头), 请检查 secrets.SSH_PUBKEY"
                # 只回显类型字段, 不把公钥正文/注释写进构建日志
                echo "       收到的行首: $(printf '%s' "$ssh_key" | cut -d' ' -f1)"
                exit 1
                ;;
        esac
        printf '%s\n' "$ssh_key" >> "$SSH_KEYS_BAKED.tmp"
    done < "$SSH_KEYS_SRC"

    if [ -s "$SSH_KEYS_BAKED.tmp" ]; then
        chmod 600 "$SSH_KEYS_BAKED.tmp"
        mv -f "$SSH_KEYS_BAKED.tmp" "$SSH_KEYS_BAKED"
        cp -f "$SSH_KEYS_BAKED" "$SSH_DROPBEAR_DIR/authorized_keys"
        chmod 700 "$SSH_DROPBEAR_DIR"
        chmod 600 "$SSH_KEYS_BAKED" "$SSH_DROPBEAR_DIR/authorized_keys"
        echo "✅ 已预置 $(wc -l < "$SSH_KEYS_BAKED" | tr -d ' ') 条 SSH 公钥 (LuCI 系统->管理权->SSH-Keys 可见)"
    else
        rm -f "$SSH_KEYS_BAKED.tmp"
        rm -f "$SSH_KEYS_BAKED"
        echo "⚪️ SSH 公钥文件为空, 固件不预置公钥"
    fi
    # 暂存文件只用于构建期注入, 不留在固件的 /etc/config 里
    rm -f "$SSH_KEYS_SRC"
else
    # 清掉上一次本地构建可能残留的 baked 文件, 避免它被带进本次固件
    rm -f "$SSH_KEYS_BAKED"
    echo "⚪️ 未提供 SSH_PUBKEY, 固件不预置 SSH 公钥"
fi

echo "Create pppoe-settings"
mkdir -p  /home/build/immortalwrt/files/etc/config

# 创建pppoe配置文件 yml传入环境变量ENABLE_PPPOE等 写入配置文件 供99-custom.sh读取
cat << EOF > /home/build/immortalwrt/files/etc/config/pppoe-settings
enable_pppoe=${ENABLE_PPPOE}
pppoe_account=${PPPOE_ACCOUNT}
pppoe_password=${PPPOE_PASSWORD}
EOF

# 创建ipv6配置文件 yml传入环境变量ENABLE_IPV6 写入配置文件 供99-custom.sh读取
cat << EOF > /home/build/immortalwrt/files/etc/config/ipv6-settings
enable_ipv6=${ENABLE_IPV6:-no}
EOF

# 创建 SQM 带宽预设文件，供首启脚本 99-sqm.sh 按标称带宽的 90% 生成 CAKE 配置
SQM_DOWNLOAD_MBPS="${SQM_DOWNLOAD_MBPS:-500}"
SQM_UPLOAD_MBPS="${SQM_UPLOAD_MBPS:-60}"
for val in "$SQM_DOWNLOAD_MBPS" "$SQM_UPLOAD_MBPS"; do
    case "$val" in
        ''|*[!0-9]*)
            echo "错误: SQM 带宽必须为非负整数 (0-10000), 当前: $val"
            exit 1
            ;;
    esac
    if (( val > 10000 )); then
        echo "错误: SQM 带宽不能超过 10000 Mbps, 当前: $val"
        exit 1
    fi
done
cat << EOF > /home/build/immortalwrt/files/etc/config/sqm-settings
sqm_download_mbps=${SQM_DOWNLOAD_MBPS}
sqm_upload_mbps=${SQM_UPLOAD_MBPS}
EOF
echo "SQM 标称带宽预设为 ${SQM_DOWNLOAD_MBPS}/${SQM_UPLOAD_MBPS} Mbps (90% 整形: $((SQM_DOWNLOAD_MBPS * 900))/$((SQM_UPLOAD_MBPS * 900)) kbps)"

if [ -z "$CUSTOM_PACKAGES" ]; then
  echo "⚪️ 未选择 任何第三方软件包"
else
  # ============= 同步第三方插件库==============
  # 同步第三方软件仓库run/apk
  echo "🔄 正在同步第三方软件仓库 Cloning run file repo..."
  git clone --depth=1 https://github.com/wukongdaily/apk.git /tmp/store-apk-repo

  # 拷贝 run/arm64 下所有 run 文件和apk文件 到 extra-packages 目录
  mkdir -p /home/build/immortalwrt/extra-packages
  cp -r /tmp/store-apk-repo/run/arm64/* /home/build/immortalwrt/extra-packages/

  echo "✅ Run files copied to extra-packages:"
  # 解压并拷贝apk到packages目录
  sh shell/apk-prepare-packages.sh
  ls -lah /home/build/immortalwrt/packages/
fi

# ============= Actions 准备的第三方 APK =============
# 移除 wukongdaily/apk 仓库中的上游 nikki 包, 避免与下方 fork 编译产物冲突
rm -f /home/build/immortalwrt/packages/nikki-*.apk \
      /home/build/immortalwrt/packages/luci-app-nikki-*.apk \
      /home/build/immortalwrt/packages/luci-i18n-nikki-*.apk

# 使用工作流校验的 UU、Bandix Plus 和 rtp2httpd 官方包，避免第三方仓库中的同名包覆盖。
rm -f /home/build/immortalwrt/packages/luci-app-uugamebooster-*.apk \
      /home/build/immortalwrt/packages/bandix-plus-*.apk \
      /home/build/immortalwrt/packages/luci-app-bandix-plus-*.apk \
      /home/build/immortalwrt/packages/luci-i18n-bandix-plus-*.apk \
      /home/build/immortalwrt/packages/rtp2httpd-*.apk \
      /home/build/immortalwrt/packages/luci-app-rtp2httpd-*.apk \
      /home/build/immortalwrt/packages/luci-i18n-rtp2httpd-*.apk

# 导入 GitHub Actions 准备的 APK（SDK 编译的 fork 插件和已校验的官方包）
if [ -d /home/build/immortalwrt/fork-packages ]; then
    echo "✅ 正在导入 Actions 准备的第三方 APK..."
    # upload-artifact 会保留 bin/packages/... 嵌套路径, 递归查找所有 apk 再拷贝
    find /home/build/immortalwrt/fork-packages -type f -name '*.apk' \
      -exec cp -v {} /home/build/immortalwrt/packages/ \; || echo "⚠️ 未找到 fork 编译产物"
    ls -lah /home/build/immortalwrt/packages/
else
    echo "⚠️ 未挂载 fork-packages 目录, 跳过 fork 插件导入"
fi

# UU 1.1 的安装脚本未使用 IPKG_INSTROOT，修复后重新打包供离线安装。
python3 shell/repair-uugamebooster.py \
    /home/build/immortalwrt/staging_dir/host/bin/apk \
    /home/build/immortalwrt/packages/luci-app-uugamebooster-1.1-r1.apk \
    /home/build/immortalwrt/packages/luci-app-uugamebooster-1.1-r2.apk || exit 1
rm -f /home/build/immortalwrt/packages/luci-app-uugamebooster-1.1-r1.apk

# stackia/rtp2httpd 的 LuCI APK 版本为 3.17.2，低于官方 luci feed 的 26.298.* 快照号，
# 重打包为 99.3.17.2-r1 让 apk 稳定选中 stackia 完整版 (含外部 M3U 与高级网卡配置)。
for rtp_pkg in \
    /home/build/immortalwrt/packages/luci-app-rtp2httpd-3.17.2-r1.apk \
    /home/build/immortalwrt/packages/luci-i18n-rtp2httpd-zh-cn-3.17.2.apk; do
    if [ -f "$rtp_pkg" ]; then
        python3 shell/repin-apk-version.py \
            /home/build/immortalwrt/staging_dir/host/bin/apk \
            "$rtp_pkg" \
            "99.3.17.2-r1" \
            /home/build/immortalwrt/packages || exit 1
        rm -f "$rtp_pkg"
    fi
done

# ============= 内置 geox 数据集 (geoip/geosite/mmdb, 给 nikki/mihomo 首次启动免下载) =============
# 取 Loyalsoldier 的 latest release, 详见 shell/nikki-geox.sh。
source shell/nikki-geox.sh
bake_nikki_geox /home/build/immortalwrt/files || exit 1

# ============= 内置 zashboard 面板 (nikki external-ui, 首启免联网) =============
source shell/nikki-ui.sh
bake_nikki_ui /home/build/immortalwrt/files || exit 1

# ============= 固件构建版本标记 (LuCI 底部栏展示, 北京时间精确到秒) =============
BUILD_TIME_BJ="$(TZ=Asia/Shanghai date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -u -d '+8 hours' '+%Y-%m-%d %H:%M:%S')"
BUILD_COMMIT_SHORT="${BUILD_COMMIT:0:7}"
[ -n "$BUILD_COMMIT_SHORT" ] || BUILD_COMMIT_SHORT="unknown"
printf '构建: %s @ %s (北京时间)\n' "$BUILD_COMMIT_SHORT" "${BUILD_TIME_BJ:-unknown}" > /home/build/immortalwrt/files/etc/immortalwrt-build-info
echo "固件构建版本标记: $(cat /home/build/immortalwrt/files/etc/immortalwrt-build-info)"

# 输出调试信息
echo "$(date '+%Y-%m-%d %H:%M:%S') - 开始构建固件..."
echo "查看repositories信息——————"
cat repositories
# 定义所需安装的包列表 下列插件你都可以自行删减
PACKAGES=""
PACKAGES="$PACKAGES curl"
PACKAGES="$PACKAGES openssh-sftp-server"
PACKAGES="$PACKAGES luci-i18n-diskman-zh-cn"
PACKAGES="$PACKAGES luci-i18n-package-manager-zh-cn"
PACKAGES="$PACKAGES luci-i18n-firewall-zh-cn"
PACKAGES="$PACKAGES luci-i18n-ttyd-zh-cn"
# 判断是否需要编译 Docker 插件 (用于 Neko Master 等容器服务)
if [ "$INCLUDE_DOCKER" = "yes" ]; then
    PACKAGES="$PACKAGES dockerd docker docker-compose luci-app-dockerman luci-i18n-dockerman-zh-cn"
    echo "Adding Docker packages: dockerd docker docker-compose luci-app-dockerman luci-i18n-dockerman-zh-cn"
fi
# 文件管理器
PACKAGES="$PACKAGES luci-i18n-filemanager-zh-cn"
# ============= 主题 (imm 内置 + Carbon / Vantage) =============
PACKAGES="$PACKAGES luci-theme-openwrt"
# Carbon 用上游自有密钥签名; ImageBuilder 的 package_install 带 --allow-untrusted (实测无需
# 导入公钥)。它的 uci-defaults 会把自己设成默认主题, 由 97-luci-theme.sh 覆盖回 DEFAULT_THEME
PACKAGES="$PACKAGES luci-theme-carbon"
PACKAGES="$PACKAGES luci-theme-vantage luci-i18n-vantage-theme-zh-cn"
# Vantage dashboard 插件 (登录后首页的实时面板, 只读状态 + 终端命名) + 中文语言包
PACKAGES="$PACKAGES luci-app-vantage luci-i18n-vantage-zh-cn"
# FlClash 主题 + 实时网络面板插件 (yanjinbin/luci-theme-flclash Release APK)
PACKAGES="$PACKAGES luci-theme-flclash luci-app-flclash"
# ============= 流量统计 (imm 官方) =============
PACKAGES="$PACKAGES luci-app-statistics luci-i18n-statistics-zh-cn"
# collectd 常用统计模块: CPU / 内存 / 负载 / 接口流量 / 磁盘 / 传感器温度 (lm-sensors 自动依赖)
PACKAGES="$PACKAGES collectd-mod-cpu collectd-mod-memory collectd-mod-load collectd-mod-interface collectd-mod-df collectd-mod-sensors"
# ============= nikki 代理 (fork 自编译; mihomo 由工作流直接下载 MetaCubeX 预编译二进制) =============
PACKAGES="$PACKAGES nikki luci-app-nikki luci-i18n-nikki-zh-cn"
# UU 的 APK 未声明运行时所需的 tun 模块，显式补齐。
PACKAGES="$PACKAGES luci-app-uugamebooster luci-compat kmod-tun"
# BBR 拥塞控制内核模块 (R5C/E20C 等 ARM 软路由网络优化, 由 97-sysctl-network.sh 启用)
PACKAGES="$PACKAGES kmod-tcp-bbr"
# ============= SQM 队列整形 (CAKE 抗 bufferbloat, 配置在 /etc/config/sqm) =============
# sqm-scripts 需要 tc 与 cake/ifb 内核模块; 固件内预置, 保留配置刷机后自动生效
PACKAGES="$PACKAGES sqm-scripts luci-app-sqm luci-i18n-sqm-zh-cn"
PACKAGES="$PACKAGES tc-full kmod-sched-core kmod-sched-cake kmod-ifb"
# ============= 流量监控 (Bandix Plus 官方 APK, 支持多接口流量监控) =============
PACKAGES="$PACKAGES bandix-plus luci-app-bandix-plus luci-i18n-bandix-plus-zh-cn"
# ============= IPTV 转发 (rtp2httpd stackia 官方 APK, 内置 combined.m3u) =============
PACKAGES="$PACKAGES rtp2httpd luci-app-rtp2httpd luci-i18n-rtp2httpd-zh-cn"
# ============= Tailscale 组网 (ImmortalWrt 官方源) =============
PACKAGES="$PACKAGES tailscale luci-app-tailscale-community luci-i18n-tailscale-community-zh-cn"
# ======== shell/custom-packages.sh =======
# 合并imm仓库以外的第三方插件
PACKAGES="$PACKAGES $CUSTOM_PACKAGES"

# 构建镜像
echo "$(date '+%Y-%m-%d %H:%M:%S') - Building image with the following packages:"
echo "$PACKAGES"

# 若构建openclash 则添加内核
if echo "$PACKAGES" | grep -q "luci-app-openclash"; then
    echo "✅ 已选择 luci-app-openclash，添加 openclash core"
    mkdir -p files/etc/openclash/core
    # Download clash_meta
    META_URL="https://raw.githubusercontent.com/vernesong/OpenClash/core/master/meta/clash-linux-arm64.tar.gz"
    wget -qO- $META_URL | tar xOvz > files/etc/openclash/core/clash_meta
    chmod +x files/etc/openclash/core/clash_meta
    # Download GeoIP and GeoSite
    wget -q https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat -O files/etc/openclash/GeoIP.dat
    wget -q https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat -O files/etc/openclash/GeoSite.dat
    # Download latest openclash Client
    URL=$(curl -s https://api.github.com/repos/vernesong/OpenClash/releases/latest \
      | grep "browser_download_url.*apk" \
      | head -n1 \
      | cut -d '"' -f 4)
    echo "OpenClash latest apk: $URL"
    wget "$URL" -P /home/build/immortalwrt/packages/
else
    echo "⚪️ 未选择 luci-app-openclash"
fi

if echo "$PACKAGES" | grep -q "luci-app-ssr-plus"; then
    echo "✅ 已选择 luci-app-ssr-plus，添加 mihomo core"
    mkdir -p files/usr/bin
    # Download mihomo
    MIHOMO_URL="https://github.com/MetaCubeX/mihomo/releases/download/v1.19.24/mihomo-linux-arm64-v1.19.24.gz"
    mkdir -p files/usr/bin
    wget -qO- "$MIHOMO_URL" | gzip -dc > files/usr/bin/mihomo
    chmod +x files/usr/bin/mihomo
    echo "✅ 已下载 mihomo core"
    ls -lah files/usr/bin
else
    echo "⚪️ 未选择 luci-app-ssr-plus"
fi


# apk 在版本号相同时优先选择仓库列表里更靠前的那一个 (solver.c: "prefer lowest available
# repository")。ImageBuilder 默认把本地 packages/ 追加在官方源之后, 同名同版本时官方包会赢;
# 本地 packages/ 里是工作流校验过的产物 (含重打包后的 footstrap), 置顶后同版本优先用本地包。
LOCAL_PACKAGE_REPO="/home/build/immortalwrt/packages/packages.adb"
if [ -f /home/build/immortalwrt/repositories ]; then
    if ! grep -qxF "$LOCAL_PACKAGE_REPO" /home/build/immortalwrt/repositories; then
        if { printf '%s\n' "$LOCAL_PACKAGE_REPO"; cat /home/build/immortalwrt/repositories; } \
                > /tmp/repositories.local-first \
           && mv /tmp/repositories.local-first /home/build/immortalwrt/repositories; then
            echo "✅ 本地 packages 仓库已置顶: $LOCAL_PACKAGE_REPO"
        else
            echo "⚠️ 置顶本地 packages 仓库失败, 相同版本时可能选中官方 footstrap"
        fi
    fi
fi

make image PROFILE=$PROFILE PACKAGES="$PACKAGES" FILES="/home/build/immortalwrt/files" ROOTFS_PARTSIZE=$ROOTFS_PARTSIZE

if [ $? -ne 0 ]; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') - Error: Build failed!"
    exit 1
fi

# 为产出的固件文件名追加北京时间时间戳后缀 (YYYYMMDD-HHMMSS)
BUILD_STAMP="$(TZ=Asia/Shanghai date '+%Y%m%d-%H%M%S' 2>/dev/null || date -u -d '+8 hours' '+%Y%m%d-%H%M%S')"
for img in /home/build/immortalwrt/bin/targets/*/*/*.img.gz; do
    [ -f "$img" ] || continue
    case "$img" in
        *-????????-??????.img.gz) continue ;;
    esac
    mv -f "$img" "${img%.img.gz}-${BUILD_STAMP}.img.gz"
done

echo "$(date '+%Y-%m-%d %H:%M:%S') - Build completed successfully."
