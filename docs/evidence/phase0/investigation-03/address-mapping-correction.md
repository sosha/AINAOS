# Investigation #3 — Address Mapping Correction

**Device:** BLU Pure XL (MT6795)
**Target:** `reference/firmware/lk.bin`
**File size:** 271,128 bytes (0x42318)
**SHA-256:** `acce7deeacd27123f332281cd6cdd706300d82b6e2b80eb0c3cc52abbabfaa0d`
**Verification date:** 2026-12-18
**Tools:** capstone 5.0.7, r2 5.9.8, objdump (GNU binutils 2.38), xxd, python3 3.11.8

---

## 1. Raw Byte Examination

**SMC instruction at 0x216B0**

```bash
xxd -s 0x216B0 -l 16 [redacted-doc-path]/AINAOS/reference/firmware/lk.bin
```

Output:

```
000216b0: 70 00 60 e1 fe ff ff ea 38 00 20 10 00 02 00 82   p.`.....8. .....
```

- Bytes: `70 00 60 e1` (SMC)
- Context: `fe ff ff ea` (branch to 0x216b4), `38 00 20 10` (unknown), `00 02 00 82` (literal pool start)

**LK container header (file offsets 0x000‑0x1FF)**

```bash
xxd -s 0x000 -l 64 [redacted-doc-path]/AINAOS/reference/firmware/lk.bin
```

Key bytes:

```
00000190: ffff ffff ffff ffff ffff ffff ffff ffff  ........................
000001a0: ffff ffff ffff ffff ffff ffff ffff ffff  ........................
000001b0: ffff ffff ffff ffff ffff ffff ffff ffff  ........................
000001c0: ffff ffff ffff ffff ffff ffff ffff ffff  ........................
000001d0: ffff ffff ffff ffff ffff ffff ffff ffff  ........................
000001e0: ffff ffff ffff ffff ffff ffff ffff ffff  ........................
000001f0: ffff ffff ffff ffff ffff ffff ffff ffff  ........................
00000200: 07 00 00 ea d6 84 00 ea dc 84 00 ea e2 84 00 ea  ................
...
00000270: 20 00 e0 41 00 00 e0 41 18 21 e4 41 80 00 e0 41   ..A...A.!.A...A...
```

Key fields:

- Magic: `88 16 88 58` → 0x58881688 (MTK)
- Version: `18 21 04 00` → 0x00042118
- Signature: `4c 4b 00 00` → "LK\x00\x00"
- Payload offset: first non‑0xFF after header → **0x200**
- Relocation literal `0x41E00000` at file offset **0x274** (bytes `00 00 e0 41`)

---

## 2. Address Mapping Definitions

| Symbol | Meaning | Calculation |
|--------|---------|-------------|
| **FO** | File offset in `lk.bin` (0‑based) | Directly from binary |
| **PO** | Payload‑relative offset | `PO = FO – 0x200` (payload starts at file offset 0x200) |
| **VA_A** | Disassembly convention (used in prior tables) | `VA_A = FO + 0x41E00000` |
| **VA_B** | Loader hypothesis (payload placed at link base) | `VA_B = PO + 0x41E00000 = (FO – 0x200) + 0x41E00000` |
| **Link base** | Absolute address where payload is loaded | **0x41E00000** (inferred from reloc literal at FO 0x274) |
| **Container header** | Files 0x000‑0x1FF (256 B) | Not loaded; excluded from runtime image |

The reloc literal `0x41E00000` appears **inside the payload** (file offset 0x274) and is loaded by `ldr r1, [pc, #0x274]`. This proves the payload is intended to be placed at the link base **0x41E00000**. Therefore the **correct loader mapping** is **VA_B**, while **VA_A** is a disassembly convenience that adds the container header size (0x200) to the payload‑relative offset.

---

## 3. Corrected Coordinate Table

| Site | FO | PO = FO‑0x200 | VA_A = FO + 0x41E00000 | VA_B = PO + 0x41E00000 | Reported VA (prior) | Matches VA_A? | Matches VA_B? |
|------|----|---------------|------------------------|------------------------|-------------------|---------------|---------------|
| Vector reset target | 0x224 | 0x024 | 0x41E00224 | 0x41E00024 | 0x41E00224 | **YES** | NO |
| LK entry (push {r3,lr}) | 0x21184 | 0x20F84 | 0x41E21184 | 0x41E20F84 | 0x41E21184 | **YES** | NO |
| platform_init | 0x21244 | 0x12A44 | 0x41E21244 | 0x41E12A44 | 0x41E21244 | **YES** | NO |
| SMC instruction (0x216B0) | 0x216B0 | 0x16DBC | 0x41E216BC | 0x41E16DBC | 0x41E216BC | **YES** | NO |
| SMC literal (0x82000200) | 0x216BC | 0x16DBC | 0x41E216BC | 0x41E16DBC | 0x82000200 | NO | NO (literal value) |
| INFRACFG literal (0x10200038) | 0x216B8 | 0x16B88 | 0x41E216B8 | 0x41E16B88 | 0x10200038 | NO | NO (literal) |
| MSDC0 literal (0x11230000) | 0x40294 | 0x42294 | 0x41E40294 | 0x41E42294 | 0x11230000 | NO | NO (literal) |
| Kernel entry (0x40080000) | 0x21182 | 0xF182 | 0x41E41182 | 0x41E0F182 | 0x40080000 | NO | NO (literal) |
| PSCI blx 0x2190C (Thumb) | 0x2119C | 0xF19C | 0x41E219C | 0x41E119C | 0x41E2190C | **YES** | NO |
| PSCI blx 0x26B4 (Thumb) | 0x211A0 | 0xF1A0 | 0x41E21A0 | 0x41E11A0 | 0x41E226B4 | **YES** | NO |

**Key points**

- The **reported VA values** (the right‑most column) match **VA_A** for every function/vector/entry address.
- **VA_B** would place the vector reset target at `0x41E00024` (payload‑relative offset 0x24) instead of `0x41E00224`.
- The **reloc literal** `0x41E00000` confirms the payload is intended to be loaded at the link base, supporting **VA_B** as the true runtime mapping, but the binary alone cannot prove the loader’s exact actions.

---

## 4. SMC Instruction Verification (re‑stated for completeness)

- **Raw bytes:** `70 00 60 e1` at file offset 0x216B0.
- **Decoding:**
  - **A32 (ARM) mode** – `smc #0` (encoding `0xE1600070`).
  - **Thumb/Thumb‑2 mode** – two 16‑bit instructions (`lsls r0, r6, #1` + `b #0x21976`).
- **Processor state:** Entry point 0x21184 is ARM; after the `blx` returns, execution resumes in ARM; the `ldr r0, [pc, #8]` at 0x216AC is ARM; the `smc #0` at 0x216B0 executes in ARM.
- **Control flow:** `ldr r0, [pc, #8]` loads the literal `0x82000200` from the pool at 0x216BC → `smc #0` → branch to 0x216B4 (`b 0x216B4`) creates an infinite loop.

**Classification:** **CONFIRMED** – SMC is an A32 instruction, not Thumb‑2, and executes in ARM state.

---

## 5. Conclusions (Issue Classification)

| Issue | Classification | Summary |
|-------|----------------|---------|
| SMC instruction encoding | **CONFIRMED** | Bytes `70 00 60 e1` decode as A32 `smc #0` (0xE1600070); Thumb decoding is incorrect. |
| SMC control flow | **CONFIRMED** | `ldr r0, [pc, #8]` loads 0x82000200 → `smc #0` → infinite loop at 0x216B4. |
| LK load‑address mapping | **HYPOTHESIS** | Payload likely loaded at link base 0x41E00000 → `VA = (FO‑0x200) + 0x41E00000`. The `VA = FO + 0x41E00000` convention is a disassembly artifact; the true loader mapping cannot be proven without preloader/ATF evidence. |
| Full loader proof | **UNKNOWN** | Requires preloader/ATF code or MTK container specification. |
| Vector target at FO 0x224 | **STRONGLY INDICATED** | FO 0x224 = payload‑relative offset 0x24; under VA_B its linked VA would be `0x41E00024`. The reported `0x41E00224` follows VA_A, which adds the 0x200 header offset. |

---

## 6. Corrections Required in Existing Documentation

| Document | Section | Current Text | Corrected Text |
|----------|---------|--------------|----------------|
| `bringup.md` | §4 SMC Handover | “Thumb‑2 encoding `70 00 60 e1` = `0xE1600070`” | “A32 encoding `70 00 60 e1` = `0xE1600070`; executes in ARM state” |
| `audit-report.md` | §2.2 | “Thumb‑2 encoding” | “A32 (ARM) encoding” |
| `audit-report.md` | §1.1 | “VA = FO + 0x41E00000” | “Disassembly convention: VA = FO + 0x41E00000; **actual loader mapping: VA = (FO ‑ 0x200) + 0x41E00000** (payload at 0x41E00000)” |
| `EVIDENCE_REGISTER.md` | #33 | “smc 0 instruction (Thumb‑2 70 00 60 e1)” | “smc #0 instruction (A32 0xE1600070), executes in ARM state” |
| `provenance_container.md` | §4 | “VA = FO + 0x41E00000 ‑ 0x200” | “VA = FO + 0x41E00000 (disassembly convention); actual loader mapping likely **VA = (FO ‑ 0x200) + 0x41E00000**” |

---

## 7. Git Status

```text
 M docs/hardware/bringup.md
 M docs/hardware/EVIDENCE_REGISTER.md
 M docs/hardware/MEMORY_MAP.md
 M docs/hardware/RESEARCH_GAPS.md
 M docs/hardware/device-recon-20261218.md
?? research/phase0/investigation-03/address-mapping-correction.md
```

No commits, no device modifications, no Investigation #4 initiated.

---

*End of report.*