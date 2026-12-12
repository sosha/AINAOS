#!/bin/bash
# Unit test: wall-clock shell command (#49).
#
# kernel/shell/shell.S `clock` derives time-of-day from
# timer_uptime_ns plus a settable base (`clock set HH:MM:SS`) and a
# signed tz offset in minutes (`clock tz <+/-minutes>`). `clock
# alarm HH:MM` arms a daily alarm checked at every shell_execute
# entry; crossing prints "ALARM HH:MM".
#
# Sequence: set 10:00:00 -> show 10:00; tz +120 -> show 12:00;
# tz -60 -> show 09:00; arm alarm 09:01; set 09:00:57; wait for the
# crossing; bare Enter fires "ALARM 09:01"; alarm off; bad set ->
# usage. No RTC in tree, so persistence/RTC alarms are out of scope.
#
# No device use; QEMU only (kernshell image, PLATFORM=qemu forced so
# the test also passes under `make PLATFORM=mt6795 test`).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_clock =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu kernshell >/dev/null \
    && ok "kernshell image built" || { echo "  FAIL: kernshell build"; exit 1; }

elf=build/ainaos.qemu.kshell.elf

tmp=$(mktemp -d)
fifo="$tmp/in.fifo"
log="$tmp/out.log"
mkfifo "$fifo"
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel "$elf" \
    <"$fifo" >"$log" 2>&1 &
qpid=$!
exec 4<>"$fifo"

# wait for the first prompt
for i in $(seq 1 300); do
    grep -qF "AINAOS> " "$log" 2>/dev/null && break
    sleep 0.1
done

send() {
    printf '%s\r' "$1" >&4
    sleep 1
}

send "clock set 10:00:00"
send "clock"
send "clock tz 120"
send "clock"
send "clock tz -60"
send "clock"
send "clock alarm 09:01"
send "clock set 09:00:57"
# Let wall time cross 09:01:00 (09:00:57 + ~1s already elapsed in send).
sleep 4
printf '\r' >&4
sleep 1
send "clock alarm off"
send "clock set 25:00:00"

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

grep -qF "clock set OK 10:00:00" "$log" \
    && ok "clock set echoes 10:00:00" || bad "clock set line missing"
grep -qE "clock 10:00:" "$log" \
    && ok "clock shows 10:00 after set" || bad "clock 10:00 display missing"
grep -qF "clock tz OK 120" "$log" \
    && ok "clock tz +120 accepted" || bad "clock tz +120 line missing"
grep -qE "clock 12:00:" "$log" \
    && ok "clock shows 12:00 after tz +120" || bad "clock 12:00 display missing"
grep -qF "clock tz OK -60" "$log" \
    && ok "clock tz -60 accepted" || bad "clock tz -60 line missing"
grep -qE "clock 09:00:" "$log" \
    && ok "clock shows 09:00 after tz -60" || bad "clock 09:00 display missing"
grep -qF "clock alarm OK 09:01" "$log" \
    && ok "clock alarm armed for 09:01" || bad "clock alarm line missing"
grep -qF "ALARM 09:01" "$log" \
    && ok "alarm fired on crossing" || bad "ALARM banner missing"
grep -qF "clock alarm OFF" "$log" \
    && ok "clock alarm off" || bad "clock alarm OFF line missing"
grep -qF "usage: clock" "$log" \
    && ok "invalid set prints usage" || bad "usage line missing"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (wall-clock shell command: set/tz/alarm #49)"
    exit 0
fi
echo "--- clock log tail ---"
tail -40 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
