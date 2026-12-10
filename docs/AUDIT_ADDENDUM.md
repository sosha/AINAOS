# AINAOS Phase 1 Audit Addendum

**Scope:** Phase 1 addendum only. No code changes, no file moves, no Phase 2 refactor. Each answer cites `file:line`.

---

## 1. WHERE DOES `0x59000000` COME FROM?

Phase 1 listed `drivers/fb_ui.S:1034` (and `drivers/fb_lk.S` via `g_fb_base`) as the backbuffer user. The address itself is never allocated by any subsystem.

### 1a. Who allocates `0x59000000`?

**Nobody. It is an immediate constant with no allocation.**

- The only definition is the render-time swap in `fb_ui_render`: `drivers/fb_ui.S:1033` comment `// Render offscreen in 0x59000000 for tear-free composition (#56)`, `drivers/fb_ui.S:1034` `movz x26, #0x5900, lsl #16` (= `0x59000000`), `drivers/fb_ui.S:1035` `str x26, [x9]` overwriting `g_fb_base` (loaded at `drivers/fb_ui.S:1028-1030`). It is restored at `drivers/fb_ui.S:1497-1499` (`str x25, [x9]`) before the blit.
- `boot/linker.ld` contains no symbol, section, or reservation at `0x59000000`. Its only absolute origin is `boot/linker.ld:12` `. = 0x40080000;` with sections `.text.boot` (`boot/linker.ld:14-16`), `.text` (`boot/linker.ld:17-25`), `.vectors` (`boot/linker.ld:28-31`), `.vectors2` (`boot/linker.ld:34-37`), `.rodata/.data/.bss` (`boot/linker.ld:39-54`). There is no `.backbuffer` or `PROVIDE` at `0x59000000`.
- `kernel/mm/mmu.S` does not allocate it either (see 1c): it only *maps* a 1 GiB identity window that happens to contain the address (`kernel/mm/mmu.S:10-12`).
- `boot/stage1_loader.S:21` `.equ S2_CACHE_SCRATCH, 0x46000000` and `boot/stage1_loader.S:22` `.equ S2_LOAD_ADDR, 0x46200000` are unrelated stage-2 addresses; neither aliases `0x59000000`.
- `boot/stage2.S:4` (`stage2_entry:`) and `platform/mt6795/init.S:14-16` (`bl fb_lk_probe` / `bl fb_ui_render`) contain no allocation; `platform/mt6795/init.S` merely calls the probe/render that later use the immediate.

**Verdict input:** the buffer is *assumed free* because the identity-mapped DRAM window covers it, not because any allocator reserved it.

### 1b. Full RAM layout and overlaps / gaps

| Address | Role | Source (`file:line`) | Approx. size / end |
|---|---|---|---|
| `0x40080000` | Kernel entry / load base (single load region) | `boot/linker.ld:3` comment LK loads kernel here; `boot/linker.ld:12` `. = 0x40080000;` | Kernel image + BSS; ends well before `0x46000000` (large free gap, tens of MiB) |
| `0x46000000` | Stage-2 cache scratch (header sector + payload staging) | `boot/stage1_loader.S:21`; read into via `boot/stage1_loader.S:175` (`movz x20, #(S2_CACHE_SCRATCH >> 16)`) and `boot/stage1_loader.S:179` (`bl mmc_read_block`) | Capped 1 MiB / 2048 sectors (`boot/stage1_loader.S:183-191`); next region starts 2 MiB later |
| `0x46200000` | Stage-2 text+data load destination | `boot/stage1_loader.S:22`; passed as `dst_addr` at `boot/stage1_loader.S:204-205` (`movz x2, #(S2_LOAD_ADDR >> 16)` … `bl stage2_validate_and_load`) | Same ≤1 MiB payload (header-checked at `boot/stage1_loader.S:94-108`); ends ~`0x46300000`, leaving a ~237 MiB gap to `0x50000000` |
| `0x50000000` | User slab PA base (per-task 2 MiB slabs) | `kernel/mm/mmu.S:52` `.equ USER_PA_BASE, 0x50000000`; slab math `kernel/mm/mmu.S:217-223` (`USER_PA_BASE + id*2MB`) | 8 tasks × 2 MiB (`kernel/mm/mmu.S:55` `USER_MAX_TASKS, 8`) ends at `0x51000000` |
| `0x51000000` | Big private slab PA base (per-task ≤16 MiB) | `kernel/mm/mmu.S:53` `.equ USER_BIG_PA, 0x51000000`; mapping `kernel/mm/mmu.S:360-365` `PA = USER_BIG_PA + (id-1)*16MB` | Up to 16 MiB per task; tasks 1..7 would theoretically span to `0x57000000` if all maximised (see overlap note below) |
| `0x58000000` | Shared-memory (SHM) PA window (16 MiB IPC/weights) | `kernel/mm/mmu.S:54` `.equ USER_SHM_PA, 0x58000000`; map `kernel/mm/mmu.S:349-357` caps `nblocks` at 8 × 2 MiB (`kernel/mm/mmu.S:341-343`) | `0x58000000 + 0x01000000 = 0x59000000` — **exactly adjacent** to the backbuffer (see below) |
| `0x59000000` | Framebuffer **backbuffer** (offscreen composition, swapped into `g_fb_base` during render) | `drivers/fb_ui.S:1034`; blit src `drivers/fb_ui.S:1508` (`mov x13, x26 // src (backbuffer 0x59000000)`) | `g_fb_height × g_fb_stride` = 2560 × 5760 ≈ 14.7 MB (`drivers/fb_lk.S:18-19` defaults); ends ~`0x59E10000` |

User *virtual* windows (VA, not PA — no physical overlap with the table above):

| VA | Role | Source |
|---|---|---|
| `0x0000004000000000` | Flat user image base / slab VA (L1 index 256) | `user/flat.ld:24` `. = 0x0000004000000000;`; `kernel/mm/mmu.S:46` `.equ USER_VA_BASE`; `kernel/mm/mmu.S:43-45` mapping note |
| `0x0000004010000000` | User FB window (maps `g_fb_base` PA on demand) | `kernel/mm/mmu.S:47` `.equ USER_FB_VA`; `kernel/mm/mmu.S:256-319` `user_map_fb` |
| `0x0000004020000000` | Big private slab VA | `kernel/mm/mmu.S:48` `.equ USER_BIG_VA` |
| `0x0000004030000000` | SHM VA | `kernel/mm/mmu.S:49` `.equ USER_SHM_VA` |

**Overlaps / gaps:**

- No overlap among the four kernel-physical regions (`0x40080000`, `0x46000000`/`0x46200000`, `0x59000000`) under current sizes. The stage-2 scratch and load addresses are separated by design (2 MiB apart, `boot/stage1_loader.S:21-22`) so the ≤1 MiB staged payload (`boot/stage1_loader.S:183-190`) cannot reach the load address.
- The user PA layout is *contiguous by construction*: slabs `0x50000000..0x51000000` (`kernel/mm/mmu.S:52,217-223`), big slabs from `0x51000000` (`kernel/mm/mmu.S:53,360-365`), SHM at `0x58000000` (`kernel/mm/mmu.S:54`). If all 7 big slabs were maximised to 16 MiB (`0x51000000 + 7×0x01000000 = 0x58000000`) they exactly meet the SHM base — safe only because `user_map_shm` caps each mapping (`kernel/mm/mmu.S:341-343`, `kernel/mm/mmu.S:386-391` records the per-task upper VA) rather than reserving the whole span.
- **The critical adjacency:** a fully-mapped 16 MiB SHM window occupies `0x58000000..0x59000000` (`kernel/mm/mmu.S:54` + cap at `kernel/mm/mmu.S:343`), ending exactly where the backbuffer begins (`drivers/fb_ui.S:1034`). There is no guard page, no linker assertion, and no allocator check between them (`boot/linker.ld:47-54` only brackets kernel `.bss`). An SHM overrun or a larger-than-assumed framebuffer would alias silently.
- Everything between `~0x46300000` (end of stage-2 load) and `0x50000000` (~237 MiB) and between `~0x59E10000` (end of backbuffer) and the 1 GiB identity ceiling `0x80000000` is unallocated free DRAM assumed by convention only.

