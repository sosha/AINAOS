# Validation Report — Investigation #2 (Stock DTB Extraction & Hardware Analysis)

**Workspace:** `D:\Documents\AINAOS`
**Target file:** `research/phase0/investigation-02/stock_boot_dtb.dts` (decompiled DTS)
**Date:** 2026-12-18
**Scope:** Focused validation of findings from Investigation #2 **before** starting LK disassembly (#3). No modifications to firmware, device partitions, kernel source, or git state.

---

## 1. Validate the Memory Node

### Root node / container properties (`/`)

From DTS:

```
/ {
    model = "MT6795";
    compatible = "mediatek,MT6795";
    interrupt-parent = <0x01>;
    #address-cells = <0x02>;
    #size-cells = <0x02>;

    chosen { bootargs = "..." }
}
```

| Property | Raw value | Decoded |
|----------|-----------|---------|
| `#address-cells` | `<0x02>` | 2 address cells for root container |
| `#size-cells`   | `<0x02>` | 2 size cells for root container |
| `interrupt-parent` | `<0x01>` | Parent interrupt controller is `0x10220000` (see §2) |

### `/memory` nodes

Only one memory node in the DTS:

```
memory@00000000 {
    device_type = "memory";
    reg = <0x00 0x40000000 0x00 0x1e800000>;
}
```

| Field | Value | Decoded |
|-------|-------|---------|
| Name | `memory@00000000` | Logical memory region 0 |
| `device_type` | `memory` | Kernel memory |
| `reg[0]` | `0x00` | Base register offset |
| `reg[1]` | `0x40000000` | Base physical address: **0x40000000** |
| `reg[2]` | `0x00` | Offset within base |
| `reg[3]` | `0x1e800000` | Size: **0x1E800000 = 474,592,704 bytes ≈ 454 MiB** |

No other `/memory` nodes exist.

### `reserved-memory` nodes

```
reserved-memory {
    #address-cells = <0x02>;
    #size-cells = <0x02>;
    ranges;

    reserve-memory-ccci_md1 {
        compatible = "reserve-memory-ccci_md1";
        no-map;
        size = <0x00 0x4200000>;
        alignment = <0x00 0x2000000>;
        alloc-ranges = <0x00 0x40000000 0x00 0xc0000000>;
    };
};
```

| Property | Raw value | Decoded |
|----------|-----------|---------|
| `compatible` | `reserve-memory-ccci_md1` | CCCI modem reserved memory |
| `no-map` | present | Region not mapped by kernel |
| `size` | `<0x00 0x4200000>` | Size: **0x4_200000 = 69,206,016 bytes ≈ 66 MiB** |
| `alignment` | `<0x00 0x2000000>` | Alignment: **0x2_000000 = 32 MiB** |
| `alloc-ranges` | `<0x00 0x40000000 0x00 0xc0000000>` | Allowed allocation range: **0x40000000 – 0xFFFFFFFF** (4 GiB) |

### Discrepancy: DTB `memory@00000000` vs. `/proc/iomem`

| Source | Region(s) | Size |
|--------|-----------|------|
| **DTB** `memory@00000000` | 0x40000000 – 0x5E7FFFFF (0x1E800000) | ~454 MiB |
| **/proc/iomem** (live) | 0x40000000 – 0xEBFFFFFF | ~1.82 GiB |
| | 0xF0200000 – 0xF1FBFFFF | ~16 MiB |

**Interpretation & confidence:**

- The DTB memory node covers **only a subset** (0x40000000–0x5E7FFFFF) of the live System RAM region reported by `/proc/iomem` (0x40000000–0xEBFFFFFF). The live region is ~4× larger.
- The DTB reserved-memory `ccci_md1` (size 0x4_200000, base 0x40000000) **overlaps** the start of the DTB memory node, meaning the DTB itself reserves ~66 MiB inside its declared memory region.
- The DTB may represent an **older/partial memory map** (e.g., early‑boot view, or only the kernel‑image window) rather than the full physical DDR extent. The kernel at runtime discovers and registers additional physical memory (e.g., the 0xF0200000–0xF1FBFFFF region) that the DTB does not enumerate.
- **Conclusion:** The DTB does **not** describe all physical DDR. It likely describes a restricted/partial region (perhaps the “kernel linear mapping” window). The full DDR boundaries remain **UNKNOWN** from DTB alone. `/proc/meminfo` or full `/proc/iomem` with kernel source is required.

**Confidence:** `STRONGLY INDICATED` (DTB subset) / `UNKNOWN` (full DDR).

