# Bring-Up Trace — BLU Pure XL (MT6795 / Helio X10) — Investigation #3

**Device:** BLU Pure XL (BLU_PURE_XL, mt6795), Serial [redacted-serial]
**OS:** Linux 3.10.72+ (aarch64)
**DTB version:** 40 (v17); DTB SHA-256 `4e47a0bcb5a000afc66cd78a3dade99fb7dc0747a0010b4bf8e6c23ef2b56519` (all four copies verified)
**File:** `reference/firmware/lk.bin` (271,128 B = 0x42318, SHA-256 `acce7dee…abfaa0d`) — size corrected in this audit
**Analysis date:** 2026-12-18

---

## 1. Execution Flow (call chain)

| Step | Address (file offset) | Function | Key actions |
|------|----------------------|----------|-------------|
| A | `0x200` | **LK entry** (file offset) | Resets stack, jumps to `platform_init` at `0x21244`. At 0x21198 writes `mcr p15, 0, r3, c12, c0, 0` with r3=`0x41E00000` (VBAR = 0x41E00000, confirmed via literal at file offset 0x274 loaded by `ldr r1,[pc,#0x274]`). |
| B | `0x21244` | **platform_init** | Saves callee-saved regs (`{r4,r5,r6,r7,r8,sb,sl,fp,lr}`), sets PSID/PSCID via 0x212f8/0x21384, cache/MMU control with `cpsid aif` + `mcr p15,c7,c5,0` (invalidate I-cache) + `msr cpsr_fc` restore frame; returns via `pop {...,pc}`. |
| C | `0x21300` | **psid/pscid helper** | `mrc p15,1,r0,c0,c0,1` read + `lsr r3,r3,#0x17` to derive PSCI/PSCID flag; inside MMU/cache enable sequence at 0x212f8. |
| D | `0x216ac` … `0x216b4` | **SMC handoff (ATF)** | `ldr r0, [0x216BC]` loads literal `0x82000200`; **`smc #0` executes at FO 0x216B0** (A32 ARM encoding `70 00 60 e1` = `0xE1600070`, executes in ARM state — not Thumb-2 as previously claimed); `b 0x216b4` infinite loop immediately after (handoff never returns). Literal 0x82000200 at FO 0x216BC is data, but an inline `smc #0` DOES exist at 0x216B0 — superseding Investigation #3's "no inline SMC" claim (that search used wrong ARM SMC opcode patterns). `blx 0x2190C` / `blx 0x26B4` at entry are separate secondary-core PSCI calls to Thumb functions. |
| E | `0x2165c` … `0x21680` | **INFRACFG / CP15 coproc-12 writes** | `ldr r1, [0x216B8]` loads literal `0x10200038` (INFRACFG/MCUCFG base at FO 0x216B8); `str r0, [r1]` writes `0x40000000` to MMIO at `0x10200038`; then `mrc/mcr p15, 0, r0, c12, c0, 2` read-modify-write of a CP15 coproc-12 register (opc2=2 — distinct from VBAR, which is opc2=0). `dsb sy` / `isb sy` barriers follow. |
| F | `0x2200`+ | **Framebuffer init** | `vram=67108864` (64 MiB) framebuffer allocation; `fb_base=0x2d133` (from disassembly). |

---

## 2. LK Entry (0x21184) — raw disassembly (file offset)

```arm
0x00021184:   push    {r3, lr}
              mov     r0, #3
              bl      0x21244           ; platform_init
              mov     r3, #0
              movt    r3, #0x41e0       ; r3 = 0x41E00000 (link base VA)
              mcr     p15, 0, r3, c12, c0, 0   ; VBAR = 0x41E00000
              blx     0x2190c           ; secondary core parking (PSCI blx 0x2190c, Thumb func)
              blx     0x26b4            ; PSCI method dispatch (Thumb func)
```

*Confirmed:* `blx 0x2190c` (secondary-core PSCI call), `blx 0x26b4` (PSCI method/switch). Link base `0x41E00000` loaded at `0x274`.

---

## 3. platform_init (0x21244)

Confirmed disassembly at file offset 0x21244 (92 bytes, 7 xrefs — it is a cache/MMU/firmware-config init):

