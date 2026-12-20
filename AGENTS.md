# AGENTS.md — AI 维护与快速排障指南

> 本文件面向协助用户部署、维护或排查 **ESurfing-OpenWrt-Armor**（OpenWrt 23.05+ 广东天翼校园网认证与防共享检测网关）的 AI 编程/运维助手。
> **阅读本文件后再执行任何修改、重启或排障命令，避免“好心办坏事”触发断网、封号或伪装失效。**

---

## 1. 仓库定位与文件地图

本项目是**外围防检测装甲 + 稳定性加固 + 诊断脚本**；底层天翼校园网认证协议与动态 ZSM 算号引擎来自上游 [BadGhost520/ESurfingClient-CVersion](https://github.com/BadGhost520/ESurfingClient-CVersion)（要求 **`v2.3.2-r1`** 或更高版本）。

| 文件 | 角色 | 修改注意点 |
| :--- | :--- | :--- |
| `setup-hardening.sh` | 一键防检测与高可用加固脚本 | 必须兼容 OpenWrt BusyBox `ash`，幂等可重跑，改防火墙前先 `fw4 check` 再 `reload` |
| `check-status.sh` | 只读健康体检脚本 | 严禁写配置或重启服务；兼容 `opkg` 与 OpenWrt 25.x `apk` |
| `40-ttl-mangle.nft` | `fw4` 出向 `TTL=128 / HopLimit=128` 规则 | 依赖**同时关闭软件与硬件流加速**，否则 ~95% 流量会被 `flowtable` 绕过 |
| `sync-school-dns.sh` | DHCP 学校 DNS 同步到 SmartDNS | IP 未变时零开销退出，仅在真实变化时重启 `smartdns` |
| `esurfingclient.example.json` | 脱敏配置模板 | 含 `v2.3.x` 默认 `probe_hosts` 与 `channel: 1` |
| `esurfing-renew.sh` / `esurfing-watchdog.sh` | **仅作手动排障留档** | **默认绝不部署到 cron**（详见第 2 节红线） |

---

## 2. 八条不可违背的维护红线（AI 最容易踩的坑）

在给出方案或操作路由器之前，**必须逐条遵守以下硬约束**：

1. **严禁挂载 `esurfing-watchdog.sh` 或 `esurfing-renew.sh` 定时任务**
   - `v2.3.x` 已内置单调钟 Watchdog 与 6 阶自愈；高频外部强杀会打断原生退避，并触发「60 秒登录 2 次 → 休眠 35 分钟」的防锁号频控。
   - `esurfing-renew.sh` 每次都会 `ifdown wan` 主动断网，曾因交换机端口重协商耗时 3 分半导致认证进程无网自杀（退出码 `0` 不被 `procd` 重生）而断网 2 小时。实测即使线路存在约 48 小时例行踢线，原生 Watchdog 也能在 **12~13 秒内原地无感重认**，无需定时重拨。
2. **严禁切换认证通道到 iOS (`4`) 或 macOS (`5`)**
   - 绝大多数广东高校 BRAS 只放行 Windows 原生客户端通道（`channel: 1`，UA `CCTP/WinSVR5/1068`）。遇到认证失败切通道会导致鉴权死锁、连续崩溃甚至封号。
3. **严禁开启软件流加速或硬件流加速（含 Turbo ACC）**
   - `flow_offloading_hw=1` 会导致 MT7621 等机型 Wi-Fi 高并发 PPE 崩溃内核 Panic 硬重启，并绕过防火墙。
   - **`flow_offloading=1`（软件流加速）同样不可开**：OpenWrt 23.05 `fw4` 的 `flowtable` 挂在 `ingress` 层，会让已建立的 TCP/UDP 转发流直接跳过 `postrouting`，**实测导致约 95% 出向数据包穿透 TTL 伪装**。
4. **严禁保留上游 `init.d` 默认的 `procd_set_param respawn 60 5 5`**
   - 学校夜间维护断网超过 ~3.5 分钟时，`esurfingclient` 会连续退出 6 次，触发 `procd crash loop` **永久放弃拉起**（`status` 显示 `running` 但无任何进程）。必须加固为 **`respawn 300 30 0`**（30 秒退避、无限次拉起），并配合 `/etc/hotplug.d/iface/99-esurfing-revive`；**每次 `opkg`/`apk` 升级主程序后必须重跑 `setup-hardening.sh`**（包升级会覆盖 `init.d`）。
5. **严禁把 `ESurfingClient.json` 里的 `mark` 当备注名填写**
   - `mark` 仅用于 mwan3 多拨（主程序按十六进制解析）；单拨场景**必须留空 `""`**。
6. **严禁仅靠 `chmod 600 ESurfingClient.json` 保护密码**
   - 上游 `Config.c` 每次启动/写回配置会用默认权限重建文件（变回 `644`），必须将配置父目录（`/etc/esurfingclient`）设为 **`chmod 700`**。
7. **严禁在 `noresolv='1'`（SmartDNS / AdGuard Home / mosdns 接管全部 DNS）时漏配学校 DNS 上游**
   - 未认证状态下校园网只放行 DHCP 下发的学校 DNS；漏配会导致浏览器 Portal 跳转与校内域名死锁。
8. **严禁在未确认根因前盲目重启路由器、重启 Wi-Fi 或连续 `esurfingclient restart`**
   - 电信 BRAS 对会话有 **30~60 秒注销冷却期**，短时间内连续重启只会把重试退避拉长或撞上频控。
   - 优先通过只读命令拿完整日志再动手；改防火墙优先 `fw4 check && /etc/init.d/firewall reload`，避免打断用户的 Wi-Fi 连接。

---

## 3. 断网快速排障决策树（先只读取证，30 秒锁定根因）

当用户报告「断网了 / 认证失败 / 卡顿」时，**第一步永远是只读执行以下一次汇总命令**（通过 SSH，严禁先盲目重启覆盖现场）：

```sh
echo "===1_TIME_PROCS==="
date; uptime
/etc/init.d/esurfingclient status 2>&1 || true
ps w | grep -iE "esurfing|smartdns|dnsmasq|udhcpc" | grep -v grep || true

echo "===2_WAN_ROUTE_DNS==="
ip -4 addr show dev wan; ip -4 route show
cat /tmp/resolv.conf.d/resolv.conf.auto 2>&1

echo "===3_RUN_LOG_TAIL==="
tail -n 45 /var/log/esurfing/logs/logs/run.log 2>&1

echo "===4_LOGREAD_EVENTS==="
logread | grep -iE "esurfing|revive|procd|crash loop|DHCP NAK|wan|Link is" | tail -n 35

echo "===5_FIVE_LAYER_PROBES==="
GW=$(ip route show default | awk '/dev wan/{print $3; exit}')
[ -n "$GW" ] && ping -c 2 -W 2 "$GW" 2>&1 | grep -E "avg|loss"
ping -c 2 -W 2 223.5.5.5 2>&1 | grep -E "avg|loss"
curl -s -i --max-time 4 http://connect.rom.miui.com/generate_204 2>&1 | head -n 10
curl -s -o /dev/null -w "auth_14.146=%{http_code}\n" --connect-timeout 3 --max-time 4 http://14.146.227.141:7001/
nslookup www.baidu.com 127.0.0.1 2>&1 | head -n 6
```

拿到输出后，按下方 **7 种典型模式** 直接定位并处理：

### 模式 A：`status` 显示 `running`，但 `ps` 无 `esurfingclient` 进程
- **特征**：`logread` 出现 `procd: Instance esurfingclient::account1 s in a crash loop`。
- **根因**：上游默认 `respawn 60 5 5` 在学校断网超 ~3.5 分钟后永久罢工（详见 README FAQ Q9）。
- **处理**：将 `/etc/init.d/esurfingclient` 的 `respawn` 改为 `300 30 0`，部署 `99-esurfing-revive`（或直接跑 `setup-hardening.sh`），再 `/etc/init.d/esurfingclient restart`。

### 模式 B：进程活着，但 `run.log` 尾行报 `Error-Code: 102, Sub-Error: 13001000` + `已暂停自动重试`
- **特征**：`logread` 里不久前有 `udhcpc: received DHCP NAK` 且 WAN IP 发生了变化；账号本身未欠费、密码未改。
- **根因**：上游 `v2.3.2-r1` `DialerLocation.c` 在首次学到跳转 URL 后会设 `last_location_lock = true`，换 IP 后仍拿旧 `wlanuserip` 去登录被服务端拒绝并永久挂起（详见 README FAQ Q10）。
- **处理**：执行一次 `/etc/init.d/esurfingclient restart` 清空内存缓存，并确保 `/etc/hotplug.d/iface/99-esurfing-revive` 已升级为带 `/var/run/esurfing-revive/last_wan_ip` 换 IP 检测的版本。
- **鉴别真账号问题**：如果 WAN IP **完全没变**，且重启后依然返回 `102 / 13001000` 或 `140100`，才让用户核实账号密码/欠费/校园网停机状态，**切勿反复重试触发锁号**。

### 模式 C：网关 `GW` 通，但 `223.5.5.5`、4 路 `probe_hosts` 与认证服务器 `14.146.227.141:7001` 全报 `curl 28`（超时）或 `curl 7`（连不上），且无 302 跳转
- **根因**：**学校机房或电信出口正在维护/拥塞/中断**（常见于 00:00~02:00 跨零点时段），不是路由器故障。
- **处理**：确认 `respawn 300 30 0` 已生效即可**静等出口恢复自愈**（恢复后通常 3~30 秒自动上线）。**严禁**乱改配置、切换通道或折腾防火墙。
- **补充检查**：若 `14.146.227.141:7001` 长期不通但其他节点（如 `121.8.177.212:7001`）能通，检查上游 [BadGhost520/ESurfingClient-CVersion Releases](https://github.com/BadGhost520/ESurfingClient-CVersion/releases) 是否发布了切换节点或合并 PR #51 的新版本。

### 模式 D：`GW` 通、`223.5.5.5` 不通、`generate_204` 返回 `302 Location: http://enet.10000.gd.cn:10001/...`
- **根因**：物理线路正常，当前处于「未认证 / 刚被机房 48h 踢线 / 会话冷却期」状态。
- **处理**：先看 `run.log` 最近 30 秒动作——若客户端正在自动登出/重认或刚重启不足 60 秒，**静待 15~60 秒**即可自动恢复；若长时间无任何动作，再检查进程是否卡死或处于冷却休眠（`60 秒内登录 2 次 → 等 35 分钟`）。

### 模式 E：`ping 223.5.5.5` 通、`generate_204` 返回 `204`（或裸 IP 通但域名 `000`），用户网页打不开
- **根因**：路由器已在线，问题在 **DNS 链路** 或 **用户终端侧**（双网卡跃点、代理软件 TUN 接管、广告规则误杀）。
- **处理**：
  1. 在路由器上测 `nslookup www.baidu.com 127.0.0.1` 与 `nslookup www.baidu.com 127.0.0.1 -port=6053` 区分是 `dnsmasq` 还是 `smartdns`；
  2. 核对 `sync-school-dns.sh` 是否同步了当前 `/tmp/resolv.conf.d/resolv.conf.auto`；
  3. 检查用户电脑路由表（如同时连着 USB 热点/VPN/代理）。

### 模式 F：网关 `GW` 不通、WAN 无 IP 或 `Link is Down`
- **根因**：物理链路、墙口交换机或 WAN 口协商问题。
- **鉴别假接触不良**：在百兆宿舍线路上，MT7530 等千兆 PHY 在**软件重启/重载 WAN** 时会先尝试 `1Gbps/Full` → 约 `0.35s` 后失败降级，反复 2~6 轮后锁定 `100Mbps/Full`。检查 `ip -s -s link show dev wan`：若 `RX CRC / errors` 全为 `0` 且平时稳定运行无掉线，说明**网线完好**，不要误判为硬件故障。

### 模式 G：怀疑防多设备检测（伪装）漏风
运行 4 秒流量采样核对 TTL 实际命中率，并检查其余暴露面：
```sh
# 1. 核对是否彻底无 flowtable 旁路，以及 4 秒内 TTL 改写包数是否接近 WAN 发包数
nft list flowtables
T0=$(nft list chain inet fw4 mangle_postrouting_ttl | awk '/ip ttl set/{for(i=1;i<=NF;i++) if($i=="packets") print $(i+1)}')
W0=$(cat /sys/class/net/wan/statistics/tx_packets)
sleep 4
T1=$(nft list chain inet fw4 mangle_postrouting_ttl | awk '/ip ttl set/{for(i=1;i<=NF;i++) if($i=="packets") print $(i+1)}')
W1=$(cat /sys/class/net/wan/statistics/tx_packets)
echo "TTL+$((T1-T0)) / WAN_TX+$((W1-W0))"

# 2. 核对 DHCP 主机名、WAN 53 端口与 WAN IPv6 Link-Local 原厂 MAC
ps w | grep udhcpc | grep -v grep
netstat -tulnp 2>/dev/null | grep ':53 ' || true
ip -6 addr show dev wan
```
健康标准：`TTL 增量 ≈ WAN_TX 增量`（允许极少量 ARP/非 IPv4 帧差值）、`udhcpc` 携带 `DESKTOP-XXXX` 而非 `OpenWrt`、WAN IP 未监听 `53`、无公网 IPv6 时 `wan` 口不广播带原厂 MAC 的 `fe80::` 地址。

---

## 4. 改动代码与部署后的强制验证清单

修改本仓库脚本或更新路由器配置后，AI 必须完成以下全部验证再交付：

1. **脚本语法与格式**：
   - 所有修改过的 `.sh` 通过 `bash -n`（本机）与 OpenWrt `sh -n`（BusyBox `ash`）检查；
   - 所有 `.sh` / `.nft` / `.json` / `.md` 保持纯 **`LF`** 换行符（严禁写入 `CRLF`，否则 OpenWrt `ash` 报语法错）；
   - `esurfingclient.example.json` 通过 JSON 解析校验。
2. **路由器改动安全规范**：
   - 修改 `/etc/config/*`、`/etc/init.d/esurfingclient`、`/etc/nftables.d/*` 前**先备份**到 `/root/opt_backup_<YYYYMMDD>/`；
   - 防火墙改动必须先 `fw4 check` 通过后再 `/etc/init.d/firewall reload`；
   - 改动后在路由器实跑 `sh /root/check-status.sh`，确认核心项全 `[PASS]`，`ping 223.5.5.5` 与 `generate_204`（204）正常。
3. **Git 提交隐私红线**：
   - 提交前必须执行 `git status` 与 `git diff --staged`，**严禁提交**任何真实宽带账号/密码、真实克隆 MAC 或原厂 MAC、个人设备名/真实校园网 IP，以及本地私有笔记（`LOCAL-NOTES.md`、`handoff.md` 等）。
