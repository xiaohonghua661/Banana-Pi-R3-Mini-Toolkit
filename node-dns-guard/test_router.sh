#!/bin/sh
# 在路由器上跑 r3mini-node-dns 的沙箱测试：只写 /tmp/nedns-t，不碰 /etc/hosts、crontab、/etc/r3mini-node-dns。
# 会真的查 DNS、直连测节点端口（gid 65534），读当前 OpenClash 运行配置。
# 电脑上（Git Bash，仓库根目录，先按 README「安装」定义好 R）：
#   R 'mkdir -p /tmp/nedns-t && cat > /tmp/nedns-t/r3mini-node-dns && chmod 755 /tmp/nedns-t/r3mini-node-dns' < node-dns-guard/router/usr/sbin/r3mini-node-dns
#   R 'sh -s' < node-dns-guard/test_router.sh
# 最后一行 TEST_SUMMARY pass=<n> fail=<n>；fail=0 才算过。KEEP=1 时保留 /tmp/nedns-t 便于排查。
# 被测的两个入口域名从当前运行配置里自动取（要至少有两个 TCP 类节点的入口域名，且此刻连得上）。
# 固定结果、不联网的测试另见 test_offline.sh。
set -u
T=/tmp/nedns-t
G=$T/r3mini-node-dns
[ -x "$G" ] || { echo "缺 $G，先把脚本传上来"; exit 2; }
export R3NDNS_HOSTS=$T/hosts R3NDNS_STATE=$T/state R3NDNS_RUN=$T/run R3NDNS_CRONTAB_FILE=$T/crontab
unset R3NDNS_CONFIG
rm -rf "$T/state" "$T/run" "$T/hosts" "$T/crontab" "$T/crontab.orig" "$T/dns.part" "$T"/*.yaml "$T/base" "$T"/out* "$T"/b? "$T/err"
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "PASS $1"; }
ng() { fail=$((fail + 1)); echo "FAIL $1"; }
d() { ruby -e 'Process.groups=[65534]; Process::Sys.setgid(65534); exec(*ARGV)' "$@"; }
reach() { d curl -s -o /dev/null --connect-timeout 3 -m 4 -k -w '%{time_connect}' "https://$1:$2/" | awk '{exit !($1 > 0)}'; }
block() { sed -n '/^# BEGIN R3MINI-NODE-DNS/,/^# END R3MINI-NODE-DNS/p' "$T/hosts"; }
base() { sed '/^# BEGIN R3MINI-NODE-DNS/,/^# END R3MINI-NODE-DNS/d' "$T/hosts"; }
sum() { sha256sum "$1" | cut -d' ' -f1; }
meta() { ls -ln --full-time "$1" | awk '{print $1, $3, $4, $6, $7}'; }

# D1:P1、D2:P2 是运行配置里头两个 TCP 类节点入口域名；$T/dns.part 是运行配置里解析入口用的 DNS，假配置照抄
RT=/etc/openclash/$(basename "$(uci -q get openclash.config.config_path)")
set -- $(ruby -ryaml -e '
c = YAML.load_file(ARGV[0], aliases: true)
t = {}
Array(c["proxies"]).each do |p|
  next unless p["server"].to_s =~ /[a-z]/i && p["server"].to_s.include?(".")
  next if %w[hysteria hysteria2 hy2 tuic wireguard masque].include?(p["type"].to_s.downcase)
  t[p["server"].to_s.downcase] ||= p["port"]
end
puts t.sort.first(2).flatten
ns = c["dns"].to_h.values_at("proxy-server-nameserver", "nameserver").flatten.compact.reject { |x| x.include?("#") }
File.write(ARGV[1], "dns:\n  proxy-server-nameserver: #{(ns + %w[223.5.5.5 119.29.29.29]).uniq.inspect}\n")' "$RT" "$T/dns.part")
[ $# -eq 4 ] || { echo "运行配置里 TCP 类节点的入口域名不到两个，没法测"; exit 2; }
D1=$1 P1=$2 D2=$3 P2=$4
port_of() { [ "$1" = "$D2" ] && echo "$P2" || echo "$P1"; }

# 沙箱起点：真实 /etc/hosts、crontab 去掉正式守护自己的受管段和那一行（正式环境装好后它们就在里面）
sed '/^# BEGIN R3MINI-NODE-DNS/,/^# END R3MINI-NODE-DNS/d' /etc/hosts > "$T/hosts"
printf '10.9.8.7 user-line.example # 用户自己的行，必须保留\n' >> "$T/hosts"; chmod 664 "$T/hosts"
cp "$T/hosts" "$T/base"
{ grep -v '#r3mini-node-dns$' /etc/crontabs/root 2>/dev/null || :; } > "$T/crontab"
cp "$T/crontab" "$T/crontab.orig"

echo "== T0 help、命令写错、没装时 run 什么都不做"
"$G" help | grep -q 'NOT_INSTALLED' && ok help || ng help
"$G" bogus >/dev/null 2>"$T/err"; rc=$?
[ $rc -eq 2 ] && grep -q 'error_kind=USAGE' "$T/err" && ok usage-error || ng "usage-error rc=$rc"
"$G" run > "$T/out0" 2>&1; rc=$?
[ $rc -eq 0 ] && grep -q '^NOT_INSTALLED' "$T/out0" && cmp -s "$T/hosts" "$T/base" && [ ! -e "$T/run" ] && ok not-installed || ng "not-installed rc=$rc"
mkdir -p "$T/state"
# 用 mark 预置保护，"钉住"相关的断言就不依赖节点商此刻是否给坏答案；自动发现坏答案在 T5a 用必定不通的端口单独测
"$G" mark "$D1" > /dev/null; "$G" mark "$D2" > /dev/null

echo "== T1 真实运行配置跑一轮"
"$G" run > "$T/out1" 2>&1; rc=$?
cat "$T/out1"
[ $rc -eq 0 ] && tail -n 1 "$T/out1" | grep -q '^RESULT_OK' && ok run-real || ng "run-real rc=$rc"
block > "$T/b1"
[ -s "$T/b1" ] && ok block-written || ng block-written
bad=0
grep -v '^#' "$T/b1" > "$T/b2"
while read -r ip dom; do reach "$ip" "$(port_of "$dom")" </dev/null || { bad=1; echo "  $dom 钉的 $ip 复测不通"; }; done < "$T/b2"
[ $bad -eq 0 ] && ok pinned-reachable || ng pinned-reachable
grep -qF "$D1" "$T/b1" && ok d1-pinned || ng d1-pinned
grep -q 'guarded=yes until=' "$T/out1" && ok until-field || ng until-field
bad=0
for x in $(sed -n 's/.* dead=\([^ ]*\) .*/\1/p' "$T/out1" | tr ',' ' '); do grep -q "^$x[[:space:]]" "$T/b1" && { bad=1; echo "  连不上的 $x 被钉了"; }; done
[ $bad -eq 0 ] && ok dead-not-pinned || ng dead-not-pinned
base > "$T/b0"; cmp -s "$T/b0" "$T/base" && ok base-preserved || ng base-preserved
[ "$(meta "$T/hosts" | cut -d' ' -f1-3)" = "-rw-rw-r-- 0 0" ] && ok mode-owner || ng "mode-owner $(meta "$T/hosts")"
[ -s "$T/run/last" ] && [ -f "$T/state/seen" ] && ok state-files || ng state-files
ls -ln "$T/state" | awk 'NR > 1 && ($3 != 0 || $4 != 0) {exit 1}' && ok state-owner-root || ng state-owner-root

