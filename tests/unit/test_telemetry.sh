#!/bin/bash
# Unit test: on-device telemetry & diagnostics (#181).
#
# Boots the kernel-shell image (make kernshell) and drives the /proc-style
# diagnostics commands over the serial console:
#   - mem        : MemTotal/MemFree/MemUsed kB (accurate vs 64 MiB arena),
#                  buddy stats (blocks, largest order, per-order, counters),
#                  slab stats, legacy bss line preserved
#   - tasks      : task table with state, prio, cpu ticks, stack usage
#   - uptime     : ms since boot, timer ticks, idle ticks + idle ms
#   - llm stats  : tok/s, requests, queue depth, KV cache bytes
#   - battery    : battery/charger status line
#   - proc [...]: /proc-style front-end (meminfo/tasklist/llmstats/battery/
#                 uptime/expdb) and unknown-entry handling
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

if command -v flock >/dev/null 2>&1; then exec 200>/tmp/ainaos-qemu.lock; flock 200; fi
pkill -f "[q]emu-system-aarch64" 2>/dev/null || true

echo "== test_telemetry =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  MISSING: $1"; fail=1; }

make --no-print-directory PLATFORM=qemu kernshell >/dev/null

log=$(mktemp)
fifo=$(mktemp -u)
mkfifo "$fifo"
trap 'exec 3>&- 2>/dev/null || true; rm -f "$log" "$fifo"' EXIT

qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
    -nographic -nic none -kernel build/ainaos.qemu.kshell.elf 200>&- \
    <"$fifo" >"$log" 2>&1 &
qpid=$!
exec 3>"$fifo"

