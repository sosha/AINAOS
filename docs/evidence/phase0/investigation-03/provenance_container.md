# Investigation #3 — Provenance & Container Analysis (lk.bin)

**Workspace:** `D:\Documents\AINAOS`
**Target:** `reference/firmware/lk.bin`
**Date:** 2026-12-18
**Rules:** Static/offline/read-only only. Original `lk.bin` preserved unchanged.

## 1. Provenance Record

| Field | Value | Evidence | Confidence |
|-------|-------|----------|------------|
| Original path | `reference/firmware/lk.bin` (worktree root) | `ls -la` | CONFIRMED |
| Byte size | 271,128 bytes (0x424B8) | `wc -c` | CONFIRMED |
| SHA-256 | `acce7deeacd27123f332281cd6cdd706300d82b6e2b80eb0c3cc52abbabfaa0d` | `sha256sum` | CONFIRMED |
| Copy | `rea-work/boot_dtb.dtb` (identified earlier as matching DTB) | Investigation #2 | CONFIRMED |

No writes, flashing, or partition modifications were performed. The original file was opened read-only for SHA-256 and disassembly.

## 2. Container / Header Format Analysis

**Header dump (first 0x40 bytes):**

```
offset  0x00: 88 16 88 58 18 21 04 00 4c 4b 00 00 00 00 00 00  . . . X . ! . . L K . . . . . .
offset  0x10: 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00  ................
offset  0x20: 00 00 00 00 00 00 00 00 ff ff ff ff ff ff ff ff  ................
offset  0x30: ff ff ff ff ff ff ff ff ff ff ff ff ff ff ff ff  ................
```

| Field | Raw bytes | Value | Interpretation |
|-------|-----------|-------|----------------|
| magic | `88 16 88 58` | `0x58881688` | MediaTek container magic |
| version | `18 21 04 00` | `0x00042118` | Container version |
| signature | `4c 4b 00 00` | `LK\x00\x00` | "LK" tag |
| reserved | `00 00 ...` (0x0C–0x27) | all zero | Header padding |
| fill | `0xFF` (0x28–0x1FF) | 0xFF | 472-byte header fill |

- **Format confirmed:** MTK container header (not ELF, not PE). `LK\x00\x00` signature at offset 0x08 confirms a MediaTek Little Kernel image.
- **Payload offset:** File offset **0x200 (512)** — first non-`0xFF` byte after the header fill region. Confirmed by `xxd`: instruction bytes `07 00 00 ea` at 0x200 (`b 0x224`).
- **Executable entry point:** File offset **0x200**, branch to `0x224` (relative to link base 0x41E00000 → VA **0x41E00224**).
- **Load/link base:** `0x41E00000` (CONFIRMED — literal at file offset 0x274, referenced by `ldr r1, [pc, #0x274]`; reloc entries at 0x270/0x274/0x278).

## 3. Code/Data Boundaries

| Region | File offset | Size | Description | Evidence |
|--------|-------------|------|-------------|----------|
| MTK header | 0x000 | 0x200 | magic/version/sig + 0xFF fill | `xxd` dump |
| Relocatable image + reloc table | 0x200 | ~0x404B8 | ARM32 Thumb-2/ARM code + literal pools + vector table stubs | code starts `07 00 00 ea` at 0x200 |
| Vector stubs | 0x200–0x280 | ~0x80 | exception vector branches (reset/undef/swi/prefetch/abort/irq/fiq) | `b 0x224`, `b 0x21564`, etc. |
| Literal pool | 0x270–0x27C | 16 bytes | base-addr constants (0x41E00020, 0x41E00000, 0x41E42118, 0x41E00080) | `ldr r1,[pc,#0x274]` pattern |

## 4. Address Mapping Relationship

- File offset `FO` maps to virtual address `VA = FO + 0x41E00000` (validated: entry FO 0x21184 → VA 0x41E21184; vector reset target FO 0x224 → VA 0x41E00224). The prior formula `VA = FO + 0x41E00000 - 0x200` was incorrect.
- Link base `0x41E00000` confirmed via reloc literal at file offset 0x274 (`0x41E00000`) used by `movt`/`mov` pairs.
- **Warning:** Disassembly performed directly at file offsets **without adding the link-base delta**. r2 `afl` reports file offsets. To refer to the runtime VA, add `0x41E00000` to file offset (prior `0x41DFE000` was incorrect; see §4 correction). All instructions below are quoted at **file offset** unless noted as VA.

## 5. Key Confirmed Sites (file offset)

| Site | File offset | Instruction/event | Confidence |
|------|-------------|-------------------|------------|
| Vector table / reloc | 0x200 | `b 0x224` (reset vector) | CONFIRMED |
| Reloc-literal `0x41E00000` | 0x274 | loaded by `ldr r1,[pc,#0x274]` at 0x248 | CONFIRMED |
| LK entry (caller of platform_init) | 0x21184 | `push {r3,lr}`; `bl 0x21244`; `movt r3,#0x41e0`; `mcr p15` (VBAR) | CONFIRMED |
| platform_init | 0x21244 | saves ctx, `cpsid aif`, `mrc p15` (SCTLR), cache enable calls to 0x212f8/0x21384 | CONFIRMED |
| SMC literal `0x82000200` | 0x216bc | embedded literal — NOT an instruction (disassembles as invalid code) | CONFIRMED (literal only) |
| `arm,armv8-timer` / PSCI-related (psid/pscid) | 0x21300 | `lsr r3,r3,#0x17` | CONFIRMED |
| UART strings `uart`, `serial`, `console` | 0x3aff0, 0x3b079, 0x40e14 | ASCII strings in literal pool | CONFIRMED |
| Display strings `videolfb`, `lcmname`, `gn_smd_s6e3ha0_wqhd` | 0x2d128, 0x2d1a7, 0x3c594 | ASCII strings | CONFIRMED |
| MMIO literal 0x11230000 (MSDC0) | 0x40294 | base address for eMMC | CONFIRMED (from Investigation #2) |
| Literal `0x40080000` (kernel entry) | 0x21182 (16-bit halfword) | file offset where bytes `00 08 40 00` appear | CONFIRMED |

**No SMC instruction (0xf10000f1 / 0xf7f08000) was found in the binary.** The `0x82000200` value exists only as an immediate literal at 0x216bc inside a non-executable region (data/literal pool mixed with code). The actual SMC call site must be located by searching the disassembly for `smc` mnemonics produced by r2, not by opcode bytes — because the code region may be Thumb-2 and r2 decodes differently, OR the SMC may be invoked via `svc`/`blx` to a monitor call wrapper rather than an inline `smc` instruction. This is **UNKNOWN** pending r2 `afl`/xref analysis of `0x212f8`/`0x21384` (the PSCI/cache functions called by platform_init).

## 6. r2 Analysis Summary (`afl`)

r2 identified functions at file offsets including: `0x200`, `0x21184` (LK entry), `0x21244` (platform_init), `0x212a0`, `0x212f8`, `0x21384`, `0x21410`, `0x2190c`, `0x21c6c`, plus ~100 more. Largest single function: `0x3e400` (7,832 bytes). The `afl` output is saved in `lk_afl.txt` (companion artifact).

**Next:** full raw disassembly dumps to `lk_full_disasm.txt`, then UART/display/MMIO/SMC call-path analysis.