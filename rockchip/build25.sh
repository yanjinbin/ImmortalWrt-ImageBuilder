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
# 预置主题必须在固件里真的存在，否则首启会回退到 Footstrap/Bootstrap。
# 它同时盖掉 Carbon 等上游主题 uci-defaults 自行设置的默认主题。
DEFAULT_THEME="${DEFAULT_THEME:-vantage}"
case "$DEFAULT_THEME" in
    vantage|aeris|carbon|footstrap|bootstrap) ;;
    *)
        echo "错误: DEFAULT_THEME 只支持 vantage/aeris/carbon/footstrap/bootstrap, 当前: $DEFAULT_THEME"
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

# 使用工作流校验的 Momo、UU 和 Bandix Plus 官方包，避免第三方仓库中的同名包覆盖。
rm -f /home/build/immortalwrt/packages/momo-*.apk \
      /home/build/immortalwrt/packages/sing-box-*.apk \
      /home/build/immortalwrt/packages/luci-app-momo-*.apk \
      /home/build/immortalwrt/packages/luci-i18n-momo-*.apk \
      /home/build/immortalwrt/packages/luci-app-uugamebooster-*.apk \
      /home/build/immortalwrt/packages/bandix-plus-*.apk \
      /home/build/immortalwrt/packages/luci-app-bandix-plus-*.apk \
      /home/build/immortalwrt/packages/luci-i18n-bandix-plus-*.apk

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

# ============= Carbon 主题签名公钥 =============
# 上游 Carbon 用自己的密钥签名 APK, 公钥也捆在包里; 只导入包不会导入公钥。ImageBuilder 的
# package_install 用 host apk 校验每个包的签名, 不信任就会被拒。镜像自带的 ImageBuilder
# Makefile 把 host apk 的密钥目录写成 $(TOPDIR)/keys (APK_KEYS), 公钥按 SHA256 校验后放进去,
# 只增加对 Carbon 这一个密钥的信任, 其它包照常校验。
CARBON_THEME_APK="$(find /home/build/immortalwrt/packages -maxdepth 1 -name 'luci-theme-carbon-[0-9]*.apk' -print -quit)"
CARBON_KEY_SHA256="c5187568040b024559e6dddbd752c4661455b0ccfb94a66b013f05eb28ef9a0b"
APK_KEYS_DIR="/home/build/immortalwrt/keys"
if [ -z "$CARBON_THEME_APK" ]; then
    echo "错误: 未找到 luci-theme-carbon APK, 无法随固件内置 Carbon 主题, 终止构建"
    exit 1
fi

# 外层是 ipk (gzip 包) 时先解开再取同名成员; 25.12 的 apk v3 原样打包, tar 一次就能取到。
# -o / --wildcards 按成员名取文件: BSD tar 认 -o, GNU tar 认 --wildcards (认不出 -o, 建不了
# 构建机上的 /usr/share/... 路径)。GNU 分支写进临时文件而不是管道, 避免 tar 在写失败后
# 仍以 0 退出导致空公钥被当成成功。
CARBON_KEY_TMP="$(mktemp -d)"
carbon_key_data() {
    tar -xzOf "$CARBON_THEME_APK" -o '*/usr/share/carbon/keys/carbon-apk.pem' 2>/dev/null && return 0
    tar -xzOf "$CARBON_THEME_APK" --wildcards '*/usr/share/carbon/keys/carbon-apk.pem' \
      > "$CARBON_KEY_TMP/key.pem" 2>/dev/null && return 0
    tar -xzOf "$CARBON_THEME_APK" --wildcards '*/data.tar.gz' 2>/dev/null \
      > "$CARBON_KEY_TMP/data.tar.gz" || return 1
    tar -xzOf "$CARBON_KEY_TMP/data.tar.gz" --wildcards '*/usr/share/carbon/keys/carbon-apk.pem'
}
CARBON_KEY_DATA="$(carbon_key_data)" || {
    echo "错误: 无法从 luci-theme-carbon APK 提取签名公钥, 终止构建"
    rm -rf "$CARBON_KEY_TMP"
    exit 1
}
CARBON_KEY_FILE="$CARBON_KEY_TMP/key.pem"
printf '%s\n' "$CARBON_KEY_DATA" > "$CARBON_KEY_FILE"
printf '%s  %s\n' "$CARBON_KEY_SHA256" "$CARBON_KEY_FILE" | sha256sum -c - || {
    echo "错误: Carbon APK 内的公钥与预期不一致, 终止构建"
    rm -rf "$CARBON_KEY_TMP"
    exit 1
}
# ImageBuilder 的 Makefile 固定用 $(TOPDIR)/keys 作 host apk 的密钥目录 (APK_KEYS), 放这里才生效
mkdir -p "$APK_KEYS_DIR"
cp -f "$CARBON_KEY_FILE" "$APK_KEYS_DIR/carbon-apk.pem"
rm -rf "$CARBON_KEY_TMP"
echo "✅ 已信任 Carbon 主题签名公钥 (${APK_KEYS_DIR}/carbon-apk.pem)"

