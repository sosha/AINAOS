#!/usr/bin/env python3
"""
Benchmark reproducibility and reporting tool (#70).
Parses AINAOS LLM bench log outputs and formats them into a reproducible JSON/text summary.
"""
import sys
import json
import re

def parse_log(path):
    with open(path, "r") as f:
        content = f.read()
    
    results = []
    # Match pattern: rate=3175 tok/s reply=... gen=32
    pattern = re.compile(r"rate=(\d+)\s+tok/s.*?gen=(\d+)")
    for match in pattern.finditer(content):
        results.append({
            "rate_tok_per_sec": int(match.group(1)),
            "gen_len": int(match.group(2))
        })
    return results

def main():
    if len(sys.argv) < 2:
        print("Usage: python3 bench_report.py <log_file>")
        sys.exit(1)
    
    data = parse_log(sys.argv[1])
    summary = {
        "benchmarks_run": len(data),
        "results": data
    }
    print(json.dumps(summary, indent=2))

if __name__ == "__main__":
    main()
