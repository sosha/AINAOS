# Panic Blink Codes (Issue #18)

## Overview

When a fatal exception occurs and the UART/display are unavailable, the CPU
blinks the LED in a coded pattern that identifies the exception class. After
the UART banner and expdb record, the handler enters an infinite blink loop.

## Code Table

| Code | Mnemonic | Exception type                    | ESR trigger          |
|------|----------|-----------------------------------|----------------------|
| P01  | data abort   | EC 0x24 (lower EL) or 0x25 (current EL) |
| P02  | instruction abort | EC 0x20 (lower EL) or 0x21 (current EL) |
| P03  | undefined instruction | EC 0x00                           |
| P04  | boot failure   | Reserved (no specific ESR)         |
| P05  | other synchronous fault | Any other ESR class               |
| P06  | FIQ entry      | FIQ vector                        |
| P07  | SError / A32 entry | SError vector                     |
| P08  | nested fault in reporter | Fault inside the fault reporter   |

## Implementation

### `boot/panic.S`

The `panic(w0 = code)` function:

1. **Validates** the code (clamp to P05 if out of range).
2. **Publishes** the code to the global `g_panic_code`.
3. **Prints** `AINAOS PANIC\r\n` via `uart_puts`.
4. **Prints** `  code P0N\r\n` via `uart_puts` + `panic_code_name`.
5. **Records** the event via `expdb_log_str` (best-effort; result ignored).
6. **Initializes** the LED via `led_init`.
7. **Blinks** the code in a short/long pattern, repeating forever.

Vector trampolines stamp their code and jump to `panic`:

- `panic_fiq`  → P06 (FIQ entry)
- `panic_serror` → P07 (SError / A32 entry)

### `kernel/irq/fault.S`

The `fault_entry` classifier reads `ESR_EL1[31:26]` and maps:

- EC 0x24 → P01 data abort (lower EL)
- EC 0x25 → P01 data abort (current EL)
- EC 0x20 → P02 instruction abort (lower EL)
- EC 0x21 → P02 instruction abort (current EL)
- EC 0x00 → P03 undefined instruction
- All others → P05 other synchronous fault

Nested faults (fault while already reporting) branch to `panic_blink` with
code P08, printing `nested fault in reporter` via `uart_puts`.

### `boot/vectors.S`

- FIQ and SError slots use `panic_fiq` / `panic_serror` trampolines.
- All 16 exception slots are wired; the coded panic supersedes the old
  bare `b panic` handler.

### `test_fault.sh`

Asserts that a data-abort-triggering payload prints:

```
AINAOS PANIC
  code P01 data abort
```

before entering the blink loop (timeout 124 seconds).

## LED Blink Pattern

`panic_blink(count)` toggles the LED `count` times with short/long pauses:

- Short delay ≈ 1/8 s (CNTFRQ_EL0 / 8)
- Long delay ≈ 1 s (CNTFRQ_EL0)
- Inter-group pause = long delay

The LED itself is the software flag in `hal/led_hal.S: led_toggle`; the
MT6795 LED GPIO pin/mux confirmation is tracked under issue #137.

## Acceptance Criteria

- `make test` and `make PLATFORM=mt6795 test` pass (QEMU fast, no device needed).
- `test_fault.sh` greps `code P01 data abort`.
- `test_fb.sh` passes all #124 status-strip peeks.
- `test_flat.sh` passes all #54 libaina self-checks.
- The `AINAOS PANIC` banner is the exact substring `AINAOS PANIC\r\n`
  (preserved from the original `boot/start.S` flow).