### 1c. Is `0x59000000` mapped by the MMU?

**Yes — by the static identity map, not by any dedicated mapping.**

`kernel/mm/mmu.S:6-12` (quoted):

> `// We use a single 4 KB-granule, 39-bit VA (512 GB), TTBR0 identity map built from`
> `// 1 GB block descriptors at level 1 (512 entries). All 512 entries are populated:`
> `// entry 0 maps device MMIO, entries 1-511 map Normal WB RAM.`
> `//   VA 0x00000000-0x3FFFFFFF  Device-nGnRnE  (GIC, UART, MMIO)`
> `//   VA 0x40000000-0x7FFFFFFF  Normal WB      (kernel + RAM, first 1 GB of RAM)`
> `//   VA 0x80000000-0x7FFFFFFFFF Normal WB      (remaining RAM, up to 512 GB)`

The table is built in `mmu_init` (`kernel/mm/mmu.S:90-121`): each L1 entry is `i << 30` (`kernel/mm/mmu.S:99`) ORed with `NORMAL_BLOCK_ATTR 0x705` (`kernel/mm/mmu.S:34`, applied at `kernel/mm/mmu.S:104-108`) except entry 0 which gets `DEVICE_BLOCK_ATTR 0x401` (`kernel/mm/mmu.S:33,110-111`). `0x59000000` has L1 index 1 (`0x59000000 >> 30 = 1`), i.e. the `0x40000000..0x7FFFFFFF` Normal WB block (`kernel/mm/mmu.S:11`). It is therefore identity-mapped VA=PA with EL1-only permissions (`kernel/mm/mmu.S:25-27`: `The kernel identity map is AP=00: EL1 read/write, no EL0 access`). The placeholder helpers confirm nothing else is needed: `kernel/mm/mmu.S:158-168` (`mmu_map_device` / `mmu_map_ram` — `// placeholder; static map is complete`).

### 1d. Different RAM base / size (e.g. 2 GiB part, base ≠ `0x40000000`)?

**`0x59000000` would not necessarily exist, and nothing in the render path checks.**

- The whole layout hardcodes DRAM base `0x40000000`: the identity comment (`kernel/mm/mmu.S:11` `VA 0x40000000-0x7FFFFFFF … first 1 GB of RAM`), the valid-RAM helper `drivers/fb_lk.S:79` (`within MT6795 3 GiB DRAM (0x40000000..0xFFFFFFFF)`) implemented at `drivers/fb_lk.S:87-92` (`movz x9, #0x4000, lsl #16 // 0x40000000 (start of DRAM)` … `movz x9, #0x0001, lsl #32 // 0x100000000`), and the kernel load address `boot/linker.ld:12`.
- `fb_ui_render` performs **no** range validation of the backbuffer: it only checks the saved frontbuffer is non-null (`drivers/fb_ui.S:1030-1031` `ldr x25, [x9]` … `cbz x25, ui_ret_early`), then unconditionally installs `0x59000000` (`drivers/fb_ui.S:1034-1035`) and draws into it. On a part whose RAM starts at e.g. `0x80000000`, or with < ~400 MiB reachable above `0x40000000`, that address is either unmapped, Device-attributed, or simply absent DRAM — the first `fb_clear`/`fb_rect` (`drivers/fb_ui.S:1048-1049`) would data-abort or corrupt whatever lives there. The SHM adjacency (1b) makes a smaller-RAM part fail even sooner (SHM `0x58000000` itself would be out of range).
- A 2 GiB part *with the same `0x40000000` base* would still contain `0x59000000` (it is only ~400 MiB above base), so size alone is not fatal — **base** is. Any base change requires re-deriving `0x59000000`, the `0x50000000/0x51000000/0x58000000` PA slabs (`kernel/mm/mmu.S:52-54`), and the `0x40000000` identity assumption together.

**Verdict (Section 1): `assumed`** — an unallocated immediate (`drivers/fb_ui.S:1034`) that works only because the static identity map (`kernel/mm/mmu.S:10-12`) covers it and because LK left that DRAM free. It is neither a linker allocation nor an LK leftover reservation owned by AINAOS; it is a convention.

---

## 2. WHAT DOES `fb_lk_probe` ACTUALLY DO?

Function: `drivers/fb_lk.S:395` `fb_lk_probe:`, called from `platform/mt6795/init.S:15` (`bl fb_lk_probe`, followed by `bl fb_ui_render` at `platform/mt6795/init.S:16`). Header contract at `drivers/fb_lk.S:1-9`: `Locate LK's pre-initialized framebuffer … Reads active DISP_OVL0 hardware registers (0x1400C000) … Walks LK's DTB /chosen … for atag,videolfb* properties`.

### 2a. Panel/DSI/OVL0/MUTEX init from scratch, or LK reuse?

**LK framebuffer reuse. The probe never initialises the panel, DSI PLL/timing, or OVL0 from scratch.**

- Its inputs are both LK leftovers: (1) the DTB pointer `g_dtb_addr` handed over by LK, walked by `fb_lk_find_dtb` (`drivers/fb_lk.S:413-414` call), and (2) the already-programmed `DISP_OVL0` registers at `0x1400C000` (`drivers/fb_lk.S:11` `.equ OVL0_BASE, 0x1400C000`; `drivers/fb_lk.S:427-428` `movz x24, #0x1400, lsl #16` / `movk x24, #0xC000`). The probe *reads* those registers (2b) and prefers `OVL0_L0_ADDR` as the framebuffer base (`drivers/fb_lk.S:474-483`: `source = OVL0` if `fb_is_valid_ram` passes, else DTB fallback).
- The probe performs **zero writes to the `0x1400C000` block**. Its only stores are to AINAOS globals: `g_fb_dtb_fb` (`drivers/fb_lk.S:416-418`), `g_fb_ovl_en/size/pitch` (`drivers/fb_lk.S:433-449`), `g_fb_source` (`drivers/fb_lk.S:485-487`), and the active geometry `g_fb_base/width/height/stride` (`drivers/fb_lk.S:510-521`). Panel power/reset, DSI clock dividers, porch/sync timing, and LP/HS mode are never (re)programmed — if LK had not already brought the panel up, the probe finds no valid `OVL0_L0_ADDR` and exits via `fb_probe_done` (`drivers/fb_lk.S:530-535`) with `g_fb_base` still zero.
- The only hardware *writes* in this file live in the separate `fb_hw_trigger` (`drivers/fb_lk.S:767-826`), which *pulses* already-programmed hardware: `MM_MUTEX0_EN = 1` at `0x14020000+0x020` (`drivers/fb_lk.S:774-782`), `DISP_REG_OVL_TRIG = 1` at `OVL0_BASE+0x010` (`drivers/fb_lk.S:784-791`, only if `OVL0_EN` bit0 was set), and a DSI command-mode `Write_Memory_Start (0x2C)` + `DSI_START` toggle (`drivers/fb_lk.S:793-820`). It is called only from `fb_flush` under `#ifdef PLATFORM_MT6795` (`drivers/fb_lk.S:760-762`), never from `fb_lk_probe` itself. Pulsing a trigger is not panel initialisation.

### 2b. Exact registers read vs written

