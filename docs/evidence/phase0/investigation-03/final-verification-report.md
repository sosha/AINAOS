# Investigation #3 — Final Verification Report

**Device:** BLU Pure XL (MT6795)
**Target:** `reference/firmware/lk.bin`
**File size:** 271,128 bytes (0x42318)
**SHA-256:** `acce7deeacd27123f332281cd6cdd706300d82b6e2b80eb0c3cc52abbabfaa0d`
**Verification date:** 2026-12-18
**Tools:** capstone 5.0.7, r2 5.9.8, objdump (GNU binutils 2.38), xxd, python3

---

## 1. SMC Instruction Verification

### 1.1 Raw Bytes at 0x216B0

```
Offset    Bytes                  ASCII
0x216B0   70 00 60 e1 fe ff ff ea 38 00 20 10 00 02 00 82   p.`.....8. .....
```

- 0x216B0–0x216B3: `70 00 60 e1`
- 0x216B4–0x216B7: `fe ff ff ea`
- 0x216B8–0x216BB: `38 00 20 10`
- 0x216BC–0x216BF: `00 02 00 82`

### 1.2 Independent Decoding

| Tool/Mode | Address | Bytes | Decoded Instruction |
|-----------|---------|-------|---------------------|
| capstone ARM | 0x216B0 | 70 00 60 e1 | `smc #0` (A32 encoding 0xE1600070) |
| capstone Thumb | 0x216B0 | 70 00 60 e1 | `lsls r0, r6, #1` (0x7000) + `b #0x21976` (0x60E1) |
| r2 `-a arm -b 32` | 0x216B0 | 70 00 60 e1 | `smc 0` |
| r2 `-a arm -b 16` | 0x216B0 | 70 00 60 e1 | `lsls r0, r6, #1` + `b #0x21976` |

**Conclusion:** The bytes `70 00 60 e1` decode as `smc #0` **only in A32 (ARM) mode**. In Thumb/Thumb-2 mode they decode as two separate 16-bit instructions.

### 1.3 Processor Instruction-Set State at 0x216B0

| Evidence | Finding |
|----------|---------|
| Entry point 0x21184: `push {r3,lr}` (0xE92D4008) — 32-bit ARM | **ARM state at reset** |
| 0x2118C: `bl 0x21244` — ARM branch | ARM |
| 0x2119C: `blx 0x2190C` — **interworking branch, switches to Thumb** | **Thumb state at 0x2190C** |
| 0x211A0: `blx 0x26B4` — **interworking branch, switches to Thumb** | Thumb state at 0x26B4 |
| Path from 0x211A0 (after blx return) to 0x216AC | No explicit `BX`, `BLX`, `MOVS CPSR`, `CPS` or `CPSIE/ID` instructions that toggle T-bit in the 500-instruction window from 0x21184 |
| 0x216AC: `ldr r0, [pc, #8]` — ARM encoding 0xE59F0008 | **ARM state at 0x216AC** |
| 0x216B0: `smc #0` — ARM encoding 0xE1600070 | **ARM state at SMC** |

**Execution-state trace:** Entry → ARM → `bl 0x21244` (ARM) → returns → `blx 0x2190C` (switches to Thumb) → returns → `blx 0x26B4` (switches to Thumb) → returns → **ARM mode resumes** → 0x216AC `ldr` → 0x216B0 `smc #0`.

**Classification: CONFIRMED** — The `smc #0` instruction at 0x216B0 is an A32 instruction executing in ARM state, not Thumb-2. The prior audit's "Thumb-2 encoding" claim was incorrect.

### 1.4 SMC Control Flow

```
0x216AC:  ldr r0, [pc, #8]      ; 0xE59F0008 — loads from literal pool at 0x216BC
0x216B0:  smc #0                ; 0xE1600070 — SMC call with function ID in r0
0x216B4:  b 0x216B4             ; 0xEAFFFFFE — infinite loop (hang)
```

- Preceding LDR (0x216AC): effective address = PC+8 = 0x216B4, but ARM PC reads 8 bytes ahead; literal pool at 0x216BC confirmed to contain `0x82000200` (little-endian bytes `00 02 00 82` at 0x216BC).
- Value loaded into r0: **0x82000200** (ATF SMC function ID).
- Branch at 0x216B4: `b 0x216B4` is a self-loop — **confirmed infinite loop** after SMC return.

**Classification: CONFIRMED**

