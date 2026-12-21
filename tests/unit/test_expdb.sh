#!/bin/bash
# Unit test: persistent expdb log (#108).
#
# QEMU virt has no eMMC, so kernel/expdb.S runs against a RAM-resident
# disk image served by hal/mmc_stub_qemu.S: a GPT with the real
# 19-entry device table (expdb at first_lba=156928, size 20480 blocks)
# backed by a sparse file large enough to contain the ring at
# expdb + 8 MiB (4096 records x 512 B).
#
# Coverage:
#   1. `expdb <base>` inits, logs seq=1, prints ring status.
#   2. A second `expdb <base>` re-scans the ring and resumes at
#      seq=2 (persistence across re-init == across reboot, because
#      the scan derives the next seq purely from on-disk records).
#   3. `expdbdump <base>` emits EXPDBREC hex lines; the test
#      reconstructs the raw records and runs the real host decoder
#      (tools/expdb_decode.py) on kernel-produced bytes.
#   4. Host-side decoder cases: corrupt CRC flagged (and --strict
#      exits 3), non-record blocks skipped, seq ordering after ring
#      wrap with a gap, truncated tail, empty file exits 2.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_expdb =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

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

# --- Boot QEMU and drive the shell ------------------------------------------
make --no-print-directory PLATFORM=qemu kernshell >/dev/null

log="$tmp/expdb_qemu.log"
fifo="$tmp/expdb_qemu.fifo"
mkfifo "$fifo"
exec 4<>"$fifo"
qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -device "loader,file=$tmp/disk.bin,addr=0x46000000" \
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
    for i in $(seq 1 200); do
        if [ "$(grep -oF 'AINAOS> ' "$log" 2>/dev/null | wc -l | tr -d ' ')" -gt "$before" ]; then break; fi
        sleep 0.05
    done
}

q_send "expdb 0x46000000"
q_send "expdb 0x46000000"
q_send "expdbdump 0x46000000"

exec 4>&- 2>/dev/null || true
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

# --- In-guest assertions ------------------------------------------------------
# Boot logs stage records unconditionally (boot/start.S #108) plus the
# shell_run SHELL_MARK expdb records: on bare QEMU the stub base is
# unset so all of them drop (dropped=5 as of 67e88de) before the shell
# sets a real base. That counter survives expdb_init. (Was dropped=2
# before the touch bring-up added marker logs; verified pre-existing
# at 67e88de, independent of the fonts change.)
grep -qF "expdb: valid=1 base=173312 seq=2 slot=1 records=0 written=1 werr=0 dropped=5" "$log" \
    && ok "first expdb command: init ok at expdb+8MiB (lba 173312), seq=1 logged" \
    || bad "first expdb status line mismatch (want valid=1 base=173312 seq=2 slot=1 records=0 written=1 werr=0 dropped=5)"
grep -qF "expdb: valid=1 base=173312 seq=3 slot=2 records=1 written=1" "$log" \
    && ok "second expdb command: re-scan resumed at seq=2 (persistence), logged seq=2" \
    || bad "second expdb status line mismatch (want seq=3 slot=2 records=1)"
grep -qF "expdbdump: records=2" "$log" \
    && ok "expdbdump emitted both records" \
    || bad "expdbdump did not report 2 records"
grep -qF "expdb: err=" "$log" \
    && bad "expdb reported an error in the success path" \
    || ok "no expdb error reported"

# --- Reconstruct raw records from EXPDBREC hex and run the decoder ---------
python3 - "$log" "$tmp" <<'PY' && ok "kernel records decode via tools/expdb_decode.py (JSON)" || bad "decoder rejected kernel-produced records"
import json, re, subprocess, sys

log_path, tmp = sys.argv[1], sys.argv[2]
raw = bytearray(2 * 512)
found = 0
for line in open(log_path, errors="replace"):
    m = re.search(r"EXPDBREC slot=(\d+) seq=(\d+) hex=([0-9A-Fa-f]+)", line)
    if not m:
        continue
    slot = int(m.group(1))
    data = bytes.fromhex(m.group(3))
    assert len(data) == 512, f"record hex must be 512 bytes, got {len(data)}"
    raw[slot * 512:(slot + 1) * 512] = data
    found += 1
assert found == 2, f"expected 2 EXPDBREC lines, found {found}"
open(f"{tmp}/raw.bin", "wb").write(bytes(raw))

out = subprocess.run(
    [sys.executable, "tools/expdb_decode.py", f"{tmp}/raw.bin", "--json"],
    capture_output=True, text=True)
assert out.returncode == 0, f"decoder rc={out.returncode}: {out.stderr}"
doc = json.loads(out.stdout)
recs = doc["records"]
assert [r["seq"] for r in recs] == [1, 2], recs
assert doc["summary"]["valid_records"] == 2 and doc["summary"]["corrupt_records"] == 0
for r in recs:
    assert r["level"] == 3 and r["level_name"] == "INFO", r
    assert r["component"] == "shell", r
    assert r["message"] == "expdb shell command", r
    assert isinstance(r["timestamp_ns"], int) and r["timestamp_ns"] >= 0, r
