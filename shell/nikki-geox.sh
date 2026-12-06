#!/bin/bash
# ============= 内置 geox 数据集 (geoip/geosite/mmdb, 给 nikki/mihomo 首次启动免下载) =============
# mihomo 以 -d /etc/nikki/run 启动, 数据文件直接放在该目录。
# 四份数据都取自 Loyalsoldier 的 latest release, 同一构建内版本一致且可追溯;
# 下载后必须与 release 附带的 sha256sum 匹配, 否则终止构建。
#
# 变量:
#   INCLUDE_GEOX       yes/no (默认 yes), 关闭时固件不带数据集
#   GEOX_MAX_AGE_HOURS 允许的最大数据年龄 (默认 168, 即 7 天), 超出视为 latest 异常
#   GEOX_ALLOW_STALE   yes 时只告警不终止, 用于上游停更时强制构建
# 构建脚本内使用原生直连地址下载, 不加 ghproxy 等代理前缀。

# 各数据文件的 release tag (发布时间 YYYYMMDDHHMM), 供构建日志和 Release 说明引用。
GEOX_DAT_TAG=""
GEOX_MMDB_TAG=""

# geox_download <repo> <远端文件名> <本地路径> <临时目录> <tag 文件>
# 从 latest release 下载数据与 sha256sum, 校验通过后把 release tag 写入 tag 文件。
geox_download() {
    local repo="$1" name="$2" dst="$3" tmp="$4" tag_file="$5"
    local url="https://github.com/${repo}/releases/latest/download/${name}"

    if ! wget -q --timeout=120 -t 3 -S -O "$dst" "$url" 2>"$tmp/headers"; then
        echo "错误: $name 下载失败 ($url)" >&2
        return 1
    fi
    if [ ! -s "$dst" ]; then
        echo "错误: $name 下载结果为空 ($url)" >&2
        return 1
    fi

    if ! wget -q --timeout=60 -t 3 -O "$tmp/${name}.sha256sum" "${url}.sha256sum"; then
        echo "错误: $name 校验文件下载失败 (${url}.sha256sum)" >&2
        return 1
    fi
    local expected actual
    expected="$(awk 'NR == 1 { print $1 }' "$tmp/${name}.sha256sum")"
    if [ "${#expected}" -ne 64 ]; then
        echo "错误: $name 校验文件格式异常" >&2
        return 1
    fi
    actual="$(sha256sum "$dst" | awk '{ print $1 }')"
    if [ "$actual" != "$expected" ]; then
        echo "错误: $name 校验和不匹配 (期望 $expected, 实际 $actual)" >&2
        return 1
    fi

    # GitHub 先把 /releases/latest/download/... 重定向到 /releases/download/<tag>/...;
    # 从重定向里取 tag, 不额外调用 API (避免 rate limit)。
    local tag
    tag="$(awk '
        tolower($1) == "location:" {
            for (i = 2; i <= NF; i++) {
                if ($i ~ /\/releases\/download\//) {
                    sub(/.*\/releases\/download\//, "", $i)
                    sub(/\/.*/, "", $i)
                    sub(/\r$/, "", $i)
                    print $i
                    exit
                }
            }
        }' "$tmp/headers")"
    if [ -z "$tag" ]; then
        echo "错误: 无法从 $name 的重定向解析 release tag" >&2
        return 1
    fi
    printf '%s\n' "$tag" >"$tag_file"
}

# latest release 的 tag 是发布时间 YYYYMMDDHHMM, 据此判断数据是否过旧。
geox_check_freshness() {
    local tag="$1" max_age="$2"
    case "$tag" in
        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;;
        *)
            echo "错误: release tag '$tag' 不是 YYYYMMDDHHMM 格式, 无法判断数据新旧" >&2
            return 1
            ;;
    esac

    local tag_epoch now age
    tag_epoch="$(date -d "$tag" +%s 2>/dev/null ||
        date -j -f '%Y%m%d%H%M' "$tag" +%s 2>/dev/null)" || {
        echo "错误: 无法解析 release tag '$tag'" >&2
        return 1
    }
    now="$(date +%s)"
    age=$(((now - tag_epoch) / 3600))
    if [ "$age" -gt "$max_age" ]; then
        if [ "${GEOX_ALLOW_STALE:-no}" = "yes" ]; then
            echo "⚠️ geox 数据 $tag 已 $age 小时未更新 (上限 $max_age), 继续构建 (GEOX_ALLOW_STALE=yes)"
            return 0
        fi
        echo "错误: geox 数据 $tag 已 $age 小时未更新 (上限 $max_age 小时), 上游可能停更" >&2
        echo "      确认后可用 GEOX_ALLOW_STALE=yes 强制构建" >&2
        return 1
    fi
    echo "geox 数据 $tag, $age 小时前发布"
}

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
    local dat_repo="Loyalsoldier/v2ray-rules-dat"
    local mmdb_repo="Loyalsoldier/geoip"
    local tmp
    tmp="$(mktemp -d)" || return 1
    mkdir -p "$run_dir"

    # mihomo 1.19 的 geox-url 有 asn 一项 (GEOIP/ASN 规则用)。用 Country-asn.mmdb
    # 而不是裸 GeoLite2-ASN: 同在 release 资产里, 可校验、可追溯版本。
    if ! geox_download "$dat_repo" geoip.dat "$run_dir/geoip.dat" "$tmp" "$tmp/tag.dat" ||
        ! geox_download "$dat_repo" geosite.dat "$run_dir/geosite.dat" "$tmp" "$tmp/tag.dat" ||
        ! geox_download "$mmdb_repo" Country.mmdb "$run_dir/country.mmdb" "$tmp" "$tmp/tag.mmdb" ||
        ! geox_download "$mmdb_repo" Country-asn.mmdb "$run_dir/ASN.mmdb" "$tmp" "$tmp/tag.mmdb"; then
        rm -rf "$tmp"
        return 1
    fi

    GEOX_DAT_TAG="$(cat "$tmp/tag.dat")"
    GEOX_MMDB_TAG="$(cat "$tmp/tag.mmdb")"
    local max_age="${GEOX_MAX_AGE_HOURS:-168}"
    if ! geox_check_freshness "$GEOX_DAT_TAG" "$max_age" ||
        ! geox_check_freshness "$GEOX_MMDB_TAG" "$max_age"; then
        rm -rf "$tmp"
        return 1
    fi
    rm -rf "$tmp"

    local f
    for f in geoip.dat geosite.dat country.mmdb ASN.mmdb; do
        if [ ! -s "$run_dir/$f" ]; then
            echo "错误: geox 数据集 $f 缺失或为空" >&2
            return 1
        fi
    done

    echo "✅ 已内置 geox 数据集 (给 nikki; dat=$GEOX_DAT_TAG mmdb=$GEOX_MMDB_TAG):"
    ls -lah "$run_dir"
}