echo "== T2 再跑一轮，结果不变时不重写"
h1=$(sum "$T/hosts"); m1=$(meta "$T/hosts")
sleep 1
"$G" run > "$T/out2" 2>&1
h2=$(sum "$T/hosts"); m2=$(meta "$T/hosts")
if [ "$h1" = "$h2" ] && [ "$m1" = "$m2" ]; then ok idempotent; else ng idempotent; cat "$T/out2"; fi
tail -n 1 "$T/out2" | grep -q 'changed=no' && ok changed-no || ng changed-no

echo "== T2b 已钉且仍测得通的 IP 保持原顺序（把第一个域名的钉倒过来再跑一轮）"
ips=$(awk -v d="$D1" '$2 == d {print $1}' "$T/hosts" | tr '\n' ' ')
if [ "$(echo $ips | wc -w)" -ge 2 ]; then
  awk -v d="$D1" '$2 == d {j[++n] = $0; next} /^# END R3MINI-NODE-DNS/ {for (i = n; i >= 1; i--) print j[i]} {print}' "$T/hosts" > "$T/hosts.rev"
  cat "$T/hosts.rev" > "$T/hosts"
  rev=$(awk -v d="$D1" '$2 == d {print $1}' "$T/hosts" | tr '\n' ' ')
  "$G" run > "$T/out2b" 2>&1
  after=$(awk -v d="$D1" '$2 == d {print $1}' "$T/hosts" | tr '\n' ' ')
  ruby -e 'rev = ARGV[0].split; after = ARGV[1].split; kept = rev & after; exit(!kept.empty? && after.first(kept.size) == kept ? 0 : 1)' "$rev" "$after" \
    && ok "pin-order-kept ($rev -> $after)" || { ng "pin-order-kept ($rev -> $after)"; cat "$T/out2b"; }