print("  decoder JSON: seqs 1,2 INFO shell 'expdb shell command' (CRC ok)")
PY

python3 tools/expdb_decode.py "$tmp/raw.bin" >"$tmp/raw.txt" \
    && grep -qF 'level=INFO comp=shell' "$tmp/raw.txt" \
    && grep -qF 'seq=1 ' "$tmp/raw.txt" \
    && grep -qF "valid=2 corrupt=0" "$tmp/raw.txt" \
    && ok "decoder text output lists both records with summary" \
    || bad "decoder text output mismatch"

# --- Corruption: flip one message byte, CRC must catch it ---------------------
cp "$tmp/raw.bin" "$tmp/corrupt.bin"
python3 - "$tmp/corrupt.bin" <<'PY'
import sys
p = sys.argv[1]
d = bytearray(open(p, "rb").read())
d[100] ^= 0xFF  # inside slot 0 message field -> CRC mismatch
open(p, "wb").write(bytes(d))
PY

python3 - "$tmp" <<'PY' && ok "decoder flags CRC-corrupt record, keeps the valid one" || bad "corrupt-record handling wrong"
import json, subprocess, sys
tmp = sys.argv[1]
out = subprocess.run(
    [sys.executable, "tools/expdb_decode.py", f"{tmp}/corrupt.bin", "--json"],
    capture_output=True, text=True)
doc = json.loads(out.stdout)
assert doc["summary"]["valid_records"] == 1 and doc["summary"]["corrupt_records"] == 1, doc["summary"]
assert doc["records"][0]["seq"] == 2 and doc["corrupt"][0]["seq"] == 1, doc
assert "crc mismatch" in doc["corrupt"][0]["reason"], doc["corrupt"]
print("  corrupt slot0 reported, seq=2 still valid")
PY

rc=0; python3 tools/expdb_decode.py "$tmp/corrupt.bin" --strict >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 3 ] \
    && ok "--strict exits 3 on corruption" \
    || bad "--strict exit code was $rc, want 3"

rc=0; python3 tools/expdb_decode.py "$tmp/raw.bin" --strict >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] \
    && ok "--strict exits 0 on a clean log" \
    || bad "--strict on clean log exited $rc, want 0"

# --- Synthetic wrap/gap/truncated-tail case (host encoder) --------------------
python3 - "$tmp" <<'PY' && ok "decoder sorts wrapped seqs, reports gap 4099, skips other/truncated" || bad "synthetic wrap/gap decode mismatch"
import json, struct, subprocess, sys, zlib

tmp = sys.argv[1]

def record(seq, ts_ns, level, comp, msg, corrupt=False):
    b = bytearray(512)
    struct.pack_into("<IIQ", b, 0, 0x314C5841, seq, ts_ns)
    struct.pack_into("<IHH", b, 16, level, len(msg), len(comp))
    struct.pack_into("<I", b, 28, 1)
    b[32:32 + len(comp)] = comp
    b[64:64 + len(msg)] = msg
    crc = zlib.crc32(bytes(b)) & 0xFFFFFFFF
    struct.pack_into("<I", b, 24, crc ^ (1 if corrupt else 0))
    return bytes(b)

buf = bytearray()
buf += record(4097, 2_500_000_000, 1, b"mmc", b"msdc timeout")          # slot 0 (wrapped)
buf += record(4098, 2_600_000_000, 3, b"boot", b"stage2 loaded")        # slot 1
buf += b"\xff" * 512                                                     # erased/other block
buf += record(4100, 2_700_000_000, 0, b"panic", b"AINAOS PANIC")        # slot 3 (4099 missing)
buf += record(4101, 2_800_000_000, 4, b"dbg", b"torn write", corrupt=True)
buf += b"\x00" * 100                                                     # truncated tail
open(f"{tmp}/synth.bin", "wb").write(bytes(buf))

out = subprocess.run(
    [sys.executable, "tools/expdb_decode.py", f"{tmp}/synth.bin", "--json"],
    capture_output=True, text=True)
doc = json.loads(out.stdout)
s = doc["summary"]
assert [r["seq"] for r in doc["records"]] == [4097, 4098, 4100], doc["records"]
assert s["gaps"] == ["4099"], s
assert s["corrupt_records"] == 1 and s["other_blocks"] == 1 and s["truncated_tail_bytes"] == 100, s
r0 = doc["records"][0]
assert r0["timestamp_ms"] == 2500 and r0["level_name"] == "ERROR" and r0["component"] == "mmc", r0
assert r0["message"] == "msdc timeout", r0
print("  synth: seqs 4097,4098,4100 sorted; gaps=[4099]; corrupt=1 other=1 tail=100")
PY

