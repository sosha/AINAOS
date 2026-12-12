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
# tz -60 -> show 09:00; FB-ring mirror check (peek g_con_buf rows:
# clock lines appear once, complete — regression for the double-mirror
# and UART-only-tz-digits defects); arm alarm 09:01; set 09:00:57 ->
# show 09:00:58 (set means LOCAL time, tz re-applied: regression for
# the off-by-tz defect); wait for the crossing; bare Enter fires
# "ALARM 09:01"; alarm off; bad set -> usage. No RTC in tree, so
# persistence/RTC alarms are out of scope.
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

# --- FB console ring mirror check (#49 review) ------------------------------
# Read g_con_cur_row, then peek only the first 16 bytes of the tz-OK
# row (crow-4) and the show row (crow-2): "clock tz OK -60" and
# "clock 09:00:05" both fit in 16 bytes, and reading more would let
# the peek echoes themselves wrap the 28-row ring and overwrite the
# rows being read. The reconstructed prefixes are asserted at the end.
#
# Pacing matters: the guest needs ~1 s per peek under TCG, and input
# sent while it is busy outputting can lose the CR byte (RX race),
# leaving a partial line in the editor that never executes and then
# fills the 128-char buffer with later commands (deadlock). So each
# peek is prompt-synchronized, and on timeout we flush the stuck line
# with a bare CR and retry the peek once.
rowg=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_con_cur_row"{print $1}')
buf=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_con_buf"{print $1}')
prompt_count() { grep -aoF 'AINAOS> ' "$log" | wc -l | tr -d ' '; }
peek_sync() {
    local addr=$1 before p i attempt
    for attempt in 1 2; do
        before=$(prompt_count)
        printf 'peek %s\r' "$addr" >&4
        for i in $(seq 1 200); do
            p=$(prompt_count)
            [ "$p" -gt "$before" ] && return 0
            sleep 0.1
        done
        printf '\r' >&4
        sleep 2
    done
    echo "  peek_sync: giving up on $addr" >&2
    return 1
}
peek_sync "0x$rowg" || true
curval=$(grep -aoE "peek 0x[0-9a-fA-F]+ = 0x[0-9a-fA-F]{16}" "$log" | tail -1 | sed 's/.*= 0x//')
crow=0
if [ "${#curval}" -ge 16 ]; then crow=$((16#${curval:8:8})); fi
echo "  fb ring: cur_row=$crow buf=$buf"
for r in $((crow-4)) $((crow-2)); do
    [ "$r" -lt 0 ] && continue
    base=$((16#$buf + r*64))
    for off in 0 8; do
        addr=$(printf '0x%x' $((base+off)))
        peek_sync "$addr" || true
    done
done
# Drain barrier: sentinel output only appears after every queued
# command ran; the alarm commands below are timing-sensitive.
printf 'echo ringdrain\r' >&4
for i in $(seq 1 240); do
    grep -aqE "^ringdrain" "$log" && break
    sleep 0.5
done
sleep 1

send "clock alarm 09:01"
send "clock set 09:00:57"
send "clock"
# Let wall time cross 09:01:00 (09:00:57 + ~1s already elapsed in send).
sleep 4
printf '\r' >&4
sleep 1
send "clock alarm off"
send "clock set 25:00:00"
send "clock set 18446744073709551625:00:00"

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
grep -qE "clock 09:00:5[0-9]" "$log" \
    && ok "clock set sets LOCAL time (09:00:5x shown with tz -60)" || bad "clock set/local-time line missing"
grep -qF "clock alarm OK 09:01" "$log" \
    && ok "clock alarm armed for 09:01" || bad "clock alarm line missing"

# FB ring: the peeked 16-byte row prefixes must be the single,
# complete clock lines (a double-mirror would start "cclloocckk...").
python3 - "$log" "$buf" "$crow" <<'PYEOF' && ok "FB ring mirrors clock lines once, complete" || bad "FB ring mirror wrong (doubled or incomplete)"
import re, sys
log = open(sys.argv[1], errors="ignore").read()
buf = int(sys.argv[2], 16)
crow = int(sys.argv[3])
vals = {}
for a, v in re.findall(r"peek 0x([0-9a-fA-F]+) = 0x([0-9a-fA-F]+)", log):
    vals[int(a, 16)] = bytes.fromhex(v.rjust(16, "0"))[::-1]
def rowprefix(row):
    base = buf + row * 64
    return b"".join(vals.get(base + off, b"") for off in (0, 8))
tz = rowprefix(crow - 4)
show = rowprefix(crow - 2)
print("  ring tz row:", tz, " show row:", show)
assert tz.startswith(b"clock tz OK -60"), "tz row wrong: %r" % tz
assert show.startswith(b"clock 09:00:"), "show row wrong: %r" % show
PYEOF
grep -qF "ALARM 09:01" "$log" \
    && ok "alarm fired on crossing" || bad "ALARM banner missing"
grep -qF "clock alarm OFF" "$log" \
    && ok "clock alarm off" || bad "clock alarm OFF line missing"
grep -qF "usage: clock" "$log" \
    && ok "invalid set prints usage" || bad "usage line missing"
[ "$(grep -acF 'usage: clock' "$log")" -ge 2 ] \
    && ok "parse_dec overflow rejected (huge hour -> usage)" || bad "parse_dec overflow not rejected"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (wall-clock shell command: set/tz/alarm #49)"
    exit 0
fi
echo "--- clock log tail ---"
tail -40 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
