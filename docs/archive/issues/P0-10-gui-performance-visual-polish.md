# Issue: GUI Performance & Visual Polish (Windows Phone 7 Metro)

**Title:** Achieve 60fps Metro GUI with smooth animations and visual polish  
**Priority:** P0 (Critical — "look good and have great performance")  
**Labels:** `gui`, `display`, `performance`, `p0`, `ux`  
**Target Device:** BLU Pure XL (MT6795, 1440×2560 AMOLED, Samsung S6E3HA0), then production device  
**Status:** Open  

## Problem

The GUI exists in `gui/` (bridge + logic layers) and `kernel/win.S` (compositor), but:
- No frame rate target or measurement
- No animations or transitions (research: "World-class motion" is 📋 future)
- Static double-buffered frames only
- The `docs/gui-spec.md` specifies Windows Phone 7 Metro design but the implementation is not yet verified at 1440×2560 on hardware (#137)
- Font rendering (Segoe atlases via `fb_ttf.S`) exists but performance unmeasured

## Why This Matters for AINAOS

AINAOS must *"look good and have great performance."* A personal assistant with a laggy, ugly UI will not be adopted. Windows Phone 7 Metro is clean, flat, typography-focused — well-suited to an assembly OS with limited GPU (PowerVR G6200). The GUI is the primary interface to the LLM assistant.

## Acceptance Criteria

- [ ] 60 fps sustained on BLU Pure XL display (1440×2560)
- [ ] Double buffering with vsync or tear-free flip (DISP_OVL0 trigger + DSI TE)
- [ ] Metro design: flat surfaces, sharp corners, typography elevated, accent color tiles
- [ ] Live tiles: CORE tile and Harness tile with live values (telemetry, LLM status)
- [ ] Touch response: tap → action within 50 ms
- [ ] Font rendering: Segoe stand-in (Gucina wordmark) at readable sizes
- [ ] Icons: monochrome line glyphs at 4× scale
- [ ] Animations: fade-in/fade-out for tile transitions, slide for drawer
- [ ] Performance profiling: frame time breakdown (logic + composite + flush)
- [ ] Unit test: render home screen with 8 tiles + telemetry, measure frame time < 16.6 ms

## Related Research

- `reference/os-design-research/Operating system based Virtualization - GeeksforGeeks.html` (display abstraction)
- `reference/os-design-research/Guide to Build an Operating System From Scratch - GeeksforGeeks.html` (display subsystem)

## Dependencies

- Depends on: P0-05 complete hardware drivers (DSI panel, backlight, touch)
- Depends on: P0-07 eMMC DMA (font/asset loading from storage)
- Depends on: P0-02 preemptive scheduler (GUI compositing must not be blocked by LLM)
- Blocks: Demo MVP visual completion, user acceptance

## Notes for Implementation

- `docs/gui-spec.md` is the authority on visual identity (WP7 Metro, supersedes "Slab-Metro")
- No gradients, blur, drop shadows, rounded-icon grids, or bottom dock
- Content, not chrome: flat solid surfaces only
- Framebuffer reuse from LK (`fb_lk_reuse.S`) is the fastest path to display; own DSI init post-demo
- The PowerVR G6200 GPU is available but drivers are missing — start with CPU composition via DISP overlay, add GPU post-demo if needed
