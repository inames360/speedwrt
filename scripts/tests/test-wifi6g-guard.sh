#!/bin/sh
# Runs files/usr/bin/wifi6g-guard with stubs in place of uci, iw, ubus and wifi.
# Usage: test-wifi6g-guard.sh [shell], for example "busybox sh"
# The new temporary directory with the results is left in place.
set -u
root=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
guard=${GUARD:-$root/files/usr/bin/wifi6g-guard}
shell=${1:-sh}
tmp=$(mktemp -d) || exit 1
[ -n "$tmp" ] && [ -d "$tmp" ] || exit 1
mkdir "$tmp/bin" || exit 1
stub() { { echo '#!/bin/sh'; cat; } > "$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
stub sleep < /dev/null
stub logger <<'S'
echo "log $*" >> "$T/calls"
S
stub wifi <<'S'
echo "wifi $* $(cat "$T/htmode")" >> "$T/calls"
[ -f "$T/stay160" ] || cp "$T/htmode" "$T/width"
S
stub ubus <<'S'
echo "ubus $*" >> "$T/calls"
S
stub uci <<'S'
case "$*" in
"-q get wireless.radio2.htmode") cat "$T/htmode" ;;
"set wireless.radio2.htmode="*) echo "${2##*=}" > "$T/htmode" ;;
"-q revert wireless.radio2.htmode") cp "$T/saved" "$T/htmode" ;;
"-q changes wireless") cat "$T/changes" ;;
esac
S
stub iw <<'S'
case "$*" in
*info) echo "	channel 37 (6135 MHz), width: $(sed 's/EHT//' "$T/width") MHz, center1: 6105 MHz" ;;
*"station dump") cat "$T/sta" ;;
esac
S
fails=0
cases=0

begin() {
	cases=$((cases + 1))
	T="$tmp/case$cases"
	export T
	mkdir -p "$T/s" || exit 1
	for f in htmode saved width; do echo EHT320 > "$T/$f"; done
	: > "$T/calls"; : > "$T/changes"; : > "$T/sta"
	retries=0
	echo "== $1"
}
# minute <retries added> <rate>: one cron call, 60 s after the last one
minute() {
	retries=$((retries + $1))
	for n in 1 2; do
		printf 'Station 02:00:00:00:00:0%s (on wl6)\n' "$n"
		printf '\ttx retries:\t%s\n\tsignal:  \t-50 [-50] dBm\n' "$retries"
		printf '\ttx bitrate:\t%s MBit/s\n\tauthorized:\tyes\n\tconnected time:\t99 seconds\n' "$2"
	done > "$T/sta"
	[ ! -f "$T/s/time" ] || echo $(($(date +%s) - 60)) > "$T/s/time"
	call
}
call() {
	RADIO=radio2 IF=wl6 S="$T/s" PATH="$tmp/bin:$PATH" $shell "$guard" "$@" >> "$T/out" 2>&1
}
count() { grep -c "$1" "$T/calls"; }
is() {
	if [ "$2" = "$3" ]; then
		echo "ok   $1"
	else
		echo "FAIL $1: got $2, expected $3"
		fails=$((fails + 1))
	fi
}

begin "healthy clients after boot: no toggle"
minute 0 2882; minute 1000 2882; minute 1000 2882
is "wifi reloads" "$(count '^wifi')" 0
is "disconnects" "$(count '^ubus')" 0

begin "one bad minute: no toggle"
minute 0 200; minute 70000 200; minute 100 2000; minute 70000 200
is "wifi reloads" "$(count '^wifi')" 0

begin "high retries at a good rate: no toggle"
minute 0 2000; minute 70000 2000; minute 70000 2000; minute 70000 2000
is "wifi reloads" "$(count '^wifi')" 0

begin "stuck for 2 minutes: toggle, then each client connects again"
minute 0 200; minute 70000 200; minute 70000 200
is "to 160 MHz" "$(count '^wifi reload radio2 EHT160')" 1
is "back to 320 MHz" "$(count '^wifi reload radio2 EHT320')" 1
is "disconnects" "$(count '^ubus call hostapd.wl6 del_client')" 2
is "disconnects follow the toggle" "$(grep -E '^(wifi|ubus)' "$T/calls" | tail -1 | cut -c1-4)" ubus
is "arguments are JSON" "$(sed -n 's/^ubus call hostapd.wl6 del_client //p' "$T/calls" | head -1 |
	python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["addr"], d["reason"], d["deauth"])')" "02:00:00:00:00:01 1 True"

begin "stuck again within 30 minutes: no second toggle"
minute 0 200; minute 70000 200; minute 70000 200
minute 0 200; minute 70000 200; minute 70000 200
is "to 160 MHz" "$(count '^wifi reload radio2 EHT160')" 1

begin "width does not come back: clients are left alone"
echo EHT160 > "$T/width"; : > "$T/stay160"
minute 0 200; minute 70000 200; minute 70000 200
is "disconnects" "$(count '^ubus')" 0

begin "force"
minute 0 2882; call force
is "wifi reloads" "$(count '^wifi')" 2
is "disconnects" "$(count '^ubus')" 2

begin "force on a radio set to 160 MHz: nothing"
echo EHT160 > "$T/htmode"; echo EHT160 > "$T/saved"
call force
is "wifi reloads" "$(count '^wifi')" 0

begin "uncommitted wireless changes: nothing"
echo "wireless.radio2.channel='37'" > "$T/changes"
minute 0 200; minute 70000 200; minute 70000 200
is "wifi reloads" "$(count '^wifi')" 0

echo "$cases cases, $fails failed, results in $tmp"
[ "$fails" = 0 ]
