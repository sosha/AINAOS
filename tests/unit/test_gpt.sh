#!/bin/bash
# Unit test: GPT parser (#31 acceptance, #104 shell commands).
#
# QEMU virt has no eMMC, so kernel/gpt.S runs against a RAM-resident GPT
# image served by hal/mmc_stub_qemu.S. Four images are loaded with
# QEMU's loader device:
#   0x46000000  good19   - count=19, the exact MT6795 device table
#                          (from backups/stock-20261130/pgpt.img when
#                          present, else the embedded copy below)
#   0x46100000  good128  - count=128, UEFI-standard layout
#   0x46200000  badarr   - one flipped byte in the partition array
#   0x46300000  badhdr   - one flipped byte in the GPT header
# The test drives the shell: `gpt <base>`, `part list <base>`,
# `part find <name> <base>` and checks the listings, the find result,
# and that both corruptions are detected and reported.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_gpt =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# --- Build the four GPT images -------------------------------------------
python3 - "$tmp" "$root" <<'PY'
import struct, zlib, sys, os

tmp, root = sys.argv[1], sys.argv[2]

# Device table (name, first_lba, last_lba). Prefer the real backup so the
# test proves "part list matches the device table" against ground truth.
parts = None
pgpt = os.path.join(root, "backups/stock-20261130/pgpt.img")
if os.path.exists(pgpt):
    d = open(pgpt, "rb").read()
    count = struct.unpack_from("<I", d, 512 + 80)[0]
    parts = []
    for i in range(count):
        e = d[1024 + i * 128 : 1024 + (i + 1) * 128]
        name = e[56:128].decode("utf-16-le").rstrip("\x00")
        first, last = struct.unpack_from("<QQ", e, 32)
        parts.append((name, first, last))
    print(f"  using device table from pgpt.img ({count} partitions)")
else:
    print("  pgpt.img not present; using embedded device table")
    parts = [
        ("proinfo", 1024, 7167), ("nvram", 7168, 17407),
        ("protect1", 17408, 37887), ("protect2", 37888, 58367),
        ("seccfg", 58368, 58879), ("lk", 58880, 59647),
        ("boot", 59648, 92415), ("recovery", 92416, 125183),
        ("secro", 125184, 137471), ("para", 137472, 138495),
        ("logo", 138496, 154879), ("frp", 154880, 156927),
        ("expdb", 156928, 177407), ("tee1", 177408, 187647),
        ("tee2", 187648, 212991), ("system", 212992, 6094847),
        ("cache", 6094848, 6963199), ("userdata", 6963200, 122108927),
        ("flashinfo", 122108928, 122141695),
    ]
assert len(parts) == 19 and parts[6][0] == "boot" and parts[6][1] == 59648

def build(path, count, entries, corrupt=None):
    arr = bytearray(count * 128)
    for i, (name, first, last) in enumerate(entries):
        e = bytearray(128)
        e[0:16] = bytes(range(1, 17))          # non-zero type GUID
        e[16:32] = bytes(range(17, 33))        # unique GUID
        struct.pack_into("<QQ", e, 32, first, last)
        e[56 : 56 + len(name) * 2] = name.encode("utf-16-le")
        arr[i * 128 : (i + 1) * 128] = e
    arr_crc = zlib.crc32(bytes(arr)) & 0xFFFFFFFF
    if corrupt == "arr":
        arr[10] ^= 0x01                        # stale CRC -> parser must reject

    hdr = bytearray(512)
    hdr[0:8] = b"EFI PART"
    struct.pack_into("<I", hdr, 8, 0x00010000)          # revision 1.0
    struct.pack_into("<I", hdr, 12, 92)                 # header size
    struct.pack_into("<Q", hdr, 24, 1)                  # current LBA
    struct.pack_into("<Q", hdr, 32, 122142719)          # backup LBA
    struct.pack_into("<Q", hdr, 40, 1024)               # first usable
    struct.pack_into("<Q", hdr, 48, 122141695)          # last usable
    struct.pack_into("<Q", hdr, 72, 2)                  # entry array LBA
    struct.pack_into("<I", hdr, 80, count)
    struct.pack_into("<I", hdr, 84, 128)
    struct.pack_into("<I", hdr, 88, arr_crc)
    struct.pack_into("<I", hdr, 16, 0)
    hdr_crc = zlib.crc32(bytes(hdr[:92])) & 0xFFFFFFFF
    struct.pack_into("<I", hdr, 16, hdr_crc)
    if corrupt == "hdr":
        hdr[40] ^= 0x01                        # stale header CRC -> reject

    mbr = bytearray(512)
    mbr[446 + 4] = 0xEE                        # protective type
    struct.pack_into("<I", mbr, 446 + 8, 1)
    struct.pack_into("<I", mbr, 446 + 12, 0xFFFFFFFF)
    mbr[510:512] = b"\x55\xaa"

    open(path, "wb").write(bytes(mbr) + bytes(hdr) + bytes(arr))

