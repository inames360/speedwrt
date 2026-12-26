#!/bin/sh
# Runs files/usr/bin/wifi-chip-guard in DRY mode, one call per simulated minute.
# Usage: test-wifi-chip-guard.sh [shell], for example "busybox sh"
# Every case gets a directory of its own below a new temporary directory, which
# is left in place. reboot, logger and sync are stubs.
set -u
root=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
guard=${GUARD:-$root/files/usr/bin/wifi-chip-guard}
shell=${1:-sh}
tmp=$(mktemp -d) || exit 1
[ -n "$tmp" ] && [ -d "$tmp" ] || exit 1
mkdir "$tmp/bin" || exit 1
for cmd in logger sync; do printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/$cmd"; done
printf '#!/bin/sh\necho REAL-REBOOT-CALLED\n' > "$tmp/bin/reboot"
chmod +x "$tmp/bin/"*
fails=0
cases=0

begin() {
	cases=$((cases + 1))
	T="$tmp/case$cases"
	mkdir -p "$T/dry" "$T/hw/hwmon3" || exit 1
	echo mt7996_phy0.0 > "$T/hw/hwmon3/name"
	echo 55000 > "$T/hw/hwmon3/temp1_input"
	: > "$T/dry/dmesg"
	: > "$T/dry/sta"
	: > "$T/out"
	echo phy0.0-ap0 > "$T/dry/aps"
	hw="$T/hw" st="$T/st" uptime=700 min=0 rx=0
	echo "== $1"
}
err() { echo "[ $1] $2" >> "$T/dry/dmesg"; }
restart() { err "$1" "ieee80211 phy0: Hardware restart was requested"; }
timed_out() { err "$1" "mt7996e 0000:01:00.0: Message 005a0002 (seq 3) timeout"; }
# run <minutes> <traffic|stalled|none>
run() {
	i=0
	while [ "$i" -lt "$1" ]; do
		i=$((i + 1)) min=$((min + 1))
		echo $((uptime + 60 * min)) > "$T/dry/up"
		case "$2" in
		traffic) rx=$((rx + 50)); echo "phy0.0-ap0-c1 $rx" ;;
		stalled) echo "phy0.0-ap0-c1 $rx" ;;
		none) ;;
		esac > "$T/dry/sta"
		S="$st" HIST="$T/hist" SNAP="$T/snap" HWMON="$hw" DRY="$T/dry" \
			PATH="$tmp/bin:$PATH" $shell "$guard" >> "$T/out" 2>&1
	done
}
is() {
	if [ "$2" = "$3" ]; then
		echo "ok   $1"
	else
		echo "FAIL $1: want $2, got $3"
		fails=$((fails + 1))
	fi
}
reboots() { grep -c '^REBOOT$' "$T/out"; }
latched() { [ -f "$st/error" ] && echo yes || echo no; }

begin "full reset, then no clients for 60 minutes"
restart 900.1; run 60 none
is "no reboot" 0 "$(reboots)"
run 3 traffic
is "settled once clients are back" no "$(latched)"

begin "full reset, then the last client leaves"
restart 900.1; run 2 traffic; run 30 none
is "no reboot" 0 "$(reboots)"

begin "chip hang with clients connected"
timed_out 900.1; run 1 traffic; run 10 stalled
is "one reboot" 1 "$(reboots)"
is "snapshot is the kernel log" "$(cat "$T/dry/dmesg")" "$(cat "$T/snap")"
is "snapshot mode" 600 "$(stat -c %a "$T/snap")"
st="$T/st-after-reboot"; run 40 stalled
is "cooldown holds after the reboot" 1 "$(reboots)"
is "breaker is logged" yes "$(grep -q 'CIRCUIT-BREAKER OPEN' "$T/out" && echo yes || echo no)"
awk '{ print $1 - 90000 }' "$T/hist" > "$T/hist.old"; cp "$T/hist.old" "$T/hist"
run 1 stalled
is "armed again after the cooldown" 2 "$(reboots)"

begin "snapshot is bounded"
awk 'BEGIN { for (i = 0; i < 1500; i++) print "[ 1." i "] line" }' > "$T/dry/dmesg"
timed_out 900.1; run 5 stalled
is "1000 lines" 1000 "$(wc -l < "$T/snap" | tr -d ' ')"

begin "chip hang without clients: the firmware does not answer"
timed_out 900.1; : > "$hw/hwmon3/temp1_input"; run 10 none
is "one reboot" 1 "$(reboots)"

begin "driver gone: no sensor, no AP"
timed_out 900.1; hw="$T/no-hw"; : > "$T/dry/aps"; run 10 none
is "one reboot" 1 "$(reboots)"

begin "no sensor, but the AP is there"
restart 900.1; hw="$T/no-hw"; run 10 none
is "no reboot" 0 "$(reboots)"

begin "traffic recovers"
restart 900.1; run 1 traffic
is "latched at first" yes "$(latched)"
run 2 traffic
is "settled" no "$(latched)"
run 5 traffic; run 30 stalled
is "old line does not latch again" no "$(latched)"
is "no reboot" 0 "$(reboots)"
is "reported once" 1 "$(grep -c 'chip error seen' "$T/out")"
restart 5000.7; run 1 stalled
is "same message at a later time latches" yes "$(latched)"
run 4 stalled
is "and reboots" 1 "$(reboots)"

begin "settled line leaves the ring buffer"
restart 900.1; run 3 traffic; : > "$T/dry/dmesg"; run 5 stalled
is "stays settled" no "$(latched)"
timed_out 6000.2; run 1 stalled
is "newer error latches" yes "$(latched)"

begin "first client after an idle time"
restart 900.1; run 4 none; run 1 traffic
is "counts as traffic" 1 "$(cat "$st/good")"

begin "newer error during recovery"
restart 900.1; run 2 traffic; timed_out 950.1; run 1 traffic
is "still latched" yes "$(latched)"

begin "no chip error"
run 20 stalled; run 20 none
is "no reboot" 0 "$(reboots)"

begin "uptime below GRACE"
timed_out 100.1; uptime=0; run 9 stalled
is "nothing happens" 0 "$(wc -c < "$T/out" | tr -d ' ')"

is "real reboot command never ran" 0 "$(cat "$tmp"/case*/out | grep -c REAL-REBOOT-CALLED)"
echo "$cases cases, $fails failed, files in $tmp"
[ "$fails" -eq 0 ]
