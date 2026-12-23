# Rockchip 网络基线（TPROXY + PPPoE，稳定优先）

适用于 `rockchip/armv8`（NanoPi R5C / E20C / R6S 等）。固件只写**系统层**，分流规则、策略组、节点、DNS 全部来自 aliyun 订阅模板。

## 1. 目标与分层

```
光猫桥接 ── PPPoE ── 路由器
                       ├─ nikki/mihomo（TPROXY tcp+udp）：接管全屋 IPv4 + 路由器自身
                       ├─ LAN 纯 IPv4：RA/NDP 关闭 + v6 出口 REJECT
                       └─ WAN IPv6：仅供路由器自身连接 IPv6 节点
```

| 层 | 归属 | 内容 |
|---|---|---|
| 系统层 | 本仓库 `files/etc/uci-defaults/` | sysctl、防火墙 offload、LAN v6 策略、nikki 启停、qdisc |
| 策略层 | aliyun `template.yaml` | 规则、代理组、节点、DNS（fake-ip / DoH / 分流） |
| 订阅 | 刷机后写入 | 不进镜像、不走 secret，令牌只存在设备 uci 里 |

## 2. 固件写入的项

| 文件 | 作用 |
|---|---|
| `97-sysctl-network.sh` | sysctl 标记块：收发缓冲 32 MB、`tcp_mtu_probing`、`slow_start_after_idle=0`、backlog/RFS（`packet_steering=2`、`steering_flows=16384`）、BBR、`tcp_tw_reuse=1`、`tcp_fastopen=1`、`nf_conntrack_max=131072` + 超时、`vm.swappiness=10`、`bridge-nf-call-ip(6)tables=0`；并删除旧镜像遗留的 `/etc/sysctl.d/11-nf-conntrack.conf`、`12-tcp-bbr.conf`，保证只有一个来源 |
| `97-r5c-net-tune.sh` / `r5c-net-tune` | 四核 Rockchip 双网口板卡（如 R5C）按 `/proc/cpuinfo` 启用多核 MSI-X IRQ 错开绑定（`eth0`/`eth1` 8 路活跃中断分摊至 4 核）、全核 RPS 与双队列 XPS，并注册 `interface.*` procd 触发器防重连丢失 |
| `98-docker-neko.sh` | 配置 `dockerd`（`iptables=0` 避开与 fw4/nikki 冲突；无 `mmcblk1p3` 时优先落盘 `/overlay/docker/` 避免 overlayfs 嵌套挂载失败）并启用 Neko Master |
| `99-sqm.sh` | 按标称带宽 90% 生成 CAKE（`layer_cake.qos`）：下行 `besteffort dual-dsthost nat ingress` + `wash` 避免运营商 CS1 DSCP 导致误落 Bulk，上行 `diffserv4 dual-srchost nat ack-filter`，PPPoE 开销 `26` + `tcMPU=64` |
| `98-nikki.sh` | 开机启用 nikki + `start_delay=30`；把构建期注入的 `NIKKI_SUBSCRIPTION_URL` 建成 `oralcure` 订阅段并选中 profile（读完即删临时文件，令牌只留 uci）；无注入时只启用服务 |
| `99-network-tuning.sh` | `flow_offloading=0` / `_hw=0`；LAN 纯 IPv4（`delegate=0`、删 `ip6assign`、`ra/dhcpv6/ndp=disabled`）；`Reject-LAN-IPv6-egress`；`dns_redirect=0`、`min_cache_ttl=300`；`ipv6_proxy=0` + `ipv6_dns_hijack=1`；`fast_reload=0`、`clear_connections_on_reload=1`；nikki 日志清理 `*/30`、5 MB |
| `files/etc/hotplug.d/iface/99-qdisc` | PPPoE `ifup` 后给 `pppoe-wan` 挂 `fq_codel`（重拨自动重挂） |

geox 数据（`geoip.dat` / `geosite.dat` / `country.mmdb` / `ASN.mmdb`）由 `shell/nikki-geox.sh` 在构建期从 Loyalsoldier 的 **latest release** 下载。设备上 nikki 的自动更新源（`99-custom.sh`）与内置文件指向同一个 release 资产。

## 3. 稳定优先的关键取舍

