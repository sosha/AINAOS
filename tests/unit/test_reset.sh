#!/bin/bash
# Unit test: TOPRGU reset fallback (#48).
#
# kernel/shell/shell.S do_reboot/do_poweroff accept
# `reboot --fallback` / `poweroff --fallback` to force the
# fallback path (the PSCI attempt is skipped). hal/reset_hal.S
# implements platform_reset_fallback: in the -DRESET_HAL_TEST build
# (make resetself) the TOPRGU register block is swapped for a fake
# file g_reset_fake_regs + g_reset_fake_count, so the QEMU test can
# assert the exact write sequence:
#   MODE   = 0x22000000 | ENABLE | AUTO_RESTART (0x22000011)
#   LENGTH = 1
#   RESTART = 0x1971
#   SWRST  = 0x1209
#   count  = 4
# The syscall SYS_REBOOT/SYS_POWEROFF handlers also fall back to
# the same routine when the PSCI call returns (refusal).
#
# No device use; QEMU only.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_reset =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu resetself >/dev/null \
    && ok "resetself image built" || { echo "  FAIL: resetself build"; exit 1; }

elf=build/ainaos.qemu.resetself.elf
reg=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_reset_fake_regs" {print "0x"$1}')
cnt=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_reset_fake_count" {print "0x"$1}')
if [ -z "$reg" ] || [ -z "$cnt" ]; then
    echo "  FAIL: fake reset symbols missing (reg=$reg cnt=$cnt)"
    exit 1
fi

# hex addresses for reg+0, +4, +8, +0xc
r=$((16#${reg#0x}))
a0=$reg
a1=$(printf '0x%08x' $((r+4)))
a2=$(printf '0x%08x' $((r+8)))
a3=$(printf '0x%08x' $((r+12)))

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

send "debug on"
send "reboot --fallback"
send "poweroff --fallback"
send "peek $a0"
send "peek $a1"
send "peek $a2"
send "peek $a3"
send "peek $cnt"

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

grep -qF "reboot: TOPRGU watchdog reset" "$log" \
    && ok "fallback banner printed" || bad "fallback banner missing"
grep -qF "reboot: fallback returned (no reset)" "$log" \
    && ok "reboot fallback return line printed" || bad "reboot fallback return line missing"
grep -qF "poweroff: TOPRGU reset fallback (PMIC off map unknown)" "$log" \
    && ok "poweroff fallback banner printed" || bad "poweroff fallback banner missing"
grep -qF "poweroff: fallback returned (no reset)" "$log" \
    && ok "poweroff fallback return line printed" || bad "poweroff fallback return line missing"
grep -qF "= 0x0000000122000011" "$log" \
    && ok "MODE = 0x22000011 (word0)" || bad "MODE word wrong"
grep -qF "= 0x0000197100000001" "$log" \
    && ok "LENGTH = 1 (word1)" || bad "LENGTH word wrong"
grep -qF "= 0x0000120900001971" "$log" \
    && ok "RESTART = 0x1971 (word2)" || bad "RESTART word wrong"
grep -qF "= 0x0000000000001209" "$log" \
    && ok "SWRST = 0x1209 (word3)" || bad "SWRST word wrong"
grep -qF "= 0x0000000000000004" "$log" \
    && ok "count = 4" || bad "count word wrong"
grep -qF "debug: 1" "$log" \
    && ok "debug gate enabled" || bad "debug gate not enabled"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (TOPRGU reset fallback #48)"
    exit 0
fi
echo "RESULT: FAIL"
exit 1