wait_for() {
    local i
    for i in $(seq 1 "$3"); do
        if grep -qF "$2" "$1" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

prompt_count() {
    grep -oF 'AINAOS> ' "$1" 2>/dev/null | wc -l | tr -d ' '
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
    local log=$1 fd=$2 cmd=$3 before i
    before=$(prompt_count "$log")
    send_bytes "$fd" "$cmd"
    printf '\r' >&"$fd"
    for i in $(seq 1 100); do
        if [ "$(prompt_count "$log")" -gt "$before" ]; then return 0; fi
        sleep 0.1
    done
    return 1
}

wait_for "$log" "AINAOS> " 100 || true
send "$log" 3 "mem"            || true
send "$log" 3 "tasks"          || true
send "$log" 3 "uptime"         || true
send "$log" 3 "llm stats"      || true
send "$log" 3 "battery"        || true
send "$log" 3 "proc"           || true
send "$log" 3 "proc meminfo"   || true
send "$log" 3 "proc tasklist"  || true
send "$log" 3 "proc llmstats"  || true
send "$log" 3 "proc uptime"    || true
send "$log" 3 "proc nosuch"    || true

exec 3>&-
kill "$qpid" 2>/dev/null || true
wait "$qpid" 2>/dev/null || true

plain=$(tr -d '\r' <"$log")

# --- meminfo ------------------------------------------------------------
if echo "$plain" | grep -qE '^MemTotal: +65536 kB$'; then
    ok "MemTotal 65536 kB (64 MiB buddy arena)"
else
    bad "MemTotal line"
fi
free_kb=$(echo "$plain" | sed -n 's/^MemFree: *\([0-9][0-9]*\) kB$/\1/p' | head -n1)
used_kb=$(echo "$plain" | sed -n 's/^MemUsed: *\([0-9][0-9]*\) kB$/\1/p' | head -n1)
if [ -n "$free_kb" ] && [ -n "$used_kb" ]; then
    ok "MemFree=$free_kb kB MemUsed=$used_kb kB"
    if [ "$((free_kb + used_kb))" -eq 65536 ]; then
        ok "MemFree + MemUsed == MemTotal"
    else
        bad "MemFree + MemUsed ($free_kb + $used_kb) != 65536"
    fi
else
    bad "MemFree/MemUsed lines"
fi
if echo "$plain" | grep -qE '^BuddyFreeBlocks: [0-9]+$' && \
   echo "$plain" | grep -qE '^BuddyAllocBlocks: [0-9]+$' && \
   echo "$plain" | grep -qE '^BuddyLargestOrder: [0-9]+$' && \
   echo "$plain" | grep -qE '^BuddyAllocs: +[0-9]+$' && \
   echo "$plain" | grep -qE '^BuddyFrees: +[0-9]+$' && \
   echo "$plain" | grep -qE '^BuddyFreeByOrder: ([0-9]+ ){15}' ; then
    ok "buddy stats (blocks, largest order, counters, per-order)"
else
    bad "buddy stats lines"
fi
if echo "$plain" | grep -qE '^SlabCaches: +[0-9]+$' && \
   echo "$plain" | grep -qE '^SlabObjectsTotal: [0-9]+$' && \
   echo "$plain" | grep -qE '^SlabObjectsUsed: [0-9]+$' && \
   echo "$plain" | grep -qE '^SlabBytes: +[0-9]+$' ; then
    ok "slab stats"
else
    bad "slab stats lines"
fi
if echo "$plain" | grep -qE 'mem: bss_start=0x[0-9a-fA-F]+ bss_end=0x[0-9a-fA-F]+'; then
    ok "legacy bss line preserved"
else
    bad "legacy bss line"
fi

# --- tasklist -----------------------------------------------------------
if echo "$plain" | grep -qF 'Tasks (id state prio cpu sp top used):'; then
    ok "tasks header with prio/cpu"
else
    bad "tasks header"
fi
if echo "$plain" | grep -qE 'task 1 (RUNNING|READY) prio=[0-9]+ cpu=[0-9]+ sp=0x[0-9a-fA-F]+ top=0x[0-9a-fA-F]+ used=0x[0-9a-fA-F]+'; then
    ok "task row has prio/cpu/stack"
else
    bad "task row"
fi

# --- uptime -------------------------------------------------------------
if echo "$plain" | grep -qE 'uptime: [0-9]+ ms ticks=[0-9]+ idle=[0-9]+ idle_ms=[0-9]+'; then
    ok "uptime line with idle time"
else
    bad "uptime line"
fi

# --- llmstats -----------------------------------------------------------
if echo "$plain" | grep -qF 'LLM stats:' && \
   echo "$plain" | grep -qE '^magic: +(OK|ABSENT)$' && \
   echo "$plain" | grep -qE '^status: (INIT|READY|BUSY|UNKNOWN)$' && \
   echo "$plain" | grep -qE '^tokens/sec: [0-9]+ tok/s$' && \
   echo "$plain" | grep -qE '^requests: [0-9]+$' && \
   echo "$plain" | grep -qE '^queue_depth: [0-9]+$' && \
   echo "$plain" | grep -qE '^kv_cache: [0-9]+ bytes \([0-9]+ kB\)$' && \
   echo "$plain" | grep -qE '^weights: (embedded|external)$' ; then
    ok "llm stats (tok/s, queue depth, kv cache)"
else
    bad "llm stats lines"
fi

# --- battery ------------------------------------------------------------
if echo "$plain" | grep -qE '^battery: '; then
    ok "battery command output"
else
    bad "battery output"
fi

# --- proc front-end -----------------------------------------------------
if echo "$plain" | grep -qF 'proc: meminfo tasklist llmstats battery uptime expdb'; then
    ok "proc entry list"
else
    bad "proc list"
fi
total_lines=$(echo "$plain" | grep -Ec '^MemTotal: +65536 kB$' || true)
if [ "$total_lines" -ge 2 ]; then
    ok "proc meminfo prints memory stats"
else
    bad "proc meminfo output"
fi
if echo "$plain" | grep -qF 'proc: unknown entry: nosuch'; then
    ok "proc unknown entry rejected"
else
    bad "proc unknown entry"
fi

if [ "$fail" -ne 0 ]; then
    echo "--- serial log ---"
    echo "$plain"
    echo "RESULT: FAIL"
    exit 1
fi

echo "RESULT: PASS (telemetry: meminfo, tasklist, uptime, llmstats, battery, proc)"
