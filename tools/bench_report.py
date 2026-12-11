#!/usr/bin/env python3
"""Aggregate AINAOS LLM bench logs into a reproducible JSON/Markdown report (#70).

A bench reply from the resident daemon (user/llm_daemon.S) looks like:

  LLM: prompt='status' tok=A logit_m=12909 rate=2548 tok/s reply=AINA:OK ... gen=AAAAAAAA

One reply is one measurement: ``rate`` is tokens/second for the yield-free
generation loop, ``gen`` is the generated continuation. This tool measures
nothing itself; it only aggregates what the guest printed, so the same log
always produces the same report.

Usage:
  tools/bench_report.py LOG [LOG ...] [--markdown] [--out FILE]

Exit codes: 0 ok, 1 usage, 2 unreadable input.
"""
import json
import re
import statistics
import sys

RE_PROMPT = re.compile(r"prompt='([^']*)'")
RE_RATE = re.compile(r"rate=(\d+)\s+tok/s")
RE_GEN = re.compile(r"\bgen=(\S*)\s*$")


def parse_log(path):
    """Return one dict per bench reply found in ``path``."""
    with open(path, "r", errors="replace") as f:
        lines = f.read().splitlines()

    results = []
    for raw in lines:
        line = raw.rstrip("\r")
        rate = RE_RATE.search(line)
        if not rate:
            continue
        prompt = RE_PROMPT.search(line)
        gen = RE_GEN.search(line)
        results.append(
            {
                "prompt": prompt.group(1) if prompt else "",
                "rate_tok_per_sec": int(rate.group(1)),
                "gen_len": len(gen.group(1)) if gen else 0,
            }
        )
    return results


def summarise(results):
    rates = [r["rate_tok_per_sec"] for r in results]
    if not rates:
        return {"count": 0}
    return {
        "count": len(rates),
        "min_tok_per_sec": min(rates),
        "median_tok_per_sec": int(statistics.median(rates)),
        "max_tok_per_sec": max(rates),
        "mean_tok_per_sec": round(sum(rates) / len(rates), 1),
    }


def build_report(paths):
    runs = []
    for path in paths:
        results = parse_log(path)
        runs.append({"log": path, "results": results, "summary": summarise(results)})
    all_rates = [r["rate_tok_per_sec"] for run in runs for r in run["results"]]
    return {
        "benchmarks_run": len(all_rates),
        "summary": summarise([{"rate_tok_per_sec": r} for r in all_rates])
        if all_rates
        else {"count": 0},
        "runs": runs,
        # Kept for callers of the first version of this tool.
        "results": [r for run in runs for r in run["results"]],
    }


def render_markdown(report):
    out = []
    out.append("| log | prompt | gen (shown) | tok/s |")
    out.append("| --- | --- | ---: | ---: |")
    for run in report["runs"]:
        for r in run["results"]:
            out.append(
                "| `%s` | `%s` | %d | %d |"
                % (run["log"], r["prompt"] or "-", r["gen_len"], r["rate_tok_per_sec"])
            )
    s = report["summary"]
    if s.get("count"):
        out.append("")
        out.append(
            "Runs: %d — min %d, median %d, mean %.1f, max %d tok/s"
            % (
                s["count"],
                s["min_tok_per_sec"],
                s["median_tok_per_sec"],
                s["mean_tok_per_sec"],
                s["max_tok_per_sec"],
            )
        )
    else:
        out.append("")
        out.append("No bench replies found.")
    return "\n".join(out)


def main(argv):
    paths, markdown, out_path = [], False, None
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in ("-h", "--help"):
            print(__doc__.strip())
            return 0
        if arg == "--markdown":
            markdown = True
        elif arg == "--out":
            i += 1
            if i >= len(argv):
                print("bench_report: --out needs a path", file=sys.stderr)
                return 1
            out_path = argv[i]
        elif arg.startswith("-"):
            print("bench_report: unknown option %s" % arg, file=sys.stderr)
            return 1
        else:
            paths.append(arg)
        i += 1

    if not paths:
        print("usage: bench_report.py <log_file> [<log_file> ...] "
              "[--markdown] [--out FILE]", file=sys.stderr)
        return 1

    for path in paths:
        try:
            with open(path, "rb"):
                pass
        except OSError as exc:
            print("bench_report: %s: %s" % (path, exc.strerror), file=sys.stderr)
            return 2

    report = build_report(paths)
    if markdown:
        text = render_markdown(report) + "\n"
    else:
        text = json.dumps(report, indent=2) + "\n"

    if out_path:
        try:
            with open(out_path, "w", encoding="utf-8", newline="\n") as f:
                f.write(text)
        except OSError as exc:
            print("bench_report: %s: %s" % (out_path, exc.strerror), file=sys.stderr)
            return 2
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
