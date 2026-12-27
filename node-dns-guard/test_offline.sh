#!/bin/sh
# r3mini-node-dns 的离线测试：假 nslookup、假 curl，不联网、不看当前订阅，结果每次都一样。
# 只写 /tmp/nedns-off，不碰 /etc/hosts、crontab、/etc/r3mini-node-dns。要 root 和 ruby，在路由器上跑：
#   sh test_offline.sh <要测的 r3mini-node-dns 路径>
# 最后一行 TEST_SUMMARY pass=<n> fail=<n>；fail=0 才算过。
# 假网络：
#   入口域名 node.example.com 只有节点商 DoH（dns.example.com）答得出来，公共 DNS 都说没有这个域名；
#   DoH 主机名只有 $T/fake/up 里列的 DNS 会答；TCP 能连上的 IP 列在 $T/fake/alive。
set -u
G=${1:?usage: sh test_offline.sh /path/to/r3mini-node-dns}
T=/tmp/nedns-off
rm -rf /tmp/nedns-off
mkdir -p "$T/bin" "$T/fake" "$T/state"
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "PASS $1"; }
ng() { fail=$((fail + 1)); echo "FAIL $1"; }

cat > "$T/bin/nslookup" <<'EOF'
#!/bin/sh
F=/tmp/nedns-off/fake
echo "$2 $3" >> "$F/asked"
grep -qxF "$3" "$F/up" || { echo ';; connection timed out; no servers could be reached'; exit 1; }
printf 'Server:\t\t%s\nAddress:\t%s:53\n\n' "$3" "$3"
case "$2" in
  dns.example.com) printf 'Name:\t%s\n' "$2"; sed 's/^/Address: /' "$F/dohip" ;;
  *) echo "** server can't find $2: NXDOMAIN"; exit 1 ;;
esac
EOF
# DoH 应答是 RFC8484 二进制：1 个问题、每个 IP 一条 A 记录
cat > "$T/bin/curl" <<'EOF'
#!/bin/sh
F=/tmp/nedns-off/fake
resolve=; url=
while [ $# -gt 0 ]; do
  case "$1" in
    --resolve) resolve=$2; shift ;;
    http*) url=$1 ;;
  esac
  shift
done
case "$url" in
  http://119.29.29.29/d*) printf 0 ;;
  https://dns.example.com:8443/api-query*)
    echo "$resolve" >> "$F/doh"
    # 和真 curl 一样：只看第一个 IP；198.51.100.8 连得上但证书不对，直接退出
    case "$resolve" in dns.example.com:8443:198.51.100.7*) ;; *) exit 35 ;; esac
    ruby -e 'ips = File.readlines(ARGV[0], chomp: true)
      name = "node.example.com".split(".").map { |l| [l.size].pack("C") + l }.join + "\0"
      $stdout.binmode
      print [1, 0x8180, 1, ips.size, 0, 0].pack("n6") + name + [1, 1].pack("n2")
      ips.each { |ip| print [0xC00C, 1, 1, 60, 4].pack("nnnNn") + ip.split(".").map(&:to_i).pack("C4") }' "$F/answers" ;;
  https://*)
    h=${url#https://}; h=${h%%:*}
    grep -qxF "$h" "$F/alive" && printf 0.030 || { printf 0.000; exit 28; } ;;
esac
EOF
printf '#!/bin/sh\necho "$*" >> /tmp/nedns-off/fake/logger\n' > "$T/bin/logger"
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"
export R3NDNS_HOSTS=$T/hosts R3NDNS_STATE=$T/state R3NDNS_RUN=$T/run R3NDNS_CRONTAB_FILE=$T/crontab R3NDNS_CONFIG=$T/config.yaml
# 脚本第一段会重设 PATH，这里直接用 ruby -x 跑正文，假命令才生效
run() { /usr/bin/ruby -x "$G" "$@" 2>&1; }
conf() { # $@ = proxy-server-nameserver
  { printf 'proxies:\n  - {name: a, type: anytls, server: node.example.com, port: 8443}\ndns:\n  proxy-server-nameserver:\n'
    for x in "$@"; do printf '  - %s\n' "$x"; done; } > "$T/config.yaml"
}
lines() { printf '%s\n' "$@"; }
echo 198.51.100.7 > "$T/fake/dohip"
DOH=https://dns.example.com:8443/api-query
printf '127.0.0.1\tlocalhost\n' > "$T/hosts"; cp "$T/hosts" "$T/base"

echo '-- O1 第一家 DNS 连不上：换别家解析 DoH 主机名，照样拿到入口 IP（v4 在这里报 NO_DNS）'
conf 192.0.2.1 "$DOH"
lines 119.29.29.29 > "$T/fake/up"; lines 198.51.100.20 > "$T/fake/answers"; lines 198.51.100.20 > "$T/fake/alive"
o=$(run run)
case "$o" in *"answers=198.51.100.20"*RESULT_OK*) ok O1-doh-survives-dead-dns ;; *) ng "O1 [$o]" ;; esac
grep -q '^dns.example.com 192.0.2.1$' "$T/fake/asked" && ok O1-dead-dns-was-asked || ng O1-dead-dns-was-asked
cmp -s "$T/hosts" "$T/base" && ok O1-healthy-not-pinned || ng O1-healthy-not-pinned

