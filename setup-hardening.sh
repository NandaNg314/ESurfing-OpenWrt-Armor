#!/bin/sh
# ==============================================================================
# ESurfing-OpenWrt-Armor
# OpenWrt 23.05+ (fw4 / nftables) 校园网防共享检测与网络层加固一键配置脚本
# 项目主页: https://github.com/NandaNg314/ESurfing-OpenWrt-Armor
# 适用固件: OpenWrt 23.05 或更高版本 (基于 fw4 / nftables 防火墙架构)
# ==============================================================================

set -e

COLOR_GREEN='\033[0;32m'
COLOR_YELLOW='\033[1;33m'
COLOR_RED='\033[0;31m'
COLOR_RESET='\033[0m'

info() {
    printf "${COLOR_GREEN}[INFO] %s${COLOR_RESET}\n" "$1"
}

warn() {
    printf "${COLOR_YELLOW}[WARN] %s${COLOR_RESET}\n" "$1"
}

error() {
    printf "${COLOR_RED}[ERROR] %s${COLOR_RESET}\n" "$1"
}

echo "============================================================"
echo "    OpenWrt 校园网防共享检测与网络加固配置程序"
echo "============================================================"

# 1. 检查运行环境
if [ "$(id -u)" -ne 0 ]; then
    error "本脚本必须以 root 权限运行，请先执行 su 或 sudo su"
    exit 1
fi

if ! command -v fw4 >/dev/null 2>&1; then
    warn "未检测到 fw4 命令，当前系统可能不是 OpenWrt 23.05+，nftables 规则可能无法生效！"
fi

# 2. 配置出向 TTL & IPv6 Hop Limit = 128 (与 Windows Channel 1 认证通道自洽)
info "步骤 1/6: 配置出向数据包 TTL / Hop Limit 强制锁定为 128 (匹配 Windows 默认值)..."
mkdir -p /etc/nftables.d
cat << 'EOF' > /etc/nftables.d/40-ttl-mangle.nft
# OpenWrt 23.05 (fw4 / nftables)
# Custom mangle rule for fixing outgoing TTL to 128 (matches Windows Channel 1) and IPv6 Hop Limit to 128
chain mangle_postrouting_ttl {
	type filter hook postrouting priority 300; policy accept;
	oifname "wan" ip ttl set 128 counter
	oifname "wan" ip6 hoplimit set 128 counter
}
EOF
info "-> 已生成 /etc/nftables.d/40-ttl-mangle.nft"

# 3. 启用本地 NTP 授时服务并配置局域网 NTP 劫持
info "步骤 2/6: 配置本地 NTP 授时与局域网 UDP 123 流量重定向..."
uci set system.ntp.enable_server='1'
uci commit system
/etc/init.d/sysntpd restart >/dev/null 2>&1 || true

# 检查是否已存在名为 Redirect-NTP 的防火墙规则，避免重复添加（不限规则数量）
EXISTING_RULE=$(uci show firewall 2>/dev/null | grep "name='Redirect-NTP'" | sed -n "s/.*@redirect\[\([0-9]*\)\].*/\1/p" | head -n1)

if [ -z "$EXISTING_RULE" ]; then
    uci add firewall redirect >/dev/null
    uci set firewall.@redirect[-1].name='Redirect-NTP'
    uci set firewall.@redirect[-1].src='lan'
    uci set firewall.@redirect[-1].proto='udp'
    uci set firewall.@redirect[-1].src_dport='123'
    uci set firewall.@redirect[-1].dest_port='123'
    uci set firewall.@redirect[-1].target='DNAT'
    uci commit firewall
    info "-> 已添加防火墙 NTP 局域网劫持规则 (Redirect-NTP)"
else
    info "-> 防火墙规则 Redirect-NTP 已存在，跳过重复创建"
fi

# 4. 关闭 UPnP / LLTD 拓扑发现、伪装 WAN DHCP 主机名并禁止 dnsmasq 监听 WAN 53 端口
info "步骤 3/6: 关闭 UPnP/LLTD、隐藏 WAN DHCP 主机名与 53 端口暴露..."
if [ -f /etc/config/upnpd ]; then
    uci set upnpd.config.enabled='0' 2>/dev/null || true
    uci commit upnpd 2>/dev/null || true
