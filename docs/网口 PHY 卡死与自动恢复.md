# 网口 PHY 卡死与自动恢复

源机 `192.168.0.242`（BPI-R3 Mini，ImmortalWrt 24.10.6，内核 6.6.133）的两个 2.5G 口都接 Airoha EN8811H PHY：`eth0`（LAN，`mdio-bus:0e`）、`eth1`（WAN，`mdio-bus:0f`）。驱动是内核模块 `air_en8811h`（包 `kmod-phy-airoha-en8811h`），固件包 `airoha-en8811h-firmware 20241110`，开机日志打印 `MD32 firmware version: 24082302`。

本文记录 2026-12-16 eth1 卡死的经过，以及装在 `.242` 上的自动恢复脚本 `r3mini-phy-guard`。

## 一、2026-12-16 的故障

- 约 18:58 起有线 WAN 不通。MESL 看门狗日志 18:59 起当前节点不通，19:00 「试了 10 个候选都不通」。
- `eth1` 的 `carrier=1`、`operstate=up`、1000 Mb/s 全双工，但 `rx_packets` 不再增长，网关 `192.168.0.254` 的 ARP 是 `INCOMPLETE`。故障前后内核日志没有一行，`carrier_changes` 没变，网线没有掉线重连。
- 19:08 起「上网出口」的「优先使用」被切到手机热点，靠热点上网。
- 19:24–19:25 对 eth1 做了三次 down/up，每次都失败：

```text
Airoha EN8811H mdio-bus:0f: en8811h_wait_mcu_ready failed: -110
Airoha EN8811H mdio-bus:0f: MCU not ready: 0x0
mtk_soc_eth 15100000.ethernet eth1: mtk_open: could not attach PHY: -19
```

- 19:26 把 PHY 驱动 unbind 再 bind 后恢复：

```text
Airoha EN8811H mdio-bus:0f: MD32 firmware version: 24082302
mtk_soc_eth 15100000.ethernet eth1: Link is Up - 1Gbps/Full - flow control rx/tx
```

## 二、为什么 down/up 救不回来

- 驱动只在 probe（绑定驱动）时把固件下载进 PHY。之后每次 up，只给 PHY 里的 MCU 发软重启，再等它报就绪；不会重新下载固件。
- MCU 已经跑死时，软重启后状态寄存器一直是 0，等满 7.5 秒超时，于是报上面三行，口子起不来。
- unbind 再 bind 会重新 probe，重新下载固件，所以能恢复。
- 健康的 PHY 正常 down/up 没问题：同一天 19:07 eth0 down/up 一次，0.6 秒就接回 PHY。所以「down 再 up 必坏」不成立，坏的前提是 MCU 先卡死了。
- MCU 为什么会卡死，日志里没有线索，原因未知。eth0 用的是同一款芯片，同样可能出这个故障。
- 升级驱动或内核解决不了。2026-12-16 查过：主线和 net-next 的 `air_en8811h.c` 仍只在 probe 时下载固件，`config_init` 软重启失败就直接返回错误（[源码](https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git/plain/drivers/net/phy/air_en8811h.c)）；OpenWrt 24.10.x、25.12 和 MediaTek 自己的驱动也一样。任何版本里，恢复都只能靠重新绑定驱动或重载模块。
- 固件有两个更新的版本：24112802（linux-firmware 2025-02，更新说明含「修一个丢包问题」「加等待机制，避免内部处理器被外部访问打断」）和 25062302（2025-09）。更新说明都没提到 MCU 卡死，换固件能不能根治不知道（[linux-firmware 记录](https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/log/airoha?showmsg=1)）。`.242` 现在用的是 24082302。

## 三、自动恢复：r3mini-phy-guard

文件：`/usr/sbin/r3mini-phy-guard`（仓库 `scripts/router/r3mini-phy-guard`）。计划任务每分钟跑一次：

```text
* * * * * /usr/sbin/r3mini-phy-guard run >/dev/null 2>&1 #r3mini-phy-guard
```

每个口遇到下面两种情况，就执行和人工恢复同样的四步：`ip link set <口> down`、unbind、bind、`ip link set <口> up`。

