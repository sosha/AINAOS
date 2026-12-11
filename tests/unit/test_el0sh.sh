#!/bin/bash
# Unit test: EL0 shell (user/sh) supervised by init as PID 1 (#53).
#
# Builds the init+FS acceptance image (make initfself) with a RAM-stub
# AINA-FS image whose /init.conf is:
#     service sh
#     service sh
# init mounts, parses both entries (services=2), execs the embedded EL0
# shell image for name "sh", and supervises it: when the shell runs
# `exit`, init reaps status 0 (restart #1) and spawns the second entry;
# when that one exits too (restart #2) init drains orphans and PASSes.
#
# The test talks to the shell over the serial console, synchronising on
# the "sh> " prompt (byte-paced sends, like test_shell.sh), and verifies
# help/echo (incl. backspace editing)/pid/uptime/unknown-command output.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# Kill orphan QEMU instances from an interrupted earlier run. The bracket
# trick keeps pkill from matching its own command line.
# Serialize QEMU across parallel agent sessions (prevents cross-session pkill).
if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_el0sh =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
fifo=$(mktemp -u)
mkfifo "$fifo"
log="$tmp/el0sh.log"
qpid=""
cleanup() {
    exec 3>&- 2>/dev/null || true
    [ -n "$qpid" ] && kill "$qpid" 2>/dev/null || true
    rm -rf "$tmp" "$fifo"
}
trap cleanup EXIT

# 2048 FS blocks (8 MiB) to match the FSRAM boot mount (16384 sectors).
printf 'service sh\nservice sh\n' > "$tmp/init.conf.host"
python3 tools/ainafs.py mkfs --blocks 2048 --inodes 512 "$tmp/fs.img" >/dev/null
python3 tools/ainafs.py write "$tmp/fs.img" "$tmp/init.conf.host" /init.conf >/dev/null

make --no-print-directory PLATFORM=qemu initfself >/dev/null

# wait_for <fixed-string> <tenths>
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