build(f"{tmp}/good19.bin", 19, parts)
build(f"{tmp}/good128.bin", 128, [
    ("boot", 59648, 92415), ("cache", 6094848, 6963199),
    ("userdata", 6963200, 122108927)])
build(f"{tmp}/badarr.bin", 19, parts, corrupt="arr")
build(f"{tmp}/badhdr.bin", 19, parts, corrupt="hdr")
print("  built good19/good128/badarr/badhdr images")
PY

# --- Boot QEMU with the images in RAM --------------------------------------
make --no-print-directory PLATFORM=qemu kernshell >/dev/null

log="$tmp/gpt_qemu.log"
fifo="$tmp/gpt_qemu.fifo"
mkfifo "$fifo"
exec 4<>"$fifo"
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -device "loader,file=$tmp/good19.bin,addr=0x46000000" \
    -device "loader,file=$tmp/good128.bin,addr=0x46100000" \
    -device "loader,file=$tmp/badarr.bin,addr=0x46200000" \
    -device "loader,file=$tmp/badhdr.bin,addr=0x46300000" \
    -nographic -nic none -kernel build/ainaos.qemu.kshell.elf \
    <"$fifo" >"$log" 2>&1  200>&-&
qpid=$!

for i in $(seq 1 100); do
    if grep -qF 'AINAOS> ' "$log" 2>/dev/null; then break; fi
    sleep 0.1
done

q_send() {
    local s=$1 before
    before=$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')
    while [ -n "$s" ]; do printf '%s' "${s:0:1}" >&4; sleep 0.005; s=${s#?}; done
    printf '\r' >&4
    for i in $(seq 1 100); do
        if [ "$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')" -gt "$before" ]; then break; fi
        sleep 0.05
    done
}

q_send "gpt 0x46000000"
q_send "part find boot 0x46000000"
q_send "gpt 0x46100000"
q_send "gpt 0x46200000"
q_send "gpt 0x46300000"
q_send "part find nosuchpart 0x46000000"

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

# --- Assertions -------------------------------------------------------------
grep -qF "[6] boot start=59648  end=92415  size=32768" "$log" \
    && ok "19-entry device table lists boot at its real LBA" \
    || bad "device-table listing mismatch (want [6] boot start=59648 ...)"
grep -qF "[18] flashinfo" "$log" \
    && ok "19-entry listing ends at flashinfo (index 18)" \
    || bad "flashinfo entry missing from 19-entry listing"
grep -qF "part: boot lba=59648" "$log" \
    && ok "part find boot -> lba 59648" \
    || bad "part find boot did not return 59648"
grep -qF "[0] boot start=59648" "$log" \
    && ok "128-entry UEFI layout also parses" \
    || bad "128-entry listing missing"
n_flash=$(grep -cF "[18] flashinfo" "$log" || true)
[ "$n_flash" -eq 1 ] \
    && ok "128-entry listing does not invent a 19th partition" \
    || bad "flashinfo listed $n_flash times (want 1)"
grep -qF "GPT: partition array CRC mismatch" "$log" \
    && ok "corrupt partition array detected and reported" \
    || bad "partition-array corruption NOT detected"
grep -qF "GPT: header CRC mismatch" "$log" \
    && ok "corrupt GPT header detected and reported" \
    || bad "header corruption NOT detected"
grep -qF "part: err=0x" "$log" \
    && ok "part find of unknown name reports an error" \
    || bad "unknown-name find did not error"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (GPT 19/128-entry parse, part find, corrupt CRC rejection)"
    exit 0
fi

echo "RESULT: FAIL"
cat "$log"
exit 1