# ============= Footstrap 壁纸保护 (cats / dinos) =============
# 官方 feeds 的 luci-theme-footstrap 与 fork 预编译包版本号完全相同（同一份 LuCI 快照），
# 但只有 fork 包带内置壁纸，而 apk 在版本相同时会选中先加载的官方源。
# 也不能用 PACKAGES="luci-theme-footstrap=<版本>" 锁定：ImageBuilder 的 FormatPackages 会把
# 最后一个 =版本 泄漏给后面所有包（world[pkg=26.315...]），package_install 直接 exit 99。
# 因此给 fork 包抬高 release 版本号（26.x~hash -> 26.x~hash-r2），让 apk 自然选中它。
FOOTSTRAP_THEME_APK="$(find /home/build/immortalwrt/packages -maxdepth 1 -name 'luci-theme-footstrap-*.apk' -print -quit 2>/dev/null)"
FOOTSTRAP_THEME_VERSION=""
if [ -z "$FOOTSTRAP_THEME_APK" ]; then
    echo "错误: 未找到 fork 的 luci-theme-footstrap APK, 无法保证内置 cats/dinos 壁纸, 终止构建"
    exit 1
fi

APK_HOST_BIN="/home/build/immortalwrt/staging_dir/host/bin/apk"
if [ ! -x "$APK_HOST_BIN" ]; then
    echo "错误: 未找到 ImageBuilder 的 apk 工具 ($APK_HOST_BIN), 无法重打包 footstrap"
    exit 1
fi

# 重打包同时校验 APK 内确实带 www/luci-static/footstrap/wallpapers/{cats,dinos}.svg
REPIN_LOG="/tmp/footstrap-repin.log"
if ! python3 shell/repin-footstrap.py "$APK_HOST_BIN" "$FOOTSTRAP_THEME_APK" /tmp/footstrap-repin > "$REPIN_LOG" 2>&1; then
    echo "错误: footstrap 重打包失败 (缺少 cats/dinos 壁纸或 mkpkg 不可用), 终止构建"
    tail -n 30 "$REPIN_LOG"
    exit 1
fi
tail -n 5 "$REPIN_LOG"
# 脚本最后一行是产物路径; 取末行, 避免 apk 的进度输出混进变量
REPIN_APK="$(tail -n 1 "$REPIN_LOG")"
if [ ! -s "$REPIN_APK" ]; then
    echo "错误: footstrap 重打包没有产物 (期望: $REPIN_APK), 终止构建"
    ls -la /tmp/footstrap-repin 2>/dev/null || true
    exit 1
fi

rm -f "$FOOTSTRAP_THEME_APK"
cp -f "$REPIN_APK" /home/build/immortalwrt/packages/
FOOTSTRAP_THEME_VERSION="$(basename "$REPIN_APK" .apk)"
FOOTSTRAP_THEME_VERSION="${FOOTSTRAP_THEME_VERSION#luci-theme-footstrap-}"
echo "✅ luci-theme-footstrap 重打包为 $FOOTSTRAP_THEME_VERSION (含内置 cats/dinos 壁纸)"

# UU 1.1 的安装脚本未使用 IPKG_INSTROOT，修复后重新打包供离线安装。
python3 shell/repair-uugamebooster.py \
    /home/build/immortalwrt/staging_dir/host/bin/apk \
    /home/build/immortalwrt/packages/luci-app-uugamebooster-1.1-r1.apk \
    /home/build/immortalwrt/packages/luci-app-uugamebooster-1.1-r2.apk || exit 1
rm -f /home/build/immortalwrt/packages/luci-app-uugamebooster-1.1-r1.apk

