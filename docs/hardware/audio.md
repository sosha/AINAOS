# Audio (AK4375 codec + MT6795 audio) — #119

**Status:** partially unblocked — but with a decisive twist. The Gionee BSP cust tree's audio driver is a **stub**, and the BSP build explicitly **disables external-codec support** — so AK4375 (the stock BLU codec) has **no in-tree driver source at all**. Register-map/clocking evidence remains stock-kernel-disassembly-gated. The BSP does pin the I2C4 bus definition and the bus-speed value.

All cust paths relative to `reference/lineage-kernel/drivers/misc/mediatek/mach/mt6795/gionee6795_lwt_l1/`.

## Direct evidence

### External-codec driver is a no-op stub
`sound/yusu_android_speaker.c` (258 lines): every function body is empty or returns a constant — `Speaker_Init` (`:66-77`), `Sound_Speaker_Turnon/off` (`:104-134`, only the `gsk_on` bool flips, register I/O sections `#if AMP_CLASS_AB/AMP_CLASS_D` are blank), `ExternalAmp` (`:84-87` → `return 0`), `Audio_eamp_command` (`:216-219` → `return 0`). Constants at `:47-51` (`SPK_WARM_UP_TIME 55ms`, `SPK_AMP_GAIN 4`=15 dB, `RCV_AMP_GAIN 1`=−3 dB) are declared but never used. **No AK4375 register access anywhere in the file.**

`sound/inc/external_codec_driver.h` (104 lines) is a header for a generic **CS4398** external-codec control interface (`$Project: MT6592_phone_v1$`), not AK4375-specific — it's the Gionee template's generic external codec API, and per the next section it's not even built.

### BSP build disables external codec + no in-tree AK4375 driver
`arch/arm64/configs/x2xtreme_defconfig:1184` — `# CONFIG_MTK_AUDIO_EXTCODEC_SUPPORT is not set`. No `ak4375`/`AK4375` source or config token exists anywhere in the tree (grep of the whole `reference/lineage-kernel` returned none). Conclusion: **AK4375 on the stock BLU is driven by Gionee's own stock kernel/vendor audio HAL, which is closed — not by anything in this BSP.** The BSP is a reference for the *bus*, not for the *codec*.

### I2C4 bus definition (the AK4375 bus)
`arch/arm64/boot/dts/mt6795.dtsi:730-738` — the `I2C4@0x11011000` node is **commented out** in the Lineage base DTSI:
```
/*	
	I2C4@0x11011000 {
		compatible = "mediatek,I2C4";
		...
		interrupts = <0 88 0x8>;
		def_speed = <140>;
	};
*/
```
So in the BSP build I2C4 is absent (matching the extcodec-off config). The *stock* BLU kernel, by contrast, has I2C4 enabled at `0x11011000` with slave `0x10` (`4-0010`) — `stock-runtime.md` I2C map, `input.md` DTB comparison (def_speed `0x8C`=140 kHz on BLU vs `0x82` on the Allview reference). **The dtsi comment is a direct contradiction worth recording: same SoC, I2C4 off in Lineage BSP / on in stock BLU — the Lineage build simply doesn't ship the external codec.**

### I2C def_speed table (DTSI)
`mt6795.dtsi:698-738`: I2C0=`100` kHz @`0x11007000` (irq 84), I2C1=`110` @`0x11008000` (85), I2C2=`120` @`0x11009000` (86), I2C3=`130` @`0x11010000` (87, the sensor bus), I2C4=`140` @`0x11011000` (88, commented out).

### ACCDET (headset jack)
`defconfig:1071 CONFIG_MTK_ACCDET=y` (see `sensors.md` for the cust `accdet/` EINT detail).

## What #119 must still produce (stock-kernel path, not in this tree)

1. **AK4375 register map** (power, format, volume, mute) — from Gionee stock audio HAL / `mt6577`-style extcodec probe, or vendor datasheet. Not in BSP.
2. **MT6795 audio programming at `0x11220000`** — I2S clock, DAC enable, speaker/headphone routing (stock disassembly).
3. **PMIC audio LDOs** (VGPx) — from `lineage-kernel.md` LDO table.
4. **Reconcile I2C4 on/off** between stock BLU DTB and this Lineage DTSI (the commented-out node).

## Prior gap inventory (pre-BSP, retained)

- Codec `AK4375`, I2C4 base `0x11011000` slave `0x10`, def_speed `0x8C` (140 kHz) on BLU vs `0x82` reference; audio subsystem base `0x11220000` — `stock-runtime.md` I2C map / `PLAN.md` §2.5 / `input.md`.
