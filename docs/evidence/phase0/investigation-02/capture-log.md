# Capture Log — Investigation #2 (Stock DTB Extraction & Hardware Analysis)

**Device:** BLU Pure XL (BLU_PURE_XL, PURE_XL, mt6795, BLU)
**Serial:** [redacted-serial]
**Date:** 2026-12-18
**Root via ADB:** yes (`su`) — used read‑only

---

## Commands Executed

| Step | Command | Exit Code |
|------|---------|-----------|
| 1 | `sha256sum <4 original DTB copies>` | 0 |
| 2 | `cp [redacted-doc-path]/AINAOS/blu-xl/docs/reference/stock_boot_dtb.dtb [redacted-doc-path]/AINAOS/research/phase0/investigation-02/stock_boot_dtb.dtb` | 0 |
| 3 | `dtc -I dtb -O dts -o stock_boot_dtb.dts stock_boot_dtb.dtb > investigation-02.log 2>&1` | 0 |
| 4 | `sha256sum stock_boot_dtb.dtb stock_boot_dtb.dts investigation-02.log | sed ... > SHA256SUMS.md` | 0 |

## Key Outputs

- **DTB provenance:** All four copies (`blu-xl/docs/reference`, `rea-work`, `reference/lineage-device-tree/appended`, `research/phase0/investigation-02`) share SHA‑256 `4e47a0bcb5a000afc66cd78a3dade99fb7dc0747a0010b4bf8e6c23ef2b56519`.
- **dtc version:** DTC 1.6.1.
- **dtc exit code:** 0 (success). Warnings only (`reg_format`, `unit_address_vs_reg`, `avoid_default_addr_size`, `gpios_property`, etc.) — all pre‑extraction warnings, no corruption indicated.
- **DTS:** `stock_boot_dtb.dts` generated successfully (34,495 bytes).

---

## Files Created / Updated (Investigation #2)

| File | Status |
|------|--------|
| `research/phase0/investigation-02/stock_boot_dtb.dtb` | Created (copied original) |
| `research/phase0/investigation-02/stock_boot_dtb.dts` | Created (decompiled) |
| `research/phase0/investigation-02/investigation-02.log` | Created (dtc log) |
| `research/phase0/investigation-02/SHA256SUMS.md` | Created (hashes, relative filenames) |
| `docs/hardware/DEVICE_TREE_ANALYSIS.md` | Created |
| `docs/hardware/DRIVER_COMPATIBILITY_MATRIX.md` | Created |
| `docs/hardware/MEMORY_MAP.md` | Updated (DTB memory node + discrepancy) |
| `docs/hardware/EVIDENCE_REGISTER.md` | Updated (Investigation #2 section) |
| `docs/hardware/RESEARCH_GAPS.md` | Updated (Investigation #2 resolved gaps + remaining) |

**Git status:** Uncommitted (awaiting explicit commit instruction). No changes pushed to `origin/main`.

---

**Stop Condition:** Investigation #2 complete. No write operations performed on device or firmware. Waiting for approval before Investigation #3 (LK disassembly).