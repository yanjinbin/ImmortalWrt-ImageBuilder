#!/bin/sh
# LuCI 登录时长参数 (默认 365 天):
#   luci.sauth.cookie_days = 365  (cookie 记住登录时长)
#   luci.sauth.sessiontime = 31536000 (rpcd 会话保持 365 天, 与 cookie 对齐)
# 两者必须对齐: cookie 存活但 rpcd 会话先过期时, 浏览器每次请求都会带着失效的
# sysauth sid 被踢回登录页, 表现为"cookie 还在却要重新登录"。
uci -q get luci.sauth >/dev/null 2>&1 || uci set luci.sauth='sauth'
# 只在没有配置时写入默认值，避免升级固件覆盖用户在 LuCI 中设置的天数。
login_days="$(cat /etc/luci-login-days 2>/dev/null)"
case "$login_days" in
	''|*[!0-9]*) login_days='365' ;;
esac
uci -q get luci.sauth.cookie_days >/dev/null 2>&1 || uci set luci.sauth.cookie_days="$login_days"
# rpcd 会话跟随 cookie 天数；固件升级时同步修正, 否则旧的 604800 会让会话先死。
uci set luci.sauth.sessiontime="$((login_days * 86400))"
uci commit luci

exit 0
