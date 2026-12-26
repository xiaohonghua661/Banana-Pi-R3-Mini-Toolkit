# 节点入口 DNS 防护（r3mini-node-dns）

订阅里的节点入口多半是域名。节点商的 DNS 时不时给出连不上的 IP，或者公共 DNS 干脆查不到这个域名，节点就会一片超时。这个脚本每分钟查一遍所有来源、逐个 IP 直连测试，把能连上的 IP 钉进路由器的 `/etc/hosts`。OpenClash 内核拨节点前会先看 `/etc/hosts`，所以不用改配置，也不用重启或重载 OpenClash。

适用：ImmortalWrt / OpenWrt + OpenClash（Meta 内核）。作者在 BPI-R3 Mini、ImmortalWrt 24.10.6、OpenClash 0.47.156 上使用。

## 它做什么

计划任务每分钟跑一轮：

1. **读入口。** 从 OpenClash 当前运行配置和本地 `proxy-providers` 文件里取所有节点的入口域名和端口。换订阅、更新订阅后自动跟着变。
2. **收集候选 IP。**
   - 第 1 组：运行配置 `proxy-server-nameserver`、`default-nameserver` 里的明文 DNS，加上内置的 6 个公共 DNS（`223.5.5.5`、`223.6.6.6`、`119.29.29.29`、`114.114.114.114`、`180.76.76.76`、`1.2.4.8`），再加上 `proxy-server-nameserver`、`nameserver`、`fallback` 里域名形式的 DoH（通常是节点商自己的）；
   - 第 2 组：DNSPod HTTPDNS，按移动、联通、电信网段各查一次；
   - 第 3 组：7 天内测通过的 IP。
3. **直连测试。** 绕过 OpenClash，对每个候选做 TCP 连接（每个域名最多测 2 个端口，都要在 3 秒内连上）；没连上的马上再测一次。
4. **钉住。** 域名在 7 天内出现过连不上的 DNS 答案，就进入「受保护」状态，把测通的 IP 写进 `/etc/hosts` 的受管段，最多 4 个。DNS 一直正常的域名不钉。
5. **全都不通时不乱动。** 保留上一次钉的 IP，下一轮有能通的再换。

受管段没变化时不写文件，不会每分钟磨损闪存。段外的内容从不改动。

### 不管的情况

- 入口本身就是 IP 的节点。
- 走 UDP 的节点：`hysteria`、`hysteria2`、`hy2`、`tuic`、`wireguard`、`masque`。
- IPv6 地址。
- 运行配置写了 `dns.use-system-hosts: false`：内核不读 `/etc/hosts`，钉了也没用。报告末尾会带 `WARN_SYSTEM_HOSTS_OFF`。

**TCP 能连上不等于节点能用。** 有的 IP 端口通，却不转发流量，这个脚本看不出来。节点本身坏了要靠测速换节点，可以配合 [MESL 看门狗](../docs/MESL%20入口中转与看门狗.md)。

## 安装

电脑上用 Git Bash，在仓库根目录执行。先把 `ROUTER` 换成你的路由器地址：

```bash
export MSYS_NO_PATHCONV=1
ROUTER=192.168.0.242
R() { ssh -i ~/.ssh/r3mini_ed25519 -o BatchMode=yes root@$ROUTER "$@"; }

# 1. 备份会改的两个文件，打印备份目录
R 'B=/root/node-dns-backup-$(date +%Y%m%d-%H%M%S); mkdir -p $B && cp -p /etc/hosts $B/hosts && cp -p /etc/crontabs/root $B/crontab-root && echo BACKUP_DIR=$B'

# 2. 传到 /tmp，先预演：只打印结论，不改 /etc/hosts
R 'cat > /tmp/r3mini-node-dns.new && chmod 755 /tmp/r3mini-node-dns.new && ruby -c -x /tmp/r3mini-node-dns.new' < node-dns-guard/router/usr/sbin/r3mini-node-dns
R '/tmp/r3mini-node-dns.new dry-run'

# 3. 预演最后一行是 RESULT_OK 再安装
R 'mv /tmp/r3mini-node-dns.new /usr/sbin/r3mini-node-dns && /usr/sbin/r3mini-node-dns install'
```

- 最后一行是 `INSTALL_OK` 就装好了。`INSTALL_INCOMPLETE` 表示计划任务已加、首轮没成功，用 `status` 看原因。
- `/etc/crontabs/root` 不存在时，第 1 步会停在复制那里。先在路由器上 `touch /etc/crontabs/root`。
- 记下第一次安装时打印的备份目录。升级时的备份里已经带着钉的 IP，卸载恢复要用第一次的那份。
- 脚本用 Ruby 写。OpenClash 本来就依赖 Ruby，不用另装。
- 第 2 组候选用到的三个 IP 写在脚本开头的 `ECS_PROBES`，换成你当地移动、联通、电信网段里的任意 IP，查到的结果更贴近你的线路。

**升级：** 重做第 1、2 步，再执行 `R 'mv /tmp/r3mini-node-dns.new /usr/sbin/r3mini-node-dns && /usr/sbin/r3mini-node-dns run'`。计划任务和保护记录不用动。

## 日常使用

在路由器上执行：

