# Phase 0 — Investigation #3 Address & Control-Flow Audit Report

**Device:** BLU Pure XL (mt6795)
**Target:** `reference/firmware/lk.bin` (271,128 B = 0x42318, SHA-256 `acce7deeacd27123f332281cd6cdd706300d82b6e2b80eb0c3cc52abbabfaa0d`)
**Audit date:** 2026-12-18
**Scope:** Static, offline verification of Investigation #3 findings — address coordinate systems, SMC handoff, VBAR, UART/display cross-reference.

---

## 1. Address Coordinate System Verification

### 1.1 Conventions Established

| Name | Definition | Source |
|------|------------|--------|
| **File Offset (FO)** | Absolute byte position in `lk.bin` | `xxd` / `sha256sum` |
| **Payload-Relative (PR)** | `FO - 0x200` (offset within MTK payload after 512-byte header) | Container header: payload starts at 0x200 |
| **r2/Disassembler Offset (DO)** | File offset as reported by `r2 -a arm -b 32` on raw `lk.bin` | `DO = FO` (r2 analyzes file directly) |
| **Linked Virtual Address (VA)** | `FO + 0x41E00000` | Confirmed by: entry FO 0x21184 → VA 0x41E21184; vector reset target FO 0x224 → VA 0x41E00224; literal `0x41E00000` at FO 0x274 |

> **Correction to Investigation #3 §4:** The stated formula `VA = FO + 0x41E00000 - 0x200` (i.e., `PR + 0x41E00000`) is **incorrect**. The correct mapping is `VA = FO + 0x41E00000` (equivalently `PR + 0x41E00200`).
> - FO 0x21184 → VA 0x41E21184 ✓ (summary claim)
> - FO 0x21184 → VA 0x41E20184 ✗ (provenance §4 formula)
> - FO 0x21184 → PR 0x20F84 → PR+0x41E00000 = 0x41E20F84 ✗

### 1.2 Key Site Coordinate Table

| Site | FO (file) | PR = FO-0x200 | DO (r2) | VA = FO+0x41E00000 | Verification |
|------|-----------|---------------|---------|---------------------|--------------|
| LK entry (push {r3,lr}) | 0x21184 | 0x20F84 | 0x21184 | 0x41E21184 | r2 afl; bl 0x21244 at 0x2118c |
| platform_init | 0x21244 | 0x21044 | 0x21244 | 0x41E21244 | r2 afl (92 bytes, 7 xrefs) |
| SMC literal 0x82000200 | 0x216BC | 0x214BC | 0x216BC | 0x41E216BC | `xxd` + python search |
| blx 0x2190c target | 0x2190C | 0x2170C | 0x2190C | 0x41E2190C | Thumb code at this offset (r2 -b 16) |
| blx 0x26b4 target | 0x26B4 | 0x24B4 | 0x26B4 | 0x41E226B4 | Thumb code at this offset (r2 -b 16) |
| MSDC0 literal 0x11230000 | 0x40294 | 0x40094 | 0x40294 | 0x41E40294 | python search; not in truncated disasm |
| INFRACFG/MCUCFG literal 0x10200038 | 0x216B8 | 0x214B8 | 0x216B8 | 0x41E216B8 | `ldr r1,[0x216b8]` at 0x2165c |

---

## 2. SMC Handoff Audit

### 2.1 Prior Claim vs. Reality