**Reads (all via guarded `peek32`, storing only to globals/logs):**

| What | Address / source | Evidence |
|---|---|---|
| DTB base pointer | `g_dtb_addr` global (LK handover) | `drivers/fb_lk.S:403-405` (`adrp x9, g_dtb_addr` … `ldr x19, [x9]`) |
| FDT magic `0xd00dfeed` | `dtb_addr+0x00` via `peek32`+`rev` | `drivers/fb_lk.S:118-124`; constants `drivers/fb_lk.S:21` `FDT_MAGIC_BE` |
| FDT `totalsize`, `off_dt_struct`, `off_dt_strings` | `dtb_addr+0x04/+0x08/+0x0C` via `peek32` | `drivers/fb_lk.S:127-146` |
| `DISP_OVL0` `OVL_EN` (`+0x00C`) | `0x1400C000+0x00C` | `drivers/fb_lk.S:12` (`.equ OVL0_EN, 0x00C`), read `drivers/fb_lk.S:430-432` |
| `DISP_OVL0` `OVL_L0_SRC_SIZE` (`+0x038`, `(h<<16)\|w`) | `0x1400C000+0x038` | `drivers/fb_lk.S:13`, read `drivers/fb_lk.S:437-439` |
| `DISP_OVL0` `OVL_L0_PITCH` (`+0x044`) | `0x1400C000+0x044` | `drivers/fb_lk.S:14`, read `drivers/fb_lk.S:444-446` |
| `DISP_OVL0` `OVL_L0_ADDR` (`+0xF40`, 32-bit phys) | `0x1400C000+0xF40` | `drivers/fb_lk.S:15`, read `drivers/fb_lk.S:451-453` |
| DTB `/chosen` props `atag,videolfb-fb_base_l/_h`, `atag,videolfb` | FDT walk in `fb_lk_find_dtb` | `drivers/fb_lk.S:99-100`, `drivers/fb_lk.S:217-266`; strings `drivers/fb_lk.S:830-832` |

**Writes (probe + trigger combined, to show the boundary):**

| What | Target | Evidence |
|---|---|---|
| `g_fb_dtb_fb` (DTB candidate) | AINAOS `.bss` global | `drivers/fb_lk.S:416-418` |
| `g_fb_ovl_en`, `g_fb_ovl_size`, `g_fb_ovl_pitch` | AINAOS `.bss` globals | `drivers/fb_lk.S:433-449` |
| `g_fb_source` (1=OVL0, 2=DTB) | AINAOS `.bss` global | `drivers/fb_lk.S:54-56` definition; `drivers/fb_lk.S:485-487` store |
| `g_fb_base`, `g_fb_width`, `g_fb_height`, `g_fb_stride` | AINAOS `.bss` globals (the *published* mode) | `drivers/fb_lk.S:510-521` |
| Framebuffer pixels + D-cache clean (test pattern) | `fb_base` RAM via `fb_lk_draw_pattern` (`dc cvac`, `dsb sy`) | `drivers/fb_lk.S:301-390`; flush loop `drivers/fb_lk.S:373-385` |
| `MM_MUTEX0_EN=1`, `OVL_TRIG=1`, DSI `CMDQ/START` pulse | `0x14020000`, `0x1400C000`, `0x1401B000` MMIO — **trigger only, `fb_flush` path, not probe** | `drivers/fb_lk.S:767-826`; call site `drivers/fb_lk.S:760-762` |

No write in `fb_lk_probe` programs OVL0 size/pitch/address, mutex routing, or any DSI timing register. If LK left `OVL0_EN=0` or garbage geometry, the sanity gate at `drivers/fb_lk.S:492-503` (width 128..2560, height 128..3840, `stride >= width*4`, else defaults) silently substitutes the hardcoded mode (2d) — it does not fix the hardware.

### 2c. How does it work on `PLATFORM=qemu` (no LK)?

**It doesn't run. QEMU fakes the same globals.**

- `platform/mt6795/init.S:3-4` states the file `is compiled only when PLATFORM != qemu`; `platform_init` (`platform/mt6795/init.S:10-19`) is therefore absent on QEMU. The Makefile selects this at `Makefile:15-17` (`UART_QEMU := 1` default, flipped when `PLATFORM != qemu`) and `Makefile:127-131` (`-DUART_QEMU` vs `-DUART_MT6795 -DPLATFORM_MT6795`).
- On QEMU there is no LK, no `DISP_OVL0` (`0x1400C000` is unmapped), and no DTB `atag,videolfb`. Tests instead boot `qemu-system-aarch64 -M virt -m 512M -kernel build/ainaos.qemu.kshell.elf` (`tests/unit/test_fb.sh:19-20`) and inject a fake framebuffer through the shell: `ui 48000000` (`tests/unit/test_fb.sh:71`), which calls `fb_set_mode` (`drivers/fb_lk.S:537-554`: `Override active framebuffer geometry (used by probe and QEMU unit tests)`) to publish `{base=0x48000000, …}` into the same `g_fb_*` globals the probe would have filled. `fb_flush` also skips the MT6795 trigger on QEMU (`drivers/fb_lk.S:760-762` `#ifdef PLATFORM_MT6795`).
- Consequence: every consumer (`fb_info` at `drivers/fb_lk.S:556-582`, `fb_pixel/fb_rect/fb_clear` at `drivers/fb_lk.S:584-681`, `fb_ui_render`) sees identical globals on both platforms, which is exactly why the LK-reuse assumption is invisible in tests — QEMU never proves the probe path.

### 2d. Panel ID / EDID / device tree vs hardcoded `1440x2560`?

**Device-tree (DTB) for the base address; OVL0 registers for geometry if sane; hardcoded `1440x2560` only as fallback. No panel ID / EDID anywhere.**

- Base address: DTB walk for `/chosen` (`drivers/fb_lk.S:99`, node match `str_chosen` at `drivers/fb_lk.S:829`) reading `atag,videolfb-fb_base_l` (`drivers/fb_lk.S:830`), `atag,videolfb-fb_base_h` (`drivers/fb_lk.S:831`), or the packed `atag,videolfb` struct (`drivers/fb_lk.S:832`, parsed at `drivers/fb_lk.S:249-265`), each validated by `fb_is_valid_ram` (`drivers/fb_lk.S:226-229`, `drivers/fb_lk.S:253-254`). OVL0 `OVL_L0_ADDR` is preferred over DTB (`drivers/fb_lk.S:474-483`).
- Geometry: `OVL_L0_SIZE`/`OVL_L0_PITCH` are unpacked at `drivers/fb_lk.S:489-491` (`ubfx w20, w22, #0, #16 // width`; `ubfx w21, w22, #16, #16 // height`; `and w22, w23, #0xffff // stride`) and accepted only inside the sanity window (`drivers/fb_lk.S:492-503`). Otherwise `fb_use_def` installs the compile-time defaults `drivers/fb_lk.S:17-19` (`FB_DEF_WIDTH 1440`, `FB_DEF_HEIGHT 2560`, `FB_DEF_STRIDE 5760`) via `drivers/fb_lk.S:504-507`.
- No code reads a panel ID register, an EDID block, or a DSI `getserial`/`read` packet; the strings table (`drivers/fb_lk.S:829-840`) contains only `chosen`/`atag,videolfb*` and log prefixes. A different panel on the same SoC would be mis-detected as `1440x2560` (or OVL0-programmed garbage) with no diagnostic beyond the UART log at `drivers/fb_lk.S:455-472`.

**Verdict (Section 2): `LK framebuffer reuse`** — probe = read LK's OVL0/DTB leftovers + publish globals + draw a test pattern; the only MMIO writes in the file (`fb_hw_trigger`, `drivers/fb_lk.S:767-826`) pulse triggers on the `fb_flush` path and do not constitute a panel/DSI driver. Not a "full panel driver"; at most a hybrid *trigger* helper bolted onto LK reuse.

