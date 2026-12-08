#!/bin/bash
# Unit test: AINA-FS host CLI tools (#107) and MT6795 MSDC0/GPT verification (#103, #104).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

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

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (AINA-FS host tools + indirect blocks + MSDC0/GPT fixes)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
