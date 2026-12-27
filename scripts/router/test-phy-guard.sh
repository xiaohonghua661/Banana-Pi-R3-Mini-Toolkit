#!/bin/sh
# r3mini-phy-guard 沙箱测试：在路由器上跑，只写 /tmp/r3pg-t。假 sysfs + 假 ip/ping/ifup/dmesg，不碰真网口。
# 用法：sh test-phy-guard.sh <要测的 r3mini-phy-guard 路径>
set -u
G=${1:?usage: sh test-phy-guard.sh /path/to/r3mini-phy-guard}
T=/tmp/r3pg-t
N=$T/sys/class/net
D="$T/sys/bus/mdio_bus/drivers/Airoha EN8811H"
rm -rf /tmp/r3pg-t
mkdir -p "$T/bin"
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "PASS $1"; }
ng() { fail=$((fail + 1)); echo "FAIL $1"; }

# 假 ip：down 时摘掉 PHY；up 时只有 unbind+bind 都写过这个口的 MDIO 且场景允许恢复（<口>.heal）才把 PHY 接回
cat >"$T/bin/ip" <<'EOF'
#!/bin/sh
T=/tmp/r3pg-t; N=$T/sys/class/net; D="$T/sys/bus/mdio_bus/drivers/Airoha EN8811H"
echo "ip $*" >>"$T/calls"
case "$*" in
	"link set "*" down")
		i=$3; echo 0x1002 >"$N/$i/flags"; echo 0 >"$N/$i/carrier"
		if [ -s "$D/bind" ] || [ -s "$D/unbind" ]; then echo BAD_ORDER >>"$T/calls"; fi
		rm -f "$N/$i/phydev" ;;
	"link set "*" up")
		i=$3; echo 0x1003 >"$N/$i/flags"; m=$(cat "$T/fake/$i.mdio")
		if [ -f "$T/fake/$i.heal" ] && grep -qx "$m" "$D/unbind" && grep -qx "$m" "$D/bind"; then
			ln -s "../../../bus/mdio_bus/devices/$m" "$N/$i/phydev"; echo 1 >"$N/$i/carrier"; touch "$T/fake/ping_ok"
		fi
		: >"$D/bind"; : >"$D/unbind" ;;
	"-4 route show default dev eth1")
		[ -f "$T/fake/route" ] && echo "default via 192.168.0.254 dev eth1 proto static src 192.168.0.29 metric 20" ;;
	"-4 neigh show dev br-lan")
		echo "192.168.0.50 lladdr aa:bb:cc:dd:ee:01 REACHABLE"
		echo "192.168.0.253 lladdr aa:bb:cc:dd:ee:02 REACHABLE" ;;
esac
exit 0
EOF
cat >"$T/bin/ping" <<'EOF'
#!/bin/sh
T=/tmp/r3pg-t; N=$T/sys/class/net
t=''; for a in "$@"; do t=$a; done
echo "ping $t" >>"$T/calls"
[ -f "$T/fake/ping_ok" ] || exit 1
case "$t" in 192.168.0.254) i=eth1 ;; *) i=eth0 ;; esac
r=$(cat "$N/$i/statistics/rx_packets"); echo $((r + 2)) >"$N/$i/statistics/rx_packets"
EOF
cat >"$T/bin/dmesg" <<'EOF'
#!/bin/sh
cat /tmp/r3pg-t/fake/dmesg 2>/dev/null
EOF
cat >"$T/bin/uci" <<'EOF'
#!/bin/sh
case "$*" in "-q show network") printf "network.lan.device='br-lan'\nnetwork.wan.device='eth1'\nnetwork.wan6.device='eth1'\n" ;; esac
EOF
cat >"$T/bin/ifstatus" <<'EOF'
#!/bin/sh
[ -f "/tmp/r3pg-t/fake/ifup_$1" ] && echo '{ "up": true }' || echo '{ "up": false }'
EOF
cat >"$T/bin/ifup" <<'EOF'
#!/bin/sh
echo "ifup $1" >>/tmp/r3pg-t/calls; touch "/tmp/r3pg-t/fake/ifup_$1"
EOF
cat >"$T/bin/logger" <<'EOF'
#!/bin/sh
echo "logger $*" >>/tmp/r3pg-t/calls
EOF
printf '#!/bin/sh\nexit 0\n' >"$T/bin/sleep"
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"
export R3PG_SYS=$T/sys R3PG_RUN=$T/run R3PG_LOG=$T/guard.log R3PG_CRON=$T/crontab R3PG_WAIT=5 R3PG_SETTLE=0

