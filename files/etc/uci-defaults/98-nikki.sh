#!/bin/sh
# 预置 nikki: 开机启用 + 启动延迟, 并把构建期注入的默认订阅建成 uci 段。
#
# 默认订阅来源: workflow 的 secrets.NIKKI_SUBSCRIPTION_URL → 构建时写入
# /etc/nikki-subscription-url。令牌只留在设备 uci 里, 读入后立刻删除该文件。
# 未提供时只启用服务, 订阅刷机后再由运维脚本 (~/.ssh/r5c-optimized/deploy.sh)
# 或 LuCI 添加。
LOGFILE="/etc/config/uci-defaults-log.txt"

uci -q get nikki >/dev/null 2>&1 || exit 0

SUB_URL_FILE="/etc/nikki-subscription-url"
if [ -f "$SUB_URL_FILE" ]; then
	SUB_URL="$(tr -d '\r\n' <"$SUB_URL_FILE")"
	rm -f "$SUB_URL_FILE"

	if [ -n "$SUB_URL" ]; then
		# 复用已有的 oralcure 段 (keep-config 刷机时可能存在), 否则新建
		section=$(uci -q show nikki | sed -n "s/^nikki\.\([^.=]*\)\.name='oralcure'\$/\1/p" | head -1)
		if [ -z "$section" ]; then
			section=$(uci add nikki subscription)
		fi
		uci set "nikki.${section}=subscription"
		uci set "nikki.${section}.name=oralcure"
		uci set "nikki.${section}.url=$SUB_URL"
		uci set "nikki.${section}.user_agent=clash"
		uci set "nikki.${section}.prefer=remote"
		uci set "nikki.${section}.auto_update=1"
		uci set nikki.config.profile="subscription:${section}"
		echo "已预置 nikki 订阅 oralcure (profile=subscription:${section})" >>"$LOGFILE"
	fi
fi

uci set nikki.config.enabled='1'
# 首启留给 PPPoE 拨号的时间, 避免订阅拉取失败导致服务没起来 (失败了也不影响直连)
uci set nikki.config.start_delay='5'

# 没有预置订阅但设备上已有订阅段时, 选中第一个, 避免「服务起来了但没配置」
if [ -z "$(uci -q get nikki.config.profile)" ]; then
	first=$(uci -q show nikki | sed -n 's/^nikki\.\([^.=]*\)=subscription$/\1/p' | head -1)
	if [ -n "$first" ]; then
		uci set nikki.config.profile="subscription:$first"
		echo "nikki profile -> subscription:$first" >>"$LOGFILE"
	fi
fi

# 内置面板: 固件已把 zashboard 铺在 /etc/nikki/ui, 指向它, 首启不依赖联网下载。
# mihomo 的 external-ui 接受绝对路径, 不写相对路径以免和 -d /etc/nikki/run 拼接。
uci -q get nikki.mixin >/dev/null || uci set nikki.mixin=mixin
if [ -f /etc/nikki/ui/index.html ]; then
	uci set nikki.mixin.ui_path='/etc/nikki/ui'
	uci -q get nikki.procd >/dev/null || uci set nikki.procd=procd
	uci set nikki.procd.env_safe_paths='/etc/nikki/ui:/etc/nikki/run'
	echo "nikki external-ui -> /etc/nikki/ui" >>"$LOGFILE"
fi
# 后续手动更新面板时拉取 fork 的 release, 与固件内置的是同一套构建。
uci set nikki.mixin.ui_url='https://github.com/yanjinbin/zashboard/releases/latest/download/dist-cdn-fonts.zip'

# 对齐 R5C：放宽文件描述符上限、默认 API 密钥（仅为空时设置，不覆盖已有密码）
uci -q get nikki.procd >/dev/null || uci set nikki.procd=procd
uci set nikki.procd.rlimit_nofile_soft='65536'
uci set nikki.procd.rlimit_nofile_hard='65536'
uci -q get nikki.mixin.api_secret >/dev/null 2>&1 || uci set nikki.mixin.api_secret='666666'

# 仅当内置 mixin.yaml 与预编译 HaGeZi .mrs 都就位时启用 mixin 文件，避免 mihomo 校验失败
if [ -s /etc/nikki/mixin.yaml ] \
	&& [ -s /etc/nikki/run/ruleset/hagezi-pro-mini.mrs ] \
	&& [ -s /etc/nikki/run/ruleset/hagezi-tif-mini.mrs ]; then
	uci set nikki.mixin.mixin_file_content='1'
	echo "nikki mixin_file_content=1 (HaGeZi PRO/TIF Mini .mrs ready)" >>"$LOGFILE"
fi

# 定时更新 HaGeZi .mrs（每日 03:30，幂等追加到 root crontab）
if [ -x /etc/nikki/scripts/update-hagezi-mrs.sh ]; then
	mkdir -p /etc/crontabs
	touch /etc/crontabs/root
	if ! grep -q '/etc/nikki/scripts/update-hagezi-mrs.sh' /etc/crontabs/root; then
		echo '30 3 * * * /etc/nikki/scripts/update-hagezi-mrs.sh' >> /etc/crontabs/root
	fi
fi

uci commit nikki
/etc/init.d/nikki enable >/dev/null 2>&1

echo "nikki 已设为开机启用" >>"$LOGFILE"

exit 0