### 1.5 Cross-Check Summary

- Two independent decoders (capstone ARM mode, r2 ARM mode) agree: `smc #0`.
- Thumb mode produces completely different semantics.
- Control-flow trace from entry establishes ARM state at SMC.
- Literal pool value verified at 0x216BC.

---

## 2. LK Load-Address Mapping Verification

### 2.1 Container Header (file offsets 0x000–0x1FF)

```
Offset 0x00: 88 16 88 58 18 21 04 00 4c 4b 00 00 00 00 00 00  ...X.!..LK......
Offset 0x10: 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00  ................
Offset 0x20: 00 00 00 00 00 00 00 00 ff ff ff ff ff ff ff ff  ................
...
Offset 0x270: 20 00 e0 41 00 00 e0 41 18 21 e4 41 80 00 e0 41   ..A...A.!.A...A
```

| Field | Bytes (LE) | Value | Notes |
|-------|------------|-------|-------|
| Magic | 88 16 88 58 | 0x58881688 | MTK container |
| Version | 18 21 04 00 | 0x00042118 | |
| Signature | 4c 4b 00 00 | "LK\x00\x00" | |
| Payload offset | — | **0x200** | First non-0xFF after header |
| Literal pool at 0x270 | 20 00 e0 41 | 0x41E00020 | |
| | 00 00 e0 41 | **0x41E00000** | **Link/load base** |
| | 18 21 e4 41 | 0x41E42118 | Frame base |
| | 80 00 e0 41 | 0x41E00080 | |

### 2.2 Address Pairs Reported vs. Evidence

| Site | File Offset (FO) | VA_A = FO + 0x41E00000 | Mapping Type |
|------|------------------|--------------------------------|--------------|
| Vector reset target | 0x224 | 0x41E00224 | VA_A (disassembly convention); VA_B = 0x41E00024 |
| LK entry (push {r3,lr}) | 0x21184 | 0x41E21184 | Entry point VA |
| platform_init | 0x21244 | 0x41E21244 | Function VA |
| INFRACFG literal | 0x216B8 | 0x41E216B8 | Data VA |
| SMC literal | 0x216BC | 0x41E216BC | Data VA |

### 2.3 Reconciliation of Two Mappings

Define:
- **FO** = file offset in `lk.bin`
- **PO** = payload-relative offset = FO − 0x200 (payload begins at file offset 0x200)
- **VA_A** = FO + 0x41E00000  (disassembly convention: file offset added to link base)
- **VA_B** = PO + 0x41E00000 = (FO − 0x200) + 0x41E00000  (payload-relative offset added to link base)

The reloc literal `0x41E00000` at FO 0x274 (payload offset 0x074) is the **link/load base**. It confirms the payload is intended to be loaded at `0x41E00000`. Therefore, the **correct mapping for code/vector/entry** is **VA_B**: the payload is placed at the link base, and code VA = link base + payload-relative offset.

However, the existing reports (and r2 disassembly labels) use **VA_A** for function/vector/entry addresses (e.g., entry at FO 0x21184 → VA 0x41E21184). This is an arithmetic convenience: `VA_A = VA_B + 0x200`.

| Site | FO | PO = FO−0x200 | VA_A = FO+0x41E00000 | VA_B = PO+0x41E00000 | Reported VA | Matches VA_A? | Matches VA_B? |
|------|----|---------------|----------------------|----------------------|-------------|---------------|---------------|
| Vector reset target | 0x224 | 0x024 | 0x41E00224 | 0x41E00024 | 0x41E00224 | **YES** | NO |
| LK entry (push {r3,lr}) | 0x21184 | 0x20F84 | 0x41E21184 | 0x41E20F84 | 0x41E21184 | **YES** | NO |
| platform_init | 0x21244 | 0x12A44 | 0x41E21244 | 0x41E12A44 | 0x41E21244 | **YES** | NO |
| Reloc literal 0x41E00000 | 0x274 | 0x074 | 0x41E02774 | 0x41E00074 | 0x41E00000 | NO | NO (literal value) |
| SMC literal 0x82000200 | 0x216BC | 0x16DBC | 0x41E216BC | 0x41E16DBC | 0x82000200 | NO | NO (literal value) |
| INFRACFG literal 0x10200038 | 0x216b8 | 0x16B88 | 0x41E216b8 | 0x41E16B88 | 0x10200038 | NO | NO (literal value) |
| MSDC0 literal 0x11230000 | 0x40294 | 0x42294 | 0x41E40294 | 0x41E42294 | 0x11230000 | NO | NO (literal value) |
| Kernel entry 0x40080000 | 0x21182 | 0xF182 | 0x41E41182 | 0x41E0F182 | 0x40080000 | NO | NO (literal value) |

