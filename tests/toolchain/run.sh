#!/usr/bin/env bash
# Verify the AArch64 toolchain and QEMU without a phone.
# Usage: bash tests/toolchain/run.sh
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
cd "$here"

echo "== versions =="
aarch64-linux-gnu-gcc --version | head -1
aarch64-linux-gnu-ld --version | head -1
qemu-system-aarch64 --version | head -1
dtc --version

echo "== build =="
rm -f hello.elf
aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie \
    -Wl,--build-id=none -Wl,-Ttext=0x40080000 -o hello.elf hello.S

echo "== run =="
set +e
out=$(timeout 5 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -display none -serial stdio -nic none -kernel hello.elf 2>&1)
code=$?
set -e
echo "$out"
echo "qemu exit: $code (124 = timeout, expected)"

if echo "$out" | grep -q "AINAOS toolchain OK"; then
    echo "RESULT: PASS"
else
    echo "RESULT: FAIL"
    exit 1
fi
