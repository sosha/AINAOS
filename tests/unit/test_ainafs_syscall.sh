#!/bin/bash
# Unit test: AINA-FS open/read/write/close/lseek/fstat/unlink syscalls
# from EL0, and /init.conf parsing into init's service table (#53).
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
#   parses `service <name>` lines (worker-d/a/b/c below, deliberately not
#   the compiled-in svc-a..d names/order, so the run proves the file —
#   not the fallback — drives supervision) -> "services=4"
#   supervision sequence (file order) -> INIT: PASS
# svc-d additionally proves SYS_AINA_WRITE + O_CREAT/O_TRUNC (create and
# truncate /fs-write-test.txt, write a marker, reopen, read back, compare),
# SYS_AINA_FSTAT (25), SYS_AINA_LSEEK (24, SEEK_END/CUR + tail read),
# SYS_AINA_UNLINK (26, reopen then fails -ENOENT), SYS_AINA_MKDIR (29,
# second mkdir must fail -EEXIST) and SYS_AINA_RENAME (30, old path gone,
# new path readable). The /init.conf below also pads past the old
# 1023-byte read cap (40 comment lines before the service lines) to prove
# the raised 8 KiB cap.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_ainafs_syscall =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 2048 FS blocks (8 MiB) to match the FSRAM boot mount (16384 sectors).
# The marker rides on a comment line; service lines use worker-* names in
# d,a,b,c order (behaviour is selected by the name's last char, so the
# usual a/b/c/d acceptance sequence still runs — file-driven). The 40
# padding comment lines push the service lines past byte 1023 (the old
# /init.conf read cap), proving the raised 8 KiB cap.
{
    printf '# AINAFS-SYSCALL-MARKER\n'
    for i in $(seq 1 40); do
        printf '# padding padding padding padding padding padding %02d\n' "$i"
    done
    printf 'service worker-d\nservice worker-a\nservice worker-b\nservice worker-c\nsvc=supervised-marker\n'
} > "$tmp/init.conf.host"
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
    </dev/null >"$log" 2>&1 || true 200>&-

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
expect "init parsed 4 service lines from /init.conf" "INIT: init.conf services=4"
expect "first service is file-driven worker-d (not compiled-in svc-a)" "SVC: start argv0=worker-d"
expect "svc-d SYS_AINA_WRITE/O_CREAT/TRUNC + readback" "SVC: fs write+readback ok"
expect "svc-d SYS_AINA_FSTAT size/inode check" "SVC: fs fstat ok"
expect "svc-d SYS_AINA_LSEEK SEEK_END/CUR + tail read" "SVC: fs lseek ok"
expect "svc-d SYS_AINA_UNLINK + reopen -ENOENT" "SVC: fs unlink ok"
expect "svc-d SYS_AINA_MKDIR (+ -EEXIST on retry)" "SVC: fs mkdir ok"
expect "svc-d SYS_AINA_RENAME + old-path gone + readback" "SVC: fs rename ok"
expect "supervision still completes after FS read" "INIT: PASS supervision complete"

# Ordering: mount ok -> conf open -> marker -> conf done -> parsed count
# -> first file-driven service -> PASS.
line_of() { grep -nF "$1" "$log" | head -1 | cut -d: -f1 || true; }
a=$(line_of "INIT: AINA-FS mounted"); b=$(line_of "INIT: /init.conf:")
c=$(line_of "AINAFS-SYSCALL-MARKER"); d=$(line_of "INIT: /init.conf done")
s=$(line_of "INIT: init.conf services="); w=$(line_of "argv0=worker-d")
e=$(line_of "INIT: PASS")
if [ -n "$a" ] && [ -n "$b" ] && [ -n "$c" ] && [ -n "$d" ] \
   && [ -n "$s" ] && [ -n "$w" ] && [ -n "$e" ] \
   && [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ] && [ "$c" -lt "$d" ] \
   && [ "$d" -lt "$s" ] && [ "$s" -lt "$w" ] && [ "$w" -lt "$e" ]; then
    ok "mount/open/read/close/parse/spawn/PASS ordering is correct"
else
    bad "ordering wrong (mount=$a open=$b marker=$c done=$d services=$s worker-d=$w pass=$e)"
fi

if grep -qF "INIT: /init.conf has no services" "$log"; then
    bad "init fell back to compiled-in services despite service lines in /init.conf"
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

echo "RESULT: PASS (SYS_AINA_OPEN/READ/WRITE/CLOSE/LSEEK/FSTAT/UNLINK from EL0 + /init.conf parse #53)"
exit 0
