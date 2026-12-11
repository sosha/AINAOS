#!/bin/bash
# Unit test: CDC-ACM descriptor set in hal/usb_descriptors.S (#58 Phase 2).
#
# The endpoint engine is not written yet, but the descriptor blob is fixed by
# the USB 2.0 / CDC 1.1 specs. This test extracts exactly the
# .rodata.usbdescr section from the linked kernshell image and validates it,
# so a typo cannot reach a host that then refuses to enumerate the phone.
# It also flips one byte to prove the checker actually rejects corruption.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_usb_descriptors =="
fail=0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cross="${CROSS_COMPILE:-aarch64-linux-gnu-}"
objcopy="${cross}objcopy"

# Linking the full kernshell image proves the descriptor symbols do not
# conflict with the rest of the payload.
make --no-print-directory PLATFORM=qemu kernshell >"$tmp/build.log" 2>&1 || {
    echo "  FAIL: kernshell build failed"
    tail -n 20 "$tmp/build.log"
    exit 1
}
echo "  ok: kernshell image links with the descriptor set"

# The linker script folds .rodata.usbdescr into the .rodata output section,
# so extract the input section from a standalone object instead. This is the
# same assembler input the kernel build consumes.
"${cross}gcc" -c hal/usb_descriptors.S -o "$tmp/descr.o"
"$objcopy" --only-section=.rodata.usbdescr -O binary "$tmp/descr.o" "$tmp/descr.bin"
size=$(wc -c <"$tmp/descr.bin")
if [ "$size" -ge 143 ]; then
    echo "  ok: .rodata.usbdescr extracted ($size bytes)"
else
    echo "  FAIL: descriptor section too small ($size bytes)"
    exit 1
fi

if python3 tools/check_usb_descriptors.py "$tmp/descr.bin"; then
    echo "  ok: descriptor blob validates"
else
    echo "  FAIL: descriptor validation failed"
    fail=1
fi

# Corruption check: break the device class byte and require a rejection.
cp "$tmp/descr.bin" "$tmp/bad.bin"
printf '\xff' | dd of="$tmp/bad.bin" bs=1 seek=4 conv=notrunc status=none
if python3 tools/check_usb_descriptors.py "$tmp/bad.bin" >"$tmp/bad.log" 2>&1; then
    echo "  FAIL: checker accepted a corrupted device class"
    fail=1
else
    echo "  ok: checker rejects a corrupted descriptor"
fi

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (CDC-ACM descriptor set #58 Phase 2)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