| Prior Claim (Investigation #3) | Audit Finding |
|--------------------------------|---------------|
| "No inline SMC instruction (0xf10000f1 / 0xf7f08000) found" | **INCORRECT** — searched for wrong opcode pattern |
| "0x82000200 literal is data, not code; SMC invoked via blx 0x2190c / blx 0x26b4" | **PARTIAL** — `blx` targets Thumb code; actual SMC at 0x216B0 |

### 2.2 Actual SMC Call Path

```
Entry 0x21184:
  bl 0x21244         ; platform_init
  movt r3, #0x41e0   ; r3 = 0x41E00000
  mcr p15, 0, r3, c12, c0, 0  ; VBAR = 0x41E00000
  blx 0x2190C        ; secondary-core PSCI (Thumb func at 0x2190C)
  blx 0x26B4         ; PSCI method dispatch (Thumb func at 0x26B4)
  ...                ; SCTLR/FPU setup
  bl 0x212A0         ; psid/pscid

SMC Handoff Function (starts ~0x21640):
  ldr r1, [0x216B8]  ; load literal 0x10200038 (INFRACFG/MCUCFG)
  str r0, [r1]       ; write 0x40000000 to INFRACFG MMIO
  mrc/mcr c12,c0,2   ; CP15 coproc 12 reg (opc2=2, NOT VBAR)
  dsb/isb
  ldr r0, [0x216BC]  ; load literal 0x82000200 (ATF SMC function ID)
  smc 0              ; <── ACTUAL SMC INSTRUCTION at FO 0x216B0
  b .-8              ; infinite loop (FO 0x216B4)
```

**Thumb SMC encoding:** `smc 0` = bytes `70 00 60 e1` (LE: 0xE1600070). The earlier search for ARM SMC opcodes (`0xF10000F1` / `0xF7F08000`) was irrelevant — the binary uses Thumb-2 `smc` at 0x216B0.

### 2.3 Register Flow for SMC

| Step | Instruction | Register State |
|------|-------------|----------------|
| Load SMC ID | `ldr r0, [0x216BC]` | r0 ← 0x82000200 |
| Execute SMC | `smc 0` | SMC #0 with r0=function_id |
| No return | `b 0x216B4` | Infinite loop (handoff never returns) |

---

## 3. VBAR Audit

### 3.1 All `mcr p15, ..., c12` Instructions

| FO | Instruction | Register | CRn/CRm/opc2 | Purpose |
|----|-------------|----------|--------------|---------|
| 0x21198 | `mcr p15, 0, r3, c12, c0, 0` | r3 = 0x41E00000 | c12,c0,0 | **VBAR write** (confirmed) |
| 0x21664 | `mrc p15, 0, r0, c12, c0, 2` | r0 ← ? | c12,c0,2 | Read CP15 coproc12 reg 2 |
| 0x2166C | `mcr p15, 0, r0, c12, c0, 2` | r0 |= 1 | c12,c0,2 | Write back (modify bit 0) |
| 0x21678 | `mrc p15, 0, r0, c12, c0, 2` | r0 ← ? | c12,c0,2 | Read again |
| 0x21680 | `mcr p15, 0, r0, c12, c0, 2` | r0 |= 2 | c12,c0,2 | Write back (modify bit 1) |

### 3.2 Conclusion

- **Single VBAR write** at FO 0x21198 (VA 0x41E21198) with value `0x41E00000`.
- The four `c12,c0,2` accesses are **NOT VBAR** (VBAR uses opc2=0). They are vendor-specific CP15 register accesses (possibly cache/TCM/power control).
- VBAR is set to link base `0x41E00000`, placing the vector table at runtime VA `0x41E00000`. The vector table in the binary is at FO 0x200 → VA 0x41E00200 (mismatch with VBAR by +0x200). This may indicate the vector table is copied to 0x41E00000 at runtime, or the VBAR value is the base and vectors are at offset 0x200 within.

---

## 4. UART / Display Cross-Reference (Static axf)

### 4.1 String Literals in Binary

| FO | String | Context |
|----|--------|---------|
| 0x3AFF0 | `"uart=1"` | Boot arg / debug flag |
| 0x3B079 | `"serialno="` | Android serial property |
| 0x40E14 | `"console=tty0 console=ttyMT3,9216"` | Partial cmdline fragment |
| 0x2D128 | `"videolfb - fb_base = 0x%llx\\n"` | Framebuffer debug print |
| 0x2D1A7 | `"lcmname = %s\\n"` | LCM (panel) name print |
| 0x3C594 | `"gn_smd_s6e3ha0_wqhd"` | Samsung S6E3HA0 WQHD panel ID |
| 0x2D133 | `"fb_base = 0x%llx\\n"` | FB base debug print |

### 4.2 MMIO Address Formation

| Literal | FO | Used By | Physical Address |
|---------|-----|---------|------------------|
| MSDC0 | 0x40294 | (referenced in data; no code xref in truncated disasm) | 0x11230000 |
| INFRACFG/MCUCFG | 0x216B8 | `ldr r1,[0x216B8]` at 0x2165C; `str r0,[r1]` writes 0x40000000 | 0x10200038 |

### 4.3 Hardware Init Code — Absent / Not Traced

- **No explicit `uart_init()`, `lcd_init()`, `panel_init()` functions** identified in the 500-instruction disassembly windows (0x200, 0x21184).
- The strings above are **data only** — they appear in literal pools, not as call-site evidence.
- UART console `ttyMT0,921600n1` from cmdline is **not** found as a string in lk.bin (only `ttyMT3` fragment at 0x40E14).
- LCM/panel strings (`videolfb`, `lcmname`, `gn_smd_s6e3ha0_wqhd`) indicate LK knows panel identity but no initialization sequence is traceable in the available disassembly.
- **MMIO clock registers** (TOPCKGEN, CLK_CFG, etc.) appear in the 0x216C0–0x21730 region (multiple `cdp2`/`mcr` to coproc 15 with `c15` — likely clock controller access) but no symbolic names.

**Gap:** Full MMIO xref of all 230 functions (r2 `axf` on each constant) is required to definitively trace UART/LCD/pinmux init.

---

## 5. Thumb Code at blx Targets (0x2190C, 0x26B4)

| Target | Mode | Function Summary |
|--------|------|------------------|
| 0x2190C | Thumb | `push {r4,lr}`; loop calling 0x21500/0x21508; `bl 0x218A0`; `pop {r4,lr}`; returns — secondary-core parking |
| 0x26B4 | Thumb | `push {r4,r5,r6,lr}`; `bl 0x22B8`; `bl 0x25FC`; loop loading from literal table at 0x26E4/0x26E8; `pop {r4,r5,r6,pc}` — PSCI method dispatch |

**Critical:** `r2 -b 32` (ARM mode) decodes these as garbage. Must use `r2 -b 16` (Thumb) to see valid code. The Investigation #3 "invalid" verdict for 0x2190C/0x26B4 was a disassembler-mode error.

---

## 6. Corrections for Live Documents

### 6.1 `bringup.md` — Required Updates

| Section | Current Text | Corrected Text |
|---------|--------------|----------------|
| §1 Step A | "No inline SMC instruction found" | "SMC instruction `smc 0` at FO 0x216B0 (ARM Thumb-2 encoding); handoff via `ldr r0, [0x216BC]` → `smc 0` → infinite loop" |
| §1 Step A | "VBAR = 0x41E00000 confirmed via literal at 0x274" | Keep — correct |
| §4 SMC Handover | "Literal 0x82000200 ... call site: blx 0x2190c ... blx 0x26b4" | "SMC call site: `ldr r0,[0x216BC]` (loads 0x82000200) → `smc 0` at FO 0x216B0; `blx 0x2190C`/`0x26B4` are separate PSCI secondary-core calls (Thumb code)" |
| §7 MMIO | "0x216B8: MCUCFG/INFRACFG literal" | "0x216B8: INFRACFG/MCUCFG literal 0x10200038; loaded at 0x2165C, written with 0x40000000 at 0x21660" |
| §8 UART/LCD | "Console: ttyMT0,921600n1 ... LCD panel: lcm=1-gn_smd_s6e3ha0_wqhd" | Keep cmdline facts; add: "No LK UART/LCD init functions traced; only string literals found in data sections" |

### 6.2 `EVIDENCE_REGISTER.md` — Required Updates

| Entry | Current | Corrected |
|-------|---------|-----------|
| #30 | "Secondary-core PSCI calls: blx 0x2190c, blx 0x26b4 at 0x2119c/0x211a0" | Add: "Targets are Thumb code (r2 -b 16); 0x2190C = core parking loop; 0x26B4 = PSCI method dispatch" |
| #32 | "SMC function ID: Literal 0x82000200 at FO 0x216BC (data, not code)" | Change to: "SMC function ID: Literal 0x82000200 at FO 0x216BC; loaded into r0 at 0x216AC; `smc 0` executed at FO 0x216B0" |
| #33 | "No inline SMC instruction (0xf10000f1 / 0xf7f08000) found" | **REMOVE/REPLACE**: "SMC instruction `smc 0` found at FO 0x216B0 (Thumb-2 encoding 0xE1600070). Prior opcode search used incorrect ARM SMC patterns." |
| #38 | "UART strings: uart, serial, console at offsets..." | Add: "Strings are data-only; no init code cross-refs found in truncated disasm" |

---

## 7. Open Questions Post-Audit

| ID | Question | Required Evidence |
|----|----------|-------------------|
| AUD-1 | Does LK copy vector table from FO 0x200 to VA 0x41E00000 (matching VBAR)? | Search for `memcpy`/`ldmia`/`stmia` of vector table region |
| AUD-2 | What CP15 register is `c12,c0,2` (accessed at 0x21664–0x21680)? | ARMv7-A manual / MTK documentation; test with `mrc` decode |
| AUD-3 | Where is UART0/ttyMT0 pinmux configured? | Full r2 `axf` on all 230 functions for MMIO 0x11002000 (UART0) |
| AUD-4 | Where is LCD/DISPLAY init sequence? | Full disassembly + xref of "videolfb"/"lcmname" string refs |
| AUD-5 | What is the runtime physical address of framebuffer? | DTB `chosen` node or kernel bootloader handoff struct |

---

## 8. Audit Sign-Off

| Check | Status |
|-------|--------|
| Address coordinate conversions verified | ✅ (4-system table produced; provenance §4 error identified) |
| SMC handoff path traced with register flow | ✅ (smc at 0x216B0 confirmed; prior "no SMC" claim corrected) |
| VBAR write sites enumerated | ✅ (single VBAR write at 0x21198; c12,c0,2 accesses are distinct) |
| UART/display string vs. init code distinction made | ✅ (strings are data; no init functions in available disasm) |
| Thumb vs. ARM disassembly mode error identified | ✅ (0x2190C/0x26B4 are Thumb; r2 -b 32 gave false negatives) |

**Next step:** Apply corrections to `bringup.md` and `EVIDENCE_REGISTER.md`, then await explicit approval before Investigation #4.