fi
if [ -f /etc/init.d/miniupnpd ]; then
    /etc/init.d/miniupnpd stop 2>/dev/null || true
    /etc/init.d/miniupnpd disable 2>/dev/null || true
fi

if [ -f /etc/init.d/lltd ]; then
    /etc/init.d/lltd stop 2>/dev/null || true
    /etc/init.d/lltd disable 2>/dev/null || true
fi

# 伪装 WAN DHCP 客户端主机名 (避免每小时向校园网自报 hostname:OpenWrt)
CUR_WAN_HOST=$(uci -q get network.wan.hostname 2>/dev/null || echo "")
if [ -z "$CUR_WAN_HOST" ] || [ "$CUR_WAN_HOST" = "OpenWrt" ] || [ "$CUR_WAN_HOST" = "openwrt" ]; then
    # 基于本机 MAC 派生稳定的 Windows 风格主机名 (同一设备幂等，不同设备不撞名)
    MAC_TAG=$(cat /sys/class/net/br-lan/address /sys/class/net/eth0/address 2>/dev/null | head -n1 | tr -d ':' | tr 'a-f' 'A-F' | cut -c 6-12)
    [ -n "$MAC_TAG" ] || MAC_TAG="7K4M9Q2"
    uci set network.wan.hostname="DESKTOP-${MAC_TAG}"
    uci set network.wan.norelease='1'
    uci commit network
    info "-> 已将 WAN DHCP 主机名伪装为 DESKTOP-${MAC_TAG} (下次续租或执行 ubus call network reload 生效)"
else
    info "-> WAN DHCP 主机名已自定义为 $CUR_WAN_HOST，保持不变"
fi

# 禁止 dnsmasq 在 WAN 口监听 53 端口，避免校园网同网段扫到路由器 DNS 服务
if uci -q get dhcp.@dnsmasq[0] >/dev/null 2>&1; then
    if ! uci -q get dhcp.@dnsmasq[0].notinterface 2>/dev/null | grep -qw "wan"; then
        uci add_list dhcp.@dnsmasq[0].notinterface='wan'
        uci commit dhcp
        /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
        info "-> 已禁止 dnsmasq 监听 WAN 口 53 端口"
    fi
fi
info "-> UPnP、LLTD、DHCP 主机名与 WAN 53 端口隐身加固完成"

# 5. 关闭 WAN 口 Ping 响应 (Allow-Ping)
info "步骤 4/6: 关闭 WAN 口 ICMP Ping 响应..."
ALLOW_PING_IDX=$(uci show firewall 2>/dev/null | grep "name='Allow-Ping'" | sed -n "s/.*@rule\[\([0-9]*\)\].*/\1/p" | head -n1)

if [ -n "$ALLOW_PING_IDX" ]; then
    uci set firewall.@rule["$ALLOW_PING_IDX"].enabled='0'
    uci commit firewall
    info "-> 已禁用 WAN 口 Allow-Ping 规则"
else
    warn "-> 未在 firewall 配置中找到名为 Allow-Ping 的规则，请按需手动检查"
fi

# 6. 关闭软件与硬件流加速
# 【实测避坑】不仅硬件加速 (flow_offloading_hw) 会引发 MT7621 PPE 崩溃并绕过防火墙，
# OpenWrt fw4 的软件流加速 (flow_offloading / nft_flow_offload) 也会通过 ingress flowtable
# 让已建立连接跳过 postrouting 链，实测导致约 95% 出向转发包绕过 TTL 改写！
info "步骤 5/6: 关闭软件与硬件流加速 (防止 flowtable 绕过 TTL 改写，并杜绝 MT7621 PPE 崩溃)..."
uci set firewall.@defaults[0].flow_offloading='0'
uci set firewall.@defaults[0].flow_offloading_hw='0'
uci commit firewall
info "-> 已禁用 flow_offloading 与 flow_offloading_hw (确保出向 TTL 伪装 100% 生效)"

