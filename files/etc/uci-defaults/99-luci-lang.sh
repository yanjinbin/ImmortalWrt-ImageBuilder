#!/bin/sh
# LuCI 默认语言：简体中文。
#
# luci.main.lang 用下划线写法 (zh_cn)；LuCI 的 dispatcher.uc 会把它转成
# zh-cn 再去 /usr/lib/lua/luci/i18n 找 base.zh-cn.lmo。默认的 auto 是跟随
# 浏览器语言，浏览器是英文时后台就是英文，所以这里写死 zh_cn。
#
# 只在当前是空值或 auto 时改写，用户显式选过的语言保持不动。
#
# 命名必须是 99-luci-lang.sh：/etc/init.d/boot 按 ls 的字母序跑 uci-defaults，
# ImmortalWrt 自带的 99-default-settings 会无条件 set luci.main.lang="auto",
# 排在它后面才能覆盖回去。用 97- 前缀时被它覆盖，刷完仍是 auto。

LANG_TARGET="zh_cn"
I18N_DIR="/usr/lib/lua/luci/i18n"

# 语言包没装就别设，否则后台加载不到翻译反而更糟。
if [ ! -f "$I18N_DIR/base.zh-cn.lmo" ]; then
    echo "未找到 base.zh-cn.lmo, 保持当前 LuCI 语言设置" >&2
    exit 0
fi

case "$(uci -q get luci.main.lang)" in
    ''|auto) ;;
    *) exit 0 ;;
esac

uci -q get luci.main >/dev/null 2>&1 || uci set luci.main='core'
uci set luci.main.lang="$LANG_TARGET"
uci commit luci

echo "LuCI 默认语言设为 $LANG_TARGET" >&2

exit 0
