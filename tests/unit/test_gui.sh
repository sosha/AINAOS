#!/bin/bash
# Unit test: EL2->EL1 drop (#113), ESC/CSI shell fix (#114), Capability Registry,
# interactive Slab-Metro GUI screens/drawers/double-buffer/tap (#56, #117).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_gui =="
fail=0

# Phase 2 geometry: the fake FB mode set by `ui 48000000` is 1440x2560,
# so peek offsets are computed as y*stride + x*4 with stride = width*4
# (5760) instead of hard-coded absolute addresses.
FB_BASE=0x48000000
FB_WIDTH=1440
FB_HEIGHT=2560
FB_STRIDE=$((FB_WIDTH * 4))
peek_at() { printf 'peek 0x%x' $((FB_BASE + $2 * FB_STRIDE + $1 * 4)); }

make --no-print-directory PLATFORM=qemu kernshell >/dev/null

# ---- 1. Verify EL2 entry drop (#113) under -M virt,virtualization=on ----
el2_log=$(mktemp)
el2_fifo=$(mktemp -u)
mkfifo "$el2_fifo"
exec 4<>"$el2_fifo"
qemu-system-aarch64 -M virt,virtualization=on -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.kshell.elf \
    <"$el2_fifo" >"$el2_log" 2>&1  200>&-&
el2_pid=$!

for i in $(seq 1 100); do
    if grep -qF 'AINAOS> ' "$el2_log" 2>/dev/null; then break; fi
    sleep 0.1
done
printf 'uptime\r' >&4
for i in $(seq 1 60); do
    if grep -qF 'uptime: ' "$el2_log" 2>/dev/null; then break; fi
    sleep 0.05
done
exec 4>&- 2>/dev/null || true
kill "$el2_pid" 2>/dev/null || true
wait "$el2_pid" 2>/dev/null || true

if grep -qF 'MMU: enabled' "$el2_log" && grep -qF 'uptime: ' "$el2_log"; then
    echo "  ok: EL2 virtualization=on drops cleanly to EL1h and boots shell (#113)"
else
    echo "  FAIL: EL2 entry failed (#113)"
    cat "$el2_log"
    fail=1
fi
rm -f "$el2_log" "$el2_fifo"

# ---- 2. Verify ESC/CSI (#114) + Capabilities + Interactive Slab-Metro UI ----
log=$(mktemp)
fifo=$(mktemp -u)
mkfifo "$fifo"
trap 'exec 3>&- 2>/dev/null || true; rm -f "$log" "$fifo"' EXIT

qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.kshell.elf \
    <"$fifo" >"$log" 2>&1  200>&-&
qpid=$!
exec 3>"$fifo"

