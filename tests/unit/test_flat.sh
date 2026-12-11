#!/bin/bash
# Unit test: flat AINA binary loader (#52).
#
# Builds the -DEXEC_SELFTEST image, which embeds a flat user binary produced by
# tools/mkainabin.py and:
#   1. copies it, flips the stored CRC, and requires flat_exec to reject it with
#      -ENOEXEC *before* creating a task;
#   2. loads the real image into a new task and runs it at EL0.
#
# The user program checks argc/argv/envp, zeroed bss, and a string from the
# initialised data segment, then exits through the syscall ABI.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_flat =="

make --no-print-directory PLATFORM=qemu execelf >/dev/null

fail=0
log=$(mktemp)
bad=$(mktemp)
trap 'rm -f "$log" "$bad"' EXIT

# Host-side format check and a negative CRC check.
if python3 tools/mkainabin.py --verify build/flat_hello.aina >/dev/null 2>&1; then
    echo "  ok: mkainabin --verify accepts the built image"
else
    echo "  FAIL: mkainabin --verify rejected the built image"
    fail=1
fi

cp build/flat_hello.aina "$bad"
python3 - "$bad" <<'PY'
import sys
p = sys.argv[1]
b = bytearray(open(p, "rb").read())
b[-1] ^= 1
open(p, "wb").write(b)
PY
if python3 tools/mkainabin.py --verify "$bad" >/dev/null 2>&1; then
    echo "  FAIL: mkainabin --verify accepted a corrupted payload"
    fail=1
else
    echo "  ok: mkainabin --verify rejects a corrupted payload"
fi

set +e
timeout 6 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M -nographic \
    -nic none -kernel build/ainaos.qemu.exec.elf </dev/null >"$log" 2>&1 200>&-
set -e

expect() {
    needle="$1"
    label="$2"
    if grep -qF "$needle" "$log"; then
        echo "  ok: $label"
    else
        echo "  FAIL: $label"
        fail=1
    fi
}

expect "EXEC: rejected crc" "corrupted CRCs are rejected with an error"
expect "EXEC: self-test: bad CRC rejected" "loader self-test confirms -ENOEXEC"
expect "EXEC: loaded task 1 entry=0x0000004000000000" "valid image loaded into task 1"
expect "FLAT-USER: hello from flat binary" "flat binary executed at EL0"
expect "FLAT-USER: argc=1 envp=NULL" "argc/envp on the initial stack"
expect "FLAT-USER: argv0=hello.aina" "argv[0] passed and printed"
expect "FLAT-USER: data segment ok" "initialised .data segment copied"
expect "LIBAINA: check -42 2b k" "libaina printf-lite %s %d %x %c (#54)"
expect "LIBAINA: puts ok" "libaina puts (#54); memcpy/memset/strcmp self-checks passed"
expect "FLAT-USER: PASS" "user program accepted the load"

rej=$(grep -nF "EXEC: rejected crc" "$log" | head -1 | cut -d: -f1 || true)
ok=$(grep -nF "EXEC: loaded task 1" "$log" | head -1 | cut -d: -f1 || true)
if [ -n "$rej" ] && [ -n "$ok" ] && [ "$rej" -lt "$ok" ]; then
    echo "  ok: CRC rejection happened before any successful load"
else
    echo "  FAIL: CRC rejection is missing or out of order"
    fail=1
fi

if grep -qF "FLAT-USER: FAIL" "$log"; then
    echo "  FAIL: user program reported a failure"
    fail=1
fi

if grep -qiE 'undefined instruction|unhandled exception|kernel panic' "$log"; then
    echo "  FAIL: kernel took an unhandled fault"
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (flat format, CRC rejection before task creation, argv/envp, data/bss, EL0 run)"
