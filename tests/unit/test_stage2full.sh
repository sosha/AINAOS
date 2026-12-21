#!/bin/bash
# Unit test: full-kernel stage-2 image (#105 task 2) - `make stage2full`
# links the payload at the stage-2 load address (0x46200000) and wraps
# it with tools/stage2.py --text; the stage-1 loader must CRC-verify it
# from the GPT 'cache' partition, jump to entry 0, and the full kernel
# must boot to the EL1 shell there.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_stage2full =="
fail=0
ok()   { echo "  ok: $1"; }
bad()  { echo "  FAIL: $1"; fail=1; }
qpid=""

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"; if [ -n "${qpid:-}" ]; then kill "$qpid" 2>/dev/null || true; fi' EXIT

# --- Build the full-kernel stage-2 image ------------------------------------
make --no-print-directory PLATFORM=qemu stage2full >/dev/null \
    && ok "stage2full image built" || { echo "  FAIL: stage2full build"; exit 1; }

# --- Host-side header/CRC verification ---------------------------------------
python3 - "$root/build/stage2full.bin" <<'PY' && ok "stage2full header+CRC verify" || bad "stage2full header+CRC verify"
import struct, sys, zlib

blob = open(sys.argv[1], "rb").read()
assert len(blob) >= 32, "blob shorter than header"
magic = blob[0:8]
version, entry, text_size, data_size, bss_size, crc = struct.unpack_from("<IIIIII", blob, 8)
assert magic == b"AINA\x00\x00\x00\x00", f"bad magic {magic!r}"
assert version == 1 and entry == 0 and text_size > 0, (version, entry, text_size)
region = blob[32:32 + text_size] + blob[32 + text_size:32 + text_size + data_size]
assert (zlib.crc32(region) & 0xFFFFFFFF) == crc, "crc32 mismatch"
print(f"  stage2full: version={version} entry={entry} text_size={text_size} crc ok")
PY

# --- GPT RAM disk: boot@1024, cache@4096 (stage2full blob at cache first LBA)
python3 - "$tmp" "$root/build/stage2full.bin" <<'PY'
import struct, sys, zlib

tmp = sys.argv[1]
blob_path = sys.argv[2]
blob = open(blob_path, "rb").read()
# Size the disk/partition from the actual blob: the full-kernel
# stage-2 image outgrew the old fixed 2 MiB cache partition (#145).
cache_sectors = (len(blob) + 511) // 512
cache_last = 4096 + cache_sectors - 1
total_sectors = cache_last + 1024          # slack for backup GPT
parts = [("boot", 1024, 4095), ("cache", 4096, cache_last)]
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
struct.pack_into("<Q", hdr, 32, total_sectors - 1)
struct.pack_into("<Q", hdr, 40, 1024)
struct.pack_into("<Q", hdr, 48, cache_last)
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

with open(f"{tmp}/disk_full.bin", "wb") as f:
    f.write(bytes(mbr) + bytes(hdr) + bytes(arr))
    f.truncate(total_sectors * 512)
    f.seek(4096 * 512)  # cache first LBA
    f.write(blob)
print("  built GPT RAM disk (cache@4096 with stage2full blob)")
PY

# --- Stage-1 acceptance image (STAGE2_BOOT_SELFTEST) -------------------------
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

# --- Run: stage-1 jumps to the full kernel at 0x46200000 ---------------------
log_full="$tmp/full.log"
run_boot "$tmp/disk_full.bin" "$log_full"

if wait_for "$log_full" "AINAOS stage2: jumping to entry=0x0000000046200000" 150; then
    ok "stage2full: boot reported jump to CRC-verified entry"
else
    bad "stage2full: no jump line in boot log"
fi

if wait_for "$log_full" "AINAOS v0.1" 200; then
    ok "stage2full: full kernel banner printed at load address"
else
    bad "stage2full: kernel banner missing"
fi

if wait_for "$log_full" 'AINAOS> ' 200; then
    send_cmd "echo s2full-ok" "$log_full" || true
    if grep -qF "s2full-ok" "$log_full"; then
        ok "stage2full: EL1 shell reachable at load address"
    else
        bad "stage2full: shell did not answer at load address"
    fi
else
    bad "stage2full: no shell prompt at load address"
fi
stop_boot

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (full-kernel stage2 image: linked at load addr + CRC + jump to shell #105)"
    exit 0
fi

echo "--- full log ---"
cat "$log_full" 2>/dev/null || true
echo "RESULT: FAIL"
exit 1