# ============= 内置 geox 数据集 (geoip/geosite/mmdb, 给 nikki/mihomo 首次启动免下载) =============
# 是否内置由 workflow 的 INCLUDE_GEOX 控制 (默认 yes);
# mihomo 以 -d /etc/nikki/run 启动, 数据文件直接放在该目录;
# 构建脚本内使用原生直连地址下载, 不加 ghproxy 等代理前缀
if [ "${INCLUDE_GEOX:-yes}" = "yes" ]; then
    NIKKI_RUN_DIR="/home/build/immortalwrt/files/etc/nikki/run"
    mkdir -p "$NIKKI_RUN_DIR"
    wget -q --timeout=60 -t 3 "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat" -O "$NIKKI_RUN_DIR/geoip.dat"
    wget -q --timeout=60 -t 3 "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat" -O "$NIKKI_RUN_DIR/geosite.dat"
    wget -q --timeout=60 -t 3 "https://github.com/Loyalsoldier/geoip/releases/latest/download/Country.mmdb" -O "$NIKKI_RUN_DIR/country.mmdb"
    # mihomo 1.19 的 geox-url 多了 asn 这一项 (GEOIP/ASN 规则用), 不预置会在首启联网抓 ~9MB。
    # 与 mihomo 默认 geox-url.asn 同一个文件, 直接取 Loyalsoldier 的 release 分支。
    wget -q --timeout=120 -t 3 "https://raw.githubusercontent.com/Loyalsoldier/geoip/release/GeoLite2-ASN.mmdb" -O "$NIKKI_RUN_DIR/ASN.mmdb"
    for f in geoip.dat geosite.dat country.mmdb ASN.mmdb; do
        if [ ! -s "$NIKKI_RUN_DIR/$f" ]; then
            echo "错误: geox 数据集 $f 下载失败或为空, 终止构建"
            exit 1
        fi
    done
    echo "✅ 已内置 geox 数据集 (给 nikki):"
    ls -lah "$NIKKI_RUN_DIR"
else
    echo "⚪️ 未内置 geox 数据集 (INCLUDE_GEOX=no)"
fi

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
# 判断是否需要编译 Docker 插件
if [ "$INCLUDE_DOCKER" = "yes" ]; then
    PACKAGES="$PACKAGES luci-i18n-dockerman-zh-cn"
    echo "Adding package: luci-i18n-dockerman-zh-cn"
fi
# 文件管理器
PACKAGES="$PACKAGES luci-i18n-filemanager-zh-cn"
# ============= 主题 (fork 编译 + imm 官方 + 上游 Release) =============
PACKAGES="$PACKAGES luci-theme-openwrt"
PACKAGES="$PACKAGES luci-theme-uniwrt"
# fork 预编译包已重打包抬高版本号, apk 会自然选中它 (官方 feeds 包不含 cats/dinos 壁纸)
PACKAGES="$PACKAGES luci-theme-footstrap"
# 内置主题: Aeris / Vantage (APK 由工作流从上游 Release 下载到 packages/)
PACKAGES="$PACKAGES luci-theme-aeris"
# Carbon 用上游自有密钥签名, 上面已把公钥写进 apk 信任目录; 它的 uci-defaults 会把自己设成
# 默认主题, 由 97-luci-theme.sh 覆盖回 DEFAULT_THEME (Vantage)
PACKAGES="$PACKAGES luci-theme-carbon"
PACKAGES="$PACKAGES luci-theme-vantage luci-i18n-vantage-theme-zh-cn"
# Vantage dashboard 插件 (登录后首页的实时面板, 只读状态 + 终端命名) + 中文语言包
PACKAGES="$PACKAGES luci-app-vantage luci-i18n-vantage-zh-cn"
# ============= 流量统计 (imm 官方) =============
PACKAGES="$PACKAGES luci-app-statistics luci-i18n-statistics-zh-cn"
# collectd 常用统计模块: CPU / 内存 / 负载 / 接口流量 / 磁盘 / 传感器温度 (lm-sensors 自动依赖)
PACKAGES="$PACKAGES collectd-mod-cpu collectd-mod-memory collectd-mod-load collectd-mod-interface collectd-mod-df collectd-mod-sensors"
# ============= nikki 代理 (fork 自编译; mihomo 由工作流直接下载 MetaCubeX 预编译二进制) =============
PACKAGES="$PACKAGES nikki luci-app-nikki luci-i18n-nikki-zh-cn"
# Momo 和 UU 保留上游默认关闭配置，启用时由用户选择。
PACKAGES="$PACKAGES momo luci-app-momo luci-i18n-momo-zh-cn sing-box"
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

# ============= 构建后校验: 固件里必须是带壁纸的 fork 版 footstrap =============
if [ -n "$FOOTSTRAP_THEME_VERSION" ]; then
    MANIFEST_FILE="$(find /home/build/immortalwrt/bin/targets -maxdepth 3 -name '*.manifest' -print -quit 2>/dev/null)"
    if [ -n "$MANIFEST_FILE" ]; then
        if grep -Fq "luci-theme-footstrap - $FOOTSTRAP_THEME_VERSION" "$MANIFEST_FILE"; then
            echo "✅ 固件 footstrap 版本校验通过: $FOOTSTRAP_THEME_VERSION (含 cats/dinos 壁纸)"
        else
            echo "错误: 固件里的 luci-theme-footstrap 不是 fork 版本, 内置壁纸会丢失"
            grep -F "luci-theme-footstrap" "$MANIFEST_FILE" || true
            exit 1
        fi
    else
        echo "⚠️ 未找到固件 manifest, 跳过 footstrap 版本校验"
    fi
fi

echo "$(date '+%Y-%m-%d %H:%M:%S') - Build completed successfully."
