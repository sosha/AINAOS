#!/bin/bash
# Unit test: framed bulk protocol logic in tools/usb_pushpull.py (#59).
# Pure host-side: frame()/unframe() round-trips, byte-stuffing of 0x1b,
# CRC corruption rejection, and back-to-back frames in one stream.
set -eu
cd "$(dirname "$0")/../.."

python3 - <<'PYEOF'
import sys
sys.path.insert(0, "tools")
import importlib.util
spec = importlib.util.spec_from_file_location("usb_pushpull", "tools/usb_pushpull.py")
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

fail = 0
def check(name, cond):
    global fail
    if cond:
        print(f"  ok: {name}")
    else:
        print(f"  FAIL: {name}")
        fail = 1

# Round-trip: plain payload
p = bytes([mod.OP_PUSH, 5]) + b"a.txt" + b"hello"
f = mod.frame(p)
got, rest = mod.unframe(f)
check("plain round-trip", got == p and rest == b"")

# Round-trip: payload containing ESC and NUL bytes (stuffing)
p2 = bytes([mod.OP_PUSH, 5]) + b"b.bin" + bytes([0x1b, 0x00, 0x1b, 0x1b, 0x41])
got2, _ = mod.unframe(mod.frame(p2))
check("stuffed round-trip", got2 == p2)

# Round-trip: empty-ish and max-size payloads
for n in (1, 2, 255):
    pp = bytes([0x02]) + bytes((i * 37) & 0xff for i in range(n - 1))
    gg, _ = mod.unframe(mod.frame(pp))
    check(f"len={n} round-trip", gg == pp)

# CRC corruption is rejected (returns None)
bad = bytearray(mod.frame(p))
bad[8] ^= 0xff
got3, _ = mod.unframe(bytes(bad))
check("corrupt CRC rejected", got3 is None)

# Truncated frame returns None (caller keeps buffering)
got4, _ = mod.unframe(mod.frame(p)[:5])
check("truncated frame withheld", got4 is None)

# Back-to-back frames in one stream parse sequentially
stream = mod.frame(p) + mod.frame(p2)
g1, r1 = mod.unframe(stream)
g2, r2 = mod.unframe(r1)
check("back-to-back frames", g1 == p and g2 == p2 and r2 == b"")

# Text bytes before a frame are not a frame (device stays in text mode)
got5, _ = mod.unframe(b"help\r\n" + mod.frame(p))
check("non-frame prefix withheld", got5 is None)

sys.exit(fail)
PYEOF
echo "RESULT: PASS (usb_pushpull framing #59)"
