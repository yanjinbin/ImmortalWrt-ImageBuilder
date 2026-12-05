#!/bin/bash
# ============= 内置 zashboard 面板 (nikki external-ui) =============
# nikki 的 mihomo 只在 /ui 静态目录存在时提供服务, 并不会在首启联网下载面板;
# 因此在构建期把 zashboard 的 dist 铺进固件 /etc/nikki/ui, 首启即可打开面板。
# files/etc/uci-defaults/98-nikki.sh 会把 nikki.mixin.ui_path 指向该目录。
#
# 变量:
#   INCLUDE_NIKKI_UI  yes/no (默认 yes), 关闭时固件不带面板
#   NIKKI_UI_URL      面板压缩包地址, 默认取 yanjinbin/zashboard 的最新 release

bake_nikki_ui() {
    local files_dir="$1"
    if [ -z "$files_dir" ]; then
        echo "错误: bake_nikki_ui 需要固件 files 目录" >&2
        return 2
    fi

    case "${INCLUDE_NIKKI_UI:-yes}" in
        yes|true|1) ;;
        *)
            echo "⚪️ 未内置 zashboard 面板 (INCLUDE_NIKKI_UI=no)"
            return 0
            ;;
    esac

    local url="${NIKKI_UI_URL:-https://github.com/yanjinbin/zashboard/releases/latest/download/dist-cdn-fonts.zip}"
    local ui_dir="$files_dir/etc/nikki/ui"
    local tmp
    tmp="$(mktemp -d)"

    if ! wget -q --timeout=120 -t 3 -O "$tmp/ui.zip" "$url"; then
        rm -rf "$tmp"
        echo "错误: zashboard 面板下载失败 ($url), 终止构建"
        return 1
    fi
    if ! python3 -m zipfile -e "$tmp/ui.zip" "$tmp/unpacked"; then
        rm -rf "$tmp"
        echo "错误: zashboard 面板解压失败 ($url)"
        return 1
    fi

    # release 包里是 dist/ 一层, 兼容直接打包根目录的情况
    local src="$tmp/unpacked/dist"
    [ -d "$src" ] || src="$tmp/unpacked"
    if [ ! -f "$src/index.html" ]; then
        rm -rf "$tmp"
        echo "错误: 面板压缩包里没有 index.html ($url)"
        return 1
    fi

    mkdir -p "$ui_dir"
    cp -a "$src/." "$ui_dir/"
    rm -rf "$tmp"

    echo "✅ 已内置 zashboard 面板: $url"
    du -sh "$ui_dir"
}