if [ -f /etc/config/turboacc ]; then
    uci set turboacc.config.sw_flow='0' 2>/dev/null || true
    uci set turboacc.config.hw_flow='0' 2>/dev/null || true
    uci set turboacc.config.sfe_flow='0' 2>/dev/null || true
    uci set turboacc.config.hw_wed='0' 2>/dev/null || true
    uci commit turboacc 2>/dev/null || true
    info "-> 已禁用 turboacc 软件/SFE/硬件加速 (防开机被 Turbo ACC 重新打开)"
fi

# 7. 清理历史遗留的主动断网/高频看门狗任务
info "步骤 6/6: 清理历史遗留的主动断网与高频看门狗定时任务..."
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# 【设计说明】不再自动安装 esurfing-renew.sh / esurfing-watchdog.sh。
#   - renew: 每次执行都会 ifdown wan 主动断网 25s~数分钟, 曾造成 2 小时断网
#   - watchdog: 高频重启会打断新版客户端 6 阶自愈, 可能触发 35 分钟防频控休眠
# 新版客户端已自带原生 Watchdog + procd 监管, 不需要任何第三方守护脚本。
# 两个脚本仍保留在仓库中, 供确认线路存在租期硬顶时手动下载使用, 但不随本脚本部署。
if [ -f "$SCRIPT_DIR/esurfing-renew.sh" ] || [ -f "$SCRIPT_DIR/esurfing-watchdog.sh" ]; then
    info "-> 检测到仓库含 renew/watchdog 脚本, 已按当前策略跳过安装 (需要时请手动复制到 /usr/bin/)"
fi

# 严格保护账号配置文件及目录权限 (兼容新旧路径)
# 上游程序在写回 ESurfingClient.json 时会用默认权限覆盖文件 (644)，
# 因此同步将父目录锁定为 chmod 700，确保非 root 进程永远无法读取明文密码。
CFG_DIR=$(uci -q get esurfingclient.config.dir 2>/dev/null || echo "/etc/esurfingclient")
[ -d "$CFG_DIR" ] && [ "$CFG_DIR" != "/etc/config" ] && chmod 700 "$CFG_DIR" 2>/dev/null || true
[ -f "$CFG_DIR/ESurfingClient.json" ] && chmod 600 "$CFG_DIR/ESurfingClient.json" 2>/dev/null || true
[ -f "/etc/config/esurfingclient" ] && chmod 600 "/etc/config/esurfingclient" 2>/dev/null || true

mkdir -p /etc/crontabs
touch /etc/crontabs/root

# 清理历史遗留的高频看门狗任务 (v2.2.1+ 已自带原生单调钟 Watchdog 与 6 阶自愈，高频强杀会导致触发 35 分钟防频控休眠)
sed -i '/esurfing-watchdog.sh/d' /etc/crontabs/root 2>/dev/null || true
sed -i '/每 2 分钟网络健康看门狗/d' /etc/crontabs/root 2>/dev/null || true
sed -i '/esurfingclient restart/d' /etc/crontabs/root 2>/dev/null || true

CRON_MODIFIED=0

# 【2026-11-13 重要变更】不再自动注入 05:30 的 esurfing-renew.sh 定时任务。
#
# 停用原因 (实测数据, 非推测):
#   1. 现代电信校园网 WAN 侧走 DHCP, 租期 2 小时, udhcpc 每小时自动续期,
#      从未出现过租期到期, WAN 层完全不需要脚本干预;
#   2. 认证会话实测可连续保持 24 小时以上 (11-12 05:31 → 11-13 05:30),
#      未观察到"48 小时硬顶"到期行为;
#   3. esurfing-renew.sh 每次执行都会 ifdown wan 主动断网, 链路重新协商
#      正常情况下 25 秒, 但交换机端口抖动时可长达 3~4 分钟甚至更久;
#   4. 2026-11-13 05:30 的真实故障: ifup 后 WAN 花了 3 分 24 秒才重新拿到 IP,
#      而旧脚本固定 sleep 5 就拉起认证进程, 导致其"无网启动 → 退出码 0 自杀",
#      而 procd 的 respawn 对退出码 0 不重生, 最终断网 2 小时直到人工发现。
#
# 结论: 该脚本"每天主动断网以规避可能的 48 小时硬顶", 属于以确定的小成本
#       对冲不确定的大风险, 在租期实际为 2 小时自动续期的线路上是净负担。
#
# 处理方式: 不再安装到 /usr/bin/, 也不写入 crontab;
#           主动清理历史上已注入的旧任务与残留注释。
#           同理清理 esurfing-watchdog.sh 的高频任务。
sed -i '/esurfing-renew\.sh/d' /etc/crontabs/root 2>/dev/null || true
sed -i '/每天清晨 05:30 优雅刷新租期/d' /etc/crontabs/root 2>/dev/null || true
sed -i '/已停用 2026-11-13.*主动断网/d' /etc/crontabs/root 2>/dev/null || true
sed -i '/esurfing-watchdog\.sh/d' /etc/crontabs/root 2>/dev/null || true
info "-> 已清理续约/看门狗定时任务 (不再部署这两个脚本，日常守护交给客户端自身 Watchdog)"

