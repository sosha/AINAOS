#!/bin/bash
# Unit test: AINA-FS open/read/write/close syscalls from EL0 (#53).
#
# Builds the init+FS acceptance image (make initfself): QEMU build with
# fs/ainafs/ainafs.S linked, -DINIT_SELFTEST -DFSRAM_SELFTEST. boot/start.S
# points the RAM MMC stub at 0x46000000 and mounts the harness image
# (populated host-side with tools/ainafs.py, /init.conf at the root).
# EL0 init then, in order:
#   SYS_AINA_MOUNT  (19) -> already mounted, logs mount ok
#   SYS_AINA_OPEN   (20) -> /init.conf, O_RDONLY
#   SYS_AINA_READ   (21) -> contents logged to the console
#   SYS_AINA_CLOSE  (23) -> done
#   supervision sequence (svc-a..d restarts) -> INIT: PASS
# svc-d additionally proves SYS_AINA_WRITE + O_CREAT/O_TRUNC (create and
# truncate /fs-write-test.txt, write a marker, reopen, read back, compare).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_ainafs_syscall =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 2048 FS blocks (8 MiB) to match the FSRAM boot mount (16384 sectors).
printf 'AINAFS-SYSCALL-MARKER\nsvc=supervised-marker\n' > "$tmp/init.conf.host"
python3 tools/ainafs.py mkfs --blocks 2048 --inodes 512 "$tmp/fs.img" >/dev/null
python3 tools/ainafs.py write "$tmp/fs.img" "$tmp/init.conf.host" /init.conf >/dev/null
if python3 tools/ainafs.py cat "$tmp/fs.img" /init.conf 2>/dev/null | grep -qF "AINAFS-SYSCALL-MARKER"; then
    ok "host tool populated /init.conf in the RAM FS image"
else
    bad "host tool did not populate /init.conf"
fi

make --no-print-directory PLATFORM=qemu initfself >/dev/null

log="$tmp/initfs.log"
timeout 10 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -device "loader,file=$tmp/fs.img,addr=0x46000000" \
    -nographic -nic none -kernel build/ainaos.qemu.initfs.elf \
    </dev/null >"$log" 2>&1 || true

expect() {
    if grep -qF "$2" "$log"; then
        ok "$1"
    else
        bad "missing '$2' ($1)"
    fi
}

expect "init mounted AINA-FS via SYS_AINA_MOUNT" "INIT: AINA-FS mounted (cache partition)"
expect "init opened /init.conf via SYS_AINA_OPEN" "INIT: /init.conf:"
expect "SYS_AINA_READ returned file line 1" "AINAFS-SYSCALL-MARKER"
expect "SYS_AINA_READ returned file line 2" "svc=supervised-marker"
expect "init closed the file via SYS_AINA_CLOSE" "INIT: /init.conf done"
expect "svc-d SYS_AINA_WRITE/O_CREAT/TRUNC + readback" "SVC: fs write+readback ok"
expect "supervision still completes after FS read" "INIT: PASS supervision complete"

# Ordering: mount ok -> conf open -> marker -> conf done -> PASS.
line_of() { grep -nF "$1" "$log" | head -1 | cut -d: -f1 || true; }
a=$(line_of "INIT: AINA-FS mounted"); b=$(line_of "INIT: /init.conf:")
c=$(line_of "AINAFS-SYSCALL-MARKER"); d=$(line_of "INIT: /init.conf done"); e=$(line_of "INIT: PASS")
if [ -n "$a" ] && [ -n "$b" ] && [ -n "$c" ] && [ -n "$d" ] && [ -n "$e" ] \
   && [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ] && [ "$c" -lt "$d" ] && [ "$d" -lt "$e" ]; then
    ok "mount/open/read/close/PASS ordering is correct"
else
    bad "ordering wrong (mount=$a open=$b marker=$c done=$d pass=$e)"
fi

if grep -qiE 'undefined instruction|unhandled exception|kernel panic|AFS-SELFTEST: FAIL' "$log"; then
    bad "kernel took an unhandled fault"
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (SYS_AINA_OPEN/READ/WRITE/CLOSE from EL0: init.conf read + svc write probe #53)"
exit 0
