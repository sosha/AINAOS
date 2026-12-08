# AINAOS GUI & Action Harness Specification ("Slab-Metro")

**Status:** Active specification (tracked in GitHub issue `#117`; UI toolkit in `#56`).  
**Design lineage:** Hybrid of **Windows Phone Metro** and **Lumen OS 2** ([dosty340-max/lumen-os-2](https://github.com/dosty340-max/lumen-os-2) Slab UI).

---

## 1. Purpose

AINAOS boots on the **BLU Pure XL** (`1440×2560`, MediaTek MT6795), runs an **on-device LLM daemon in the background**, and presents a touch-first **GUI + Action Harness** as the primary user shell:

1. **LLM Action Harness (primary surface):** Captures user intent (text/touch initially; voice/context later), forwards it over kernel IPC to the background LLM daemon, and executes structured actions against registered OS and phone capabilities (`sys.info`, `shell.exec`, `ui.*`, `disp.brightness`, and device functions such as `Phone`, `Camera`, `WiFi`, `Fingerprint`, `Audio`).
2. **Phone Launcher & Device Functions:** Exposes all phone functions cleanly in one flat, responsive UI for both direct touch use and agent-driven control.

---

## 2. Priority Split: Funding Demo MVP vs Full Build

### Phase A — Funding Demo MVP (Immediate Priority)
All current kernel, display, and model work is directed toward getting this end-to-end demo running on the BLU Pure XL ASAP:
1. **Boot on BLU Pure XL** with visible display output (`#16`, `#17`, `#38` — reusing LK's `fb_base` first).
2. **Background LLM daemon** running in EL0 (tiny int8 transformer `#67`/`#68`, with `CPACR_EL1.FPEN` + NEON context switching and >2 MB user slabs from `#118`).
3. **Slab-Metro GUI + Harness shell** (`#56`, `#117`): Lock/Home screen with pinned **AINA Harness Bar**, **Live Harness Tile**, **System/Device tiles** (with Phone/Camera/WiFi/Fingerprint registered as clean stubs), on-screen/UART input, and live LLM prompt → action execution visible on screen.

### Phase B — Post-Demo Full Hardware & Apps
- Full touch driver (`#45`), 60 fps double-buffered spring compositor, Control Center, PDA apps (`#49`), and full device drivers (`Camera`, `Fingerprint fpc1020`, `WiFi MT6630`, `Modem/Phone`, `Audio`, `Sensors`) via `morluto/rea` reverse engineering (`#119`) and/or Halium-style driver wrapping (`#115`).

---

## 3. Visual Identity: "Slab-Metro"

### 3.1 Core Rules
- **Solid color fields only:** No gradients, no blur/glassmorphism, no drop shadows, no rounded-icon grids, and no bottom dock.
- **Depth via layering and scale:** Overlapping color slabs with `30 px` (logical) top corner radii on stacked drawers/sheets, combined with Windows Phone Metro edge-to-edge bold typography and `2 px` ink-outlined live tiles.
- **Icons:** Custom `2 px`-stroke monochrome line icons in `ink` or `paper` (no emoji).
- **Motion & touch feedback:** Finger-follow dragging, critically/under-damped spring transitions, and a subtle translucent touch circle at the active pointer position.

### 3.2 Design Tokens
Logical coordinate system `390×844` scaled to physical `1440×2560` (`S ≈ 3.69` on BLU Pure XL, or `720×1560` in QEMU/preview tests):

| Token | Hex | Role |
|---|---|---|
| `ink` | `#141414` | Primary dark background, text on light/accent slabs, `2 px` tile borders |
| `paper` | `#F3F0E8` | Warm off-white text on `ink`, System slab, light mode background |
| `muted` | `#C9C5BC` | Secondary metadata, telemetry, timestamps on `ink` |
| `orange` | `#FF6A2B` | Primary Metro-Slab accent (AINA Harness / Phone / Core hub) |
| `lilac` | `#C8B8FF` | Media / Camera / Vision slab accent |
| `lime` | `#DFFF5E` | Unlock slab, Tools / Utilities, active focus & key-press flash |
| `sky` | `#7FD4FF` | Connectivity / WiFi / Sensors slab accent |

- **Typography:** Single geometric sans-serif (`400 Regular`, `600 SemiBold`, `800 ExtraBold`):
  - Giant bleed numerals (clock / telemetry): `800` weight, `-0.06em` tracking, bleeding off screen edges.
  - Panorama / drawer headings: `800` weight (`24–32 pt`).
  - Tile labels & Harness log: `600` weight (`14–16 pt`), crisp lowercase/sentence case.

---

## 4. Screen Layout

1. **Boot Splash (`1–2 s`):** On `ink` (`#141414`), three color bands (`orange`, `lilac`, `lime`) animate in while the background LLM daemon initializes (`LLM: READY`).
2. **Lock Screen (3-Band Slab):**
   - Top (`orange`): status strip (`ainaos` left, LLM + signal/battery right) + giant `800` Hour numeral bleeding left.
   - Middle (`lilac`): giant `800` Minute numeral bleeding right + live LLM readiness line.
   - Bottom (`lime`, `30 px` top radii): date (`800`), up to 2 compact Metro live notifications, and `"PUSH THIS SLAB UP TO OPEN"` grab bar.
3. **Home Screen (Metro Panorama + Lumen Accordion Drawers):**
   - **Status Bar:** clock left; `AINA: READY` + WiFi + Battery right.
   - **Panorama Header:** oversized `800` title (`ainaos` / date) + hardware/model summary (`MT6795 · 3 GB`).
   - **Pinned AINA Harness Bar:** full-width `paper` prompt slab (`"Ask AINA or command the phone..."`) opening the **Harness Workspace** (on-screen Slab keyboard with `lime` key flash + UART/physical input, streaming LLM text, and **Action Execution Cards**).
   - **Accordion Drawers (one expanded at a time):**
     - **AINA / Core (`orange`, default open):** 2-column `ink` **Harness Live Tile** (last prompt/action + tok/s), **Phone** tile, **Shell / Monitor** tile.
     - **Capture (`lilac`):** **Camera** tile, **Photos / Audio** tiles.
     - **Tools (`lime`):** **Notes**, **Clock**, **Calculator**, **Files (AINA-FS)**.
     - **System (`paper`):** **Settings**, **Security / Fingerprint (`fpc1020`)**, **Connectivity (`WiFi MT6630`)**.
4. **Pull-Down Control Center:** Top-edge stacked slabs for WiFi, Airplane, Dark/Light, Mute/LLM Pause, thick-slab Brightness/Volume sliders, and LLM Daemon status.

---

## 5. Kernel & Harness Interface Requirements

To ensure current kernel work supports both the demo and future hardware (`#118`):
- **FP/SIMD (NEON):** `CPACR_EL1.FPEN` enabled at boot + `q0–q31`/`fpsr`/`fpcr` saved in TCB on task switch.
- **Large Memory Slabs:** Per-task `TTBR0` mapping >2 MB (for 1440×2560 double-buffered framebuffer `~29.5 MB` and background LLM weights/KV cache).
- **Syscalls (`svc #0`):**
  - `fb_info` / `fb_flush` — framebuffer dimensions, pixel format, VA mapping, and flush.
  - `input_read` — unified touch/key/UART event queue.
  - `ipc_send` / `ipc_recv` / `shm_map` — GUI Harness ↔ background LLM daemon (and future driver services).
- **Capability Registry:** Every device function (including `Phone`, `Camera`, `Fingerprint`, `WiFi`, `Audio`, `Sensors`) registers a uniform capability descriptor so the Harness can invoke real drivers as they land and return clear status for post-demo stubs.