# 清理仅匹配 *.rotate.log 的旧版日志任务（v2.3.x 归档日志格式为 YYYYMMDD-HHMMSS.log）
if grep -q 'rotate\.log' /etc/crontabs/root 2>/dev/null; then
    sed -i '/rotate\.log/d' /etc/crontabs/root 2>/dev/null || true
    sed -i '/每月 1 号凌晨 04:00 自动清理历史轮转日志/d' /etc/crontabs/root 2>/dev/null || true
    CRON_MODIFIED=1
fi

if ! grep -q '/tmp/log/esurfing/logs' /etc/crontabs/root 2>/dev/null; then
    cat << 'EOF' >> /etc/crontabs/root
# 每周日凌晨 04:00 自动清理 7 天前的历史归档日志 (兼容 v2.3.x YYYYMMDD-HHMMSS.log 与旧版 rotate.log)
0 4 * * 0 find /tmp/log/esurfing/logs/logs -type f -name "*.log" ! -name "run.log" -mtime +7 -exec rm -f {} + >/dev/null 2>&1
EOF
    CRON_MODIFIED=1
    info "-> 已注入每周历史归档日志自动清理兜底任务"
fi

if [ "$CRON_MODIFIED" -eq 1 ]; then
    /etc/init.d/cron restart >/dev/null 2>&1 || true
else
    info "-> 计划任务已完整，跳过重复写入"
fi

# 7.1 修复上游 init.d 的 procd crash loop 永久罢工陷阱并注入 WAN ifup 唤醒兜底
# 上游默认 "procd_set_param respawn 60 5 5" 在学校半夜断网超过 ~3.5 分钟时会连崩 6 次，
# 触发 procd 永久放弃拉起 (active with no instances)，导致学校恢复后整晚断网。
# 改为 "respawn 300 30 0" (崩溃等 30s 重试防撞锁，retry=0 无限次拉起)，
# 并配 99-esurfing-revive 防止未来 opkg 升级覆盖 init.d 再次罢工。
if [ -f /etc/init.d/esurfingclient ]; then
    if grep -qE 'procd_set_param respawn[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[1-9][0-9]*' /etc/init.d/esurfingclient; then
        sed -i -E 's/procd_set_param respawn[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[1-9][0-9]*/procd_set_param respawn 300 30 0/' /etc/init.d/esurfingclient
        info "-> 已将 /etc/init.d/esurfingclient 的 procd respawn 修正为 300 30 0 (防夜间断网触发 crash loop 永久罢工；下次服务重启生效)"
    elif grep -q 'procd_set_param respawn 300 30 0' /etc/init.d/esurfingclient; then
        info "-> /etc/init.d/esurfingclient 的 procd respawn 已为安全值 (300 30 0)"
    fi
fi

mkdir -p /etc/hotplug.d/iface
cat << 'EOF' > /etc/hotplug.d/iface/99-esurfing-revive
#!/bin/sh
# 1. WAN ifup/ifupdate 时若认证进程已退出 (如 procd crash loop)，自动拉起
# 2. 若学校 DHCP NAK 导致 WAN IPv4 发生真实变化，重启一次认证服务清空上游 v2.3.x
#    内存锁死的旧 last_location (wlanuserip)，防止拿旧 IP 登录触发 102/13001000 永久挂起
# 3. 状态文件存放于 root 独占 700 目录 (/var/run/esurfing-revive)，杜绝 /tmp symlink 风险
# 平时每小时正常 DHCP 续租 (IP 未变化且进程存活) 直接退出，零干扰。
[ "$ACTION" = "ifup" ] || [ "$ACTION" = "ifupdate" ] || exit 0
case "$INTERFACE" in wan*) ;; *) exit 0 ;; esac
[ -x /etc/init.d/esurfingclient ] || exit 0
/etc/init.d/esurfingclient enabled || exit 0

