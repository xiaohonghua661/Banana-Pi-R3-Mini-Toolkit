#!/bin/sh
# 在路由器上证明"内核拨节点时会读 /etc/hosts"（r3mini-node-dns 的前提），不碰正式内核和 SOCKS5 小内核。
# 做法：起一个临时 mihomo（与正式内核同一个程序），只装运行配置里第一个 TLS 类节点，入口改成假名字
# r3mini-nodedns-selftest.invalid（SNI 仍是原域名）。不写 hosts 时应解析失败；往 /etc/hosts 加一行假名字后，
# 经这个临时内核访问 http://www.gstatic.com/generate_204 应得 204。结束时删掉那一行，并核对 /etc/hosts 与开始时逐字节相同。
# 电脑上（Git Bash，仓库根目录）：ssh ... root@192.168.0.242 'sh -s' < node-dns-guard/selftest_system_hosts.sh
# 最后一行：SELFTEST_OK 或 SELFTEST_FAIL <原因>；另有 HOSTS_RESTORED_OK / HOSTS_RESTORE_MISMATCH。
set -u
W=/tmp/nedns-selftest
NAME=r3mini-nodedns-selftest.invalid
TAG=r3mini-nodedns-selftest
PORT=27961
API=27962
CORE=/etc/openclash/core/clash_meta
Y=/etc/openclash/$(basename "$(uci -q get openclash.config.config_path)")
PID=
d() { ruby -e 'Process.groups=[65534]; Process::Sys.setgid(65534); exec(*ARGV)' "$@"; }
drop_tag() {
  grep -q "$TAG\$" /etc/hosts || return 0
  cp -p /etc/hosts /etc/hosts.selftest.$$ && grep -v "$TAG\$" /etc/hosts > /etc/hosts.selftest.$$ && mv /etc/hosts.selftest.$$ /etc/hosts
}
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null
  # 兜底：按命令行找临时内核（方括号让模式不匹配本 shell 自己的命令行）
  for p in $(pgrep -f "clash_meta -d /tmp/nedns-selftes[t]"); do kill "$p" 2>/dev/null; done
  drop_tag
  rm -f /etc/hosts.selftest.$$
  rm -rf "$W"
}
trap cleanup EXIT INT TERM
for p in $PORT $API; do netstat -lnt 2>/dev/null | grep -q ":$p " && { echo "SELFTEST_FAIL 端口 $p 已被占用"; exit 1; }; done
[ -x "$CORE" ] || { echo "SELFTEST_FAIL 没有 $CORE"; exit 1; }
grep -q "$TAG" /etc/hosts && { echo "SELFTEST_FAIL /etc/hosts 里已有上次残留的 $TAG 行，先人工看一下"; exit 1; }
rm -rf "$W"; mkdir -p "$W"; chmod 700 "$W"
H0=$(sha256sum /etc/hosts | cut -d' ' -f1)

# 选节点、写临时配置（含节点凭据，只在 0700 目录里，不打印）
ruby -ryaml - "$Y" "$W/config.yaml" "$NAME" "$PORT" "$API" > "$W/pick" <<'RUBY' || { echo "SELFTEST_FAIL 选节点失败"; exit 1; }
src, dst, name, port, api = ARGV
cfg = YAML.load_file(src, aliases: true)
sni_key = { 'anytls' => 'sni', 'trojan' => 'sni', 'vless' => 'servername', 'vmess' => 'servername' }
node = Array(cfg['proxies']).find do |p|
  p.is_a?(Hash) && sni_key.key?(p['type'].to_s) && p['server'].to_s =~ /[a-z]/i && p['server'].to_s.include?('.')
end
abort 'no tls node' unless node
node = node.dup
orig = node['server'].to_s
node[sni_key[node['type']]] ||= orig
node['server'] = name
secret = Array.new(24) { rand(36).to_s(36) }.join
out = {
  'mode' => 'rule', 'log-level' => 'debug', 'ipv6' => false, 'allow-lan' => false,
  'external-controller' => "127.0.0.1:#{api}", 'secret' => secret,
  'dns' => { 'enable' => true, 'ipv6' => false, 'default-nameserver' => ['223.5.5.5'],
             'nameserver' => ['223.5.5.5'], 'proxy-server-nameserver' => ['223.5.5.5'] },
  'sniffer' => { 'enable' => false },
  'proxies' => [node],
  'listeners' => [{ 'name' => 'selftest', 'type' => 'socks', 'port' => port.to_i, 'listen' => '127.0.0.1',
                    'udp' => false, 'proxy' => node['name'] }],
  'rules' => ['MATCH,REJECT']
}
File.open(dst, 'w', 0o600) { |f| f.write(YAML.dump(out)) }
puts "#{orig} #{node['port']}"
RUBY
set -- $(cat "$W/pick")
ORIG=$1; NPORT=$2
echo "节点入口 $ORIG:$NPORT（临时内核里改名为 $NAME）"

# 找一个直连能连上的入口 IP
R=
for srv in 119.29.29.29 114.114.114.114 223.6.6.6 223.5.5.5; do
  for ip in $(d nslookup -type=a "$ORIG" "$srv" 2>/dev/null | awk '/^Name:/ {n = 1} n && /^Address/ {print $NF}'); do
    t=$(d curl -s -o /dev/null --connect-timeout 3 -m 4 -k -w '%{time_connect}' "https://$ip:$NPORT/")
    awk -v t="$t" 'BEGIN {exit !(t > 0)}' && { R=$ip; break 2; }
  done
done
[ -n "$R" ] || { echo "SELFTEST_FAIL $ORIG 找不到直连能通的地址"; exit 1; }
echo "可连入口 $R"

# 不能经 shell 函数 d 放后台：那样 $! 是子 shell，杀不到内核。直接放后台，ruby exec 成内核后 PID 不变。
ruby -e 'Process.groups=[65534]; Process::Sys.setgid(65534); exec(*ARGV)' "$CORE" -d "$W" -f "$W/config.yaml" > "$W/core.log" 2>&1 &
PID=$!
i=0
until netstat -lnt 2>/dev/null | grep -q "127.0.0.1:$PORT "; do
  i=$((i + 1)); [ $i -gt 15 ] && { echo "SELFTEST_FAIL 临时内核 15 秒没起来"; grep -i -E 'error|fatal' "$W/core.log" | tail -5; exit 1; }
  sleep 1
done

probe() { curl -s -o /dev/null -m 12 -w '%{http_code}' -x "socks5h://127.0.0.1:$PORT" http://www.gstatic.com/generate_204; }
A=$(probe)
echo "不写 hosts：HTTP $A"
grep -E "$NAME" "$W/core.log" | grep -i -E 'error|fail|resolve' | tail -2 | cut -c1-220

printf '%s\t%s # %s\n' "$R" "$NAME" "$TAG" >> /etc/hosts
sleep 6
B=$(probe)
echo "写了 hosts：HTTP $B"
grep -E "$NAME|$R" "$W/core.log" | tail -3 | cut -c1-220

kill "$PID" 2>/dev/null; PID=
drop_tag
H1=$(sha256sum /etc/hosts | cut -d' ' -f1)
[ "$H0" = "$H1" ] && echo HOSTS_RESTORED_OK || echo "HOSTS_RESTORE_MISMATCH $H0 $H1"
if [ "$A" != 204 ] && [ "$B" = 204 ] && [ "$H0" = "$H1" ]; then echo SELFTEST_OK; else echo "SELFTEST_FAIL A=$A B=$B"; exit 1; fi
