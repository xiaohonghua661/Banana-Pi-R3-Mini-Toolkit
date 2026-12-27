# AI 分组看门狗与家宽校验
更新时间：2026-12-17 +08:00。适用于源机 `192.168.0.242` 的 `🤖 AI` 组看门狗 `/usr/sbin/r3mini-ai-watchdog`（仓库 `scripts/router/r3mini-ai-watchdog`）；MESL 看门狗不在此范围。
## 硬规则
- 当前节点连续 2 次测不通才动；当前节点健康时不动它。
- 只在当前所选地区的家宽节点里换。地区取 AI 组节点名第二段：`🇨🇳 台湾 07 家宽` → `台湾`，`🇺🇸 美国 12 家宽` → `美国`。
- 候选节点名必须含「家宽」且属同一地区。
- 候选须实测通过 `https://ip.net.coffee/claude/` 同款判定：① 经该候选请求 `https://claude.ai/cdn-cgi/trace`，取 `ip=` 字段值；② 请求 `https://ip.net.coffee/api/iprisk/<IP>`，要求 `isResidential: true` 且 `is_datacenter: false`，`countryCode` 等于当前地区的国家码。
- 校验不过、缺少校验条件（无 `/etc/openclash/core/clash_meta` 或运行 YAML）、没有合格候选：保持原样，不切换。
- 绝不切到机房节点、跨地区节点、`MESL`/`Fallback`/`Auto` 等组或香港节点。
- 用户手动选了非家宽节点但节点能通时，看门狗不会主动改。

地区→国家码（Ruby 内嵌映射）：香港 hk、新加坡 sg、台湾 tw、澳门 mo、菲律宾 ph、马来西亚 my、泰国 th、越南 vn、蒙古国 mn、澳大利亚 au、新西兰 nz、日本 jp、韩国 kr、美国 us、加拿大 ca、墨西哥 mx、阿根廷 ar、乌拉圭 uy、厄瓜多尔 ec、德国 de、英国 gb、法国 fr、捷克 cz、土耳其 tr、哈萨克 kz、巴林 bh、埃塞俄比亚 et。
## 实现要点
- 候选初筛：控制器 `GET /proxies/<节点>/delay?url=https://api.anthropic.com/`，延迟 ≤ 2500 ms 才进入家宽校验。
- 家宽校验：在 `/tmp/r3mini-ai-watchdog/probe/` 生成只含该候选的临时配置，启动隔离的 `clash_meta`（`mixed-port` 从 17890 起找空闲的 127.0.0.1 端口，以 gid 65534 运行以绕过 OpenClash 透明代理），经它请求 `claude.ai/cdn-cgi/trace` 与 `ip.net.coffee/api/iprisk/<IP>`，测完杀进程、删临时目录；生产分组不参与校验期间的路由。
- 核心监听约 2 秒启动延迟：先等真正监听（最多 12 秒）再发请求。
- 切换用 `PUT /proxies/🤖 AI`，回读 `now` 等于目标节点才成功。
- 日志写 `/mnt/mmcblk0p6/ai-watchdog/watch.log`，格式：`PASS ... OK ip=... countryCode=tw isResidential=true is_datacenter=false`、`REJECT ...`、`NONE ...`、`SWITCH ... 同地区家宽校验通过`；`dry-run` 只打印，不写日志、不写 state。
## 命令
```sh
/usr/sbin/r3mini-ai-watchdog status
/usr/sbin/r3mini-ai-watchdog dry-run                       # 当前节点健康时只测当前
R3AW_FORCE_FAIL=1 /usr/sbin/r3mini-ai-watchdog dry-run    # 强制按“当前节点失败”演练候选，不切换
R3AW_RUN=/tmp/r3mini-ai-watchdog-dry R3AW_FORCE_FAIL=1 /usr/sbin/r3mini-ai-watchdog dry-run
```
计划任务：`* * * * * /usr/sbin/r3mini-ai-watchdog run >/dev/null 2>&1 #r3mini-ai-watchdog`。
## 安装
把仓库 `scripts/router/r3mini-ai-watchdog` 传到路由器 `/usr/sbin/`，`chmod 755`，再执行：
```sh
/usr/sbin/r3mini-ai-watchdog dry-run      # 先看判断，不切换
/usr/sbin/r3mini-ai-watchdog install      # 加计划任务并通知 crond 重读，每分钟一轮；重复执行只有一行
/usr/sbin/r3mini-ai-watchdog uninstall    # 删计划任务和状态
```
组名 `🤖 AI` 写死在脚本的 `GROUP` 里，你的组名不同就改它。没有自动化测试脚本。2026-12-26 在 `/tmp` 沙箱里验过安装两次只写一行、卸载后别的计划任务还在，`dry-run` 正常。
## 实测（2026-12-17，IP 已换成示例地址）
强制失败演练（`dry-run`，state 前后逐字节相同，未切分组）：
```text
DEAD 🇨🇳 台湾 07 家宽 连续 2 次不通，只在同地区（台湾）家宽里找候选
PASS 🇨🇳 台湾 05 家宽 OK ip=198.51.100.5 countryCode=tw isResidential=true is_datacenter=false
WOULD_SWITCH 🇨🇳 台湾 07 家宽 -> 🇨🇳 台湾 05 家宽 455ms tried=1
```
同机 `verify_node` 直接测试（不切成生产分组）：
```text
🇨🇳 台湾 07 家宽（当前所选）→ OK ip=198.51.100.7 countryCode=tw isResidential=true is_datacenter=false
🇨🇳 台湾 05 家宽 → OK ip=198.51.100.5 countryCode=tw isResidential=true is_datacenter=false
🇨🇳 台湾 01 [0.3X] → REJECT 非家宽或无法确认非机房 ip=198.51.100.1 isResidential=0 is_datacenter_false=0
🇺🇸 美国 12 家宽 按台湾地区校验 → REJECT 非家宽或无法确认非机房 ip=203.0.113.12 isResidential=0 is_datacenter_false=1
```
## 已知限制
- 当前 AI 组节点名必须能解析出地区（第二段），否则记录 `SKIP 当前节点地区无法识别` 并保持原样。
- 校验用隔离核心逐节点进行，只在实际需要切换的轮次执行；只在当前节点连续失败后校验候选，当前节点健康时不会因手动选了非家宽节点而强制改。
- 校验判定来自 `ip.net.coffee/api/iprisk` 的字段，与 `https://ip.net.coffee/claude/` 页面 JS 使用的 `isResidential` 一致，不是渲染页面截图。
## 回滚
执行上面的 `uninstall`，再 `rm -f /usr/sbin/r3mini-ai-watchdog`。