```arm
0x21244:   push  {r4,r5,r6,r7,r8,sb,sl,fp,ip,lr}
0x21248:   mov   r7, r0                    ; r7 = arg (PSID/PSCID flag)
0x2124c:   mrs   ip, apsr                  ; save APSR
0x21250:   cpsid aif                       ; disable interrupts (FPU/all)
0x21254:   tst   r7, #2                    ; test PSID flag bit-1
0x21258:   beq   0x2127c                   ; if clear -> skip branch
0x2125c:   mrc   p15,0,r0,c1,c0,0          ; read SCTLR
0x21260:   tst   r0, #4                    ; test cache bit
0x21264:   beq   0x21278                   ; if clear -> call 0x21384
0x21268:   bic   r0, r0, #4                ; clear cache bit
0x2126c:   mcr   p15,0,r0,c1,c0,0          ; write SCTLR
0x21270:   bl    0x212f8                   ; MMU/cache helper (140 bytes, 9 xrefs)
0x21274:   b     0x2127c
0x21278:   bl    0x21384                   ; MMU/cache helper (140 bytes, 9 xrefs)
0x2127c:   tst   r7, #1                    ; test PSCID flag bit-0
0x21280:   beq   0x21290                   ; if clear -> skip
0x21284:   mrc   p15,0,r0,c1,c0,0          ; read SCTLR
0x21288:   bic   r0, r0, #0x1000           ; clear bit 12 (V/I)
0x2128c:   mcr   p15,0,r0,c1,c0,0          ; write SCTLR
0x21290:   mov   r0, #0
0x21294:   mcr   p15,0,r0,c7,c5,0          ; invalidate I-cache all
0x21298:   msr   cpsr_fc, ip               ; restore APSR
0x2129c:   pop   {r4,r5,r6,r7,r8,sb,sl,fp,ip,pc}
```

Note: `0x212f8` and `0x21384` are separate 140-byte functions (9 xrefs each) — likely MMU/cache enable sequence. `cpsid aif` + `mcr p15,c7,c5,0` (invalidate I-cache) + `msr cpsr_fc` restore frame.

---

## 4. SMC Handover (0x216ac–0x216b4)

