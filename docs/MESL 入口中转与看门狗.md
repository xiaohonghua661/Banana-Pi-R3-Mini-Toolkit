# MESL 入口中转与看门狗

MESL 是作者用的一份机场订阅，OpenClash 里对应名为 `MESL` 的代理组。本文讲三件配合使用的东西：

| 组件 | 管什么 |
|---|---|
| `r3mini-node-dns` | 入口域名解析到坏 IP 时，钉住能连上的 IP。见 [node-dns-guard/README.md](../node-dns-guard/README.md) |
| `r3mini-mesl-relay` | 直连入口不通时，把节点入口换成节点商的中转主机 |
| `r3mini-mesl-watchdog` | 当前节点不通时自动换节点，恢复后切回你选的那个 |

**用之前先看：** `r3mini-mesl-relay` 和 `r3mini-mesl-watchdog` 只认名为 `MESL` 的代理组，组名写死在脚本里（`MESL_GROUP` 和 `/proxies/MESL`），你的组名不同就要改脚本。看门狗按节点名认地区，名字要像 `🇺🇸 美国 12 家宽` 这样：旗帜、空格、中文地区名、其余部分。

文中 IP 和 `example.com` 域名是示例。

## 一、为什么要这三件

2026-11-26、11-27、12-07 出过三次国外网站全断：

1. MESL 停在一个美国节点上，它的入口 IP 整批失效，连不上了。
2. 运行配置的国外 DNS 走 MESL 组（`https://1.1.1.1/dns-query#MESL`）。节点一死，国外域名全解析不了，看起来像 DNS 坏了。

节点死 → DNS 死 → 找不到可用入口，自己恢复不了。处置办法是换到中转入口，并让看门狗自动换节点。

## 二、中转入口（r3mini-mesl-relay）

同一份订阅的旧副本里，节点入口是节点商的中转主机，每个节点一个端口、一个 SNI；后来的订阅只给直连入口。脚本把旧副本里的中转入口存成对照表，OpenClash 每次生成运行配置时按节点名换上去。

| 路径 | 作用 |
|---|---|
| `/usr/sbin/r3mini-mesl-relay`（仓库 `mesl-relay/router/usr/sbin/`） | `build-map` 建对照表、`hook` 换入口、`status` 查看、`on` / `off` 开关，`help` 看全部用法 |
| `/etc/r3mini-mesl-relay/map.yaml` | 节点名 → 中转 server、port、sni，不含密码 |
| `/etc/openclash/custom/openclash_custom_overwrite.sh` 的 `R3MINI-MESL-RELAY` 段（仓库 `mesl-relay/hook-block.sh`） | OpenClash 每次生成运行配置时调用 `hook` |

`hook` 只处理含 `MESL` 组的配置。换入口前先解析每个中转主机，直连测 2 个端口，不通的主机上的节点保持原入口。

运行配置里没有节点商的 https DoH 时，`hook` 直接跳过（`skip reason=no_doh`）。有的话，解析中转主机的顺序是：先看 `/etc/hosts`（`r3mini-node-dns` 钉的 IP 在这里），没有再查节点商的 DoH；DoH 的主机名依次用 `119.29.29.29`、`114.114.114.114`、`223.5.5.5`、本机 dnsmasq 解析。早先的版本只问 `223.5.5.5`，它连不上时，OpenClash 一重启所有中转都会被判成不通：

```text
MESL_RELAY skip reason=all_hosts_down hosts=relay-a.example.com:-:down,relay-b.example.com:-:down
```

正常时：

```text
MESL_RELAY applied=171 mapped=171 nodes=172 hosts=relay-a.example.com:198.51.100.20:ok,relay-b.example.com:198.51.100.21:ok
```

### 安装

1. 把 `mesl-relay/router/usr/sbin/r3mini-mesl-relay` 传到路由器 `/usr/sbin/`，`chmod 755`。
2. 建对照表。两份订阅里同名、同类型、入口不同的节点才会记下来：

   ```sh
   /usr/sbin/r3mini-mesl-relay build-map /etc/openclash/config/<带中转入口的旧副本>.yaml   # 输出 MAP_OK
   ```

3. 备份 `/etc/openclash/custom/openclash_custom_overwrite.sh`，把 `mesl-relay/hook-block.sh` 的内容贴进去，放在文件末尾的 `exit 0` 之前。
4. 重启 OpenClash 后生效（会断网几十秒），用 `/usr/sbin/r3mini-mesl-relay status` 看有多少节点走中转。

临时停用：`r3mini-mesl-relay off`，下次生成运行配置时生效。卸载：从覆写脚本里删掉 `# BEGIN R3MINI-MESL-RELAY` 到 `# END R3MINI-MESL-RELAY`，再 `rm -rf /usr/sbin/r3mini-mesl-relay /etc/r3mini-mesl-relay`，重启 OpenClash。

### 不重启 OpenClash，手动换入口

用 `scripts/router/apply-relay.rb`。它跳过连通检查，直接按对照表改 `server`、`port`、`sni`，密码等字段不动。先传到路由器 `/tmp`，再在路由器上执行：

```sh
RT=/etc/openclash/$(basename "$(uci -q get openclash.config.config_path)")
cp -p "$RT" /tmp/runtime.bak
ruby /tmp/apply-relay.rb "$RT" /etc/r3mini-mesl-relay/map.yaml     # 输出 APPLIED changed=<节点数> skipped=<类型不同的>

# 热重载，输出 204 就是成功
S=$(uci -q get openclash.config.dashboard_password); P=$(uci -q get openclash.config.cn_port)
curl -s -o /dev/null -w '%{http_code}\n' -X PUT -H "Authorization: Bearer $S" -H 'Content-Type: application/json' \
  "http://127.0.0.1:$P/configs?force=true" -d "{\"path\":\"$RT\"}"
```