WAN_DEV=$(uci -q get network.wan.device 2>/dev/null || uci -q get network.wan.ifname 2>/dev/null || echo "wan")
CUR_IP=$(ip -4 addr show dev "$WAN_DEV" 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | head -n1)
[ -n "$CUR_IP" ] || exit 0

STATE_DIR="/var/run/esurfing-revive"
mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"
STATE_FILE="$STATE_DIR/last_wan_ip"
LOCK_FILE="$STATE_DIR/revive.ts"
OLD_IP=""
[ -f "$STATE_FILE" ] && OLD_IP=$(cat "$STATE_FILE" 2>/dev/null || echo "")

if ! pgrep -f 'esurfingclient --role auth' >/dev/null 2>&1; then
    echo "$CUR_IP" > "$STATE_FILE"
    logger -t esurfing-revive "WAN $ACTION ($CUR_IP) 时发现认证进程未运行，自动拉起"
    /etc/init.d/esurfingclient start >/dev/null 2>&1 &
    exit 0
fi

if [ -z "$OLD_IP" ]; then
    echo "$CUR_IP" > "$STATE_FILE"
    exit 0
fi

[ "$OLD_IP" = "$CUR_IP" ] && exit 0

NOW=$(date +%s)
LAST_TS=$(cat "$LOCK_FILE" 2>/dev/null || echo 0)
case "$LAST_TS" in ''|*[!0-9]*) LAST_TS=0 ;; esac
echo "$CUR_IP" > "$STATE_FILE"
if [ $((NOW - LAST_TS)) -lt 10 ]; then
    exit 0
fi
echo "$NOW" > "$LOCK_FILE"

logger -t esurfing-revive "检测到 WAN IP 变更 ($OLD_IP -> $CUR_IP)，重启认证服务清除旧 last_location 缓存"
/etc/init.d/esurfingclient restart >/dev/null 2>&1 &
EOF
chmod 755 /etc/hotplug.d/iface/99-esurfing-revive

# 预记录当前 WAN IP 至 root 独占目录，并清理旧版 /tmp 残留文件
mkdir -p /var/run/esurfing-revive
chmod 700 /var/run/esurfing-revive
CUR_WAN_DEV=$(uci -q get network.wan.device 2>/dev/null || uci -q get network.wan.ifname 2>/dev/null || echo "wan")
CUR_WAN_IP=$(ip -4 addr show dev "$CUR_WAN_DEV" 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | head -n1)
[ -n "$CUR_WAN_IP" ] && echo "$CUR_WAN_IP" > /var/run/esurfing-revive/last_wan_ip
rm -f /tmp/esurfing_last_wan_ip /tmp/esurfing_revive.ts 2>/dev/null || true
info "-> 已部署 WAN 进程唤醒与换 IP 清缓存兜底钩子 (/etc/hotplug.d/iface/99-esurfing-revive)"

# 8. 校验并重载防火墙使规则生效（reload 尽量减少对现有连接的抖动）
info "正在校验并重载防火墙服务 (fw4 check & firewall reload)..."
if command -v fw4 >/dev/null 2>&1; then
    fw4 check >/dev/null 2>&1 || warn "fw4 语法检查返回非零，尝试继续重载..."
fi
/etc/init.d/firewall reload >/dev/null 2>&1 || /etc/init.d/firewall restart >/dev/null 2>&1

echo ""
echo "============================================================"
info "防共享检测与网络加固配置已成功应用！"
echo "============================================================"
echo "你可以使用以下命令验证加固状态："
echo "  1. 验证 TTL 改写计数:   nft list chain inet fw4 mangle_postrouting_ttl"
echo "  2. 验证 NTP 服务状态:   netstat -anu | grep :123"
echo "  3. 运行完整诊断脚本:   sh check-status.sh"
echo "============================================================"
