#!/bin/bash
# Unit test: expdb boot logging + EL0 syscall path (#108, phase 2).
#
# test_expdb.sh drives the EL1 kernel shell (expdb/expdbdump). This
# test proves the other two producers end-to-end in one boot:
#
#   1. boot/start.S unconditionally runs expdb_init + logs the
#      platform_init stage (comp "boot") and the scheduler stage
#      (comp "sched") — no shell command involved.
#   2. The EL0 shell `log <text>` command appends an INFO record
#      (comp "sh") via SYS_EXPDB_LOG (34), with user pointers
#      validated in the kernel.
#
# Build: `make expdbelf` (default QEMU payload — ainafs.S excluded —
# with -DINIT_SELFTEST -DINIT_LOOP_DEFAULT -DEXPDB_BOOT_SELFTEST; the
# last makes start.S point the MMC stub at 0x46000000 before the boot
# expdb_init, with NO afs_mount, so init's SYS_AINA_MOUNT returns
# -ENODEV cleanly and the loop-default fallback spawns {sh}).
#
# The harness loads the same sparse GPT disk as test_expdb.sh at
# 0x46000000. The boot expdb_init finds the expdb partition and logs
# seq 1 and 2 before init even starts. After `log phase2-marker-text`
# (seq 3) the ring is read back
# out of guest RAM with the QEMU monitor (memsave of the physical
# ring region: 0x46000000 + (156928+16384)*512 = 0x4b4a0000, 2 MiB)
# and decoded with the real host decoder.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_expdb_phase2 =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"; [ -n "${qpid:-}" ] && kill "$qpid" 2>/dev/null || true' EXIT

# --- Build the RAM disk image (GPT + sparse ring space) --------------------
python3 - "$tmp" <<'PY'
import struct, sys, zlib

tmp = sys.argv[1]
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
assert len(parts) == 19 and parts[12] == ("expdb", 156928, 177407)

count = 19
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
struct.pack_into("<Q", hdr, 32, 122142719)
struct.pack_into("<Q", hdr, 40, 1024)
struct.pack_into("<Q", hdr, 48, 122141695)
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

# Ring end LBA = expdb first (156928) + offset (16384) + records (4096).
total = (156928 + 16384 + 4096) * 512
with open(f"{tmp}/disk.bin", "wb") as f:
    f.write(bytes(mbr) + bytes(hdr) + bytes(arr))
    f.truncate(total)  # sparse: all ring slots read back as zeroes
print(f"  built RAM disk image ({total} bytes, sparse)")
PY

# --- Build the expdbelf acceptance image ------------------------------------
make --no-print-directory PLATFORM=qemu expdbelf >/dev/null \
    && ok "expdbelf image built" || bad "expdbelf build failed"

# --- Boot QEMU and drive the EL0 shell --------------------------------------
log="$tmp/expdb2_qemu.log"
fifo="$tmp/expdb2_qemu.fifo"
mkfifo "$fifo"
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -device "loader,file=$tmp/disk.bin,addr=0x46000000" \
    -display none -nic none -serial stdio \
    -monitor "unix:$tmp/mon.sock,server,nowait" \
    -kernel build/ainaos.qemu.expdb.elf \
    <"$fifo" >"$log" 2>&1  200>&-&
qpid=$!
exec 3>"$fifo"