| 情况 | 判据 | 多久动手 |
|---|---|---|
| attach | 口子没接上 PHY、不是 up 状态，内核日志新出现 `<口>: mtk_open: could not attach PHY` | 当轮 |
| stall | 口子 up、`carrier=1`、期间 `carrier_changes` 没变，但一分钟里收包数没变；主动探测也没换来一个包（eth1 用 `ping -I eth1` 网关；eth0 ping 网桥里最近从网线进来的邻居，最多 3 个） | 连续 2 轮，约 2–3 分钟 |

不动手的情况：

- 你自己 `ifdown` 的口：内核日志没有新的 attach 失败。
- 拔线、对端休眠降速：`carrier=0` 或 `carrier_changes` 变了。
- eth0 上一分钟没人从网线说话、网桥表里也没有可 ping 的邻居：当作没人用。

限速：同一个口两次动手至少隔 10 分钟。动手后口子没恢复收包，间隔翻倍，最多 6 小时；口子恢复收包后清零。OpenClash 自己限制 5 分钟内最多重载 10 次防火墙规则，这个间隔碰不到它。

eth1 恢复后，脚本等 5 秒，`wan`、`wan6` 里还没起来的接口会执行 `ifup`。eth1 每次 down/up 都会让 OpenClash 重载一次防火墙规则，日志 `【N/10】Reload OpenClash Firewall Rules...`，几秒内规则回来。

### 安装

电脑上在仓库根目录执行，地址换成你的：

```sh
scp -O -i ~/.ssh/r3mini_ed25519 scripts/router/r3mini-phy-guard root@192.168.0.242:/usr/sbin/
ssh -i ~/.ssh/r3mini_ed25519 root@192.168.0.242 'chmod 755 /usr/sbin/r3mini-phy-guard && /usr/sbin/r3mini-phy-guard dry-run && /usr/sbin/r3mini-phy-guard install'
```

### 命令

```sh
/usr/sbin/r3mini-phy-guard status        # 每个口的 PHY、carrier、收包数、连续卡死次数、上次动手；日志最后 5 行
/usr/sbin/r3mini-phy-guard dry-run       # 每个口当场测 3 秒，只打印判断（OK / IDLE / WOULD_REBIND），不动手、不写状态
/usr/sbin/r3mini-phy-guard rebind eth1   # 手动重新绑定，不受间隔限制；成功打印 REBIND_OK eth1；什么都没打印是计划任务那一轮正占着锁，再执行一次
/usr/sbin/r3mini-phy-guard install       # 写计划任务（重复执行只写一行），并写 /etc/crontabs/cron.update 让 crond 重读
/usr/sbin/r3mini-phy-guard uninstall     # 删计划任务和 /tmp 下的状态，同样通知 crond
```

日志：`/mnt/mmcblk0p6/phy-guard/guard.log`（超过 512 KB 留最后 300 行）；动手和结果另写系统日志，`logread | grep r3mini-phy-guard`。

| 日志 | 含义 |
|---|---|
| `STALL eth1 第 1 次：…` | 一分钟没收到包、探测也没回包，还没到动手次数 |
| `ACTION eth1 stall：…；重新绑定 PHY mdio-bus:0f` | 开始恢复 |
| `RESULT eth1 OK：PHY 已接回，carrier=1，收包恢复（用时 N 秒）` | 恢复成功 |
| `RESULT eth1 FAILED：attached=… carrier=…，下次至少隔 N 秒` | 重新绑定后还是没收到包；可能是上级设备的问题，不一定是 PHY |
| `WAIT eth1 stall：距上次动手 N 秒，不到 M 秒` | 限速中，这轮不动手 |
| `ERROR eth1 找不到驱动目录 …` | 驱动没加载或改了名，见下面「人工恢复」 |

### 人工恢复

脚本不在或不起作用时，在路由器上执行（eth0 把 `eth1`、`mdio-bus:0f` 换成 `eth0`、`mdio-bus:0e`）：

```sh
D="/sys/bus/mdio_bus/drivers/Airoha EN8811H"
ip link set eth1 down
echo mdio-bus:0f > "$D/unbind"
echo mdio-bus:0f > "$D/bind"
ip link set eth1 up
ifstatus wan | grep -q '"up": true' || ifup wan
```

只读检查：

```sh
dmesg | grep -iE 'en8811|eth1.*PHY'
cat /sys/class/net/eth1/statistics/rx_packets   # 隔几秒再看，应该在涨
ping -I eth1 -c 2 -W 2 192.168.0.254
ip neigh show 192.168.0.254 dev eth1
```

