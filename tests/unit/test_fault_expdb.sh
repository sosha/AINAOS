#!/bin/bash
# Unit test: guarded, fatal and EL0 fault records persist in expdb (#225).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi

echo "== test_fault_expdb =="
tmp=$(mktemp -d)
qpid=""
cleanup() {
    if [ -n "$qpid" ]; then
        kill "$qpid" 2>/dev/null || true
        wait "$qpid" 2>/dev/null || true
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT

# RAM-backed GPT with the expdb partition used by the other expdb acceptance
# tests. The ring itself starts zeroed and lives at 0x4b4a0000 in guest RAM.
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
entries = bytearray(len(parts) * 128)
for i, (name, first, last) in enumerate(parts):
    entry = bytearray(128)
    entry[:16] = bytes(range(1, 17))
    entry[16:32] = bytes(range(17, 33))
    struct.pack_into("<QQ", entry, 32, first, last)
    entry[56:56 + len(name) * 2] = name.encode("utf-16-le")
    entries[i * 128:(i + 1) * 128] = entry

header = bytearray(512)
header[:8] = b"EFI PART"
struct.pack_into("<I", header, 8, 0x00010000)
struct.pack_into("<I", header, 12, 92)
struct.pack_into("<Q", header, 24, 1)
struct.pack_into("<Q", header, 32, 122142719)
struct.pack_into("<Q", header, 40, 1024)
struct.pack_into("<Q", header, 48, 122141695)
struct.pack_into("<Q", header, 72, 2)
struct.pack_into("<I", header, 80, len(parts))
struct.pack_into("<I", header, 84, 128)
struct.pack_into("<I", header, 88, zlib.crc32(entries) & 0xFFFFFFFF)
struct.pack_into("<I", header, 16, 0)
struct.pack_into("<I", header, 16, zlib.crc32(header[:92]) & 0xFFFFFFFF)

mbr = bytearray(512)
mbr[446 + 4] = 0xEE
struct.pack_into("<II", mbr, 446 + 8, 1, 0xFFFFFFFF)
mbr[510:512] = b"\x55\xaa"

size = (156928 + 16384 + 4096) * 512
with open(f"{tmp}/disk.bin", "wb") as disk:
    disk.write(mbr + header + entries)
    disk.truncate(size)
PY

make --no-print-directory PLATFORM=qemu faultexpdbelf el0expdbelf >/dev/null

run_and_dump() {
    name="$1"
    image="$2"
    needle="$3"
    log="$tmp/$name.log"
    monitor="$tmp/$name.mon"
    ring="$tmp/$name-ring.bin"

    qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
        -device "loader,file=$tmp/disk.bin,addr=0x46000000" \
        -display none -nic none -serial "file:$log" \
        -monitor "unix:$monitor,server,nowait" \
        -kernel "$image" </dev/null >/dev/null 2>&1 &
    qpid=$!

    found=0
    for _ in $(seq 1 250); do
        if grep -qF "$needle" "$log" 2>/dev/null; then
            found=1
            break
        fi
        if ! kill -0 "$qpid" 2>/dev/null; then break; fi
        sleep 0.1
    done
    if [ "$found" -ne 1 ]; then
        echo "  FAIL: $name did not reach '$needle'"
        sed 's/\r$//' "$log" 2>/dev/null || true
        return 1
    fi

    python3 - "$monitor" "$ring" <<'PY'
import socket, sys, time

sock_path, ring_path = sys.argv[1:]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(15)
for _ in range(60):
    try:
        s.connect(sock_path)
        break
    except OSError:
        time.sleep(0.25)
else:
    raise SystemExit("QEMU monitor socket did not appear")

buf = b""
def read_prompt():
    global buf
    while b"(qemu)" not in buf:
        chunk = s.recv(4096)
        if not chunk:
            raise SystemExit("QEMU monitor closed unexpectedly")
        buf += chunk
    pos = buf.index(b"(qemu)")
    out, buf = buf[:pos], buf[pos + 6:]
    return out

read_prompt()
s.sendall(f'memsave 0x4b4a0000 2097152 "{ring_path}"\n'.encode())
read_prompt()
s.sendall(b"quit\n")
s.close()
PY
kill "$qpid" 2>/dev/null || true
    wait "$qpid" 2>/dev/null || true
    qpid=""
    echo "  ok: $name fault run completed and ring dumped"
}

decode_ring() {
    ring="$1"
    output="$2"
    python3 - "$ring" "$output" <<'PY'
import json, subprocess, sys

ring, output = sys.argv[1:]
result = subprocess.run(
    [sys.executable, "tools/expdb_decode.py", ring, "--json"],
    capture_output=True, text=True)
if result.returncode:
    raise SystemExit(f"decoder failed: {result.stderr}")
doc = json.loads(result.stdout)
if doc["summary"]["corrupt_records"] or doc["summary"]["gaps"]:
    raise SystemExit(f"corrupt or gapped ring: {doc['summary']}")
with open(output, "w", encoding="utf-8") as f:
    json.dump(doc, f)
PY
}

run_and_dump fault build/ainaos.qemu.fault-expdb.elf "AINAOS PANIC"
decode_ring "$tmp/fault-ring.bin" "$tmp/fault.json"
python3 - "$tmp/fault.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
messages = [record["message"] for record in doc["records"]]
tags = [message.split("=", 1)[0] for message in messages
        if message.startswith(("FESR=", "FFAR=", "FELR="))]
assert tags == ["FESR", "FFAR", "FELR"] * 3, tags
print("  ok: two guarded aborts and the fatal EL1 abort each persisted ESR/FAR/ELR")
PY

run_and_dump el0 build/ainaos.qemu.el0-expdb.elf "EL0: killed task"
decode_ring "$tmp/el0-ring.bin" "$tmp/el0.json"
python3 - "$tmp/el0.json" <<'PY'
import json, re, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
messages = [record["message"] for record in doc["records"]]
for tag in ("EL0PID=0x1", "ESR=0x", "FAR=0x40080000", "ELR=0x"):
    assert any(tag in message for message in messages), (tag, messages)
elr = next(message.split("ELR=", 1)[1] for message in messages
           if message.startswith("ELR="))
assert re.fullmatch(r"0x[0-9A-Fa-f]+", elr), elr
print("  ok: EL0PID/ESR/FAR/ELR records decoded from the persistent ring")
PY

echo "RESULT: PASS (guarded, fatal EL1 and EL0 fault records persisted in expdb)"
