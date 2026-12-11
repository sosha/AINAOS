#!/bin/bash
# Unit test: Stage-2 boot wiring (#105) — the boot-time
# load_stage2_from_cache in boot/start.S must locate 'cache' via GPT on
# the harness RAM disk, CRC-verify the stage-2 blob, and jump to it
# (valid image: payload writes "HI"); a 1-bit-corrupted image must fall
# back to the built-in payload and reach the shell.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_stage2_boot =="
fail=0
ok()   { echo "  ok: $1"; }
bad()  { echo "  FAIL: $1"; fail=1; }
qpid=""

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"; if [ -n "${qpid:-}" ]; then kill "$qpid" 2>/dev/null || true; fi' EXIT

# --- Stage-2 blobs: valid + 1-bit-corrupted ---------------------------------
python3 tools/stage2.py --out "$tmp/stage2_good.bin" >/dev/null
python3 - "$tmp/stage2_good.bin" "$tmp/stage2_bad.bin" <<'PY'
import sys
b = bytearray(open(sys.argv[1], "rb").read())
b[32 + 16] ^= 0x01  # flip 1 bit inside the payload text -> CRC failure
open(sys.argv[2], "wb").write(b)
PY

# --- GPT RAM disks: boot@1024, cache@4096 (blob at cache first LBA) ---------
python3 - "$tmp" <<'PY'
import struct, sys, zlib

tmp = sys.argv[1]
parts = [("boot", 1024, 4095), ("cache", 4096, 8191)]
count = len(parts)
arr = bytearray(count * 128)
for i, (name, first, last) in enumerate(parts):
    e = bytearray(128)
    e[0:16] = bytes(range(1, 17))
    e[16:32] = bytes(range(17, 33))
    struct.pack_into("<QQ", e, 32, first, last)
    e[56 : 56 + len(name) * 2] = name.encode("utf-16-le")
    arr[i * 128 : (i + 1) * 128] = e
arr_crc = zlib.crc32(bytes(arr)) & 0xFFFFFFFF

hdr = bytearray(512)
hdr[0:8] = b"EFI PART"
struct.pack_into("<I", hdr, 8, 0x00010000)
struct.pack_into("<I", hdr, 12, 92)
struct.pack_into("<Q", hdr, 24, 1)
struct.pack_into("<Q", hdr, 32, 8191)
struct.pack_into("<Q", hdr, 40, 1024)
struct.pack_into("<Q", hdr, 48, 8190)
struct.pack_into("<Q", hdr, 72, 2)
struct.pack_into("<I", hdr, 80, count)
struct.pack_into("<I", hdr, 84, 128)
struct.pack_into("<I", hdr, 88, arr_crc)
struct.pack_into("<I", hdr, 16, 0)
struct.pack_into("<I", hdr, 16, zlib.crc32(bytes(hdr[:92])) & 0xFFFFFFFF)

mbr = bytearray(512)
mbr[446 + 4] = 0xEE
struct.pack_into("<I", mbr, 446 + 8, 1)
struct.pack_into("<I", mbr, 446 + 12, 0xFFFFFFFF)
mbr[510:512] = b"\x55\xaa"

for tag in ("good", "bad"):
    blob = open(f"{tmp}/stage2_{tag}.bin", "rb").read()
    with open(f"{tmp}/disk_{tag}.bin", "wb") as f:
        f.write(bytes(mbr) + bytes(hdr) + bytes(arr))
        f.truncate(8192 * 512)
        f.seek(4096 * 512)  # cache first LBA
        f.write(blob)
print("  built GPT RAM disks (cache@4096 with stage2 blob)")
PY

# --- Boot-wiring acceptance image -------------------------------------------
make --no-print-directory PLATFORM=qemu stage2bootelf >/dev/null \
    && ok "stage2bootelf image built" || bad "stage2bootelf build failed"

wait_for() {
    local i
    for i in $(seq 1 "$3"); do
        if grep -qF "$2" "$1" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

run_boot() {
    # $1 = disk image, $2 = log path; sets qpid, leaves QEMU running
    local disk=$1 log=$2 fifo="$2.fifo"
    rm -f "$fifo"
    mkfifo "$fifo"
    qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
        -device "loader,file=$disk,addr=0x46000000" \
        -nographic -nic none -kernel build/ainaos.qemu.stage2boot.elf \
        <"$fifo" >"$log" 2>&1  200>&-&
    qpid=$!
    exec 4<>"$fifo"
}

stop_boot() {
    exec 4>&- 2>/dev/null || true
    if [ -n "${qpid:-}" ]; then
        kill "$qpid" 2>/dev/null || true
        wait "$qpid" 2>/dev/null || true
        qpid=""
    fi
    return 0
}

send_cmd() {
    # $1 = command, $2 = log; send via fd 4 and wait for a fresh prompt
    local cmd=$1 log=$2 before p i ch
    before=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
    while [ -n "$cmd" ]; do
        ch=${cmd:0:1}
        printf '%s' "$ch" >&4
        sleep 0.005
        cmd=${cmd#?}
    done
    printf '\r' >&4
    for i in $(seq 1 120); do
        p=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
        if [ "$p" -gt "$before" ]; then return 0; fi
        sleep 0.1
    done
    return 1
}

# --- Run 1: valid stage-2 -> boot jumps, payload runs ------------------------
log_good="$tmp/good.log"
run_boot "$tmp/disk_good.bin" "$log_good"
if wait_for "$log_good" "AINAOS stage2: jumping to entry=0x0000000046200000" 150; then
    ok "valid stage2: boot reported jump to CRC-verified entry"
else
    bad "valid stage2: no jump line in boot log"
fi
sleep 0.3
if tr -d '\r' <"$log_good" | grep -qx "HI"; then
    ok "valid stage2: payload executed (wrote HI via UART)"
else
    bad "valid stage2: payload output missing"
fi
stop_boot

# --- Run 2: corrupted stage-2 -> fallback, shell still reachable ------------
log_bad="$tmp/bad.log"
run_boot "$tmp/disk_bad.bin" "$log_bad"
if wait_for "$log_bad" "AINAOS stage2: fallback to built-in payload" 150; then
    ok "corrupt stage2: boot fell back to built-in payload"
else
    bad "corrupt stage2: no fallback line in boot log"
fi
if wait_for "$log_bad" 'AINAOS> ' 100; then
    send_cmd "echo s2-fallback-ok" "$log_bad" || true
    if grep -qF "s2-fallback-ok" "$log_bad"; then
        ok "corrupt stage2: shell reachable after fallback"
    else
        bad "corrupt stage2: shell did not answer after fallback"
    fi
else
    bad "corrupt stage2: no shell prompt after fallback"
fi
stop_boot

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (stage2 boot wiring: GPT cache locate + CRC jump + corrupt fallback #105)"
    exit 0
fi

echo "--- good log ---"
cat "$log_good" 2>/dev/null || true
echo "--- bad log ---"
cat "$log_bad" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
