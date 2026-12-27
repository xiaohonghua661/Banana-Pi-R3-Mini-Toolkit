#!/bin/sh
# r3mini-mesl-watchdog 沙箱测试：在路由器上跑，只写 /tmp/r3mw-t；假 curl 模拟控制器，假 uci 不读真口令。
# 用法：sh test-mesl-watchdog.sh <要测的 r3mini-mesl-watchdog 路径>
set -u
W=${1:?usage: sh test-mesl-watchdog.sh /path/to/r3mini-mesl-watchdog}
T=/tmp/r3mw-t
rm -rf /tmp/r3mw-t
mkdir -p "$T/bin" "$T/fake"
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "PASS $1"; }
ng() { fail=$((fail + 1)); echo "FAIL $1"; }

cat >"$T/bin/uci" <<'EOF'
#!/bin/sh
case "$*" in *dashboard_password*) echo testsecret ;; esac
EOF
cat >"$T/bin/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
# 假控制器：now、all（一行一个）、alive（「毫秒<TAB>名称」）；记下测过的节点和 PUT
cat >"$T/bin/curl" <<'EOF'
#!/bin/sh
F=/tmp/r3mw-t/fake
method=GET; body=''; wfmt=''; url=''
while [ $# -gt 0 ]; do
	case "$1" in
		-X) method=$2; shift ;;
		--data-binary) body=$2; shift ;;
		-w) wfmt=$2; shift ;;
		-H|-m|-o) shift ;;
		http*) url=$1 ;;
	esac
	shift
