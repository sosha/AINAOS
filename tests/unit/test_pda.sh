#!/bin/bash
# Unit test: PDA apps screens (#49) — Notes, Calculator, Files.
#
# Boots the kernshell image and drives the new screens through the
# shell: `screen notes|calc|files`, `note <slot> <text>`, and `tap`
# injection on the Notes slot bands / Calculator key grid. State is
# verified by peeking the backing globals (g_notes_buf, g_note_focus,
# g_calc_acc, g_files_count). QEMU has no MMC, so Files must report
# g_files_count == 0 (placeholder card). Physical touch is #45/#137.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_pda =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu kernshell >/dev/null \
    && ok "kernshell image built" || { echo "  FAIL: kernshell build"; exit 1; }

elf=build/ainaos.qemu.kshell.elf
notes_buf=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_notes_buf"{print $1}')
note_focus=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_note_focus"{print $1}')
calc_acc=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_calc_acc"{print $1}')
calc_entry=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_calc_entry"{print $1}')
files_count=$(aarch64-linux-gnu-nm "$elf" | awk '$3=="g_files_count"{print $1}')
if [ -z "$notes_buf" ] || [ -z "$calc_acc" ] || [ -z "$files_count" ]; then
    echo "  FAIL: PDA globals missing from image"; exit 1
fi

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

# Send a command prompt-synchronized (guest renders are slow under TCG;
# pipelined input can lose CR bytes — see test_clock).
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

# wait for first prompt
for i in $(seq 1 300); do
    [ "$(prompt_count)" -ge 1 ] && break
    sleep 0.1
done

slot1=$(printf '0x%x' $((16#$notes_buf + 32)))
send "screen notes"
send "note 1 hello notes"
send "peek $slot1"
send "tap 100 400"          # notes slot 1 band -> focus 1, hit 21
send "peek 0x$note_focus"
send "screen calc"
send "tap 204 1100"         # 1 (row3 col0)
send "tap 544 1100"         # 2 (row3 col1)
send "tap 1224 740"         # + (row1 col3)
send "tap 884 1100"         # 3 (row3 col2)
send "tap 1224 920"         # = (row2 col3)
send "peek 0x$calc_acc"     # expect 15
send "peek 0x$calc_entry"   # expect 15
send "tap 204 560"          # C  (row0 col0)
send "peek 0x$calc_acc"     # expect 0
send "tap 544 1100"         # 2
send "tap 1224 1100"        # 0 (row3 col3)
send "tap 544 560"          # / (row0 col1)
send "tap 204 920"          # 4 (row2 col0)
send "tap 1224 920"         # =
send "peek 0x$calc_acc"     # expect 5
send "screen files"
send "peek 0x$files_count"  # expect 0 on QEMU (no MMC/GPT)

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true
trap - EXIT

grep -qF "screen: notes" "$log" && ok "screen notes selects Notes" || bad "screen notes missing"
grep -qF "note OK 1" "$log" && ok "note 1 sets slot" || bad "note OK line missing"
grep -qF "tap: hit=21" "$log" && ok "notes slot tap hit=21" || bad "notes tap hit missing"
grep -qF "tap: hit=1" "$log" && ok "calc digit tap hit=1" || bad "calc digit tap missing"
grep -qF "screen: calc" "$log" && ok "screen calc selects Calculator" || bad "screen calc missing"
grep -qF "screen: files" "$log" && ok "screen files selects Files" || bad "screen files missing"

python3 - "$log" "$slot1" "0x$note_focus" "0x$calc_acc" "0x$calc_entry" "0x$files_count" <<'PYEOF' \
    && ok "peeked state: note text/focus, calc 12+3=15, C=0, 20/4=5, files=0" \
    || bad "peeked PDA state wrong"
import re, sys
log = open(sys.argv[1], errors="ignore").read()
addrs = [int(a, 16) for a in sys.argv[2:]]
slot1, focus_a, acc_a, entry_a, files_a = addrs
vals = {}
for a, v in re.findall(r"peek 0x([0-9a-fA-F]+) = 0x([0-9a-fA-F]+)", log):
    vals.setdefault(int(a, 16), []).append(bytes.fromhex(v.rjust(16, "0"))[::-1])

def words(addr):
    return [w[:4] for w in vals.get(addr, [])]

def u32s(addr):
    import struct
    return [struct.unpack("<I", w)[0] for w in words(addr)]

assert vals.get(slot1) and vals[slot1][-1][:8] == b"hello no", vals.get(slot1)
assert u32s(focus_a) and u32s(focus_a)[-1] == 1, u32s(focus_a)
assert u32s(acc_a) == [15, 0, 5], u32s(acc_a)
assert u32s(entry_a) and u32s(entry_a)[-1] == 15, u32s(entry_a)
assert u32s(files_a) and u32s(files_a)[-1] == 0, u32s(files_a)
print("  peeked:", vals.get(slot1), u32s(focus_a), u32s(acc_a), u32s(entry_a), u32s(files_a))
PYEOF

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (PDA Notes/Calculator/Files screens #49)"
    exit 0
fi
echo "--- pda log tail ---"
tail -40 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