# send_bytes <fd> <string> — one byte at a time with a small gap so the
# 16-byte UART FIFO never overflows while the guest is busy.
send_bytes() {
    local fd=$1 s=$2 ch
    while [ -n "$s" ]; do
        ch=${s:0:1}
        printf '%s' "$ch" >&"$fd"
        sleep 0.01
        s=${s#?}
    done
}

# send <fd> <command> — send a line, then wait for the next sh> prompt.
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

qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -device "loader,file=$tmp/fs.img,addr=0x46000000" \
    -nographic -nic none -kernel build/ainaos.qemu.initfs.elf \
    <"$fifo" >"$log" 2>&1  200>&-&
qpid=$!
exec 3>"$fifo"

if ! wait_for "sh> " 100; then
    bad "EL0 shell prompt never appeared"
fi

send 3 "help"            || true
send 3 "echo el0-marker" || true
# Backspace editing: type "ecX", DEL erases the X, finish "ho bs-marker".
send_bytes 3 "ecX"
printf '\177' >&3
sleep 0.3
send 3 "ho bs-marker"    || true
send 3 "pid"             || true
send 3 "uptime"          || true
# AINA-FS commands (#35): init mounted the RAM FS image at boot.
send 3 "mount"            || true
send 3 "cat /init.conf"   || true
send 3 "stat /init.conf"  || true
send 3 "write /note.txt fs-marker" || true
send 3 "cat /note.txt"    || true
send 3 "mkdir /docs"      || true
send 3 "ls /"             || true
send 3 "ls /docs"         || true   # empty directory
send 3 "ls /missing"      || true   # -ENOENT error path
send 3 "cp /init.conf /copy.txt" || true
send 3 "mv /copy.txt /moved.txt" || true
send 3 "stat /copy.txt"   || true   # moved away: -ENOENT
send 3 "clock"            || true
send 3 "kill 999"         || true   # pid >= MAX_TASKS: -EINVAL
send 3 "kill 5"           || true   # unused slot: -ESRCH
send 3 "kill"             || true   # usage error
send 3 "calc 2+3*4"        || true
send 3 "calc (2+3)*4"      || true
send 3 "calc 20/3"         || true
send 3 "calc 20%3"         || true
send 3 "calc -5+3"         || true
send 3 "calc 7*(3+4)/2"    || true
send 3 "calc 1/0"          || true   # division by zero
send 3 "calc 2+*3"         || true   # syntax error
send 3 "df"               || true
send 3 "ps"               || true
send 3 "mkdir /docs"      || true   # second time: -EEXIST error path
# edit (#55): multi-line session; an empty line finishes editing.
send_bytes 3 "edit /edit.txt" || true
printf '\r' >&3; sleep 0.3
send_bytes 3 "hello" || true; printf '\r' >&3; sleep 0.2
send_bytes 3 "world" || true; printf '\r' >&3; sleep 0.2
printf '\r' >&3; sleep 0.5        # empty line: finish -> new sh> prompt
send 3 "cat /edit.txt"    || true
send 3 "rm /note.txt"     || true
send 3 "cat /note.txt"    || true   # gone: -ENOENT error path
send 3 "stat /missing"    || true   # -ENOENT error path
# Redirection/pipes (#55): shell-level > >> < and buffered a|b pipeline.
send 3 "echo redir-one > /r1.txt" || true
send 3 "cat /r1.txt"    || true
send 3 "echo redir-two >> /r1.txt" || true
send 3 "cat /r1.txt"    || true
send 3 "cat < /r1.txt"  || true   # stdin redirect into cat's stdin mode
send 3 "echo abc123 | grep abc" || true
send 3 "echo qx7nomatch | grep qqq" || true   # no match: prints nothing
send 3 "echo 2+3*4 | calc" || true            # calc reads expr from stdin
send 3 "cat /r1.txt | wc" || true
send 3 "echo pipe-data | cat > /r2.txt" || true
send 3 "cat /r2.txt"    || true
send 3 "ls /"           || true   # /.shpipe must be unlinked by now
send 3 "echo x >"       || true   # missing redirect target: error
send 3 "echo x |"       || true   # empty pipeline stage: error
send 3 "echo x | | wc"  || true   # second pipe: error
send 3 "write /persist.txt respawn-marker" || true
send 3 "nosuchcmd"       || true
send 3 "exit"            || true   # 2nd incarnation prompt must follow
send 3 "cat /persist.txt" || true   # file written by incarnation 1 survives
send 3 "exit"            || true   # table exhausted -> drain -> PASS

wait_for "INIT: PASS supervision complete" 100 || true
exec 3>&-
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true
qpid=""

check() {
    if grep -qF "$1" "$log"; then ok "$2"; else bad "missing '$1' ($2)"; fi
}
check_re() {
    if grep -qE "$1" "$log"; then ok "$2"; else bad "missing regex '$1' ($2)"; fi
}
# Exact-line check (CR stripped): echo output appears at column 0, the
# merely-echoed input rides on the "sh> ..." line.
check_line() {
    if tr -d '\r' <"$log" | grep -qxF "$1"; then ok "$2"; else bad "missing exact line '$1' ($2)"; fi
}
check_absent() {
    if tr -d '\r' <"$log" | grep -qF "$1"; then bad "unexpected '$1' ($2)"; else ok "$2"; fi
}
check_absent_line() {
    if tr -d '\r' <"$log" | grep -qxF "$1"; then bad "unexpected exact line '$1' ($2)"; else ok "$2"; fi
}

check "INIT: init.conf services=2" "init parsed both sh entries from /init.conf"
check "sh: EL0 shell ready" "EL0 shell banner printed"
banners=$(grep -cF "sh: EL0 shell ready" "$log" || true)
if [ "$banners" -ge 2 ]; then
    ok "shell respawned after exit (banner x$banners)"
else
    bad "expected >= 2 shell banners (respawn), saw $banners"
fi
check "commands: help echo uptime pid exit reboot poweroff mount ls cat stat rm mkdir write cp mv clock kill df ps edit calc wc grep log | < > >>" "help lists the EL0 commands"
check "mount: aina-fs mounted at /" "mount probes the init-owned FS mount (#35)"
check_line "service sh" "cat /init.conf prints the FS file (#35)"
check_re 'stat: /init.conf inode=[0-9]+ size=22 file' "stat reports inode+size of /init.conf (#35)"
check "write: /note.txt ok" "write creates/truncates a file (#35)"
check_line "fs-marker" "cat reads back the written file (#35)"
check "mkdir: /docs created" "mkdir creates a directory (#35)"
check_line "init.conf" "ls / lists init.conf (#35)"
check_line "note.txt" "ls / lists the written file (#35)"
check_line "docs/" "ls / marks directories with / (#35)"
check "(empty)" "ls of an empty directory prints (empty) (#35)"
check "ls: /missing: err=-2" "ls of a missing path reports -ENOENT (#35)"
check "cp: /init.conf -> /copy.txt ok" "cp copies a file (#55)"
check "mv: /copy.txt -> /moved.txt ok" "mv renames the copy (#55)"
check "stat: /copy.txt: err=-2" "source path is gone after mv (#55)"
check_re 'clock: [0-9]+:[0-9]+:[0-9]+ \(since boot\)' "clock prints elapsed h:m:s (#55)"
check "kill: 999: err=-22" "kill out-of-range pid reports -EINVAL (#55)"
check "kill: 5: err=-3" "kill unused pid reports -ESRCH (#55)"
check "kill: usage: kill <pid>" "kill without arg prints usage (#55)"
check_re 'df: blocks=[0-9]+ free=[0-9]+ inodes=[0-9]+ free_inodes=[0-9]+' "df prints FS usage (#55)"
check_line "pid ppid state" "ps prints header (#55)"
check_re '^[0-9]+ 1 running' "ps lists the running shell with ppid 1 (#55)"
check_line "calc: 14" "calc honours precedence 2+3*4 (#55)"
check_line "calc: 20" "calc honours parentheses (2+3)*4 (#55)"
check_line "calc: 6" "calc integer division 20/3 (#55)"
check_line "calc: 2" "calc modulo 20%3 (#55)"
check_line "calc: -2" "calc unary minus -5+3 (#55)"
check_line "calc: 24" "calc nested expression 7*(3+4)/2 (#55)"
check_line "calc: division by zero" "calc reports division by zero (#55)"
check_line "calc: syntax error" "calc reports syntax errors (#55)"
check "edit: /edit.txt (empty line to finish)" "edit prints its banner (#55)"
check "edit: /edit.txt ok" "edit finishes cleanly (#55)"
check_line "hello" "edit wrote line 1 (#55)"
check_line "world" "edit wrote line 2 (#55)"
check_line "redir-one" "stdout redirect > writes to file (#55)"
check_line "redir-two" "append redirect >> appends to file (#55)"
check_line "abc123" "pipe into grep prints matching line (#55)"
check_absent_line "qx7nomatch" "grep with no match prints nothing (#55)"
check_line "wc: 2 22" "pipe into wc counts lines+bytes (#55)"
check_line "pipe-data" "pipe with > on stage 2 writes file (#55)"
check_absent ".shpipe" "pipeline temp file is unlinked afterwards (#55)"
check_line "redir: missing target" "bare > reports missing target (#55)"
check_line "redir: empty command in pipeline" "trailing | reports empty stage (#55)"
check_line "redir: only one pipe supported" "second | reports single-pipe limit (#55)"
check_re 'mkdir: /docs: err=-[0-9]+' "second mkdir fails cleanly with errno (#35)"
check "rm: /note.txt removed" "rm unlinks the file (#35)"
check "cat: /note.txt: err=-2" "cat of removed file reports -ENOENT (#35)"
check "stat: /missing: err=-2" "stat of missing file reports -ENOENT (#35)"
check_line "respawn-marker" "file written by shell #1 is readable after respawn (#35)"
check_line "el0-marker" "echo prints its argument"
check_line "bs-marker" "backspace editing works (ecX<DEL>ho -> echo)"
check_re '^pid=[0-9]+' "pid prints the shell's EL0 pid"
check_re 'uptime: [0-9]+ ms' "uptime prints ms since boot (SYS_TIME)"
check "unknown command: nosuchcmd" "unknown command rejected by name"
check_re 'INIT: svc pid=[0-9]+ exited status=0 restart #1' "init reaped first shell exit"
check_re 'INIT: svc pid=[0-9]+ exited status=0 restart #2' "init reaped second shell exit"
check "INIT: PASS supervision complete" "init PASS after supervised shell exits"

if grep -qF "INIT: svc exec FAILED" "$log"; then
    bad "a SYS_EXEC spawn failed"
fi
if grep -qiE 'undefined instruction|unhandled exception|kernel panic' "$log"; then
    bad "kernel took an unhandled fault"
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    sed 's/\r$//' "$log"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (EL0 shell supervised by init: prompts, commands, exit+respawn #53; AINA-FS mount/ls/cat/stat/write/rm/mkdir #35; cp/mv/clock/kill/df/ps/edit/calc/wc/grep + redir/pipes #55)"
exit 0