---

## 3. EXPLAIN STRIDE `5760` vs `5648`

Phase 1 listed `drivers/fb_lk.S:17-19` (stride 5760) and `drivers/fb_lk.S:510` (5648). The second citation is imprecise: `5648` does not live in `fb_lk.S` at all — it is an immediate in the icon snapshot loop in `drivers/fb_ui.S`. The two numbers are **not competing strides**; one is the framebuffer row stride, the other is derived arithmetic that happens to look like a stride. (Explanation only — no fix applied.)

### 3a. Which buffer uses which?

| Value | Meaning | Where | Buffer |
|---|---|---|---|
| **`5760`** bytes | Full row stride: `1440 px × 4 B/px` (RGBA8888) | `drivers/fb_lk.S:19` `.equ FB_DEF_STRIDE, 5760 // 1440 * 4 bytes`; published as `g_fb_stride` (`drivers/fb_lk.S:39-41`, stored `drivers/fb_lk.S:519-521`), returned by `fb_info` (`drivers/fb_lk.S:571-573` `ldr w3, [x10]` stride slot; struct write `drivers/fb_lk.S:578`) | **Both** frontbuffer and backbuffer (they share one stride — see 3c) |
| **`5648`** bytes | Next-row *advance* inside the icon snapshot copy: full row (`5760`) minus the 28 px (`112` B) already copied on the current row | `drivers/fb_ui.S:529` `mov x10, #5648 // +1440*4 (row stride) - 28*4 (copied)` | Neither buffer — a loop constant in `fb_draw_icon_scaled` only |

There is no second framebuffer with stride 5648. Frontbuffer (`g_fb_base` as probed, `drivers/fb_lk.S:510-512`) and backbuffer (`0x59000000`, `drivers/fb_ui.S:1034`) are both addressed with `g_fb_stride`/`g_fb_width`/`g_fb_height` everywhere except the icon snapshot (3b).

### 3b. Why `5648 / 4 = 1412` and not 1440?

`1412 px = 1440 − 28`. Intentional, but hardcoded — a latent bug rather than a margin/crop:

- `fb_draw_icon` first paints the native 28×28 glyph at `(x,y)` (`drivers/fb_ui.S:504-508` `bl fb_draw_icon`). `fb_draw_icon_scaled` then snapshots that cell to `icon_snap` (`drivers/fb_ui.S:571-574`, `28*28*4` bytes) starting from the pixel offset computed at `drivers/fb_ui.S:510-517`:
  `ldr x9,[g_fb_base]`; `mov x10, #1440`; `mul x10, x20, x10` (`y*1440`); `add x10, x10, x19` (`+x`); `lsl x10, x10, #2` (`×4` bytes); `add x9, x9, x10`.
- The copy loop (`drivers/fb_ui.S:521-532`) copies 28 pixels per row (`drivers/fb_ui.S:523` `mov x10, #28 // 28 px per row (112 bytes)`; inner `ldr/str w11,[x9],#4` at `drivers/fb_ui.S:525-526`), so after one row the cursor sits at `row_start + 112`. Advancing by `5648` (`drivers/fb_ui.S:529-530` `add x9, x9, x10`) lands exactly on `next_row_start + x`, because `112 + 5648 = 5760 = 1440×4`. In pixel units: `28 + 1412 = 1440`.
- So `5648` is correct *only if* width is 1440 and stride is `width×4`. Both are baked as immediates (`#1440` at `drivers/fb_ui.S:513`, `#5648` at `drivers/fb_ui.S:529`) instead of reading `g_fb_width`/`g_fb_stride` (`drivers/fb_lk.S:33-41`). On any other geometry the snapshot shears diagonally (each successive icon row drifts), and the repaint at scale ×4 (`drivers/fb_ui.S:534-561`, `bl fb_rect` per source pixel) faithfully magnifies the corruption. It is not a copy-paste accident — the comment at `drivers/fb_ui.S:529` shows the author derived it — but it is a hardcoded-width bug waiting for a second panel.

### 3c. How does `ui_blit_backbuf` copy — 5760 or 5648?

**With `g_fb_stride` (5760 on MT6795), linearly, with no per-row handling.**

`ui_blit_backbuf` (`drivers/fb_ui.S:1495-1533`):

- `drivers/fb_ui.S:1497-1499` restores the real frontbuffer (`str x25, [x9]` where `x25` was saved at `drivers/fb_ui.S:1030`, `x9` is `&g_fb_base`).
- `drivers/fb_ui.S:1501-1507` loads `g_fb_stride` into `w10` and `g_fb_height` into `w11`, then `mul x12, x10, x11 // total byte size`.
- `drivers/fb_ui.S:1508-1509` sets `x13 = x26` (backbuffer `0x59000000`) and `x14 = x25` (frontbuffer), then copies `x12` bytes linearly in 64-byte `ldp/stp` chunks (`drivers/fb_ui.S:1510-1532`), finishing with `bl fb_flush` (`drivers/fb_ui.S:1533`).

Because the copy is a single linear `memcpy` of `stride×height` bytes, it is correct **iff** backbuffer and frontbuffer share stride, width, and height — true today because rendering simply retargets `g_fb_base` (`drivers/fb_ui.S:1035` `str x26, [x9]`) and every draw (`fb_pixel` `drivers/fb_lk.S:584-609`, `fb_rect` `drivers/fb_lk.S:611-662`, `fb_clear` `drivers/fb_lk.S:664-681`) goes through the same `g_fb_stride` math. If the two ever diverged (e.g. a frontbuffer pitch with padding ≠ `width×4` from OVL0 `OVL_L0_PITCH` at `drivers/fb_lk.S:444-446`), the linear blit would over-read the backbuffer tail and shear every row after the first, with no error. The `5648` constant never participates in the blit; it only affects what gets *drawn* into the backbuffer via scaled icons.

### 3d. Single source of truth (proposal — not applied)

- **Canonical value:** `g_fb_stride` as published by `fb_info` (`drivers/fb_lk.S:39-41`, `drivers/fb_lk.S:571-578`; syscall surface `kernel/syscall.S:322-341` `sys_fb_info` returns `w/h/stride/fmt` with `fmt=1` RGBA8888 at `kernel/syscall.S:340`). Default `5760` (`drivers/fb_lk.S:19`) stays the MT6795 fallback.
- `fb_draw_icon_scaled` should compute `row_advance = g_fb_stride − 28×4` and base offset `(y×g_fb_width + x)×4` from those globals, replacing the immediates at `drivers/fb_ui.S:513` (`#1440`) and `drivers/fb_ui.S:529` (`#5648`). `5648` then exists only as a derived value, never a literal.
- `ui_blit_backbuf` already honours the single source (`drivers/fb_ui.S:1501-1507`); Phase 2 should keep it and add a `stride_back == stride_front` assert when the HAL (Phase 1 §3) splits the buffers.

**Summary (Section 3):** `5760` is the framebuffer stride (front = back); `5648` is `5760 − 28×4`, the icon-snapshot inter-row advance (`drivers/fb_ui.S:529`). The mismatch is apparent, not real — but the hardcoded `1440`/`5648` pair (`drivers/fb_ui.S:513,529`) is a genuine width-coupling bug because it bypasses `g_fb_stride`.

---

## 4. AUDIT THE FILES THE FIRST AUDIT SKIPPED

Same columns as Phase 1 §2 (File | Line | What | Used By | Portability).

### 4a. `kernel/sched/sched.S`, `kernel/syscall.S`, `kernel/irq/irq.S`