mk() {
	rm -rf "$T/sys" "$T/run" "$T/guard.log" "$T/calls" "$T/fake"
	mkdir -p "$T/fake" "$D" "$T/sys/bus/mdio_bus/devices/mdio-bus:0f" "$T/sys/bus/mdio_bus/devices/mdio-bus:0e" "$N/br-lan"
	: >"$D/bind"; : >"$D/unbind"; : >"$T/calls"
	for p in eth1:mdio-bus:0f eth0:mdio-bus:0e; do
		i=${p%%:*}; m=${p#*:}
		mkdir -p "$N/$i/statistics"
		echo 0x1003 >"$N/$i/flags"; echo 1 >"$N/$i/carrier"; echo 3 >"$N/$i/carrier_changes"
		echo 1000 >"$N/$i/statistics/rx_packets"
		ln -s "../../../bus/mdio_bus/devices/$m" "$N/$i/phydev"
		echo "$m" >"$T/fake/$i.mdio"
	done
	mkdir -p "$N/eth0/brport"; echo 0x1 >"$N/eth0/brport/port_no"
	ruby -e 'print [0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0x01, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0].pack("C*")' >"$N/br-lan/brforward"
	touch "$T/fake/route" "$T/fake/ifup_wan" "$T/fake/ifup_wan6"
}
bump() { r=$(cat "$N/$1/statistics/rx_packets"); echo $((r + 5)) >"$N/$1/statistics/rx_packets"; }
run() { sh "$G" run 2>&1; }
downs() { grep -c "^ip link set $1 down" "$T/calls"; }
rs() { sed -n "s/^$2=//p" "$T/run/$1" 2>/dev/null | tail -1; }

echo '-- P1 第一次只记数；收包在涨就是正常'
mk
o=$(run); case "$o" in *"INIT eth1 rx=1000"*"INIT eth0 rx=1000"*) ok P1-init ;; *) ng "P1-init [$o]" ;; esac
bump eth1; bump eth0
o=$(run); case "$o" in *"OK eth1 rx+5"*"OK eth0 rx+5"*) ok P1-ok ;; *) ng "P1-ok [$o]" ;; esac
[ "$(downs eth1)$(downs eth0)" = 00 ] && ok P1-noaction || ng P1-noaction

echo '-- P2 eth1 一分钟没收包、ping 网关没回：第 1 次只记，第 2 次重新绑定并恢复'
bump eth0; o=$(run)
case "$o" in *"STALL eth1 x1"*) ok P2-first ;; *) ng "P2-first [$o]" ;; esac
[ "$(downs eth1)" = 0 ] && ok P2-no-early || ng P2-no-early
touch "$T/fake/eth1.heal"; bump eth0; o=$(run)
case "$o" in *"REBIND_OK eth1"*) ok P2-rebind ;; *) ng "P2-rebind [$o]" ;; esac
[ "$(downs eth1)" = 1 ] && ! grep -q BAD_ORDER "$T/calls" && [ -e "$N/eth1/phydev" ] && ok P2-sequence || ng "P2-sequence [$(tr '\n' '|' <"$T/calls")]"
grep -q 'ACTION eth1 stall' "$T/guard.log" && grep -q 'RESULT eth1 OK' "$T/guard.log" && ok P2-log || ng P2-log
grep -q 'logger -t r3mini-phy-guard ACTION eth1 stall: rebind mdio-bus:0f' "$T/calls" && ok P2-syslog || ng P2-syslog
grep -q '^ifup' "$T/calls" && ng "P2-unneeded-ifup" || ok P2-no-ifup-when-up

echo '-- P3 10 分钟内再卡：只记 WAIT，不连续动手'
rm -f "$T/fake/ping_ok"; bump eth0; run >/dev/null; bump eth0; run >/dev/null
[ "$(downs eth1)" = 1 ] && grep -q 'WAIT eth1 stall' "$T/guard.log" && ok P3-ratelimit || ng "P3 downs=$(downs eth1)"

echo '-- P4 重新绑定后还是没好：报 FAILED，下次间隔翻倍'
mk; run >/dev/null; bump eth0; run >/dev/null; bump eth0; o=$(run)
case "$o" in *"REBIND_FAILED eth1"*) ok P4-failed ;; *) ng "P4 [$o]" ;; esac
[ "$(rs eth1 gap)" = 1200 ] && ok P4-backoff || ng "P4-backoff gap=$(rs eth1 gap)"

echo '-- P5 up 不起来（could not attach PHY）：重新绑定，wan 没起来就 ifup'
mk; run >/dev/null
rm -f "$N/eth1/phydev"; echo 0x1002 >"$N/eth1/flags"; echo 0 >"$N/eth1/carrier"
echo '[1979214.316827] mtk_soc_eth 15100000.ethernet eth1: mtk_open: could not attach PHY: -19' >"$T/fake/dmesg"
touch "$T/fake/eth1.heal"; rm -f "$T/fake/ifup_wan"; bump eth0
o=$(run)
case "$o" in *"REBIND_OK eth1"*) ok P5-attach-rebind ;; *) ng "P5 [$o]" ;; esac
grep -qx 'ifup wan' "$T/calls" && ! grep -qx 'ifup wan6' "$T/calls" && ok P5-ifup-only-down-iface || ng "P5-ifup [$(grep ifup "$T/calls" | tr '\n' '|')]"
grep -q 'ACTION eth1 attach' "$T/guard.log" && ok P5-log || ng P5-log

