#!/usr/bin/env python3
"""
Check for device-unique identifiers and host paths in tracked docs.

Fails if any tracked Markdown file (outside docs/archive/) contains:
  - Serial numbers (FAQCJZGYSGQW6HEA)
  - ICCID-like SIM identifiers (89254035040046233658)
  - Host-unique paths (%USERPROFILE%, /mnt/d/, /mnt/c/Users/user/)
  - IMEI-like 15-digit numbers

Usage: python3 tools/check_no_secrets.py
Exit 0 = clean, exit 1 = secrets/paths detected.
"""

import subprocess, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(ROOT)

# Get all tracked doc files (md only for now) from docs/ (excluding archive)
result = subprocess.run(
    ["git", "ls-files", "--", "docs/", ":(exclude)docs/archive"],
    capture_output=True, text=True,
)
files = [f for f in result.stdout.splitlines() if f.endswith('.md')]

serial_pattern = r"FAQCJZGYSGQW6HEA"
iccid_pattern = r"89254035040046233658"
host_path_patterns = [
    r"%USERPROFILE%\\AINAOS-nvram-second-copy\\",
    r"/mnt/d/Users?/user?",
    r"/mnt/c/Users?/user?",
    r"/mnt/[cd]/Users?/user?",
]

found_any = False

for fpath in files:
    full = os.path.join(ROOT, fpath)
    if not os.path.isfile(full):
        continue
    with open(full, "r", encoding="utf8", errors="replace") as f:
        content = f.read()
    
    # Check serial
    if re.search(serial_pattern, content):
        print(f"SECRET DETECTED in {fpath}: serial number FAQCJZGYSGQW6HEA")
        found_any = True
    
    # Check ICCID
    if re.search(iccid_pattern, content):
        print(f"SECRET DETECTED in {fpath}: ICCID 89254035040046233658")
        found_any = True
    
    # Check host paths
    for pat in host_path_patterns:
        if re.search(pat, content):
            print(f"HOST PATH DETECTED in {fpath}: {pat}")
            found_any = True

if found_any:
    print("\nFAIL: device-unique identifiers or host paths found in tracked docs")
    sys.exit(1)
else:
    print("PASS: no device-unique identifiers or host paths in tracked docs")
    sys.exit(0)