# --- Fixture matrix (tests/fixtures/expdb) -----------------------------------
# Deterministic synthetic dumps exercise the decoder's corrupt-block and
# truncated-tail reporting without needing a device or a live QEMU run.
python3 tests/fixtures/expdb/make_fixtures.py "$tmp/fixtures" >/dev/null
python3 - "$tmp/fixtures" <<'PY' && ok "fixture matrix: corrupt headers, torn tails, gaps/duplicates" || bad "fixture matrix mismatch"
import json, os, subprocess, sys

fixtures = sys.argv[1]
decoder = "tools/expdb_decode.py"

def run(name, *args):
    p = subprocess.run(
        [sys.executable, decoder, os.path.join(fixtures, name), *args],
        capture_output=True, text=True)
    doc = json.loads(p.stdout) if "--json" in args else None
    return p, doc

# clean: no corruption, no tail, strict clean
p, d = run("clean.bin", "--json")
assert p.returncode == 0, p.stderr
s = d["summary"]
assert s["valid_records"] == 3 and s["corrupt_records"] == 0, s
assert s["truncated_tail_bytes"] == 0 and s["truncated_tail_state"] == "none", s
assert run("clean.bin", "--strict")[0].returncode == 0

# corrupt: each header failure is classified and the safe header fields survive
p, d = run("corrupt.bin", "--json")
assert p.returncode == 0, p.stderr
s = d["summary"]
assert s["valid_records"] == 1 and s["corrupt_records"] == 4, s
reasons = " | ".join(c["reason"] for c in d["corrupt"])
assert "bad version 2" in reasons, reasons
assert "msg_len 449 out of range" in reasons, reasons
assert "comp_len 33 out of range" in reasons, reasons
assert "crc mismatch" in reasons, reasons
bad_version = [c for c in d["corrupt"] if c["seq"] == 2][0]
assert bad_version["version"] == 2 and bad_version["msg_len"] == 11, bad_version
assert run("corrupt.bin", "--strict")[0].returncode == 3
text = run("corrupt.bin")[0].stdout
assert "CORRUPT offset=" in text and "version=2" in text, text

# truncated tails: zero/erased padding is benign, magic/nonzero is torn
for name, state in (("truncated_zero.bin", "zero"),
                    ("truncated_erased.bin", "erased")):
    p, d = run(name, "--json")
    s = d["summary"]
    assert s["valid_records"] == 1 and s["truncated_tail_bytes"] == 100, s
    assert s["truncated_tail_state"] == state, s
    assert not s["truncated_tail_magic"], s
    assert s["truncated_tail_nonzero_bytes"] == 0, s
    assert run(name, "--strict")[0].returncode == 0, name

p, d = run("truncated_magic.bin", "--json")
s = d["summary"]
assert s["truncated_tail_bytes"] == 64 and s["truncated_tail_state"] == "nonzero", s
assert s["truncated_tail_magic"] and s["truncated_tail_nonzero_bytes"] > 0, s
assert run("truncated_magic.bin", "--strict")[0].returncode == 3
text = run("truncated_magic.bin")[0].stdout
assert "TRUNCATED" in text and "torn record" in text, text

p, d = run("truncated_partial_magic.bin", "--json")
s = d["summary"]
assert s["truncated_tail_state"] == "nonzero" and s["truncated_tail_partial_magic"], s
assert run("truncated_partial_magic.bin", "--strict")[0].returncode == 3

# mixed: sequence gap + duplicate + non-record block all reported together
p, d = run("mixed.bin", "--json")
s = d["summary"]
assert [r["seq"] for r in d["records"]] == [10, 12, 12], d["records"]
assert s["gaps"] == ["11"] and s["duplicate_seqs"] == [12], s
assert s["other_blocks"] == 1, s
assert run("mixed.bin", "--strict")[0].returncode == 3
text = run("mixed.bin")[0].stdout
assert "gaps=11" in text and "duplicate_seqs=12" in text, text

print("  clean 3/0; corrupt 1/4 (version/msg_len/comp_len/CRC);")
print("  tails zero/erased benign, magic/partial torn -> strict 3;")
print("  mixed gap=11 duplicate=12 other=1")
PY

# --- Empty file: no records -> exit 2 ------------------------------------------
: > "$tmp/empty.bin"
rc=0; python3 tools/expdb_decode.py "$tmp/empty.bin" >"$tmp/empty.txt" 2>&1 || rc=$?
[ "$rc" -eq 2 ] && grep -qF "valid=0" "$tmp/empty.txt" \
    && ok "empty dump exits 2 with valid=0" \
    || bad "empty-file handling wrong (rc=$rc)"

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (expdb ring init/resume/write, decoder JSON+text, CRC corrupt, wrap/gap)"
    exit 0
fi

echo "RESULT: FAIL"
cat "$log"
exit 1