wait_for() {
    local i
    for i in $(seq 1 "$3"); do
        if grep -qF "$2" "$1" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

send_bytes() {
    local s=$1 ch
    while [ -n "$s" ]; do
        ch=${s:0:1}
        printf '%s' "$ch" >&3
        sleep 0.005
        s=${s#?}
    done
}

send() {
    local cmd=$1 before p i
    before=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
    send_bytes "$cmd"
    printf '\r' >&3
    for i in $(seq 1 120); do
        p=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
        if [ "$p" -gt "$before" ]; then return 0; fi
        sleep 0.1
    done
    return 1
}

wait_for "$log" "AINAOS> " 100 || true

# #114: standalone ESC clears aborted line without blocking; ESC[3~ (Delete) deletes cleanly
send_bytes "junk"
printf '\033' >&3
sleep 0.12
send "echo after-esc" || true
send_bytes "echo csi-okZ"
printf '\033[3~' >&3
before=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
printf '\r' >&3
for i in $(seq 1 100); do
    p=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
    if [ "$p" -gt "$before" ]; then break; fi
    sleep 0.05
done

# #56, #117: capability registry + double-buffered UI + lock/home/drawer/tap + harness
send "debug on"             || true
send "cap"                  || true
send "ui 48000000"          || true
send "screen lock"          || true
send "$(peek_at 0 0)"      || true
send "tap 400 2000"         || true
send "$(peek_at 0 0)"      || true
send "tap 600 700"          || true
send "$(peek_at 100 700)"      || true
send "tap 100 700"          || true
send "tap 200 450"          || true
send "$(peek_at 48 60)"      || true
send "cap"                  || true
send "screen home"          || true
send "drawer core"          || true
send "focus 0"              || true
send "$(peek_at 12 300)"      || true
send "kpd"                  || true
send "kpd 1"                || true
send "kpd 1 650"            || true
send "$(peek_at 60 2440)"      || true
send "kpd 1 650"            || true
send "screen home"          || true
send "touch"                || true
send "touch 44 44 17"       || true

exec 3>&-
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

expect() {
    local pat=$1 desc=$2
    if grep -qF "$pat" "$log"; then
        echo "  ok: $desc"
    else
        echo "  FAIL: missing '$pat' ($desc)"
        fail=1
    fi
}

expect "after-esc"                                      "standalone ESC does not stall shell (#114)"
if tr -d '\r' <"$log" | grep -qx "csi-ok"; then
    echo "  ok: CSI Delete sequence ESC[3~ handled without ~ leak (#114)"
else
    echo "  FAIL: CSI Delete sequence failed (#114)"
    fail=1
fi
expect "SYS.INFO  [LIVE]"                               "capability registry lists live SYS.INFO"
expect "APP.DEMO  [LIVE]"                               "capability registry lists live APP.DEMO (#142 stubs retired)"
expect "screen: lock"                                   "switched to Metro Lock screen (#125 tranche 2)"
expect "peek 0x0000000048000000 = 0xFF141414FF141414"   "Lock Screen ink ground, no slab bands (#125 tranche 2)"
expect "tap: hit=0"                                     "tap on Lock Screen unlocked back to Home"
expect "peek 0x0000000048000000 = 0xFF141414FF141414"   "Home Screen background restored to ink (#141414)"
expect "tap: hit=7"                                     "tapping Camera tile switched to CAPTURE drawer"
expect "peek 0x00000000483D8790 = 0xFF1E1E1EFF1E1E1E"   "CAPTURE drawer card is Metro dark (#1E1E1E) #125t2"
expect "AINA:OK [ACT:SYS.INFO]"                        "tapping CAPTURE card triggers LLM -> SYS.INFO (#142)"
expect "tap: hit=1"                                     "tapping Harness tile opens Workspace + queries status"
expect "peek 0x00000000480546C0 = 0xFF2B6AFFFF2B6AFF"   "Harness Workspace orange accent bar on dark title (#125 tranche 2)"
expect "SYS.INFO  [LIVE] calls=2"                       "capability call counter incremented by card + tile taps"
expect "peek 0x00000000481A5E30 = 0xFF5EFFDFFF5EFFDF"   "focus 0 draws lime focus border around Harness tile"
expect "kpd: raw=0x0000000000000000 events=0"           "kpd initial state clean"
expect "kpd: evt=1"                                     "kpd debounced short press emits NEXT (1)"
expect "kpd: evt=4"                                     "kpd >=600ms long press emits one-shot LONG (4)"
expect "peek 0x0000000048D674F0 = 0xFF5EFFDFFF5EFFDF"   "long press toggled Full-Screen Console view (#42/#46)"
expect "touch: I2C2 0x20 mfr_id=0x0000000000000001"     "I2C2 Synaptics 0x20 RMI4 probe succeeds (#44/#45)"
expect "touch: xy=300,300"                              "Synaptics 12-bit RMI4 coords decode cleanly and trigger tap"

if grep -qF "unknown command: junk" "$log"; then
    echo "  FAIL: aborted 'junk' before ESC was executed"
    fail=1
fi

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (EL2 drop, ESC/CSI, capabilities, double-buffer UI, screens, drawers, tap)"
    exit 0
fi

echo "--- guest log ---"
cat "$log"
echo "RESULT: FAIL"
exit 1