wait_for() {
    local i
    for i in $(seq 1 "$2"); do
        if grep -qF "$1" "$log" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

prompt_count() {
    grep -oF 'sh> ' "$log" 2>/dev/null | wc -l | tr -d ' '
}

send_bytes() {
    local fd=$1 s=$2 ch
    while [ -n "$s" ]; do
        ch=${s:0:1}
        printf '%s' "$ch" >&"$fd"
        sleep 0.01
        s=${s#?}
    done
}

send() {
    local fd=$1 cmd=$2 before i
    before=$(prompt_count)
    send_bytes "$fd" "$cmd"
    printf '\r' >&"$fd"
    for i in $(seq 1 80); do
        if [ "$(prompt_count)" -gt "$before" ]; then return 0; fi
        sleep 0.1
    done
    return 1
}

if wait_for "sh> " 150; then
    ok "EL0 shell prompt appeared (boot reached init fallback {sh})"
else
    bad "EL0 shell prompt never appeared"
fi

send 3 "log" || true
sleep 0.3
grep -qF "log: usage: log <text> (to expdb ring)" "$log" \
    && ok "bare \`log\` prints usage" \
    || bad "bare \`log\` did not print usage"

send 3 "log phase2-marker-text" || true
sleep 0.3
grep -qF "log:  ok" "$log" \
    && ok "EL0 \`log\` via SYS_EXPDB_LOG succeeded (log:  ok)" \
    || bad "EL0 \`log\` did not report ok"

# --- Read the ring back out of guest RAM via the monitor ---------------------
python3 - "$tmp" <<'PY' && ok "monitor memsave dumped the RAM ring region" \
    || bad "monitor memsave failed"
import socket, sys, time

tmp = sys.argv[1]
sock_path = f"{tmp}/mon.sock"
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(15)
for _ in range(60):
    try:
        s.connect(sock_path)
        break
    except OSError:
        time.sleep(0.25)
else:
    raise SystemExit("monitor socket never appeared")

buf = b""
def read_prompt():
    global buf
    while b"(qemu)" not in buf:
        chunk = s.recv(4096)
        if not chunk:
            raise SystemExit("monitor closed unexpectedly")
        buf += chunk
    i = buf.index(b"(qemu)")
    out, buf = buf[:i], buf[i + 6:]
    return out

read_prompt()  # greeting
s.sendall(f'memsave 0x4b4a0000 2097152 "{tmp}/ring.bin"\n'.encode())
read_prompt()
s.sendall(b"quit\n")
s.close()
PY

kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true
qpid=""

# --- Decode the RAM-dumped ring and assert all three producers --------------
python3 - "$tmp" <<'PY' && ok "boot seq1/2 + EL0 seq3 decode clean (comps boot/sched/sh)" \
    || bad "RAM-dumped ring decode mismatch"
import json, subprocess, sys

tmp = sys.argv[1]
out = subprocess.run(
    [sys.executable, "tools/expdb_decode.py", f"{tmp}/ring.bin", "--json"],
    capture_output=True, text=True)
assert out.returncode == 0, f"decoder rc={out.returncode}: {out.stderr}"
doc = json.loads(out.stdout)
recs = doc["records"]
assert [r["seq"] for r in recs] == [1, 2, 3], recs
assert doc["summary"]["valid_records"] == 3, doc["summary"]
assert doc["summary"]["corrupt_records"] == 0, doc["summary"]
assert doc["summary"]["gaps"] == [], doc["summary"]
assert doc["records"][0]["component"] == "boot", recs[0]
assert doc["records"][0]["message"] == "AINAOS boot: platform_init done", recs[0]
assert doc["records"][1]["component"] == "sched", recs[1]
assert doc["records"][1]["message"] == "AINAOS boot: scheduler initialised", recs[1]
assert doc["records"][2]["component"] == "sh", recs[2]
assert doc["records"][2]["message"] == "phase2-marker-text", recs[2]
for r in recs:
    assert r["level_name"] == "INFO", r
print("  ring: seq1 boot/platform_init, seq2 sched/scheduler, seq3 sh/phase2-marker")
PY

rc=0; python3 tools/expdb_decode.py "$tmp/ring.bin" --strict >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] \
    && ok "--strict exits 0 on the kernel-produced ring" \
    || bad "--strict on RAM-dumped ring exited $rc, want 0"

# CRC must catch a flipped byte in the kernel-produced record (seq 3).
cp "$tmp/ring.bin" "$tmp/ring_corrupt.bin"
python3 - "$tmp/ring_corrupt.bin" <<'PY'
import sys
p = sys.argv[1]
d = bytearray(open(p, "rb").read())
d[2 * 512 + 100] ^= 0xFF  # inside slot 2 (seq 3) message field
open(p, "wb").write(bytes(d))
PY
python3 - "$tmp" <<'PY' && ok "CRC flags flipped byte in seq3, seq1/2 stay valid" \
    || bad "CRC corruption handling on RAM dump wrong"
import json, subprocess, sys

tmp = sys.argv[1]
out = subprocess.run(
    [sys.executable, "tools/expdb_decode.py", f"{tmp}/ring_corrupt.bin", "--json"],
    capture_output=True, text=True)
doc = json.loads(out.stdout)
assert doc["summary"]["valid_records"] == 2, doc["summary"]
assert doc["summary"]["corrupt_records"] == 1, doc["summary"]
assert [r["seq"] for r in doc["records"]] == [1, 2], doc["records"]
assert doc["corrupt"][0]["seq"] == 3, doc["corrupt"]
assert "crc mismatch" in doc["corrupt"][0]["reason"], doc["corrupt"]
print("  seq3 corrupt (crc mismatch), seq1/2 valid")
PY

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (boot stage records + EL0 SYS_EXPDB_LOG + RAM ring decode #108)"
    exit 0
fi

echo "RESULT: FAIL"
tail -40 "$log" 2>/dev/null || true
exit 1