- **Literal:** `0x82000200` (ATF SMC function id) embedded at file offset `0x216bc` (data).
- **SMC call site:** **`smc 0` at FO 0x216B0** (Thumb-2 encoding `70 00 60 e1` = `0xE1600070`). Sequence: `ldr r0, [0x216BC]` loads literal `0x82000200` into r0 at 0x216AC; `smc 0` executes at 0x216B0; `b 0x216B4` infinite loop immediately after — handoff never returns.
- **blx 0x2190C / 0x26B4 at entry (0x2119C/0x211A0):** Separate secondary-core PSCI calls targeting **Thumb code** (r2 -b 16 decode required); 0x2190C = core parking loop; 0x26B4 = PSCI method dispatch. They do NOT directly invoke the SMC handoff.
- **MMIO constant:** `MSDC0 @ 0x11230000` located at lk.bin offset `0x40294` (Investigation #2).

---

## 5. INFRACFG / CP15 coproc-12 accesses (0x2165c – 0x21680) — audit correction

- **0x216b8 (FO):** literal `0x10200038` (INFRACFG/MCUCFG base). `ldr r1, [0x216b8]` at 0x2165c; `str r0, [r1]` (r0 = 0x40000000) writes to MMIO `0x10200038`.
- **0x21664–0x21680 (FO):** `mrc/mcr p15, 0, r0, c12, c0, 2` (opc2=2) — read-modify-write of a CP15 coproc-12 register (NOT VBAR; VBAR is c12,c0,0). `orr r0,#1`, `orr r0,#2` modify bits 0/1; `dsb sy` / `isb sy` follow.
- No symbolic `MCUCFG`/`TOPCKGEN` write evidence found; the c15/c14-based accesses in the 0x21244–0x216b8 block remain unattributed to named registers.

---

## 6. Framebuffer (FB)

- `vram=67108864` (64 MiB) in cmdline → framebuffer size.
- `fb_base = 0x2d133` (disassembly line `mcr p15, #0x2d133` at 0x000211c0).
- Physical FB address unknown (no `linux,fb-base` node in DTB; unresolved — see RESEARCH_GAPS MEM-2).

---

## 7. MMIO Register References (from r2 xrefs)

| Region | File offset | Instructions referencing |
|--------|-------------|--------------------------|
| Vector table / reset vector | 0x200 | `b 0x224` (reset), `b 0x21564`, `b 0x21580`, `b 0x2159c`, `b 0x215b8`, `b 0x215d4` |
| Reloc-literal `0x41E00000` | 0x274 | `ldr r1,[pc,#0x274]` |
| LK entry (0x21184) | 0x21184 | `push {r3,lr}`; `mov r0,#3`; `bl 0x21244`; `mov r3,#0`; `movt r3,#0x41e0`; `mcr p15,0,r3,c12,c0,0`; `blx 0x2190c`; `blx 0x26b4` |
| Platform init (0x21244) | 0x21244 | `cpsid aif`; `psid/pscid`; `lsr r1, #1`; `mrs sp, sp, #0x421e0000`; `mrs fp, fp, #0`; `mrs irq, irq, #0`; `minvalid ip, ip, #0`; `stmdbami` |
| SMC handoff (0x216b8) | 0x216b8 | `lsr r0,4`; `ldrblt`/`ldrbltmi`; `mrs sp, sp, #0x421e0000` |
| MCUCFG/INFRACFG/TOPCKGEN | 0x216c0–0x21728 | `mrs r0, #0x258ff` … `mrs r0, #0x27cff`; `mrs r0, #0x28ff`; `mrs r0, #0x29ff`; `mrs r0, #0x2cff`; `mrs r0, #0x31cff`; `mrs r0, #0x39ff`; `mrs r0, #0x3cff`; `mrs r0, #0x3dfff`; `mrs r0, #0x3eeff`; `mrs r0, #0x3fffff` |

---

## 8. UART / LCD / Display Init

- Console: `ttyMT0,921600n1` (cmdline `console=tty0 console=ttyMT0,921600n1`).
- LCD panel: `lcm=1-gn_smd_s6e3ha0_wqhd` (cmdline + LK strings `videolfb`, `lcmname`, `gn_smd_s6e3ha0_wqhd`).
- Touchscreen: `touch-panel@6` under EINTC, EINT6 falling edge, bus 6, device 2‑0020, address 0x20 (runtime).
- Audio: `ak4375-codec@0x10` on I2C4 (0x11011000), compatible `dac,ak4375`.

**DTB lacks display/panel node** — confirmed absent; runtime/cmdline/LK strings confirm Samsung S6E3HA0 WQHD panel.

**Audit correction (see audit-report.md):** The LK UART/LCD strings are **data literals only** in the binary literal pool (FO 0x3AFF0 `uart=1`, 0x3B079 `serialno=`, 0x40E14 partial `console=tty0 console=ttyMT3,9216`, 0x2D128 `videolfb - fb_base = 0x%llx\n`, 0x2D1A7 `lcmname = %s\n`, 0x3C594 `gn_smd_s6e3ha0_wqhd`). No explicit `uart_init()` / `lcd_init()` / `panel_init()` functions were identified in the available disassembly windows (r2 `pd 500 @ 0x200`). UART console config (`ttyMT0,921600n1`) comes from cmdline only; `ttyMT0` string is not present in lk.bin.

---

## 9. Partition Map (live, no frp)

- 18 GPT entries (frp removed from live table).
- Live partitions: boot→mmcblk0p7, recovery→mmcblk0p8, lk→mmcblk0p6, etc.
- No `frp` by-name link present in live directory (confirmed absent from live GPT).

---

## 10. Summary of Confirmed Constants

| Constant | Value | Location |
|----------|-------|----------|
| Bootloader link base | `0x41E00000` | reloc 0x274 |
| Kernel entry (loaded by ATF after SMC) | `0x40080000` | iomem.md |
| Ramdisk load addr | `0x44000000` (primary), `0x40F00000` (recovery) | iomem.md |
| System RAM region 1 | `0x40000000 – 0xEBFFFFFF` (~1.82 GiB) | iomem.md |
| System RAM region 2 | `0xF0200000 – 0xF1FBFFFF` (~16 MiB) | iomem.md |
| Reserved-memory `ccci_md1` | base `0x40000000`, size `0x4200000`, align `0x2000000`, alloc `0x40000000–0xC0000000` | stock_boot_dts |
| MSDC0 literal | `0x11230000` at lk.bin offset `0x40294` | binary-catalog / find_lk_literals2.py |
| INFRACFG/MCUCFG literal | `0x10200038` at lk.bin offset `0x216b8` | binary-catalog / capture-log |

---

## 11. Open Questions (Investigation #3 pending)

1. **Full disassembly xref of ALL MMIO-register-referencing code in LK** (not just sample regions) — need `axf` on each MMIO constant to map LK functions to MMIO addresses.

2. **UART base pinmux / hardware UART configuration** (separate from kernel `ttyMT0`): need to locate where UART0 `ttyMT0` is configured via MMIO (likely `0x11002000` range) — requires full LK disassembly of UART init code.

3. **LCD init sequence (videolfb, lcmname probes)** — find the code path from LK entry to LCD enable; `videolfb` and `lcmname` strings exist but no init sequence trace.

4. **Secondary-core PSCI calls (blx 0x2190c, 0x26b4)** — confirm Thumb code execution (r2 -b 16) and find the actual function boundaries.

5. **Exact SMC call path (thumb-2 vs arm encoding mismatch)** — resolved: SMC `0` is at 0x216B0 (`70 00 60 e1` = `0xE1600070`), not inline at 0x216BC (data literal); blx 0x2190c/0x26B4 are Thumb code targets.

6. **Framebuffer physical address** — DTB `chosen` node missing; need kernel bootloader handoff struct or LK disassembly to find `fb_base` physical address.

7. **GPU/Mali node mapping** — absent from DTB; need kernel source or stock kernel DTB analysis.