| File | Line | What | Used By | Portability |
|---|---|---|---|---|
| `kernel/irq/irq.S` | `:90` `cmp w9, #30 // timer PPI 30`, dispatch `:94-96` (`timer_rearm`/`timer_tick`/`sched_wake`) | Hardcoded PPI 30 = generic timer; INTID extracted at `:80` (`and w9, w19, #0x3ff`) | Every timer tick via vector IRQ slot (`boot/vectors.S:42,50,58`) | **High.** Breaks if timer is a different PPI or an SPI. Contrast UART below. |
| `kernel/irq/irq.S` | `:99-108` UART RX via runtime `g_uart_irq` (0 = disabled) | Platform INTID stored by `uart_rx_init`, compared at `:105-107` | `uart_rx_irq` | **Low (good pattern).** The model the timer should follow (see §5). |
| `kernel/sched/sched.S` | `:741-742` `sched_wake` comment `Called from the timer IRQ`; `:724` `bl timer_uptime_ns`; `:706-737` `task_sleep` deadline in ns | Depends on a working generic-timer uptime, but never names PPI 30 or the framebuffer; switch is cooperative `task_yield` (`kernel/sched/sched.S:149`) | `task_sleep`/`sched_wake` (deadline wake) | **Low.** Only assumes `timer_uptime_ns()` semantics, not the interrupt number. |
| `kernel/syscall.S` | `:58` `.equ SYS_FB_INFO, 9`; `:59` `.equ SYS_FB_FLUSH, 10`; `sys_fb_info` `:322-345`; `sys_fb_flush:347-349` (`bl fb_flush`) | EL0 framebuffer ABI: returns `va/w/h/stride/fmt` (`kernel/syscall.S:336-341`, `fmt=1` RGBA8888) after `user_map_fb` (`kernel/syscall.S:332`) | EL0 apps via `svc #0` dispatch (`kernel/syscall.S:168-171`) | **Medium.** Does **not** assume `0x59000000` — `fb_flush` (`drivers/fb_lk.S:736-765`) cleans `g_fb_base..+height*stride` (frontbuffer) and pulses MT6795 triggers only under `PLATFORM_MT6795` (`drivers/fb_lk.S:760-762`). Couples EL0 to `g_fb_stride` instead. |
| `kernel/sched/sched.S` | `:133-138` `task_stacks` `.skip 32768*(MAX_TASKS-1)`; TCB `:35-52` | Fixed 8-task, 32 KiB-stack layout in kernel `.bss` (linker-placed after `0x40080000`, §1b) | `task_create` auto-stack (`kernel/sched/sched.S:364-368`) | **Low–Med.** Scales only by editing `MAX_TASKS` (`kernel/sched/sched.S:33`); no FB coupling. |

Answers: **PPI 30 — yes**, hardcoded in the IRQ dispatcher (`kernel/irq/irq.S:90`), not in sched/syscall. **Framebuffer — only via the two syscalls** (`kernel/syscall.S:58-59,322-349`), which use the frontbuffer globals. **`FB_FLUSH` assumes `0x59000000`? No** — it flushes `g_fb_base` (`drivers/fb_lk.S:739-749`); the backbuffer exists only inside `fb_ui_render` (`drivers/fb_ui.S:1034`).

### 4b. `boot/stage1_loader.S`, `boot/stage2.S`, `boot/vectors.S`, `boot/panic.S` — boot jump chain

| File | Line | What | Used By | Portability |
|---|---|---|---|---|
| `boot/linker.ld` | `:8` `ENTRY(_start)`; `:12` `. = 0x40080000;`; `:27,33` `. = ALIGN(0x800)` before `.vectors`/`.vectors2` | Single load region at `0x40080000` (comment `:3` `LK loads the kernel to 0x40080000`), vectors 2 KiB-aligned | LK handoff (jumps to `0x40080000` = `_start` in `.text.boot` `:14-16`) | **High.** Changing load addr breaks LK expectation, VBAR alignment, and stage-1 constants together. |
| `boot/vectors.S` | `:27` `.section .vectors`; `:29` `__vectors_start`; `:36-38` `.vectors2`/`__vectors_start2`; slots `:40-62` (`fault_entry`/`irq_handler`/`panic`/`el0_sync_entry`) | Two 16×128 B tables (`.vectors` all-`panic` stub `:31-34`; `.vectors2` real handlers) | VBAR programmed in `boot/start.S` to `__vectors_start2` (symbols exported `:29,38`); IRQ slot → `kernel/irq/irq.S:43` `irq_handler` | **Med.** Works at any load addr *if* `ALIGN(0x800)` (`boot/linker.ld:27,33`) and VBAR agree; `panic`-only `.vectors` masks early faults. |
| `boot/stage1_loader.S` | `:21-22` `S2_CACHE_SCRATCH 0x46000000` / `S2_LOAD_ADDR 0x46200000`; `:55-59` `stage2_validate_and_load`; `:139` `add x0, x21, x22 // return entry PC`; `:162` `load_stage2_from_cache` (`#ifdef PLATFORM_MT6795` at `:158`); `:169` `gpt_find_partition` (`cache_name` `:218-219` `"cache"`); `:175-205` read scratch → validate into load addr | Validates 32 B `AINA` header + CRC32 (`:74-110`), copies text+data, zeroes BSS (`:112-132`), returns `dst+entry` | **No boot caller.** `load_stage2_from_cache` is exported with no caller anywhere in the tree (grep finds only its definition, `boot/stage1_loader.S:160-162`); the only live caller of `stage2_validate_and_load` is the interactive shell `do_stage2`, which loads to a duplicated `0x46200000` immediate (`kernel/shell/shell.S:1403-1404`), prints the entry PC and returns to the shell **without branching** (`kernel/shell/shell.S:1408-1414`). The file is compiled in only because `Makefile:106-107` wildcard-collects every `.S` under `boot/` (`PAYLOAD_SRCS := $(shell find $(RUNTIME_DIRS) …)`). | **High.** Scratch/load are immediates in two files (`boot/stage1_loader.S:21-22`, `kernel/shell/shell.S:1403`); moving the kernel changes neither, so a larger kernel would collide with `0x46000000` unchecked. Entry bounds checked `:94-97` (`entry < text_size`). |
| `boot/stage2.S` | `:4` `stage2_entry:`; `:10` `movz x2, #0x0900, lsl #16 // QEMU PL011 at 0x09000000`; `:11-14` writes `'H'`,`'I'`; `:17-18` `b 1b` | Minimal self-contained payload proving stage-1 load+branch | Stage-1 loader (above) | **High.** UART base hardcoded to QEMU PL011 — on MT6795 (`0x11002000`, §5) it writes to the wrong block. |
| `boot/panic.S` | `:13-14` `bl uart_puts`; `:22-25` `bl expdb_log_str`; `:28-29` `bl led_init`/`bl led_heartbeat`; `:31-33` `wfi` loop | Fault sink for every vector slot (`boot/vectors.S:33,44-62`) | All exception vectors | **Med.** Assumes UART/LED up; `expdb` deliberately best-effort (`boot/panic.S:16-21` comment: `-ENODEV` before `expdb_init`). |