else
  echo "SKIP pin-order-kept：$D1 这时只有 ${ips:-0 个} 钉，没法测顺序"
fi

echo "== T3 换订阅：健康域名不钉、UDP 类型和 IP 入口不管、读 provider 文件"
cat > "$T/prov.yaml" <<EOF
proxies:
  - {name: p, type: anytls, server: $D2, port: $P2}
EOF
cat > "$T/fake1.yaml" <<EOF
proxy-providers:
  p1: {type: file, path: $T/prov.yaml}
proxies:
  - {name: a, type: anytls, server: $D1, port: $P1}
  - {name: b, type: trojan, server: www.baidu.com, port: 443}
  - {name: c, type: hysteria2, server: udp-only.example.com, port: 8443}
  - {name: e, type: socks5, server: 127.0.0.1, port: 17896}
EOF
cat "$T/dns.part" >> "$T/fake1.yaml"
R3NDNS_CONFIG=$T/fake1.yaml "$G" run > "$T/out3" 2>&1; rc=$?
cat "$T/out3"
block > "$T/b3"
[ $rc -eq 0 ] && grep -qF "$D1" "$T/b3" && ok fake-d1-pinned || ng fake-d1-pinned
grep -qF "$D2" "$T/b3" && ok provider-node-pinned || ng provider-node-pinned
grep -q 'www.baidu.com' "$T/b3" && ng healthy-not-pinned || ok healthy-not-pinned
grep -q 'udp-only' "$T/out3" "$T/b3" && ng udp-type-skipped || ok udp-type-skipped
grep -q 'domains=3' "$T/out3" && ok three-domains || ng three-domains
echo "-- 只改 provider 文件、主配置不动，下一轮要跟着变"
sleep 1
cat > "$T/prov.yaml" <<'EOF'
proxies:
  - {name: p, type: anytls, server: www.qq.com, port: 443}
EOF
R3NDNS_CONFIG=$T/fake1.yaml "$G" run > "$T/out3b" 2>&1
grep -q '^www.qq.com ' "$T/out3b" && ! grep -qF "$D2" "$T/out3b" && ok provider-change-followed || { ng provider-change-followed; cat "$T/out3b"; }

echo "== T4 换成没有这些域名的订阅：受管段整段删掉"
cat > "$T/fake2.yaml" <<'EOF'
proxies:
  - {name: b, type: trojan, server: www.baidu.com, port: 443}
EOF
R3NDNS_CONFIG=$T/fake2.yaml "$G" run > "$T/out4" 2>&1
cmp -s "$T/hosts" "$T/base" && ok block-removed || { ng block-removed; cat "$T/out4"; }

echo "== T5 候选全都不通：有上次的就保留，没有就不钉"
cat > "$T/fake3.yaml" <<EOF
proxies:
  - {name: a, type: anytls, server: $D1, port: 9}
EOF
cat "$T/dns.part" >> "$T/fake3.yaml"
R3NDNS_CONFIG=$T/fake3.yaml "$G" run > "$T/out5a" 2>&1
grep -q 'ALL_DEAD_NO_PIN' "$T/out5a" && cmp -s "$T/hosts" "$T/base" && ok all-dead-no-pin || { ng all-dead-no-pin; cat "$T/out5a"; }
echo "-- 没 mark 过的域名，DNS 答案全连不上（端口 9）时自动受保护"
cat > "$T/fake4.yaml" <<'EOF'
proxies:
  - {name: z, type: trojan, server: www.baidu.com, port: 9}