```sh
r3mini-node-dns status          # 只读：装没装、上一轮结果、钉了什么、保护到什么时候
r3mini-node-dns dry-run         # 现在跑一轮只看结论
r3mini-node-dns mark <域名>     # 手动保护这个入口域名 7 天
r3mini-node-dns unmark <域名>   # 取消保护
r3mini-node-dns help            # 全部命令、输出格式、错误代码
cat /tmp/r3mini-node-dns/log    # 受管段每次怎么变的（重启后清空）
```

报告里一个域名一行（示例地址）：

```text
node.example.com ports=8443 guarded=yes until=01-02T09:30 pin=198.51.100.20 dead=198.51.100.66 good=198.51.100.20(30ms) answers=198.51.100.66,198.51.100.20
RESULT_OK changed=no pinned=1 domains=1
```

- `pin`：钉在 `/etc/hosts` 里的 IP，按拨号顺序；`-` 是没钉。
- `dead`：这一轮 DNS 给的、连不上的 IP。`good`：测通的候选。`answers`：DNS 给的全部答案。
- 行尾 `ALL_DEAD_KEEP_PREVIOUS`：候选全不通，保留上次钉的。`ALL_DEAD_NO_PIN`：候选全不通，之前也没钉过。

## 出问题时

| 现象 | 处理 |
|---|---|
| `NO_DNS 所有 DNS 都没给出入口 IP…` | 先看路由器自己能不能上网。能上网还一直这样，说明能用的 DNS 都查不到入口域名：检查运行配置的 `proxy-server-nameserver` 有没有节点商的 DoH，没有就更新订阅 |
| `status` 里 `version=4`，外网正常却每轮都是 `NO_DNS` | 旧版的毛病：解析节点商 DoH 的主机名时只问一家 DNS，那一家连不上就全断。升级到 v6 |
| `ALL_DEAD_…` | 入口 IP 全挂了，路由器上没办法，等节点商换 IP，或换别的入口、别的节点 |
| `last_run_age=… STALE` | 计划任务没在跑。`cron=absent` 就重新 `install`；否则 `/etc/init.d/cron restart` |
| `error_kind=CONFIG_UNREADABLE` | OpenClash 正在重写配置时会出现，下一轮自动恢复。连续 5 分钟以上再检查运行配置 |
| `error_kind=HOSTS_BLOCK_BROKEN` | `/etc/hosts` 里受管段的首尾标记不成对，多半是手改过。先备份，用 `grep -n R3MINI-NODE-DNS /etc/hosts` 找到标记，按行号删掉标记行和它们之间的 `IP<Tab>域名` 行，下一轮会重建 |

其他 `error_kind` 的含义和退出码见 `r3mini-node-dns help`。

## 卸载

```sh
/usr/sbin/r3mini-node-dns uninstall && rm -f /usr/sbin/r3mini-node-dns
```

成功时输出 `UNINSTALL_OK`，受管段、计划任务和保护记录一起删掉，`/etc/hosts` 其余内容不变。之后节点入口回到普通 DNS 解析。

`uninstall` 报错跑不完时，用安装第 1 步的备份恢复：

```sh
B=/root/node-dns-backup-<第一次安装时打印的时间>
rm -rf /etc/r3mini-node-dns            # 没有这个目录，计划任务就什么都不做
sleep 60                               # 等正在跑的那一轮结束
cp -p $B/hosts /etc/hosts
sed -i '/#r3mini-node-dns/d' /etc/crontabs/root && echo root >> /etc/crontabs/cron.update
rm -rf /tmp/r3mini-node-dns /usr/sbin/r3mini-node-dns
```

备份之后你自己改过 `/etc/hosts` 的话，不要整份覆盖，只删受管段。

## 测试

三个脚本都在路由器上跑，前两个只写 `/tmp`，不碰 `/etc/hosts`、计划任务和保护记录。沿用「安装」里的 `R`：

```bash
R 'mkdir -p /tmp/nedns-t && cat > /tmp/nedns-t/r3mini-node-dns && chmod 755 /tmp/nedns-t/r3mini-node-dns' < node-dns-guard/router/usr/sbin/r3mini-node-dns
R 'cat > /tmp/test_offline.sh && sh /tmp/test_offline.sh /tmp/nedns-t/r3mini-node-dns; rm -f /tmp/test_offline.sh' < node-dns-guard/test_offline.sh
R 'sh -s' < node-dns-guard/test_router.sh
R 'sh -s' < node-dns-guard/selftest_system_hosts.sh
```

| 脚本 | 测什么 | v6 实测（2026-12-26） |
|---|---|---|
| `test_offline.sh` | 用假 DNS、假 DoH，不联网：DNS 部分或全部连不上、恢复、DoH 主机名解析到内网或错误的 IP | `pass=12 fail=0`，约 5 秒 |
| `test_router.sh` | 用你当前的运行配置和真实 DNS：钉住、换订阅、锁、安装卸载、各种坏情况。运行配置里要有至少两个 TCP 类节点的入口域名 | `pass=44 fail=0`，约 3 分钟；有一项因为域名只有一个可用 IP 打印 `SKIP` |
| `selftest_system_hosts.sh` | 起一个临时内核，证明内核拨节点会读 `/etc/hosts`。会往真的 `/etc/hosts` 临时加一行，结束时删掉并核对 | 2026-11-24 通过（`SELFTEST_OK`），v6 没有重跑 |