| 项 | 值 | 理由 |
|---|---|---|
| `flow_offloading` / `_hw` | 0 / 0 | TPROXY 在 prerouting 接管，卸载走 forward 快速路径；UDP/QUIC + fullcone 组合下有边界，历史事故是「代理时通时断」 |
| 峰值吞吐 | 交给多核分流 + fq_codel | 若要压满 2.5G：`uci set firewall.@defaults[0].flow_offloading=1 && uci commit firewall && fw4 reload`（自担风险） |
| `tcp_tw_reuse` | 1 | 含 loopback 复用有 TIME_WAIT 串号风险 |
| `tcp_fastopen` | 1 | 路由器不做 TFO 服务端 |
| `dnsmasq.dns_redirect` | 0 | 交给 nikki 的 `:53 → :1053` 劫持，避免双重 |
| `min_cache_ttl` | 300 | 避免 CDN IP 被锁 1 小时 |
| LAN IPv6 | 全关 | 终端双栈会并发探测 v6，被 REJECT 后应用体验变差（微信发图转圈等）；WAN v6 仍给节点用 |

## 4. 流量接管范围（实测口径）

接管：LAN IPv4 的 TCP/UDP（含 QUIC 之外的 UDP）、路由器自身 TCP/UDP、所有 DNS（v4/v6 的 53 端口被劫持到 mihomo）。

不接管（设计如此）：

- LAN 内部互访、`loopback`、RFC1918、组播等 `reserved_ip` 命中流量；
- LAN 的 IPv6 出网（直接 REJECT，不做代理）；
- 打 `DSCP=4` 标记的包（`bypass_dscp=4`）；
- LAN → 路由器自身的管理流量（INPUT，不走 TPROXY）。

核对方法：`curl -u <user:pass> http://127.0.0.1:9090/connections` 看源 IP 与 `chains`，或看 nft `tproxy` 规则计数。

## 5. 刷机后要做的事

1. 配好 PPPoE（构建时已有开关，账号密码由 workflow 输入）。
2. 订阅：
   - 构建时设置了 `secrets.NIKKI_SUBSCRIPTION_URL` → 首启自动建好一条 `oralcure` 订阅并选中，直接用；
   - 未设置 → 运维脚本 `~/.ssh/r5c-optimized/deploy.sh`（推荐，含校验与回滚），或 LuCI 手工加：
     - ✈️ 带机场：`…?device=nikki&dns=doh&ipv6=true`
     - 🏠 只含自建：`…?device=nikki&dns=doh&ipv6=true&profile=simple`
   - secret 的值必须是**完整订阅 URL**（含上面那些参数），否则下发的配置会退回默认的桌面/unified 形态。
3. 验证（全部应通过）：

```sh
/etc/init.d/nikki status
mihomo -t -d /etc/nikki/run -f /etc/nikki/run/config.yaml
grep -c "NETWORK,UDP" /etc/nikki/run/config.yaml            # 期望 1
nft list ruleset | grep -c tproxy                            # ≥1
curl -s -m 10 https://ipinfo.io/ip                           # 节点 IP，不是 PPPoE 地址
uci get dhcp.lan.ra                                          # disabled
tc qdisc show dev pppoe-wan                                  # fq_codel
```

## 6. 回滚

本仓库的改动都属于「下次刷机生效」，不影响当前运行的设备。若刷入后要临时回退：

```sh
uci set firewall.@defaults[0].flow_offloading=1; uci commit firewall; fw4 reload   # 恢复 offload
uci set dhcp.lan.ra=server; uci set network.lan.ip6assign=60                       # 恢复 LAN IPv6
uci set nikki.config.enabled=0; uci commit nikki; /etc/init.d/nikki stop           # 停代理
```

## 7. 已知坑

- 旧镜像把 conntrack/BBR 写在 `/etc/sysctl.d/`，与本仓库的标记块冲突；`97-sysctl-network.sh` 会自动删除它们。
- nikki 的控制口默认 `[::]:9090`、`allow-lan=1`、端口 7890/8080/1080，属于局域网可达面；需要收紧时在设备上执行：
  ```sh
  uci set nikki.mixin.allow_lan=0
  uci set nikki.mixin.api_listen='127.0.0.1:9090'
  uci commit nikki && /etc/init.d/nikki restart
  ```
  TPROXY 不依赖这些端口，关闭不影响全屋代理。
