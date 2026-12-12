#!/bin/bash
# Unit test: LLM weights load from AINA-FS (#68 acceptance: "Weights
# load from disk, not a baked-in blob").
#
# Generates the small preset blob host-side, populates a RAM AINA-FS
# image with it via tools/ainafs.py, boots the llmfself image (EL1
# kernshell + ainfs + FSRAM mount at 0x46000000) under QEMU with the
# FS image loaded at that PA, then drives the EL1 shell:
#   llm load /weights.bin   -> bytes copied into SHM external window
#   llm status              -> daemon selects external weights (SHM_SRC=1)
#   peek LAST_TOK/LOGIT_M   -> matches the Python reference tolerances
#                              used by test_llm_scale_qemu.sh
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_llm_load =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"; if [ -n "${qpid:-}" ]; then kill "$qpid" 2>/dev/null || true; fi' EXIT

# --- weights blob + FS image -------------------------------------------------
bin="$tmp/small.bin"
python3 tools/gen_tiny_llm.py --scale small --bin "$bin" >"$tmp/gen.log" 2>&1 \
    && ok "generated small preset ($(stat -c%s "$bin") bytes)" \
    || { echo "  FAIL: preset generation"; cat "$tmp/gen.log"; exit 1; }
sz=$(stat -c%s "$bin")

python3 tools/ainafs.py mkfs --blocks 2048 --inodes 512 "$tmp/fs.img" >/dev/null
python3 tools/ainafs.py write "$tmp/fs.img" "$bin" /weights.bin >/dev/null
if [ "$(python3 tools/ainafs.py cat "$tmp/fs.img" /weights.bin | md5sum | cut -d' ' -f1)" = "$(md5sum "$bin" | cut -d' ' -f1)" ]; then
    ok "host tool populated /weights.bin in the RAM FS image"
else
    bad "host tool FS population mismatch"
fi

make --no-print-directory PLATFORM=qemu llmfself >/dev/null \
    && ok "llmfself image built" || { echo "  FAIL: llmfself build"; exit 1; }

# --- boot + drive the EL1 shell ---------------------------------------------
fifo="$tmp/in.fifo"
log="$tmp/out.log"
mkfifo "$fifo"
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -device "loader,file=$tmp/fs.img,addr=0x46000000" \
    -nographic -nic none -kernel build/ainaos.qemu.llmfs.elf \
    <"$fifo" >"$log" 2>&1 &
qpid=$!
exec 4<>"$fifo"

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
    for i in $(seq 1 300); do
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

send "llm load /weights.bin" || bad "llm load timed out"
send "llm status" || bad "llm status timed out"
send "peek 0x580000ec" || true
send "peek 0x5800000c" || true

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true
qpid=""

grep -qF "llm: loaded $sz bytes" "$log" \
    && ok "llm load copied $sz bytes from AINA-FS" || bad "llm load line missing"
grep -qF "peek 0x00000000580000EC = 0x0000000000000001" "$log" \
    && ok "external weights selected (SHM_SRC=1)" || bad "SHM_SRC != 1 (external weights not used)"
grep -qF "AINAOS PANIC" "$log" && bad "kernel panicked"

ref_tok=$(sed -n 's/.*top_tok=\([0-9]*\).*/\1/p' "$tmp/gen.log" | head -n1)
ref_milli=$(awk -v v="$(sed -n 's/.*max_logit=\([0-9.]*\).*/\1/p' "$tmp/gen.log" | head -n1)" 'BEGIN{printf "%d", v*1000}')
peek_hex=$(grep -F "peek 0x000000005800000C = " "$log" | tail -n1 | sed -n 's/.*= 0x\([0-9A-Fa-f]*\).*/\1/p')
if [ -n "$peek_hex" ]; then
    read got_tok got_milli <<EOF
$(python3 -c "
v = int('$peek_hex', 16)
tok = v & 0xFFFFFFFF
m = (v >> 32) & 0xFFFFFFFF
m -= 0x100000000 if m >= 0x80000000 else 0
print(tok, m)
")
EOF
    [ "$got_tok" = "$ref_tok" ] \
        && ok "argmax token matches Python ref ($got_tok)" \
        || bad "argmax token $got_tok != Python ref $ref_tok"
    diff=$(( got_milli - ref_milli )); [ "$diff" -lt 0 ] && diff=$(( -diff ))
    [ "$diff" -le 100 ] \
        && ok "NEON logit matches Python ref (diff=${diff}m)" \
        || bad "NEON logit mismatch (diff=${diff}m)"
else
    bad "no peek result for LAST_TOK/LOGIT_M"
fi

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (LLM weights load from AINA-FS via llm load #68)"
    exit 0
fi
echo "--- llm_load log tail ---"
tail -40 "$log" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