## 四、验证（2026-12-16）

- 沙箱：`scripts/router/test-phy-guard.sh` 在路由器 `/tmp/r3pg-t` 用假 sysfs 和假 `ip`/`ping`/`ifup`/`dmesg`，不碰真网口。覆盖正常、eth1 卡死恢复、限速、恢复失败翻倍、attach 失败、手动 ifdown 不碰、掉线重连、没插线、eth0 空闲、eth0 卡死、dry-run、手动 rebind、安装卸载，2026-12-26 结果 `TEST_SUMMARY pass=34 fail=0`。
- 计划任务：第一次 `install` 只往 `/etc/crontabs/root` 追加了一行，BusyBox crond 没有重读，5 分钟里一次都没跑。改成同时写 `cron.update` 后，19:59:00 起每分钟运行。
- 实机 dry-run：`OK eth1 rx+3`、`OK eth0 rx+351`；eth0 找到 2 个网线邻居（`.254`、`.253`）。
- 实机演练 19:53:29 `rebind eth1`：PHY 重新下载固件，2.5 秒后 `Link is Up - 1Gbps/Full`，`wan` 拿回 `192.168.0.29`，`ping -I eth1` 网关 3/3，全程 12 秒，打印 `REBIND_OK eth1`；OpenClash 19:53:51 重载防火墙规则，随后 nftables 里 OpenClash 规则恢复。
- 没有实机演练 eth0 的 rebind（会断有线局域网几秒），eth0 的动手路径只在沙箱里测过。
- 没有在真故障里验证自动判定：这个故障发生过一次，复现不了。

改脚本前先跑沙箱：

```sh
K=~/.ssh/r3mini_ed25519
ssh -i $K root@192.168.0.242 'mkdir -p /tmp/r3mini-t'
scp -O -i $K scripts/router/r3mini-phy-guard scripts/router/test-phy-guard.sh root@192.168.0.242:/tmp/r3mini-t/
ssh -i $K root@192.168.0.242 'sh /tmp/r3mini-t/test-phy-guard.sh /tmp/r3mini-t/r3mini-phy-guard'
```

## 五、回滚

```sh
/usr/sbin/r3mini-phy-guard uninstall
rm -f /usr/sbin/r3mini-phy-guard
```

## 六、已知限制

1. **它是兜底，不是根治。** MCU 为什么卡死不知道；脚本只把恢复从「人发现 + 手动操作」缩短到 2–3 分钟自动完成。
2. **有线 WAN 卡死时不会自动切热点。** `carrier` 一直是 1，默认路由不会变。「优先使用」是有线 WAN 时，卡死到恢复之间（约 2–3 分钟）会断网。
3. **PPPoE 拨号时认不出 eth1 卡死。** 主动探测要 ping eth1 上的网关；PPPoE 的默认路由在拨号接口上，脚本拿不到网关，收包停了只会记成 `IDLE`。口子起不来（attach）那种情况照样能恢复。
4. **eth0 的恢复只看链路。** 重新绑定后 PHY 接回、有载波就算成功，不确认真的收到包，所以 eth0 的动手间隔不会翻倍。
5. **eth0 判定依赖网线邻居。** 网桥表里的邻居 5 分钟没说话就过期；卡死后 5 分钟内脚本能判出来，之后就当作空闲。
6. **上级设备挂了也会触发。** 上级交换口还亮着但不转发时，eth1 同样收不到包，脚本会 rebind，结果是 `RESULT … FAILED`，之后按翻倍间隔重试，每次会让 OpenClash 重载一次防火墙。
7. **重新绑定期间不能有别人把口子 up。** 有报告称 mtk_eth_soc 上 PHY 驱动 unbind 与 `ip link set … up` 撞车会让内核出错（[netdev 补丁说明](https://lore.kernel.org/netdev/20261009180551.1234107-1-f@lex.la/)）。脚本先 down 再 unbind/bind，bind 里下载固件约 2.5 秒。12-16 查过 `.242` 上除了 netifd 没有脚本会 up eth1 或 wan；演练时内核日志在 down 和脚本自己的 up 之间没有别的接入。以后加会 `ifup wan` 或 `ip link set eth1 up` 的脚本时要避开这个窗口。
