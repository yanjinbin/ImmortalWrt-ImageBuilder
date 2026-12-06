#!/bin/bash
# ============= 内置 geox 数据集 (geoip/geosite/mmdb, 给 nikki/mihomo 首次启动免下载) =============
# 四份数据都取自 Loyalsoldier 的 latest release；mihomo 以 -d /etc/nikki/run 启动,
# 文件直接放在该目录。
#
# 变量:
#   INCLUDE_GEOX  yes/no (默认 yes), 关闭时固件不带数据集
# 构建脚本内使用原生直连地址下载, 不加 ghproxy 等代理前缀。

bake_nikki_geox() {
    local files_dir="$1"
    if [ -z "$files_dir" ]; then
        echo "错误: bake_nikki_geox 需要固件 files 目录" >&2
        return 2
    fi

    case "${INCLUDE_GEOX:-yes}" in
        yes|true|1) ;;
        *)
            echo "⚪️ 未内置 geox 数据集 (INCLUDE_GEOX=no)"
            return 0
            ;;
    esac

    local run_dir="$files_dir/etc/nikki/run"
    local dat_url="https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download"
    local mmdb_url="https://github.com/Loyalsoldier/geoip/releases/latest/download"
    mkdir -p "$run_dir"

    # mihomo 1.19 的 geox-url 有 asn 一项 (GEOIP/ASN 规则用), 用 Country-asn.mmdb,
    # 与另外三个文件同在一个 release 资产里。
    local name url
    for name in geoip.dat geosite.dat country.mmdb ASN.mmdb; do
        case "$name" in
            geoip.dat|geosite.dat) url="$dat_url/$name" ;;
            country.mmdb) url="$mmdb_url/Country.mmdb" ;;
            ASN.mmdb) url="$mmdb_url/Country-asn.mmdb" ;;
        esac
        if ! wget -q --timeout=120 -t 3 "$url" -O "$run_dir/$name"; then
            echo "错误: $name 下载失败 ($url)" >&2
            return 1
        fi
        if [ ! -s "$run_dir/$name" ]; then
            echo "错误: $name 下载结果为空 ($url)" >&2
            return 1
        fi
    done

    echo "✅ 已内置 geox 数据集 (给 nikki, Loyalsoldier latest):"
    ls -lah "$run_dir"
}
