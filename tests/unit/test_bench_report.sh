#!/bin/bash
# Unit test: tools/bench_report.py aggregation (#70).
#
# Host-only: feeds synthetic daemon replies to the reporter and checks the
# JSON contract, the Markdown table, multi-log aggregation, and the error
# paths. No QEMU, so this runs fast on both platforms.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_bench_report =="
fail=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Two logs in the shape the daemon prints, plus one with no bench reply.
cat >"$tmp/demo.log" <<'EOF'
AINAOS> llm bench
LLM: prompt='status' tok=A logit_m=12909 rate=3000 tok/s reply=AINA:OK [ACT:SYS.INFO] gen=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AINAOS> llm status
LLM: prompt='status' tok=A logit_m=12909 rate=1800 tok/s reply=AINA:OK [ACT:SYS.INFO] gen=AAAAAAAA
EOF

cat >"$tmp/small.log" <<'EOF'
LLM: prompt='status' tok=A logit_m=12909 rate=1500 tok/s reply=AINA:OK [ACT:SYS.INFO] gen=AAAAAAAAAAAAAAAA
EOF

echo "not a bench line" >"$tmp/empty.log"

# --- JSON, single log -----------------------------------------------------
python3 tools/bench_report.py "$tmp/demo.log" >"$tmp/demo.json"
if python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["benchmarks_run"]==2; assert len(d["results"])==2' "$tmp/demo.json"; then
    ok "JSON parses, benchmarks_run=2"
else
    bad "JSON shape wrong"
fi

if grep -q '"rate_tok_per_sec": 3000' "$tmp/demo.json" \
   && grep -q '"gen_len": 32' "$tmp/demo.json"; then
    ok "rate and gen length parsed (3000 tok/s, gen=32)"
else
    bad "rate/gen not parsed"
fi

if grep -q '"median_tok_per_sec": 2400' "$tmp/demo.json"; then
    ok "summary median across replies"
else
    bad "summary median missing"
fi

# --- Markdown, multiple logs ---------------------------------------------
python3 tools/bench_report.py "$tmp/demo.log" "$tmp/small.log" --markdown >"$tmp/all.md"
if grep -q '| `'"$tmp"'/demo.log` | `status` | 32 | 3000 |' "$tmp/all.md"; then
    ok "markdown table row for demo log"
else
    bad "markdown table row missing"
fi
if grep -q 'Runs: 3' "$tmp/all.md"; then
    ok "markdown aggregates across logs (3 runs)"
else
    bad "markdown run count wrong"
fi

# --- --out writes the same bytes -----------------------------------------
python3 tools/bench_report.py "$tmp/small.log" --markdown --out "$tmp/small.md"
if [ -s "$tmp/small.md" ] && grep -q '1500' "$tmp/small.md"; then
    ok "--out writes the report"
else
    bad "--out produced nothing"
fi

# --- empty log is not an error -------------------------------------------
python3 tools/bench_report.py "$tmp/empty.log" >"$tmp/empty.json"
if grep -q '"benchmarks_run": 0' "$tmp/empty.json"; then
    ok "log without bench replies reports 0 runs"
else
    bad "empty log handling wrong"
fi

# --- unreadable input fails loudly ---------------------------------------
if python3 tools/bench_report.py "$tmp/nope.log" >/dev/null 2>&1; then
    bad "missing file exited 0"
else
    ok "missing file exits non-zero"
fi

if python3 tools/bench_report.py >/dev/null 2>&1; then
    bad "no arguments exited 0"
else
    ok "no arguments exits non-zero"
fi

if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS (bench_report.py JSON/Markdown aggregation #70)"
    exit 0
fi

echo "RESULT: FAIL"
exit 1
