#!/bin/bash
# Unit test: PMIC power-key + backlight blank (#46/#47, #43 subset).
#
# hal/pwrkey_hal.S polls the MT6331 PWRKEY edge (INT_STATUS0 bit0)
# and debounced level (TOPSTATUS bit1); hal/pwm_hal.S drives
# DISP_PWM0 duty. The pwrself image (-DPWRKEY_HAL_TEST) swaps both
# for fake state, so QEMU can drive the real service paths:
# `pwrkey inject` latches a press, the idle-loop poll toggles the
# backlight blank, peek asserts the fake CON_1 duty field, and a
# 2 s hold requests poweroff (shell_execute consumes the request).
#
# No device use; QEMU only.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_pwrkey =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu pwrself >/dev/null \
    && ok "pwrself image built" || { echo "  FAIL: pwrself build"; exit 1; }

elf=build/ainaos.qemu.pwrself.elf
reg=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_pwm_fake_regs" {print "0x"$1}')
write_log=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_pwm_fake_writes" {print "0x"$1}')
write_count=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_pwm_fake_write_count" {print "0x"$1}')
if [ -z "$reg" ] || [ -z "$write_log" ] || [ -z "$write_count" ]; then
    echo "  FAIL: PWM fake symbols missing (reg=$reg writes=$write_log count=$write_count)"
    exit 1
fi
r=$((16#${reg#0x}))
con1=$(printf '0x%08x' $((r+0x14)))   # DISP_PWM0 CON_1 fake word
wl=$((16#${write_log#0x}))
seq0=$(printf '0x%08x' $((wl+16)))     # first pwm_set_level write after pwm_init
seq1=$(printf '0x%08x' $((wl+24)))
seq2=$(printf '0x%08x' $((wl+32)))
seq3=$(printf '0x%08x' $((wl+40)))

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
prompt_count() { grep -aoF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' '; }
for i in $(seq 1 300); do
    [ "$(prompt_count)" -ge 1 ] && break
    sleep 0.1
done

send() {
    local before p i ch s=$1
    before=$(prompt_count)
    while [ -n "$s" ]; do
        ch=${s:0:1}
        printf '%s' "$ch" >&4
        sleep 0.01
        s=${s#?}
    done
    printf '\r' >&4
    for i in $(seq 1 200); do
        p=$(prompt_count)
        [ "$p" -gt "$before" ] && return 0
        sleep 0.1
    done
    echo "  send timeout: $1" >&2
    return 1
}

send "debug on"
send "pwrkey"
send "peek $con1"
# Press: inject latches edge+deb; the idle poll consumes the edge
# (toggle) within the 1 s send sleep. Release right after so the
# hold stays well under the 2 s long-press threshold.
send "pwrkey inject"
send "pwrkey release"
send "pwrkey"
send "peek $con1"
send "peek $seq0"
send "peek $seq1"
send "peek $seq2"
send "peek $seq3"
send "peek $write_count"
send "pwrkey inject"
send "pwrkey release"
send "pwrkey"
send "peek $con1"
# Long press: inject (edge toggles blank in the idle poll), then hold
# past the soft and hard thresholds without sending any more input.
send "pwrkey inject"
sleep 3
grep -qF "poweroff: long-press (PWRKEY)" "$log" \
    && ok "long-press starts shutdown without more input" \
    || bad "long-press waited for more input before shutdown"
send "echo alive"

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

grep -qF "pwrkey: down=0 blank=0" "$log" \
    && ok "idle status: down=0 blank=0" || bad "idle status line missing"
grep -qF "= 0x0000000001F403FF" "$log" \
    && ok "CON_1 seeded duty=500 period=1023" || bad "seeded CON_1 mismatch"
grep -qF "= 0x000003FF00000014" "$log" \
    && ok "PWM blank sequence writes duty before enable" || bad "PWM duty write order wrong"
grep -qF "= 0x0000000000000000" "$log" \
    && ok "PWM blank sequence disables EN after duty" || bad "PWM EN write order wrong"
grep -qF "= 0x0000000100000008" "$log" \
    && ok "PWM blank sequence pulses COMMIT high" || bad "PWM COMMIT high missing"
grep -qF "= 0x0000000000000008" "$log" \
    && ok "PWM blank sequence clears COMMIT" || bad "PWM COMMIT clear missing"
grep -qF "= 0x0000000000000006" "$log" \
    && ok "PWM fake log recorded init and first blank writes" || bad "PWM write log count wrong"
grep -qF "pwrkey: injected" "$log" \
    && ok "inject accepted" || bad "inject line missing"
grep -qF "pwrkey: down=0 blank=1" "$log" \
    && ok "press toggled backlight blank" || bad "blank toggle missing"
grep -qF "= 0x00000000000003FF" "$log" \
    && ok "CON_1 duty zeroed while blank (period kept)" || bad "blanked CON_1 mismatch"
n0=$(grep -oF "pwrkey: down=0 blank=0" "$log" | wc -l)
[ "$n0" -ge 2 ] \
    && ok "second press unblanked" || bad "unblank missing (count=$n0)"
grep -qF "poweroff: long-press (PWRKEY)" "$log" \
    && ok "long-press requested poweroff" || bad "long-press line missing"

# The restored-duty peek is the second 0x01f403ff occurrence.
n=$(grep -oF "= 0x0000000001F403FF" "$log" | wc -l)
[ "$n" -ge 2 ] \
    && ok "CON_1 duty restored after unblank" || bad "restored CON_1 mismatch (count=$n)"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (PMIC power-key poll + PWM blank/unblank + long-press #46)"
    exit 0
fi
echo "--- pwrkey log tail ---"
tail -40 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