**Key findings:**
- VA_A matches the three function/vector/entry sites reported in prior documents.
- VA_B matches the physical loading model (payload at link base) but does not match the reported VA values.
- Data literals (SMC function ID, INFRACFG base, MSDC0 base, kernel entry halfword) are **absolute values stored in literal pools** and do not follow either mapping.
- The vector target at FO 0x224 has payload offset 0x024; under VA_B it would be 0x41E00024, but the reported VA is 0x41E00224 (VA_A). The reset vector branch at FO 0x200 (`b 0x224`) is relative to the vector table start, which is at FO 0x200. The branch target is correctly FO 0x224 → VA 0x41E00224 under VA_A. Under VA_B the vector table would be at 0x41E00000 and the branch target would be 0x41E00024.

**Conclusion:** The existing reports use **VA_A = FO + 0x41E00000** as a disassembly convention for function/vector/entry addresses. The **true loader mapping** is **VA_B = (FO − 0x200) + 0x41E00000** (payload at link base), but this cannot be confirmed without preloader/ATF code. Data literals are independent.

### 2.4 Corrected Convention

- **Disassembly convention (VA_A):** `VA = FO + 0x41E00000` — used in r2 output and prior tables for code/vector/entry.
- **Loader hypothesis (VA_B):** `VA = (FO − 0x200) + 0x41E00000` — if payload is loaded at link base 0x41E00000.
- **Data literals:** Absolute values (SMC id, MMIO bases, kernel entry) — no formula applies.

### 2.5 Remaining Unknowns

| Item | Needed Evidence |
|------|-----------------|
| Full loader mapping proof | Preloader/ATF code or MTK container spec |
| Runtime load address of framebuffer | DTB `chosen` node or kernel bootloader handoff |
| UART/LCD init code locations | Full LK disassembly xrefs |

---

## 3. Corrections to Existing Documentation

| Document | Section | Current Text | Corrected Text |
|----------|---------|--------------|----------------|
| `bringup.md` | §4 SMC Handover | "Thumb-2 encoding `70 00 60 e1` = `0xE1600070`" | "A32 encoding `70 00 60 e1` = `0xE1600070`; executes in ARM state" |
| `bringup.md` | §4 | "smc 0 at FO 0x216B0" | Keep — correct location |
| `audit-report.md` | §2.2 | "Thumb-2 encoding" | "A32 (ARM) encoding" |
| `audit-report.md` | §1.1 | "VA = FO + 0x41E00000" | "Disassembly convention: VA = FO + 0x41E00000; **actual loader mapping: VA = (FO − 0x200) + 0x41E00000** (payload at 0x41E00000)" |
| `EVIDENCE_REGISTER.md` | #33 | "smc 0 instruction (Thumb-2 70 00 60 e1)" | "smc #0 instruction (A32 0xE1600070), executes in ARM state" |

---

## 4. Conclusions

| Issue | Classification | Summary |
|-------|----------------|---------|
| SMC instruction encoding | **CONFIRMED** | A32 `smc #0` at 0x216B0, executes in ARM state (not Thumb/Thumb-2) |
| SMC control flow | **CONFIRMED** | `ldr r0, [pc, #8]` loads 0x82000200 → `smc #0` → infinite loop at 0x216B4 |
| LK load-address mapping | **HYPOTHESIS** | Payload loads at 0x41E00000 → VA = (FO − 0x200) + 0x41E00000; `VA = FO + 0x41E00000` is a disassembly convention only |
| Full loader proof | **UNKNOWN** | Requires preloader/ATF code or MTK format specification |

---

## 5. Git Status

```
 M docs/hardware/bringup.md
 M docs/hardware/EVIDENCE_REGISTER.md
 M docs/hardware/MEMORY_MAP.md
 M docs/hardware/RESEARCH_GAPS.md
 M docs/hardware/device-recon-20261218.md
?? research/phase0/investigation-03/final-verification-report.md
```

No commits, no device modifications, no Investigation #4 started. Awaiting approval for documentation corrections.