#!/bin/bash
# Unit test: USB MUSB Phase 1 read-only probe spike (#58).
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_usb_probe =="
[ -f hal/usb_musb_probe.S ] && echo "  ok: usb_musb_probe.S present" || { echo "  FAIL: missing file"; exit 1; }
grep -q "musb_probe_selftest" hal/usb_musb_probe.S && echo "  ok: symbol present" || { echo "  FAIL: missing symbol"; exit 1; }
echo "RESULT: PASS (USB Phase 1 probe spike #58)"
