#!/bin/bash
# Unit test: Settings screen brightness/volume (#49).
#
# Boots the pwrself image (-DPWRKEY_HAL_TEST: fake PMIC/PWM regs).
# `screen settings` selects screen 11; BRIGHT-/+ taps step the
# persisted brightness index and drive pwm_set_level (asserted via
# the fake DISP_PWM0 CON_1 duty field + EN bit); VOL+ taps step the
# stored volume (audio driver pending, value persists).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_settings =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu pwrself >/dev/null \
    && ok "pwrself image built" || { echo "  FAIL: pwrself build"; exit 1; }

elf=build/ainaos.qemu.pwrself.elf
reg=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_pwm_fake_regs" {print "0x"$1}')
vol=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_settings_volume" {print "0x"$1}')
if [ -z "$reg" ] || [ -z "$vol" ]; then
    echo "  FAIL: settings symbols missing (reg=$reg vol=$vol)"
    exit 1
fi
r=$((16#${reg#0x}))
en0=$reg
con1=$(printf '0x%08x' $((r+0x14)))   # DISP_PWM0 CON_1 fake word

tmp=$(mktemp -d)
fifo="$tmp/in.fifo"
log="$tmp/out.log"
mkfifo "$fifo"
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel "$elf" \
    <"$fifo" >"$log" 2>&1 &
qpid=$!
exec 4<>"$fifo"
trap 'kill "$qpid" 2>/dev/null || true; exec 4>&- 2>/dev/null || true' EXIT

prompt_count() { grep -aoF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' '; }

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

for i in $(seq 1 300); do
    [ "$(prompt_count)" -ge 1 ] && break
    sleep 0.1
done

send "debug on"
send "screen settings"
send "tap 200 1070"          # BRIGHT- : idx 8 -> 7 (level 896)
send "peek $con1"
send "tap 1000 1070"         # BRIGHT+ : idx 7 -> 8 (level 1023)
send "tap 1000 1070"         # BRIGHT+ : clamped at 8
send "peek $con1"
send "tap 1000 1370"         # VOL+ : 8 -> 9
send "peek $vol"
for i in 1 2 3 4 5 6 7 8; do send "tap 200 1070"; done  # BRIGHT- x8 -> idx 0
send "peek $con1"
send "peek $en0"

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true
trap - EXIT

grep -qF "screen: settings" "$log" && ok "screen settings selects Settings" || bad "screen settings missing"
grep -qF "tap: hit=60" "$log" && ok "BRIGHT- tap hit=60" || bad "BRIGHT- hit missing"
grep -qF "tap: hit=61" "$log" && ok "BRIGHT+ tap hit=61" || bad "BRIGHT+ hit missing"
grep -qF "tap: hit=63" "$log" && ok "VOL+ tap hit=63" || bad "VOL+ hit missing"
# CON_1/EN/volume peeks parsed by address (8-byte reads, LE words):
python3 - "$log" "$con1" "$en0" "$vol" <<'PYEOF' \
    && ok "CON_1 duty sequence 896/1023-clamp/0, EN cleared at idx0, volume=9" \
    || bad "peeked PWM/volume state wrong"
import re, sys
log = open(sys.argv[1], errors="ignore").read()
con1_a, en_a, vol_a = [int(a, 16) for a in sys.argv[2:]]
vals = {}
for a, v in re.findall(r"peek 0x([0-9a-fA-F]+) = 0x([0-9a-fA-F]+)", log):
    vals.setdefault(int(a, 16), []).append(int(v, 16) & 0xFFFFFFFF)
con1 = vals.get(con1_a, [])
assert con1[:1] == [0x038003FF], con1          # idx7: 896<<16 | 1023
assert con1[1:2] == [0x03FF03FF], con1         # idx8 clamped: 1023<<16 | 1023
assert con1[-1:] == [0x000003FF], con1         # idx0: duty 0, period only
assert vals.get(en_a) and vals[en_a][-1] == 0, vals.get(en_a)
assert vals.get(vol_a) and vals[vol_a][-1] == 9, vals.get(vol_a)
print("  peeked con1:", [hex(x) for x in con1], "en:", vals.get(en_a), "vol:", vals.get(vol_a))
PYEOF

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (Settings brightness/volume #49)"
    rm -rf "$tmp"
    exit 0
fi
echo "--- settings log tail ---"
tail -40 "$log" 2>/dev/null || true
rm -rf "$tmp"
echo "RESULT: FAIL"
exit 1