退回：`cp -p /tmp/runtime.bak "$RT"`，再热重载一次。

### 测试

`mesl-relay/test_router.sh` 在路由器 `/tmp/mesl-relay-t` 里跑，用法写在文件开头。需要一份带中转入口的旧副本（`SNAP`）；当前订阅已经是中转入口时，再用 `BASE` 指定一份只有直连入口的副本。2026-12-26 实测 `pass=18 fail=0`；同样条件下旧版是 `pass=14 fail=4`，中转全判成不通。

## 三、看门狗（r3mini-mesl-watchdog）

每分钟测一次 MESL 当前节点。你手动选的节点是「首选」，看门狗临时换上去的叫「替补」。

- **换节点：** 当前节点测一次不通，隔 2 秒再测；两次都不通算一次失败。连续 2 次失败，就按下面的顺序找第一个 2000 ms 以内的节点：
  1. 首选（当前在替补上时）；
  2. 首选同地区的节点，家宽优先，最多 3 个；
  3. 日本、新加坡、台湾、韩国、英国、美国各 1 个，家宽优先；
  4. 香港最多 2 个。香港排最后，因为很多 AI 服务不认香港出口。
- **切回：** 在替补上时每轮也测首选，连续 2 次测通就切回。
- **换更好的替补：** 首选一直不通、替补又不在首选地区时，每 5 轮试最多 4 个更靠前的节点。
- **手动优先：** 你随时在面板里换节点，看门狗就以你换的为新首选。

### 安装

```sh
# 先把 scripts/router/r3mini-mesl-watchdog 传到路由器 /usr/sbin/ 并 chmod 755
/usr/sbin/r3mini-mesl-watchdog dry-run    # 测一轮，只打印要做的事，不切换
/usr/sbin/r3mini-mesl-watchdog install    # 加计划任务，每分钟一轮
/usr/sbin/r3mini-mesl-watchdog status     # 当前节点、首选、替补、失败次数、日志路径
/usr/sbin/r3mini-mesl-watchdog uninstall  # 删计划任务和状态
```

改脚本前先跑沙箱测试（假控制器，只写 `/tmp/r3mw-t`），期望 `TEST_SUMMARY pass=32 fail=0`：

```sh
sh test-mesl-watchdog.sh <要测的 r3mini-mesl-watchdog 路径>
```

### 参数

都是环境变量，写在计划任务那一行的命令前面。手改 `/etc/crontabs/root` 之后要 `/etc/init.d/cron restart`。改了 `R3MW_STATE`、`R3MW_RUN`、`R3MW_LOG` 的话，手动执行 `status`、`uninstall` 时也要带上同样的值，否则看的是默认路径。

| 变量 | 默认值 | 含义 |
|---|---|---|
| `R3MW_FAIL_LIMIT` | 2 | 连续几次不通才换 |
| `R3MW_TIMEOUT` | 5000 | 单节点测速超时（毫秒） |
| `R3MW_GOOD_LIMIT` | 2000 | 候选节点延时上限（毫秒） |
| `R3MW_MAX_CAND` | 12 | 最多试几个候选 |
| `R3MW_RECOVER_LIMIT` | 2 | 首选连续测通几次才切回 |
| `R3MW_RETRY_SLEEP` | 2 | 第一次不通后隔几秒重测 |
| `R3MW_UPGRADE_EVERY` | 5 | 每几轮试一次更靠前的替补 |
| `R3MW_UPGRADE_TRY` | 4 | 每次最多试几个 |
| `R3MW_STATE` | `/etc/r3mini-mesl-watchdog` | 首选、替补等长期状态，值变了才写闪存 |
| `R3MW_RUN` | `/tmp/r3mini-mesl-watchdog` | 锁和计数 |
| `R3MW_LOG` | `/mnt/mmcblk0p6/mesl-watchdog/watch.log` | 日志，超过 512 KB 留最后 200 行。没有这个分区就改成别的路径 |

### 输出

`OK`、`FAIL … x1`、`NONE tried=`、`ERROR http=` 是命令行的输出；`SKIP`、`BADNAME` 只写在日志里；换节点的几种两边都有。

| 输出 | 含义 |
|---|---|
| `OK <节点> 429ms` | 正常 |
| `OK <替补> (standby; home <首选> still down)` | 在替补上，首选还没恢复 |
| `FAIL <节点> x1` | 这一轮不通，还没到换的次数 |
| `SWITCH <旧> -> <新> (…)` | 换到替补 |
| `RETURN <替补> -> <首选> (…)` | 首选恢复，切回 |
| `UPGRADE <旧替补> -> <新替补> (…)` | 换到更靠前的替补 |
| `NONE tried=N` | 候选全不通。多半是入口整批失效或路由器断网：先看 `r3mini-phy-guard status` 和默认路由，再看 `r3mini-node-dns status` |
| `ERROR http=400 now=<节点>` | 控制器拒绝了切换，用 `status` 看当前节点 |
| `BADNAME <节点> 含引号，跳过` | 节点名含 `"` 或 `\`，不处理 |
| `SKIP 控制器没响应或没有 MESL 组` | OpenClash 没起来，或当前配置没有 MESL 组 |

## 四、已知限制

1. **看门狗只管 MESL 组。** AI 组另有 [AI 分组看门狗](AI%20分组看门狗与家宽校验.md)。
2. **对照表会过期。** 节点商改了中转主机的端口，要拿新的副本重新 `build-map`。
3. **整组一起测速，数字会偏高。** 一次测一百多个节点会把延时抬到 1–2 秒，判断单个节点要单独测。