**Jump chain (as built):** LK → `0x40080000` (`boot/linker.ld:12`, `ENTRY(_start)` at `boot/linker.ld:8`, `_start` at `boot/start.S:6-8`) → optional EL3/EL2 drop to EL1h (`boot/start.S:18-87`) → **VBAR set by `boot/start.S`**: `adrp`/`add` of `__vectors_start2` then `msr vbar_el1` (`boot/start.S:127-129`) or `msr vbar_el2` (`boot/start.S:133-135`) depending on entry EL; the symbol itself is defined in the `.vectors2` section at `boot/vectors.S:36-39` (linker-placed at `boot/linker.ld:34-37`, 2 KiB `ALIGN(0x800)` at `boot/linker.ld:33`) → `mmu_init` (`boot/start.S:189`), `gic_set_base`/`gic_init` (`boot/start.S:207-208`), `timer_init` (`boot/start.S:217`) → … interactive shell. ⚠️ **Correction to the intended chain:** stage-2 is *not* entered during boot. `load_stage2_from_cache` (`boot/stage1_loader.S:162`, MT6795-only from `:158`) would read the `cache` partition (`boot/stage1_loader.S:167-169,218-219`) to scratch `0x46000000` (`boot/stage1_loader.S:21,175`), validate/copy to `0x46200000` (`boot/stage1_loader.S:22,202-205`) and return `0x46200000+entry` (`boot/stage1_loader.S:139`) — but **nothing calls it and nothing branches to the returned PC**; the shell's `do_stage2` (`kernel/shell/shell.S:1393-1414`) is the sole live path and it only loads + prints. `stage2_entry` (`boot/stage2.S:4`) is therefore reachable only by a future/external caller. Neither stage-1 nor stage-2 touches VBAR. **What breaks if load addr changes:** LK still jumps to the old `0x40080000` (`boot/linker.ld:3,12`); the VBAR *value* follows the linker symbols if `ALIGN(0x800)` is retained (`boot/linker.ld:27,33`, `boot/start.S:121` comment still assumes `0x40080000+0x800`), but the absolute `0x46000000/0x46200000` pair — duplicated at `boot/stage1_loader.S:21-22` and `kernel/shell/shell.S:1403` — must move in lockstep or kernel, vectors and stage-2 payload alias each other.

### 4c. `fs/*.S`, `user/*.S`, `user/flat.ld`

| File | Line | What | Used By | Portability |
|---|---|---|---|---|
| `user/flat.ld` | `:24` `. = 0x0000004000000000;`; `:3-5` comment `linked at its final user virtual address … absolute addresses resolve without relocation` | Every flat EL0 binary linked at fixed VA `0x4000000000` (slab base) | `tools/mkainabin.py` payload → loader copies to process slab (`user/flat.ld:13-15`) | **High.** Changing `USER_VA_BASE` (`kernel/mm/mmu.S:46`) requires relinking *all* flat binaries; no PIC/relocation. |
| `kernel/mm/mmu.S` | `:46-49` VA windows `0x4000000000/0x4010000000/0x4020000000/0x4030000000`; `:52-54` PA slabs `0x50000000/0x51000000/0x58000000`; `:256-319` `user_map_fb` reads `g_fb_base` PA (`:263-265`) + `height*stride` (`:267-274`) | EL0 sees the framebuffer only through the `USER_FB_VA` window mapped on demand from the *current* `g_fb_base` | `sys_fb_info` (`kernel/syscall.S:332`) | **Med.** User code never names `0x59000000`; it names the VA window. **Race:** during `fb_ui_render`, `g_fb_base == 0x59000000` (`drivers/fb_ui.S:1035`), so a concurrent `fb_info` would map the backbuffer as the FB. |
| `fs/ainafs/ainafs.S` (+ `kernel/syscall.S` FS syscalls `:19-30` numbers, `:761-1688` handlers) | GPT `cache` partition mount (`kernel/syscall.S:787-804`: `gpt_partition_range("cache")` → `afs_mount`); root inode fallback `2` (`kernel/syscall.S:900-901`) | AINA-FS lives on the `cache` GPT partition (same partition as stage-2, `boot/stage1_loader.S:169`) | EL0 via `aina_*` syscalls | **Med.** Partition *name* is the coupling (`cache`), not an address; stage-2 and FS sharing one partition is the risk (see 4b). |
| `user/init/*`, `user/sh/*`, `user/flat_hello.S` etc. (linked via `user/flat.ld:24`) | Absolute VA code/data/BSS layout `user/flat.ld:26-49` (`__image_start/__data_start/__bss_start/__bss_end`) | EL0 init/shell/test binaries | `flat_exec` loader | **Low** beyond the VA-base coupling above. No file references PA `0x59000000`. |

Answer: **user code assumes fixed VAs, not PAs.** Nothing in `user/` assumes `0x59000000` is free — it cannot see that PA at all except transiently through the FB window race noted above. The PA slabs (`kernel/mm/mmu.S:52-54`) are kernel-only bookkeeping.

### 4d. `tools/make_logo.py`, `tools/make_logo_charge.py`, `docs/hardware/boot-logo.md`, `docs/gui-spec.md`

**Yes — baked at `1440×2560` (plus `856×856` charge frames).**

| File | Line | What | Used By | Portability |
|---|---|---|---|---|
| `tools/make_logo.py` | `:51` `W, H = 1440, 2560`; `:85` `Image.new("RGBA", (W, H), INK)`; `:142-144` PNG must be `WxH` else exit; `:164-166` stock slot must decompress to `W*H*4` | Splash renderer + slot-0 splice (BGRA swap `to_logo_bgra` `:130-135`) | `build/logo-ainaos.img` flashed to `logo` partition | **High.** Any other panel size fails the asserts; the 8 MiB stock template (`:150-151`) is MT6795-specific. |
| `tools/make_logo_charge.py` | `:46` `W, H = 1440, 2560`; `:47` `S = 856 // square charge-frame size`; `:180-184` `EXPECTED_RAW` (slot 1 full-size, slots 2..50/84/85/86/88/89 `856×856`); `:54` `FRAME_BG = (0,0,0,255)` | Boot + charge/off-mode frames | `build/logo-ainaos-charge.img` | **High.** Same, plus 856² geometry tied to LK centring on a `1440×2560` panel. |
| `docs/hardware/boot-logo.md` | `:20` image 0 `decompresses to 1440x2560 RGBA8888`; `:84-93` slot map (0/1 full-size, 2/3..50/84/85/86/88/89 `856x856`, 51..83 glyphs, 87 full-size near-black) | Normative partition format | Tool authors / flashing | **High.** Documents the bake; Phase 2 must update doc + tools together. |
| `docs/gui-spec.md` | `:10` boots on BLU Pure XL (`1440×2560`); `:39` logical `390×844` scaled to physical `1440×2560`; `:61-64` grid metrics `physical 1440x2560`, `x(col)=10+238·col` etc. | Design spec | `drivers/fb_ui.S` tile math (`:1128-1131` comment mirrors it) | **High.** Spec, code (`drivers/fb_ui.S:1054` `#1440`, `:1671,1693,1715` `#1440`), and tools all repeat the same literals. |

### 4e. `tests/unit/test_fb.sh`, `tests/unit/test_gui.sh`

**Yes — both encode `1440×2560`/`5760` implicitly via absolute peek offsets. Phase 2 must update them.**

