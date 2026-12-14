#!/usr/bin/env python3
import struct
vml = open("/tmp/stock-vmlinux.bin", "rb").read()
probe_start = 0x2d4040
probe_bytes = vml[probe_start:probe_start+0x1000]
# The stock driver uses synaptics_rmi4_probe - let's find the i2c addr reference
# Search for bytes that would load 0x36 << 1 = 0x6C or the 7-bit 0x36
print("Searching for I2C addr immediate in probe + 0x1000...")
for i in range(len(probe_bytes) - 4):
    w = struct.unpack_from("<I", probe_bytes, i)[0]
    if w & 0xFFFF == 0x3600 or w & 0xFFFF == 0x2000 or w == 0x00360000:
        print(f"offset 0x{i:x}: {w:08x}")