echo '-- P6 你自己 ifdown（内核日志没有新的 attach 失败）：不碰'
mk; echo '[100.0] mtk_soc_eth 15100000.ethernet eth1: mtk_open: could not attach PHY: -19' >"$T/fake/dmesg"
run >/dev/null
rm -f "$N/eth1/phydev"; echo 0x1002 >"$N/eth1/flags"; echo 0 >"$N/eth1/carrier"; bump eth0
o=$(run)
case "$o" in *"IDLE eth1 (no PHY attached"*) ok P6-idle ;; *) ng "P6 [$o]" ;; esac
[ "$(downs eth1)" = 0 ] && ok P6-noaction || ng P6-noaction

echo '-- P7 掉线重连过（carrier_changes 变了）：不算卡死'
mk; run >/dev/null; echo 4 >"$N/eth1/carrier_changes"; bump eth0
o=$(run); case "$o" in *"IDLE eth1 (link renegotiated)"*) ok P7-renegotiated ;; *) ng "P7 [$o]" ;; esac

echo '-- P8 没插线（carrier=0）：不碰'
mk; run >/dev/null; echo 0 >"$N/eth1/carrier"; bump eth0
o=$(run); case "$o" in *"IDLE eth1 (down or no carrier)"*) ok P8-nocarrier ;; *) ng "P8 [$o]" ;; esac

echo '-- P9 eth0 没人从网线说话（网桥表里没有）：当作空闲，连跑 3 次都不动手'
mk; : >"$N/br-lan/brforward"; run >/dev/null
for k in 1 2 3; do bump eth1; o=$(run); done
case "$o" in *"IDLE eth0 (quiet, nothing to probe)"*) ok P9-quiet ;; *) ng "P9 [$o]" ;; esac
[ "$(downs eth0)" = 0 ] && ok P9-noaction || ng P9-noaction

echo '-- P10 eth0 有网线邻居但 ping 不回、收包不动：第 2 次重新绑定 mdio-bus:0e，不 ifup'
mk; touch "$T/fake/eth0.heal"; run >/dev/null
bump eth1; o=$(run); case "$o" in *"STALL eth0 x1"*) ok P10-first ;; *) ng "P10-first [$o]" ;; esac
grep -qx 'ping 192.168.0.50' "$T/calls" && ok P10-probed-wired-neighbour || ng "P10-probe [$(grep ping "$T/calls" | tr '\n' '|')]"
bump eth1; o=$(run)
case "$o" in *"REBIND_OK eth0"*) ok P10-rebind ;; *) ng "P10 [$o]" ;; esac
[ -e "$N/eth0/phydev" ] && ! grep -q '^ifup' "$T/calls" && ok P10-no-ifup || ng P10-no-ifup

echo '-- P11 dry-run：只报告 WOULD_REBIND，不写 bind/unbind，不改状态'
mk; run >/dev/null; cp "$T/run/eth1" "$T/eth1.before"; : >"$T/calls"
o=$(sh "$G" dry-run 2>&1)
case "$o" in *"WOULD_REBIND eth1 mdio-bus:0f"*) ok P11-would ;; *) ng "P11 [$o]" ;; esac
[ ! -s "$D/bind" ] && [ ! -s "$D/unbind" ] && ! grep -q '^ip link set' "$T/calls" && cmp -s "$T/run/eth1" "$T/eth1.before" && ok P11-nowrite || ng P11-nowrite

echo '-- P12 手动 rebind 不受间隔限制'
mk; touch "$T/fake/eth1.heal"; run >/dev/null
o1=$(sh "$G" rebind eth1 2>&1); o2=$(sh "$G" rebind eth1 2>&1)
case "$o1$o2" in *"REBIND_OK eth1"*"REBIND_OK eth1"*) ok P12-manual ;; *) ng "P12 [$o1|$o2]" ;; esac
[ "$(downs eth1)" = 2 ] && ok P12-twice || ng "P12-twice downs=$(downs eth1)"

echo '-- P13 安装/卸载幂等'
printf '0 0 * * * other #x\n' >"$T/crontab"
sh "$G" install >/dev/null; sh "$G" install >/dev/null
[ "$(grep -c '#r3mini-phy-guard' "$T/crontab")" = 1 ] && ok P13-install-once || ng P13-install
grep -qx crontab "$T/cron.update" && ok P13-crond-reload || ng P13-crond-reload
sh "$G" uninstall >/dev/null
[ "$(grep -c '#r3mini-phy-guard' "$T/crontab")" = 0 ] && grep -q '#x' "$T/crontab" && ok P13-uninstall || ng P13-uninstall
# 计划任务里只有它自己这一行时，卸载也要删干净
rm -f "$T/crontab"; sh "$G" install >/dev/null; sh "$G" uninstall >/dev/null
grep -q '#r3mini-phy-guard' "$T/crontab" && ng P13-uninstall-only-line || ok P13-uninstall-only-line

echo "TEST_SUMMARY pass=$pass fail=$fail"
rm -rf /tmp/r3pg-t
[ "$fail" = 0 ]
