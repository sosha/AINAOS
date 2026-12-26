# Audio (AK4375 codec + MT6795 audio) — #119

**Status:** partially unblocked — but with a decisive twist. The Gionee BSP cust tree's audio driver is a **stub**, and the BSP build explicitly **disables external-codec support** — so AK4375 (the stock BLU codec) has **no in-tree driver source at all**. Register-map/clocking evidence remains stock-kernel-disassembly-gated. The BSP does pin the I2C4 bus definition and the bus-speed value.

All cust paths relative to `reference/lineage-kernel/drivers/misc/mediatek/mach/mt6795/gionee6795_lwt_l1/`.

## Direct evidence

### External-codec driver is a no-op stub
`sound/yusu_android_speaker.c` (258 lines): every function body is empty or returns a constant — `Speaker_Init` (`:66-77`), `Sound_Speaker_Turnon/off` (`:104-134`, only the `gsk_on` bool flips, register I/O sections `#if AMP_CLASS_AB/AMP_CLASS_D` are blank), `ExternalAmp` (`:84-87` → `return 0`), `Audio_eamp_command` (`:216-219` → `return 0`). Constants at `:47-51` (`SPK_WARM_UP_TIME 55ms`, `SPK_AMP_GAIN 4`=15 dB, `RCV_AMP_GAIN 1`=−3 dB) are declared but never used. **No AK4375 register access anywhere in the file.**

`sound/inc/external_codec_driver.h` (104 lines) is a header for a generic **CS4398** external-codec control interface (`$Project: MT6592_phone_v1$`), not AK4375-specific — it's the Gionee template's generic external codec API, and per the next section it's not even built.

### BSP build disables external codec + no in-tree AK4375 driver
`arch/arm64/configs/x2xtreme_defconfig:1184` — `# CONFIG_MTK_AUDIO_EXTCODEC_SUPPORT is not set`. No `ak4375`/`AK4375` source or config token exists anywhere in the tree (grep of the whole `reference/lineage-kernel` returned none). Conclusion: **AK4375 on the stock BLU is driven by Gionee's own stock kernel/vendor audio HAL, which is closed — not by anything in this BSP.** The BSP is a reference for the *bus*, not for the *codec*.

### I2C4 bus definition + AK4375 node — **stock DTB resolves the contradiction** (2026-12-16)
The stock `boot.img` DTB (`rea-work/boot_dtb.dts`, extracted from `reference/firmware/boot.img` offset `0x62517f` — 27 929 bytes, FDT v17; scripts `rea-work/scan_gz.py`/`dtb_extract.py`) has I2C4 **enabled** with the codec attached:
```
I2C4@0x11011000 { compatible = "mediatek,I2C4"; cell-index = <0x04>;
    reg = <0x11011000 0x1000>; interrupts = <0x00 0x58 0x08>; def_speed = <0x8c>;
    ak4375-codec@0x10 { status = "ok"; reg = <0x10>; compatible = "dac,ak4375"; label = "ak4375"; }; };
```
(`boot_dtb.dts:801-813`). So on the **stock BLU unit**: I2C4 @ `0x11011000`, **def_speed `0x8c` = 140 kHz** (matching `stock-runtime.md`), AK4375 at slave **`0x10`**, driver compatible string **`dac,ak4375`**. This resolves the BSP-vs-stock contradiction: the Lineage BSP DTSI comments I2C4 out and disables extcodec (a BSP build choice), while stock ships the codec — AINAOS should follow stock.

Also in the stock DTB audio cluster (`boot_dtb.dts:876-1005`):
- `AUDIO@0x11220000 { reg = <0x11220000 0x10000>; interrupts = <0x00 0x8e 0x08>; }` — audio subsystem base + IRQ 142 confirmed.
- `MT_SOC_ROUTING_PCM` carries the I2S1 pin assignment: `i2s1ws-gpio = <0x93 0x5>`, `i2s1clk-gpio = <0x94 0x5>`, `i2s1mclk-gpio = <0x95 0x5>`, `i2s1dat-gpio = <0x96 0x5>` (`:986-989`) — phandles **0x93-0x96 are external refs** (the pinctrl/GPIO-number provider node is not in this DTB; verified by binary struct parse, `rea-work/i2s_phandle_binary.py`), so the physical GPIO numbers stay DCT-gated.
- `mt_soc_codec_63xx` (PMIC internal codec) + `mt_soc_codec_dummy` coexist with the external AK4375 node.

### I2C def_speed table (DTSI)
`mt6795.dtsi:698-738`: I2C0=`100` kHz @`0x11007000` (irq 84), I2C1=`110` @`0x11008000` (85), I2C2=`120` @`0x11009000` (86), I2C3=`130` @`0x11010000` (87, the sensor bus), I2C4=`140` @`0x11011000` (88, commented out).

### ACCDET (headset jack)
`defconfig:1071 CONFIG_MTK_ACCDET=y` (see `sensors.md` for the cust `accdet/` EINT detail).

## What #119 must still produce (stock-kernel path, not in this tree)

1. **AK4375 register map** (power, format, volume, mute) — the DTB gives compatible `dac,ak4375` @ I2C4 slave `0x10` but the probe/reset/register programming is in Gionee's closed stock kernel driver; needs stock disassembly or vendor datasheet.
2. **MT6795 audio programming at `0x11220000`** — I2S clock, DAC enable, speaker/headphone routing (stock disassembly). IRQ 142 confirmed from DTB.
3. **PMIC audio LDOs** (VGPx) — from `lineage-kernel.md` LDO table.
4. **I2S1 GPIO numbers** — DTB references phandles 0x93-0x96 externally; DCT-gated.

## Prior gap inventory (pre-BSP, retained)

- Codec `AK4375`, I2C4 base `0x11011000` slave `0x10`, def_speed `0x8C` (140 kHz) on BLU vs `0x82` reference; audio subsystem base `0x11220000` — `stock-runtime.md` I2C map / `docs/archive/PLAN-2026-11-28.md` §2.5 / `input.md`.