| File | Line | Hardcoded assertion | Encodes |
|---|---|---|---|
| `tests/unit/test_fb.sh` | `:4-6` comment `renders the 1440x2560 Slab-Metro dashboard at 0x48000000`; `:71` `ui 48000000`; peeks `:75-83` (`0x48000000`, `0x480a8c50`, `0x480d3ea0`, `0x48627050`, `0x486277d0`, `0x48627fa0`, `0x48aef510`, `0x4889fd88`, `0x48c86bd0`); expects `:102-110` (exact `0xFF…FF…` colour pairs) | Offset `0x480a8c50−0x48000000 = 0xA8C50` ⇒ `y×5760 + x×4` for Harness tile; every peek likewise assumes stride 5760, width 1440 | `1440`, `2560`, `5760` (never literal, always via offset) |
| `tests/unit/test_gui.sh` | `:111` `ui 48000000`; taps `:114` `tap 400 2000`, `:116` `tap 600 700`, `:118` `tap 100 700`, `:119` `tap 200 450`; peeks `:113,115` `0x48000000`, `:117` `0x483d8790`, `:120` `0x480546c0`, `:125` `0x481a5e30`, `:129` `0x48d674f0`; expects `:159-172` (`hit=0/7/1`, lilac `0xFFFFB8C8`, lime focus `0xFF5EFFDF`, `calls=2`) | Tap coordinates are pixel positions in a `1440×2560` space (`drivers/fb_ui.S:2051` `ui_tap`, boxes `:1484-1493`); peek offsets again `y×5760+x×4` | `1440`, `2560`, `5760`, tile rects (10/238/240 metrics, `docs/gui-spec.md:61-64`) |

Neither suite mentions `5648` or `0x59000000` literally — QEMU tests render to the fake `0x48000000` frontbuffer (`tests/unit/test_fb.sh:19-20` `-m 512M`), so `0x59000000` appears only as the *contents* copied there. Any HAL change to stride/geometry/tap boxes breaks the offset arithmetic in both suites; the `expect` colours themselves (`#141414/#FF6A2B/#1E1E1E/#C8B8FF/#DFFF5E`) survive only if tile positions survive.

---

## 5. EXPLAIN INTERRUPT IDs `123` / `33` (AND PPI 30)

Phase 1 §6 ranked "UART interrupt IDs (123/33) hard-coded" alongside PPI 30. The two UART numbers look like a matched pair of literals; in fact they are selected in exactly one place, at compile time, and consumed through a runtime global — the dispatcher itself contains neither number. PPI 30 is the opposite pattern.

### 5a. Where `123` and `33` come from

Both are GIC INTIDs for an SPI, using the GIC encoding **INTID = SPI + 32** (SPIs start at INTID 32; PPIs are 16–31, SGIs 0–15):

| INTID | Device / platform | Source SPI | Evidence (`file:line`) |
|---|---|---|---|
| **`33`** | QEMU `virt` PL011 UART RX | SPI 1 → 1 + 32 | `boot/start.S:427` `mov x0, #33 // QEMU virt PL011 SPI 1` (the `#else` branch at `boot/start.S:426-428`); `drivers/uart.S:284` `QEMU PL011: … IRQ 33 (SPI 1)`; `docs/hardware/uart.md:25` `SPI 1 → INTID 33 on QEMU virt`; `docs/hardware/gic.md:98` |
| **`123`** | MT6795 UART0 RX (boot UART at `0x11002000`) | SPI 91 → 91 + 32 (`0x5b` = 91) | `boot/start.S:422-425`: comment `Stock DTB node AP_UART0@0x11002000 has interrupts = <0x00 0x5b 0x08> (SPI 91 -> GIC INTID 123), so route INTID 123 to CPU0 via gic_route`, then `mov x0, #123` under `#elif defined(UART_MT6795)` (`boot/start.S:421`); `drivers/uart.S:285-286` `MT6795 boot passes UART0 INTID 123 (stock DTB AP_UART0 SPI 91 + 32; see boot/start.S)`; `docs/hardware/uart.md:49-54`; `docs/hardware/gic.md:99-100` (adds: *hardware verification pending*) |
| **`0`** (disable sentinel) | Polled test image | — | `boot/start.S:418-420` `#ifdef SHELL_POLLED` → `mov x0, #0`; documented at `drivers/uart.S:287` `x0 = 0 disables RX IRQ (SHELL_POLLED test image…)` |

**Selection is compile-time, in one `#ifdef` ladder.** The default shell path passes the INTID as `x0` to `uart_rx_init` (`boot/start.S:429` `bl uart_rx_init`), choosing between the three cases at `boot/start.S:418-428`:

```asm
#ifdef SHELL_POLLED
    mov x0, #0                       // boot/start.S:420
#elif defined(UART_MT6795)
    mov x0, #123                     // boot/start.S:425
#else
    mov x0, #33                      // boot/start.S:427
#endif
    bl uart_rx_init                  // boot/start.S:429
```