echo '-- O2 只写了 DoH、没写明文 DNS：用内置的明文 DNS 解析 DoH 主机名'
conf "$DOH"; lines 180.76.76.76 > "$T/fake/up"
o=$(run run)
case "$o" in *"answers=198.51.100.20"*RESULT_OK*) ok O2-builtin-dns ;; *) ng "O2 [$o]" ;; esac

echo '-- O3 DoH 一半答案连不上：自动受保护，只钉连得上的'
lines 119.29.29.29 > "$T/fake/up"; lines 198.51.100.66 198.51.100.20 > "$T/fake/answers"
o=$(run run)
case "$o" in *"guarded=yes"*"pin=198.51.100.20 dead=198.51.100.66"*RESULT_OK*) ok O3-dead-answer-guarded ;; *) ng "O3 [$o]" ;; esac
[ "$(awk '$2 == "node.example.com" {print $1}' "$T/hosts")" = 198.51.100.20 ] && ok O3-pinned || ng O3-pinned

echo '-- O4 明文 DNS 全连不上：NO_DNS，已经钉的不动，status 看得到'
cp "$T/hosts" "$T/before"; lines none > "$T/fake/up"
o=$(run run); rc=$?
case "$o" in NO_DNS*) [ $rc -eq 0 ] && ok O4-no-dns || ng "O4 rc=$rc" ;; *) ng "O4 [$o]" ;; esac
cmp -s "$T/hosts" "$T/before" && ok O4-pin-kept || ng O4-pin-kept
run status | grep -q '^NO_DNS' && ok O4-in-status || ng O4-in-status

echo '-- O5 DNS 恢复：下一轮自动接着干'
lines 114.114.114.114 > "$T/fake/up"
o=$(run run)
case "$o" in *"pin=198.51.100.20"*"RESULT_OK changed=no"*) ok O5-recovered ;; *) ng "O5 [$o]" ;; esac

echo '-- O6 DoH 主机名解析到内网地址（被劫持）：不用'
echo 192.168.1.1 > "$T/fake/dohip"; : > "$T/fake/doh"
o=$(run run)
case "$o" in NO_DNS*) [ ! -s "$T/fake/doh" ] && ok O6-private-doh-ip-ignored || ng O6-doh-was-queried ;; *) ng "O6 [$o]" ;; esac

echo '-- O7 DoH 主机名的第一个 IP 连得上但不是 DoH：换下一个'
lines 198.51.100.8 198.51.100.7 > "$T/fake/dohip"
o=$(run run)
case "$o" in *"answers=198.51.100.66,198.51.100.20"*RESULT_OK*) ok O7-next-doh-ip ;; *) ng "O7 [$o]" ;; esac

echo "TEST_SUMMARY pass=$pass fail=$fail"
rm -rf /tmp/nedns-off
[ "$fail" = 0 ]