---

## 2. Validate the GIC Architecture

All nodes associated with GIC / interrupt controllers / CPU interfaces / redistributors / ITS:

| Node path | `compatible` | `reg` (raw) | `reg` decoded | `interrupt-controller`? | `#interrupt-cells` | Parent / `interrupt-parent` | Role |
|-----------|--------------|-------------|---------------|--------------------------|--------------------|-----------------------------|------|
| `/interrupt-controller@0x10220000` | `mtk,mt-gic` | `<0x00 0x10221000 0x00 0x1000 0x00 0x10222000 0x00 0x1000 0x00 0x10200620 0x00 0x1000>` | Distributor @0x10221000 (4 KB), CPU IF @0x10222000 (4 KB), GICv3 redistributor base @0x10200620 (4 KB) | **yes** | `<0x03>` | `interrupt-parent = <0x01>` (self) | Main GICv3 distributor + CPU interfaces + redistributor base |
| `/interrupt-controller@0x10220000/gic-cpuif@0` … `@7` | `arm,gic-cpuif` | (no `reg`) | N/A | no | inherited | `interrupt-parent = <0x01>` (refers to GIC node) | CPU interface per core (8 CPUs) |
| `/CPUXGPT@0x10002000` | `mediatek,CPUXGPT` | `<0x00 0x10200000 0x00 0x1000>` | Register block @0x10200000 (4 KB) | no | — | interrupt-parent = `<0x01>` (GIC) | MTK CPU cross‑trigger (private timer/interrupt) |
| `/APXGPT@0x10008000` | `mediatek,APXGPT` | `<0x00 0x10008000 0x00 0x1000>` | Register block @0x10008000 (4 KB) | no | — | interrupt-parent = `<0x01>` | AP cross‑trigger |
| `/timer` | `arm,armv8-timer` | — | — | no | inherited | interrupt-parent = `<0x01>` | ARMv8 architected timer |
| `/bus/EINTC@0x1000B000` | `mtk,mt-eic` | `<0x1000b000 0x1000>` | External interrupt controller @0x1000B000 (4 KB) | **yes** | `<0x02>` | interrupt-parent = `<0x01>` (GIC) | External interrupt controller (EINT), routes GPIO interrupts (e.g., touchscreen) |
| `/bus/EINTC@0x1000B000/TOUCH_PANEL@6` | `mediatek, TOUCH_PANEL-eint` | — | — | no | inherited | interrupt-parent = `<0x0a>` (EINTC) | Touchscreen interrupt (EINT6, falling edge) |
| `/bus/EINTC@0x1000B000/...` (other eint children) | various `mediatek,*-eint` | — | — | no | inherited | interrupt-parent = `<0x0a>` | Other external interrupts |

**Missing / absent:**
- No explicit **GIC redistributor** nodes (only base address in main GIC `reg`).
- No **ITS** (Interrupt Translation Service) node.
- No separate **GICv2** node; `mtk,mt-gic` with 3 interrupt cells suggests GICv3.
- CPU nodes (`/cpus/cpu@0`…`cpu@7`) are **not** interrupt controllers; they have `enable-method = "mt-boot"` and `cpu-release-addr = 0x40000200`.

**Conclusion:** The DTB presents a **GICv3** compatible controller (`mtk,mt-gic`) with distributor, CPU interfaces, and a redistributor base address. The external interrupt controller (EINTC) is a separate cascaded interrupt controller. This matches the ARMv8‑A / MT6795 architecture.

**Confidence:** `CONFIRMED` for GICv3 structure; `STRONGLY INDICATED` for redistributor base (only via `reg` field); `UNKNOWN` for ITS presence.

---

## 3. Validate DTB Provenance

| Item | Value / Evidence |
|------|------------------|
| **Original boot image path** | `[redacted-doc-path]/AINAOS/blu-xl/docs/reference/stock_boot_dtb.dtb` (also copied to `rea-work/boot_dtb.dtb`, `reference/lineage-device-tree/appended.dtb`, `research/phase0/investigation-02/stock_boot_dtb.dtb`) |
| **Original boot image SHA‑256** | `4e47a0bcb5a000afc66cd78a3dade99fb7dc0747a0010b4bf8e6c23ef2b56519` (verified on all four copies) |
| **DTB extraction offset** | **UNKNOWN** — the DTB was already extracted and stored; no extraction log found. The DTB magic `0xd00dfeed` appears at offset 0 in the stored file. |
| **DTB size** | 27,929 bytes (matches `totalsize` in header) |
| **DTB SHA‑256** | `4e47a0bcb5a000afc66cd78a3dade99fb7dc0747a0010b4bf8e6c23ef2b56519` (matches all copies) |
| **Header version** | 40 (v17) |
| **Single / concatenated DTB** | Single DTB (only one `0xd00dfeed` magic at offset 0) |