done
path=${url#http://127.0.0.1:9090}
[ -f "$F/down" ] && exit 7
if [ "$method" = PUT ]; then
	name=$(printf '%s' "$body" | sed 's/^{"name":"//; s/"}$//')
	printf '%s\n' "$name" >"$F/now"
	printf '%s\n' "$name" >>"$F/puts"
	[ -n "$wfmt" ] && printf '204'
	exit 0
fi
case "$path" in
	/proxies/MESL)
		printf '{"now":"%s","all":[' "$(cat "$F/now")"
		awk 'BEGIN{ORS=""} {if (NR > 1) print ","; printf "\"%s\"", $0}' "$F/all"
		printf ']}'
		;;
	/proxies/*/delay*)
		e=${path#/proxies/}; e=${e%%/delay*}
		name=$(ruby -e 'print ARGV[0].gsub(/%([0-9A-F]{2})/) { $1.hex.chr }.force_encoding("UTF-8")' "$e")
		printf '%s\n' "$name" >>"$F/tested"
		ms=$(awk -F '\t' -v n="$name" '$2 == n {print $1; exit}' "$F/alive")
		if [ -n "$ms" ]; then printf '{"delay":%s}' "$ms"; else printf '{"message":"Timeout"}'; fi
		;;
esac
EOF
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"
export R3MW_STATE=$T/state R3MW_RUN=$T/run R3MW_LOG=$T/watch.log R3MW_CRON=$T/crontab R3MW_RETRY_SLEEP=0

US12='🇺🇸 美国 12 家宽'; US10='🇺🇸 美国 10 家宽'; US11='🇺🇸 美国 11 家宽'; US13='🇺🇸 美国 13 家宽'
JP12='🇯🇵 日本 12 家宽'; HK01='🇭🇰 香港 01'; HK07='🇭🇰 香港 07'
cat >"$T/fake/all" <<EOF
Fallback
Auto
$HK01
🇭🇰 香港 03 [0.3X]
$HK07
🇨🇳 台湾 01
🇨🇳 台湾 09 家宽
🇸🇬 新加坡 01
🇯🇵 日本 01
$JP12
🇰🇷 韩国 01
🇬🇧 英国 01
🇺🇸 美国 01
$US10
$US11
$US12
$US13
EOF
alive() { : >"$T/fake/alive"; for n in "$@"; do printf '300\t%s\n' "$n" >>"$T/fake/alive"; done; }
setnow() { printf '%s\n' "$1" >"$T/fake/now"; }
reset() { rm -rf "$T/state" "$T/run" "$T/watch.log" "$T/fake/puts" "$T/fake/tested" "$T/fake/down"; }
run() { sh "$W" run 2>&1; }
puts() { cat "$T/fake/puts" 2>/dev/null; }
tested() { grep -v -F -x -- "$US12" "$T/fake/tested" 2>/dev/null; } # 去掉当前节点自己的两次测速，只看候选顺序
st() { sed -n "s/^$1=//p" "$T/state/state" 2>/dev/null | tail -1; }

echo '-- T1 当前节点通：不切，首选记成当前'
reset; setnow "$US12"; alive "$US12" "$HK01"
o=$(run)
case "$o" in "OK $US12 300ms") ok T1-ok ;; *) ng "T1-ok [$o]" ;; esac
[ -z "$(puts)" ] && [ "$(st home)" = "$US12" ] && [ -z "$(st auto)" ] && ok T1-state || ng "T1-state home=$(st home) auto=$(st auto)"

echo '-- T2 第一次不通：不切'
alive "$HK01" "$US10"
o=$(run)
case "$o" in "FAIL $US12 x1") ok T2 ;; *) ng "T2 [$o]" ;; esac
[ -z "$(puts)" ] && ok T2-noput || ng T2-noput

echo '-- T3 第二次不通：先切同地区家宽，不切香港'
: >"$T/fake/tested"
o=$(run)
[ "$(puts)" = "$US10" ] && ok "T3-switch-same-region" || ng "T3 puts=[$(puts)] out=[$o]"
[ "$(st home)" = "$US12" ] && [ "$(st auto)" = "$US10" ] && ok T3-state || ng "T3-state home=$(st home) auto=$(st auto)"
[ "$(tested | head -1)" = "$US10" ] && ok T3-first-tested || ng "T3-first-tested [$(tested | head -1)]"

echo '-- T4 美国全不通：去日本家宽，还是不去香港'
reset; setnow "$US12"; alive "$JP12" "$HK01" "$HK07"
run >/dev/null; : >"$T/fake/tested"; o=$(run)
[ "$(puts)" = "$JP12" ] && ok T4-japan || ng "T4 puts=[$(puts)] out=[$o]"
exp=$(printf '%s\n' "$US10" "$US11" "$US13" "$JP12")
[ "$(tested)" = "$exp" ] && ok T4-order || ng "T4-order [$(tested | tr '\n' '|')]"

echo '-- T5 只有香港通：最后才用香港'
reset; setnow "$US12"; alive "$HK07" "$HK01"
run >/dev/null; : >"$T/fake/tested"; o=$(run)
[ "$(puts)" = "$HK01" ] && ok T5-hk-last-resort || ng "T5 puts=[$(puts)] out=[$o]"
n=$(tested | wc -l)
[ "$(tested | tail -1)" = "$HK01" ] && [ "$n" -eq 9 ] && ok "T5-hk-tried-last ($n tested)" || ng "T5-order n=$n [$(tested | tr '\n' '|')]"

echo '-- T6 首选恢复：连续 2 次测通就切回'
alive "$HK01" "$US12"
o=$(run)
case "$o" in *"home $US12 up x1"*) ok T6-first-ok ;; *) ng "T6-first [$o]" ;; esac
[ "$(puts | tail -1)" = "$HK01" ] && ok T6-no-early-return || ng "T6-early [$(puts | tail -1)]"
o=$(run)
[ "$(puts | tail -1)" = "$US12" ] && [ -z "$(st auto)" ] && ok T6-returned || ng "T6-return puts=[$(puts | tail -1)] auto=$(st auto) out=[$o]"
grep -q "RETURN $HK01 -> $US12" "$T/watch.log" && ok T6-log || ng T6-log

echo '-- T7 替补期间手动换节点：以手动的为新首选，不切回旧首选'
reset; setnow "$US12"; alive "$US10" "$US12" "$JP12"
run >/dev/null; alive "$US10" "$JP12"; run >/dev/null; run >/dev/null
[ "$(st auto)" = "$US10" ] || ng "T7-setup auto=$(st auto)"
setnow "$JP12"; alive "$JP12" "$US12" "$US10"
: >"$T/fake/puts"; o=$(run); run >/dev/null; run >/dev/null
[ -z "$(puts)" ] && [ "$(st home)" = "$JP12" ] && [ -z "$(st auto)" ] && ok T7-manual-wins || ng "T7 puts=[$(puts)] home=$(st home) auto=$(st auto) out=[$o]"
grep -q "MANUAL 替补 $US10 被改成 $JP12" "$T/watch.log" && ok T7-log || ng T7-log

echo '-- T8 旧状态文件迁移：丢掉 last_good（香港），不再优先它'
reset; mkdir -p "$T/state"
printf 'last_good=%s\nlast_switch=1797420156\nfails=0\nlast_ok=1797420900\ncurrent=%s\n' "$HK07" "$US12" >"$T/state/state"
setnow "$US12"; alive "$US11" "$HK07"
run >/dev/null; o=$(run)
[ "$(puts)" = "$US11" ] && ok T8-no-sticky-hk || ng "T8 puts=[$(puts)] out=[$o]"
grep -q -e '^last_good=' -e '^fails=' -e '^current=' "$T/state/state" && ng "T8-migrate [$(tr '\n' '|' <"$T/state/state")]" || ok T8-migrated

echo '-- T9 dry-run：不切、不写状态'
reset; setnow "$US12"; alive "$US12"; run >/dev/null
cp "$T/state/state" "$T/state.before"; alive "$US10"
o=$(R3MW_FAIL_LIMIT=1 sh "$W" dry-run 2>&1)
case "$o" in *"WOULD SWITCH $US12 -> $US10"*) ok T9-would ;; *) ng "T9 [$o]" ;; esac
[ -z "$(puts)" ] && cmp -s "$T/state/state" "$T/state.before" && ok T9-nowrite || ng T9-nowrite

echo '-- T10 控制器没响应：跳过，不报错'
reset; setnow "$US12"; touch "$T/fake/down"
o=$(run); rc=$?
[ "$rc" = 0 ] && grep -q 'SKIP 控制器没响应' "$T/watch.log" && ok T10-skip || ng "T10 rc=$rc out=[$o]"

echo '-- T11 全部不通：NONE，原样不动，最多试 12 个'
reset; setnow "$US12"; : >"$T/fake/alive"
run >/dev/null; : >"$T/fake/tested"; o=$(run)
case "$o" in NONE*) ok T11-none ;; *) ng "T11 [$o]" ;; esac
[ -z "$(puts)" ] && [ "$(tested | wc -l)" -le 12 ] && ok T11-bounded || ng "T11-bounded n=$(tested | wc -l)"

echo '-- T13 首选一直不通、落在香港：每 N 轮试更靠前的，美国家宽通了就从香港换过去'
reset; setnow "$US12"; alive "$US12"; run >/dev/null
alive "$HK01"; run >/dev/null; run >/dev/null
[ "$(st auto)" = "$HK01" ] || ng "T13-setup auto=$(st auto)"
alive "$HK01" "$US11"; : >"$T/fake/puts"
o1=$(R3MW_UPGRADE_EVERY=2 sh "$W" run 2>&1); o2=$(R3MW_UPGRADE_EVERY=2 sh "$W" run 2>&1)
[ "$(puts)" = "$US11" ] && [ "$(st auto)" = "$US11" ] && [ "$(st home)" = "$US12" ] && ok T13-upgrade || ng "T13 puts=[$(puts)] auto=$(st auto) home=$(st home) [$o1|$o2]"
grep -q "UPGRADE $HK01 -> $US11" "$T/watch.log" && ok T13-log || ng T13-log

echo '-- T14 替补已在首选地区：不再折腾；首选恢复后切回'
: >"$T/fake/puts"
for k in 1 2 3; do R3MW_UPGRADE_EVERY=2 sh "$W" run >/dev/null 2>&1; done
[ -z "$(puts)" ] && ok T14-stay-same-region || ng "T14-stay puts=[$(puts)]"
alive "$US11" "$US12"; run >/dev/null; run >/dev/null
[ "$(puts)" = "$US12" ] && [ -z "$(st auto)" ] && ok T14-return || ng "T14-return puts=[$(puts)] auto=$(st auto)"

echo '-- T12 安装/卸载幂等'
reset; printf '0 0 * * * other #x\n' >"$T/crontab"
sh "$W" install >/dev/null; sh "$W" install >/dev/null
[ "$(grep -c '#r3mini-mesl-watchdog' "$T/crontab")" = 1 ] && ok T12-install-once || ng T12-install
grep -qx crontab "$T/cron.update" && ok T12-crond-reload || ng T12-crond-reload
sh "$W" uninstall >/dev/null
[ "$(grep -c '#r3mini-mesl-watchdog' "$T/crontab")" = 0 ] && grep -q '#x' "$T/crontab" && ok T12-uninstall || ng T12-uninstall
# 计划任务里只有它自己这一行时，卸载也要删干净
rm -f "$T/crontab"; sh "$W" install >/dev/null; sh "$W" uninstall >/dev/null
grep -q '#r3mini-mesl-watchdog' "$T/crontab" && ng T12-uninstall-only-line || ok T12-uninstall-only-line

echo "TEST_SUMMARY pass=$pass fail=$fail"
rm -rf /tmp/r3mw-t
[ "$fail" = 0 ]
