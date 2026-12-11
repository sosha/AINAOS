#!/bin/bash
# Unit test: the flat payload starts at _start (regression test for issue #75).
#
# LK loads the raw boot image at 0x40080000 and jumps to its first byte, so the
# flat image must begin with _start. The original bug linked boot/panic.S first:
# `panic` sat at 0x40080000 while the ELF entry point still pointed at _start
# (0x40080020), so `qemu -kernel build/ainaos.elf` worked but the flashed .bin
# started in panic before .bss/UART init and hung. Checking the ELF entry point
# alone cannot catch that: the flat image layout is what matters.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_flat_entry =="

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail=0

for p in qemu mt6795; do
    make --no-print-directory PLATFORM="$p" build >/dev/null

    elf="build/ainaos.$p.elf"
    bin="build/ainaos.$p.bin"

    addr=$(aarch64-linux-gnu-nm -n "$elf" | awk '$3 == "_start" { print $1 }')
    entry=$(aarch64-linux-gnu-readelf -h "$elf" |
        awk '/Entry point address/ { print $4 }')

    # Flat binary starts with the .text.boot payload: byte 0 is _start.
    aarch64-linux-gnu-objcopy -O binary --only-section=.text.boot \
        "$elf" "$tmp/entry-$p.bin"
    n=$(stat -c%s "$tmp/entry-$p.bin")

    if [ "$addr" != "0000000040080000" ] || [ "$entry" != "0x40080000" ]; then
        echo "  $p: FAIL (_start=$addr entry=$entry, want 0x40080000)"
        fail=1
    elif ! cmp -n "$n" "$tmp/entry-$p.bin" "$bin"; then
        echo "  $p: FAIL (flat binary does not start with .text.boot)"
        fail=1
    else
        echo "  $p: PASS (_start at 0x40080000, flat binary starts with .text.boot)"
    fi
done

# Boot the raw image directly: QEMU loads -kernel <raw> at 0x40080000, exactly
# what LK does on the phone. The ELF happened to boot even with the bug.
log="$tmp/serial.log"
set +e
timeout 3 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.bin \
    </dev/null >"$log" 2>&1 200>&-
set -e

if grep -q "AINAOS boot/start.S v0.1" "$log"; then
    echo "  raw bin: PASS (boots from the flat image)"
else
    echo "  raw bin: FAIL (no boot banner from -kernel build/ainaos.qemu.bin)"
    head -c 128 "$log" | od -An -tx1
    fail=1
fi

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (flat payload starts at _start and boots)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