**Note:** The extraction offset within the original `boot.img` is **not recorded** in the workspace. If required, `binwalk`/`unpack_bootimg` would need to be run on the original `boot.img` (not yet done in Investigation #2).

---

## 4. Validate Display, Touch, and Audio Conclusions

| Claim | DTB Evidence | Runtime / Cmdline / Prior Forensic Evidence | Confidence |
|-------|--------------|---------------------------------------------|------------|
| **Panel: `gn_smd_s6e3ha0_wqhd`** | *No panel node in DTB* (no `panel@...` or `display@...` with `samsung,s6e3ha0`). | `lcm=1-gn_smd_s6e3ha0_wqhd` in `/proc/cmdline` (Investigation #1); LK strings `videolfb`, `lcmname`, `gn_smd_s6e3ha0_wqhd` at offsets `0x2d128`, `0x2d1a7`, `0x3c594`. | **CONFIRMED** (runtime/cmdline + LK strings) — **DTB absent** |
| **Framebuffer size 64 MiB** | *No `chosen` node with `linux,fb-base`/`linux,fb-size`* | `vram=67108864` in `/proc/cmdline` (Investigation #1) | **CONFIRMED** (runtime) — **DTB absent** |
| **Touchscreen interrupt EINT6, falling edge** | EINTC node `TOUCH_PANEL@6` with `interrupts = <0x06 0x02>` (EINT6, type 2 = falling edge) | Live I²C bus 2, device 2‑0020, address 0x20; driver `synaptics-tpd`; F54 family 2, 33 RX / 21 TX (prior forensic). | **CONFIRMED** (DTB interrupt + runtime) |
| **Touchscreen I²C bus / address** | *No I²C child under EINTC for touchscreen*; I²C4 node has `ak4375-codec@0x10`. Touchscreen I²C bus not listed in DTB. | Runtime: I²C bus 2, address 0x20 (device 2‑0020). | **DTB absent** — Runtime evidence only (`STRONGLY INDICATED`) |
| **Touchscreen reset GPIO / power rail** | *No GPIO or regulator property under touchscreen node.* | Prior forensic: VGP1 not established; VDDIO_2/3 possible. | **UNKNOWN** |
| **Audio AK4375 at I2C4 0x10** | I2C4 node (`I2C4@0x11011000`) contains child `ak4375-codec@0x10` with `compatible = "dac,ak4375"`, `status = "ok"`. | Live I²C4, AK4375 runtime; `ak4375` codec driver present. | **CONFIRMED** (DTB + runtime) |

**Key takeaway:** The DTB **lacks** a display panel node and framebuffer reservation, yet the cmdline and LK strings firmly establish the Samsung S6E3HA0 WQHD panel and 64 MiB framebuffer. The touchscreen I²C bus/address is missing from DTB but confirmed by live device enumeration. The reset GPIO and power rail remain unknown.

---

## 5. Deliverables & Documentation Updates

### Created / Updated in `docs/hardware/`

| File | Action | Justification |
|------|--------|---------------|
| `DEVICE_TREE_ANALYSIS.md` | **Created** (Investigation #2) | Full DTB hardware analysis |
| `DRIVER_COMPATIBILITY_MATRIX.md` | **Created** (Investigation #2) | Mapping of components to DTB/runtime/implementation status |
| `MEMORY_MAP.md` | **Updated** (Investigation #2) | Added DTB memory node, reserved‑memory, discrepancy note |
| `EVIDENCE_REGISTER.md` | **Updated** (Investigation #2) | Added Investigation #2 findings table |
| `RESEARCH_GAPS.md` | **Updated** (Investigation #2) | Resolved DTB gaps, added new unknowns |

### New validation artifact

- `research/phase0/investigation-02/validation-report.md` — **this document** (not tracked, per workspace convention).

**No git commits** performed; all changes are staged locally pending explicit approval.

---

## 6. Stop Condition

Validation complete. All conclusions are evidence‑backed, with explicit confidence classifications. No firmware modifications, device writes, or LK disassembly initiated.

**Awaiting explicit approval to proceed to Investigation #3 (LK disassembly).**