EOF
R3NDNS_CONFIG=$T/fake4.yaml "$G" run > "$T/out5c" 2>&1
grep -q '^www.baidu.com ports=9 guarded=yes until=' "$T/out5c" && grep -q '^www.baidu.com ' "$T/state/flaky" && ok auto-flag || { ng auto-flag; cat "$T/out5c"; }
printf '# BEGIN R3MINI-NODE-DNS (managed by /usr/sbin/r3mini-node-dns, do not edit)\n203.0.113.9\t%s\n# END R3MINI-NODE-DNS\n' "$D1" >> "$T/hosts"
R3NDNS_CONFIG=$T/fake3.yaml "$G" run > "$T/out5" 2>&1
grep -q 'ALL_DEAD_KEEP_PREVIOUS' "$T/out5" && grep -q "^203.0.113.9[[:space:]]$D1" "$T/hosts" && ok keep-previous || { ng keep-previous; cat "$T/out5"; }

echo "== T6 受管段首尾不成对：不动文件，报错进 status"
cp "$T/base" "$T/hosts"
printf '# BEGIN R3MINI-NODE-DNS (managed by /usr/sbin/r3mini-node-dns, do not edit)\n1.2.3.4\tx.example\n10.1.1.1 after-begin.example\n' >> "$T/hosts"
cp "$T/hosts" "$T/broken"
"$G" run > /dev/null 2>"$T/err"; rc=$?
[ $rc -eq 4 ] && grep -q 'error_kind=HOSTS_BLOCK_BROKEN' "$T/err" && cmp -s "$T/hosts" "$T/broken" && ok broken-block-untouched || { ng "broken-block-untouched rc=$rc"; cat "$T/err"; }
"$G" status > "$T/out6" 2>&1
grep -q '^hosts_block=BROKEN' "$T/out6" && grep -q 'error_kind=HOSTS_BLOCK_BROKEN' "$T/out6" && ok broken-in-status || { ng broken-in-status; cat "$T/out6"; }
cp "$T/base" "$T/hosts"

echo "== T7 运行配置坏了：报错、不动文件、status 看得到"
printf 'proxies: [\n  - {name: a\n' > "$T/bad.yaml"
R3NDNS_CONFIG=$T/bad.yaml "$G" run > /dev/null 2>"$T/err"; rc=$?
[ $rc -eq 3 ] && grep -q 'error_kind=CONFIG_UNREADABLE' "$T/err" && cmp -s "$T/hosts" "$T/base" && ok bad-config || { ng "bad-config rc=$rc"; cat "$T/err"; }
"$G" status > "$T/out7" 2>&1
grep -q 'ERROR' "$T/out7" && grep -q 'error_kind=CONFIG_UNREADABLE' "$T/out7" && ! grep -q STALE "$T/out7" && ok error-in-status || { ng error-in-status; cat "$T/out7"; }

echo "== T8 install / status / mark / unmark / uninstall（计划任务写到沙箱文件）"
rm -rf "$T/state"
"$G" install > "$T/out8" 2>&1; rc=$?
[ $rc -eq 0 ] && tail -n 1 "$T/out8" | grep -q '^INSTALL_OK' && ok install || { ng "install rc=$rc"; cat "$T/out8"; }
"$G" install > /dev/null 2>&1
[ "$(grep -c '#r3mini-node-dns$' "$T/crontab")" = 1 ] && ok cron-once || ng cron-once
grep -v '#r3mini-node-dns$' "$T/crontab" | cmp -s - "$T/crontab.orig" && ok cron-others-kept || ng cron-others-kept
"$G" status > "$T/out9" 2>&1
grep -q '^installed=yes' "$T/out9" && grep -q '^cron=installed' "$T/out9" && grep -q '^hosts_block=' "$T/out9" && grep -q '^guarded_until=' "$T/out9" && ok status || { ng status; cat "$T/out9"; }
"$G" mark Example.COM. > "$T/out10" && grep -q '^example.com ' "$T/state/flaky" && grep -q '^MARKED example.com' "$T/out10" && grep -q '注意' "$T/out10" && ok mark || { ng mark; cat "$T/out10"; }
"$G" unmark example.com > /dev/null && ! grep -q '^example.com ' "$T/state/flaky" && ok unmark || ng unmark
"$G" mark 1.2.3.4 > /dev/null 2>"$T/err"; [ $? -eq 2 ] && grep -q BAD_DOMAIN "$T/err" && ok mark-bad || ng mark-bad
"$G" uninstall > "$T/out11" 2>&1
grep -q UNINSTALL_OK "$T/out11" && cmp -s "$T/crontab" "$T/crontab.orig" && cmp -s "$T/hosts" "$T/base" && [ ! -e "$T/state" ] && [ ! -e "$T/run" ] && ok uninstall || { ng uninstall; cat "$T/out11"; }
"$G" run > "$T/out12" 2>&1
grep -q '^NOT_INSTALLED' "$T/out12" && cmp -s "$T/hosts" "$T/base" && [ ! -e "$T/run" ] && ok straggler-run-noop || ng straggler-run-noop
echo "-- 首轮失败时不报 INSTALL_OK"
R3NDNS_CONFIG=$T/bad.yaml "$G" install > "$T/out13" 2>&1; rc=$?
[ $rc -eq 5 ] && tail -n 1 "$T/out13" | grep -q '^INSTALL_INCOMPLETE' && ok install-incomplete || { ng "install-incomplete rc=$rc"; cat "$T/out13"; }
"$G" uninstall > /dev/null 2>&1