The controlling macro comes from the platform selection: `Makefile:11-18` defaults `PLATFORM ?= qemu` with `UART_QEMU := 1`, flipping to `UART_MT6795 := 1` when `PLATFORM != qemu`, and `Makefile:127-132` passes `-DUART_QEMU` or `-DUART_MT6795 -DPLATFORM_MT6795` accordingly. There is no runtime board detection, no DTB walk for the UART node in `start.S` (contrast `fb_lk_probe`'s DTB walk in §2), and no other executable occurrence of either literal — grep finds `123`/`33` as INTIDs only at `boot/start.S:425,427` plus comments in `drivers/uart.S:284-286`, `docs/hardware/uart.md:25,49-51`, `docs/hardware/gic.md:98-99` and the test at `tests/unit/test_uart.sh:39-46` (see 5c).

**PPI 30 (timer) for contrast** is not an SPI+32 value at all: it is the architecturally-defined non-secure physical timer PPI (`drivers/timer.S:11`, `drivers/timer.S:67-70` `mov x0, #30` → `bl gic_route`). Its Group-1 placement on a security-aware GIC is programmed only on the EL3-entry path: `boot/start.S:24-35` (`GICD_IGROUPR0: PPI 30 -> Group 1`, bit 30 set via `lsl w1, w1, #30` at `boot/start.S:33-34`, GICD base `0x10221000`/`0x08000000` chosen by `#ifdef UART_MT6795` at `boot/start.S:27-32`), with the rationale repeated at `drivers/gic.S:109-110`.

### 5b. How the chosen ID is consumed — runtime global for UART, literal for the timer

**UART (123/33): compile-time selection → runtime global → runtime dispatch. The dispatcher is clean.**

1. `uart_rx_init(x0 = irq)` (`drivers/uart.S:283-290`) immediately stores the ID: `adrp`/`add` of `g_uart_irq`, `str x19, [x9]` (`drivers/uart.S:294-298`, `x19` preserving `x0` across calls at `drivers/uart.S:294`). `g_uart_irq` is the `.bss` global defined at `drivers/uart.S:30-32` (`// routed RX IRQ ID (0 = RX disabled)`); `0` short-circuits at `drivers/uart.S:299` (`cbz x19, rx_init_done`).
2. The driver then unmasks the source by *UART type*, selected at runtime via `uart_is_pl011` (`drivers/uart.S:306-309`): PL011 sets `UARTCR` RXE bits in place + `UARTIMSC = RXIM` (`drivers/uart.S:316-323`); the 16550/MT6795 path asserts `MCR.OUT2` (offset `0x10`, bit 3) and `IER` bit 0 (`drivers/uart.S:336-341`). Both paths drain pre-route bytes through `uart_rx_irq` (`drivers/uart.S:329` PL011, `drivers/uart.S:345` 16550; rationale at `drivers/uart.S:324-328,342-344`).
3. Routing goes through the generic wrapper: `rx_init_route` (`drivers/uart.S:347-350`) does `mov x0, x19` / `mov x1, #0x40` / `bl gic_route`. `gic_route` (`drivers/gic.S:263-281`) applies priority, then — for any INTID ≥ 32 — CPU0 targeting (`drivers/gic.S:273-276` `cmp x0, #32` … `mov x1, #0x01 // route SPIs to CPU 0` … `bl gic_set_target`; `gic_set_target` itself early-outs for SGIs/PPIs at `drivers/gic.S:239-240`), then enables the IRQ (`drivers/gic.S:279`). Both 33 and 123 take the SPI branch.
4. At interrupt time the dispatcher extracts INTID[9:0] from the IAR (`kernel/irq/irq.S:78-80` `bl gic_ack` … `and w9, w19, #0x3ff`), handles PPI 30 first (below), and otherwise loads the *runtime* `g_uart_irq` and compares: `kernel/irq/irq.S:99-108` (`ldr x9, [x9]` … `cbz x9, 1f // 0 = disabled` … `cmp w10, w9` … `b.ne 1f` … `bl uart_rx_irq`). Non-matching IDs fall through to the single EOI at `kernel/irq/irq.S:110-111` (`mov x0, x19` … `bl gic_eoi`).

**Timer (PPI 30): literal at both ends.** `timer_init` routes the literal `30` (`drivers/timer.S:67-70`), but the dispatcher *re-hardcodes* it — `kernel/irq/irq.S:90` `cmp w9, #30 // timer PPI 30` — instead of loading a `g_timer_irq` global the way the UART does. There is no `g_timer_irq` anywhere (grep: only `g_uart_irq` exists). The EL3 Group-1 setup is likewise a literal bit (`boot/start.S:33-35`). In mitigation, PPI 30 *is* the AArch64 architectural number for the physical timer, so unlike the UART SPIs it does not vary per board; what varies per entry path is whether the Group-1 programming runs at all (see 5c).

### 5c. What breaks if the ID is wrong, and how it is tested

- **Wrong-platform binary:** because selection is `Makefile`-driven (`Makefile:15-18,127-132`), booting the QEMU image on MT6795 (or vice versa) routes the wrong INTID (`gic_route` enables/targets 33 resp. 123 at `drivers/gic.S:267-281`) while the real source INTID is never enabled in the GICD. The UART itself is unmasked (`drivers/uart.S:322-323` / `336-341`), but its interrupt is never delivered; the dispatcher only ever compares against the wrong stored ID (`kernel/irq/irq.S:101-107`), so incoming bytes are never drained by IRQ after the one-shot pre-route drain at init (`drivers/uart.S:329,345`). The IRQ counter still increments for any delivered interrupt (`kernel/irq/irq.S:84-88`) before falling through to EOI, which masks the failure in casual inspection. (The equally compile-time UART *base* — `0x09000000` vs `0x11002000` at `boot/start.S:149-155` — would break polled TX too, but that is the §2/`uart_set_base` coupling, separate from the INTID.)
- **Split selection model:** UART *type* (PL011 vs 16550) is runtime (`uart_is_pl011`, `drivers/uart.S:306-309`, set from the base at `uart_set_base` time, `drivers/uart.S:3-4,46-65`), while UART *base + INTID* are compile-time. A board reusing the PL011 at a different base, or an 16550-class UART0 on a different SPI, needs edits in three places (`boot/start.S:149-155`, `boot/start.S:421-428`, and the `Makefile` macro plumbing) before the runtime branch is even reached.
- **PPI 30 group failure:** the EL3 `GICD_IGROUPR0` programming (`boot/start.S:24-35`) runs only when entered at EL3 (`boot/start.S:18-22` `cmp x0, #3` / `b.ne check_el2`); on MT6795, LK hands over at EL1 NS (`boot/start.S:15-16` comment), so the bit is never set by AINAOS and correctness depends entirely on LK/firmware having already grouped PPI 30 as Group 1 — the dependency is noted at `drivers/gic.S:109-110`. If it is Group 0 on a security-aware GIC, NS EL1 never sees timer ticks and `sched_wake` deadlines (`kernel/sched/sched.S:741-753`) never fire, with no diagnostic.
- **Verification gap:** on-device delivery of INTID 123 is explicitly unverified — `docs/hardware/uart.md:54-55` (`On-device delivery is not yet verified; uart_rx_init(0) (polled fallback) is now only used by the SHELL_POLLED test image`) and `docs/hardware/gic.md:99-100` (`hardware verification pending`). The automated coverage is static: `make PLATFORM=mt6795 build` then objdump-grep for `#0x7b` (123) in the six instructions before `bl <uart_rx_init>` (`tests/unit/test_uart.sh:39-46`), plus source greps for the 16550 `MCR.OUT2` offset/drain (`tests/unit/test_uart.sh:53-60`) and 32-bit GIC MMIO (`tests/unit/test_uart.sh:62-67`). Any `board_irq_init` refactor (5d) must update the `#0x7b` expectation or the test will pass/fail for the wrong reason.

### 5d. Recommendation: a `board_irq_init` hook (proposal — not applied)

Keep the UART's runtime-global pattern and extend it to the timer/board constants, behind one platform hook called next to the existing `gic_set_base`/`timer_init` sequence (`boot/start.S:207-217`):

- **One board table, in `platform/<board>/irq.S`**, exporting globals analogous to `g_uart_irq` (`drivers/uart.S:30-32`): e.g. `g_board_uart_intid`, `g_board_timer_ppi`, plus the already-parameterised `gicd_base`/`gicc_base` (`drivers/gic.S:33-39`, set via `gic_set_base` at `drivers/gic.S:44-55`) and `uart_base`/`uart_is_pl011` (`drivers/uart.S:18-22`). Per-board values cite their source in-comment: MT6795 `123` ← stock DTB `AP_UART0` SPI 91 (`boot/start.S:423`), QEMU `33` ← PL011 SPI 1 (`boot/start.S:427`); store the INTID (post-+32 encoding) to preclude SPI/INTID confusion, with the SPI number in the comment only.
- **`board_irq_init` replaces the `#ifdef` ladder** at `boot/start.S:418-429` (and, in the same pass, the `#ifdef` GICD/GICC bases at `boot/start.S:27-32,41-48,198-206` and UART base at `boot/start.S:149-155`): load `g_board_uart_intid` into `x0` (or have the hook call `uart_rx_init` itself), preserving the `0 = disabled` polled sentinel (`drivers/uart.S:287,299`; `kernel/irq/irq.S:104`).
- **Timer:** store PPI 30 in `g_board_timer_ppi` at `timer_init` time (`drivers/timer.S:67-70`) and compare against the loaded global in the dispatcher instead of the literal at `kernel/irq/irq.S:90`. This costs one extra load on the timer path only and makes the two dispatch arms symmetric (`kernel/irq/irq.S:90-108`); functionally identical on both current boards since PPI 30 is architectural.
- **No DTB parsing required initially** — a compile-time per-board table is enough for QEMU vs MT6795 and matches how `platform/mt6795/init.S` already specialises display probe (§2). A DTB-sourced UART INTID (walk `/soc` for the UART node, as `fb_lk_probe` walks `/chosen`, §2d) can replace the table later without touching `uart_rx_init` or the dispatcher, because both already consume a runtime value.
- **Tests/docs to move with it:** `tests/unit/test_uart.sh:44-46` (`#0x7b` before `uart_rx_init` → check the board global / `board_irq_init` call instead), `docs/hardware/uart.md:49-55`, `docs/hardware/gic.md:98-100`, `docs/hardware/shell.md:12-13`.

**Verdict (Section 5):** UART INTIDs are *compile-time selected, runtime dispatched* — the literals live only at `boot/start.S:425,427` (plus comments/docs/`tests/unit/test_uart.sh:45`), and `kernel/irq/irq.S:99-108` is already board-agnostic via `g_uart_irq`. PPI 30 is *hard-coded at route and dispatch* (`drivers/timer.S:68`, `kernel/irq/irq.S:90`, group bit at `boot/start.S:33-35`) — defensible because it is architectural, but inconsistent with the UART pattern and silently dependent on LK grouping when entered at EL1 (`boot/start.S:15-16,24-35`). A `board_irq_init` table (§5d) removes the remaining literals without new machinery.

---

*End of addendum.*

Addendum complete. Ready for Phase 2?
