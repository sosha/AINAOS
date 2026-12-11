#!/bin/bash
# Unit test: AINA-FS host CLI tools (#107) and MT6795 MSDC0/GPT verification (#103, #104).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_storage =="
fail=0

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

img="$tmp/aina.img"
mkimg="$tmp/mkfs_compat.img"
small_in="$tmp/hello.txt"
big_in="$tmp/weights_80k.bin"
big_out="$tmp/weights_out.bin"

printf 'AINA-FS-HELLO-123\n' >"$small_in"
python3 - "$big_in" <<'PY'
import sys, hashlib
# 80 KiB payload > 12*4096 = 49152 B -> exercises direct[12] AND indirect1[512] blocks
data = bytes((i * 131 + (i >> 8)) & 0xFF for i in range(80 * 1024))
open(sys.argv[1], "wb").write(data)
PY

# 1. tools/ainafs.py round-trip: mkfs -> mkdir -> write -> ls -> stat -> cat -> rm
python3 tools/ainafs.py mkfs "$img" --blocks 256 --inodes 64 >/dev/null
python3 tools/ainafs.py mkdir "$img" /weights
python3 tools/ainafs.py write "$img" "$small_in" /hello.txt
python3 tools/ainafs.py write "$img" "$big_in" /weights/model.q8

ls_root=$(python3 tools/ainafs.py ls "$img" /)
ls_dir=$(python3 tools/ainafs.py ls "$img" /weights)
st_big=$(python3 tools/ainafs.py stat "$img" /weights/model.q8)
python3 tools/ainafs.py cat "$img" /weights/model.q8 "$big_out"
cat_small=$(python3 tools/ainafs.py cat "$img" /hello.txt)

if [ "$cat_small" = "AINA-FS-HELLO-123" ]; then
    echo "  ok: small file write/cat round-trip"
else
    echo "  FAIL: small file mismatch ($cat_small)"
    fail=1
fi

if cmp -s "$big_in" "$big_out"; then
    echo "  ok: 80 KiB indirect1 file write/cat exact binary match"
else
    echo "  FAIL: 80 KiB indirect1 file mismatch"
    fail=1
fi

echo "$ls_root" | grep -qF "hello.txt" && echo "$ls_dir" | grep -qF "model.q8" && \
    echo "$st_big" | grep -qF "size: 81920" && {
    echo "  ok: mkdir, ls, stat metadata verified"
} || {
    echo "  FAIL: ls/stat metadata check failed"
    fail=1
}

python3 tools/ainafs.py rm "$img" /weights/model.q8
if python3 tools/ainafs.py ls "$img" /weights | grep -qF "model.q8"; then
    echo "  FAIL: rm did not remove /weights/model.q8"
    fail=1
else
    echo "  ok: rm removed file cleanly"
fi

# 1b. Double-indirect round-trip: 3 MiB > (12+512)*4096 ~2 MiB -> exercises ind2 too
huge_in="$tmp/weights_3m.bin"
huge_out="$tmp/weights_3m_out.bin"
huge_img="$tmp/aina_huge.img"
python3 - "$huge_in" <<'PY'
import sys
data = bytes((i * 37 + (i >> 10)) & 0xFF for i in range(3 * 1024 * 1024))
open(sys.argv[1], "wb").write(data)
PY
python3 tools/ainafs.py mkfs "$huge_img" --blocks 8192 --inodes 64 >/dev/null
python3 tools/ainafs.py write "$huge_img" "$huge_in" /big.bin
python3 tools/ainafs.py cat "$huge_img" /big.bin "$huge_out"
if cmp -s "$huge_in" "$huge_out"; then
    echo "  ok: 3 MiB double-indirect file write/cat exact binary match"
else
    echo "  FAIL: 3 MiB double-indirect file mismatch"
    fail=1
fi
python3 tools/ainafs.py rm "$huge_img" /big.bin
if python3 tools/ainafs.py ls "$huge_img" / | grep -qF "big.bin"; then
    echo "  FAIL: rm did not remove /big.bin"
    fail=1
else
    echo "  ok: rm freed double-indirect file cleanly"
fi