echo "== T9 锁：run 跳过；dry-run 不占锁"
mkdir -p "$T/state" "$T/run/lock"
"$G" run > "$T/out14" 2>&1; rc=$?
[ $rc -eq 0 ] && grep -q '^LOCKED' "$T/out14" && cmp -s "$T/hosts" "$T/base" && ok locked || ng "locked rc=$rc"
"$G" dry-run > "$T/out15" 2>&1
tail -n 1 "$T/out15" | grep -q '^RESULT_OK' && ok dry-run-ignores-lock || { ng dry-run-ignores-lock; cat "$T/out15"; }
rmdir "$T/run/lock"

echo "== T10 dry-run 不写 hosts，也不建状态目录"
cp "$T/base" "$T/hosts"; rm -rf "$T/state" "$T/run"
"$G" dry-run > "$T/out16" 2>&1
cmp -s "$T/hosts" "$T/base" && [ ! -e "$T/state" ] && tail -n 1 "$T/out16" | grep -q '^RESULT_OK' && ok dry-run || { ng dry-run; cat "$T/out16"; }

echo "== T11 这一轮跑到一半锁被接管：什么都不写（LOCK_LOST）"
cp "$T/base" "$T/hosts"; rm -rf "$T/run"; mkdir -p "$T/state"
"$G" mark "$D1" > /dev/null
"$G" run > "$T/out17" 2>&1 &
p=$!
i=0; while [ ! -f "$T/run/lock/owner" ] && [ $i -lt 20 ]; do sleep 1; i=$((i + 1)); done
echo 99999 > "$T/run/lock/owner"
wait $p; rc=$?
[ $rc -eq 6 ] && grep -q 'error_kind=LOCK_LOST' "$T/out17" && cmp -s "$T/hosts" "$T/base" && [ "$(cat "$T/run/lock/owner")" = 99999 ] && ok lock-lost-no-write || { ng "lock-lost-no-write rc=$rc"; cat "$T/out17"; }
rm -f "$T/run/lock/owner"; rmdir "$T/run/lock"

echo "== T12 这一轮跑到一半守护被卸载（状态目录没了）：什么都不写"
cp "$T/base" "$T/hosts"
"$G" mark "$D1" > /dev/null
"$G" run > "$T/out18" 2>&1 &
p=$!
i=0; while [ ! -f "$T/run/lock/owner" ] && [ $i -lt 20 ]; do sleep 1; i=$((i + 1)); done
rm -rf "$T/state"
wait $p; rc=$?
[ $rc -eq 6 ] && grep -q 'error_kind=LOCK_LOST' "$T/out18" && cmp -s "$T/hosts" "$T/base" && [ ! -e "$T/state" ] && [ ! -e "$T/run/lock" ] && ok uninstalled-mid-run-no-write || { ng "uninstalled-mid-run-no-write rc=$rc"; cat "$T/out18"; }

[ "${KEEP:-0}" = 1 ] || rm -rf "$T"
echo "TEST_SUMMARY pass=$pass fail=$fail"
[ $fail -eq 0 ]
