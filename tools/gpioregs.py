#!/usr/bin/env python3
"""Calculate MT6795 GPIO register offsets for pin 102."""
import struct

# MT6795 GPIO register layout from kernel headers
# Mode: base + 0x600 + (pin/5)*0x10
# Dir: base + (pin/32)*0x20  (or base + 0x10 + word*0x10 pattern)
# Dout: base + 0x400 + (pin/32)*0x20

base = 0x10005000
pin = 102

mode_word_idx = pin // 5  # 20
dir_word_idx = pin // 32  # 3
mode_bit_shift = (pin % 5) * 3  # 6

# Calculate addresses
mode_addr = base + 0x600 + mode_word_idx * 0x10
dir_addr = base + dir_word_idx * 0x20
dout_addr = base + 0x400 + dir_word_idx * 0x20

print(f"GPIO{pin} registers:")
print(f"  Mode word  : 0x{mode_addr:08X} (word {mode_word_idx}), bit[{mode_bit_shift+2}:{mode_bit_shift}]")
print(f"  Dir word   : 0x{dir_addr:08X} (word {dir_word_idx})")
print(f"  Dout word  : 0x{dout_addr:08X} (word {dir_word_idx})")
print(f"  Dir/dout bit: {dir_word_idx} (since pin in word is {pin - dir_word_idx*32})")

# For comparison, GPIO56:
print(f"\nGPIO56 registers (reference):")
pin56 = 56
mode_word_idx56 = pin56 // 5
dir_word_idx56 = pin56 // 32
mode_bit_shift56 = (pin56 % 5) * 3
mode_addr56 = base + 0x600 + mode_word_idx56 * 0x10
dir_addr56 = base + dir_word_idx56 * 0x20
dout_addr56 = base + 0x400 + dir_word_idx56 * 0x20

print(f"  Mode word  : 0x{mode_addr56:08X} (word {mode_word_idx56}), bit[{mode_bit_shift56+2}:{mode_bit_shift56}]")
print(f"  Dir word   : 0x{dir_addr56:08X} (word {dir_word_idx56})")
print(f"  Dout word  : 0x{dout_addr56:08X} (word {dir_word_idx56})")