# 2. Cross-tool compatibility with existing tools/mkfs_aina.py
python3 tools/mkfs_aina.py --blocks 256 --inodes 64 --out "$mkimg" >/dev/null
python3 tools/ainafs.py write "$mkimg" "$small_in" /hello.txt
if [ "$(python3 tools/ainafs.py cat "$mkimg" /hello.txt)" = "AINA-FS-HELLO-123" ]; then
    echo "  ok: tools/ainafs.py interoperates with tools/mkfs_aina.py"
else
    echo "  FAIL: cross-tool mkfs_aina.py compatibility failed"
    fail=1
fi

# 3. Verify MT6795 MSDC0 (0x11230000) & GPT (32 sectors, no 16KB stack frame) codegen
make --no-print-directory PLATFORM=mt6795 build >/dev/null
if aarch64-linux-gnu-objdump -d build/ainaos.mt6795.elf | awk '/<mmc_reg_read>:/,/<mmc_wait_cmd_done>:/' | grep -qE '0x11230000'; then
    echo "  ok: mmc_reg_read/write load MMIO 0x11230000 directly (no adrp bug)"
else
    echo "  FAIL: mmc_reg_read/write missing 0x11230000"
    fail=1
fi

if aarch64-linux-gnu-objdump -d build/ainaos.mt6795.elf | awk '/<gpt_init>:/,/<gpt_done>:/' | grep -qE 'add[[:space:]]+sp, sp, #0x400' && \
   ! aarch64-linux-gnu-objdump -d build/ainaos.mt6795.elf | awk '/<gpt_init>:/,/<gpt_done>:/' | grep -qE 'sp, sp, #0x[1-9a-f][0-9a-f]{3}'; then
    echo "  ok: gpt_init uses BSS g_gpt_array_buf cleanly (zero 16KB stack overflow)"
else
    echo "  FAIL: gpt_init stack allocation check failed"
    fail=1
fi

# 4. Stage-2 header/CRC32 validation & corruption fallback in QEMU (#105)
make --no-print-directory PLATFORM=qemu kernshell >/dev/null
s2_good="$tmp/stage2_good.bin"
s2_bad="$tmp/stage2_bad.bin"
python3 tools/stage2.py --out "$s2_good" >/dev/null
python3 - "$s2_good" "$s2_bad" <<'PY'
import sys
b = bytearray(open(sys.argv[1], "rb").read())
b[32 + 16] ^= 0x01  # flip 1 bit inside the payload text to trigger CRC failure
open(sys.argv[2], "wb").write(b)
PY
s2_len=$(wc -c < "$s2_good" | tr -d ' ')
s2_hex=$(printf '0x%x' "$s2_len")

q_log="$tmp/stage2_qemu.log"
q_fifo="$tmp/stage2_qemu.fifo"
mkfifo "$q_fifo"
exec 4<>"$q_fifo"
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -device "loader,file=$s2_good,addr=0x46000000" \
    -device "loader,file=$s2_bad,addr=0x46100000" \
    -nographic -nic none -kernel build/ainaos.qemu.kshell.elf \
    <"$q_fifo" >"$q_log" 2>&1  200>&-&
qpid=$!

for i in $(seq 1 100); do
    if grep -qF 'AINAOS> ' "$q_log" 2>/dev/null; then break; fi
    sleep 0.1
done
q_send() {
    local s=$1 before ch
    before=$(grep -oF 'AINAOS> ' "$q_log" 2>/dev/null | wc -l | tr -d ' ')
    while [ -n "$s" ]; do ch=${s:0:1}; printf '%s' "$ch" >&4; sleep 0.005; s=${s#?}; done
    printf '\r' >&4
    for i in $(seq 1 80); do
        if [ "$(grep -oF 'AINAOS> ' "$q_log" 2>/dev/null | wc -l | tr -d ' ')" -gt "$before" ]; then break; fi
        sleep 0.05
    done
}
q_send "stage2 0x46000000 $s2_hex"
q_send "stage2 0x46100000 $s2_hex"
exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

if grep -qE "stage2: ok entry=0x00000000462000[0-9a-fA-F]{2}" "$q_log" && grep -qF "stage2: err=-3 fallback" "$q_log"; then
    echo "  ok: Stage-2 CRC32 validation passed and 1-bit corruption triggered fallback (#105)"
else
    echo "  FAIL: Stage-2 validation/fallback check failed"
    cat "$q_log"
    fail=1
fi

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (AINA-FS host tools + indirect blocks + MSDC0/GPT fixes)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
