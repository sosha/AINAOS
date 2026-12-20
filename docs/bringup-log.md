## 2026-12-15 - Windowed EL0 apps: launch/touch/composite (#56 full stack, QEMU-verified)

Implemented the full remaining #56 stack host-side (device verification pending — the phone is busy with parallel worktree work):

- `kernel/win.S`: one windowed EL0 app at a time. Offscreen surface
  (1200×1440 px in .bss) mapped via new `user_map_fb_surface`
  (`hal/mmu_hal.S`); `SYS_FB_FLUSH` composites surface → frontbuffer
  at the window rect (120, 520); `SYS_TOUCH_READ` (35) event queue
  (down/up, window-local coords, owner-only, blocking-yield read);
  `win_launch`/`win_close`/`win_poll` lifecycle with expdb
  `WINPID=`/`WINERR=` records.
- Launcher: HOME "AppDemo" tile (Word split 2×1 + new 1×1 tile, hit
  45) → `APP.DEMO` capability (registry #7) → `flat_exec` of the
  embedded `user/appdemo.S` (built via `make appdemo`, embedded by
  `user/appdemo_blob.S`). Shell routing: in-window tap → queued to
  app, outside tap / keypad LONG → close, app self-exit reaped in
  idle (hit 46 = routed). Skill: shell idle loops now yield every
  iteration (both platforms) so EL0 tasks get slices — the QEMU
  `rl_wfi` branch previously starved them indefinitely.
- Bugs found en route: `APPDEMO_AINA` defined after use in the
  Makefile (prerequisites expanded empty → stale .incbin blob);
  64-bit loads of adjacent 4-byte app globals (`fb_w`/`fb_h`)
  writing past the window and corrupting kernel globals; HOME
  re-render after launch clobbering the first composite; coord
  registers clobbered across `win_touch_route` at shell call sites.

**Tests:** `test_appdemo.sh` PASS (tile launch → orange composite →
in-window tap → lime re-composite → up → outside close → relaunch);
`test_touch_home`, `test_gui`, `test_lumen_home`, `test_fbhello`,
`test_el0`, `test_pda` all PASS.

**Build:** `make PLATFORM=mt6795 kshellimg` — image sha256
`fe0ae3d9f540d0139c7578c3cc0ea94addbc4e73bd72adf5046c34a6222bcf98`,
55,296 B (flat 147,160 B, starts `f4 03 00 aa`). **Not flashed yet:**
EL0 exec + FB mapping on MT6795 silicon is the remaining verification
(previous p7 `c55c999c...` still live; flash when the phone frees up).

**Observed (device tests 2026-12-15):** merged-tree image
`cfe69bad...` — AppDemo tile missing (render loop still bounded at 15
tiles; fixed to 16). Boot timeline from expdb: shell created 4.3 s,
touch probe done 4.6 s, first touch 36.8 s — the gap was the old
boot-path LLM query (spawn-wait + initial inference) blocking render
and input. Power-key edges latch (`PKEDGE`) but backlight blanking
does nothing (PWM path — diagnostics added: `PKRD=`/`PKWR=` init
results were 0x5/0x0, so PMIC comms work; duty path suspect).

Image `6b39568d` (boot reorder: render before any LLM work, daemon
spawn deferred) — touch responsive at ~5 s (remaining time is the
pre-shell expdb scan + boot chain). AppDemo tap froze the phone at
first composite: expdb fault records (`FESR=0x96000044`,
`FFAR=0x208f229b5e0`, `WBLITST=0x100001680`) pinpointed a 64-bit load
of the 32-bit `g_fb_stride` merging `g_fb_ovl_en` above it.

Image `fdbca804` (stride load fixed to `ldr w23`) — inside-tap works
on hardware (accent cycles, `WBLITST=0x1680`), but the outside-tap
close froze: `FESR=0x96000061`, `FFAR=0xd`, FELR in `win_evt_push` —
the seq temp `ldr w12` clobbered the slot pointer in `x12` (QEMU's
identity map covers VA 0, masking it; MT6795 faults). Fixed to `w13`.
That image also carries: chunked expdb scan (4096 single-block reads
→ 32×128 multi-block; shell-created 4.3 s → ~2 s), the AI supervisor
task + `SYS_AI_START` (PID-1-only, detached ppid) with init-side
ensure, wait-only shell queries, and fault-path expdb logging
(`EL0ESR/EL0FAR/FESR/FFAR/FELR`).

**Boot-trim (host):** `.fontdata` LMA packed after `.data` with an
early copy loop in `start.S` — flat payload 11.4 MB (incl. a 7.3 MB
zero hole for .bss) → 4.06 MB; LK inflate output shrinks accordingly.

Stock Android restored (`cf2b71c1` boot + `dbef6882` logo verified)
per owner request; AINAOS test image `ccf5d1c5...` (build/boot-kshell.img,
243,712 B) built and ready — flash + full retest (outside-close,
power blank via `PWMDUTY`/`PKBLANK` logs, boot-to-touch time) when
the phone is next in TWRP.

**#48 PMIC fallbacks implemented (host, 2026-12-15):**
`platform_poweroff_fallback` (RTC BBPU pull-low via PWRAP at 0x8000:
unlock seq, F32KOB, BBPU=0x4309, ~1 s charger grace then TOPRGU
reset) and a PMIC full-reset second layer in
`platform_reset_fallback` (TOP_RST_MISC SET 0x0168/0x80C4 after
TOPRGU). `test_reset.sh` PASS incl. the 8-write PMIC sequence.
Device test image `1d26a94e...` (243,712 B) ready for the next
TWRP flash alongside the outside-close fix verification.

**#49 clock screen + Notes persistence (host, 2026-12-15):** screen
10 Clock (big live time from `clock_now_sod`, TZ±/ALARM±/ARM tap
buttons hits 50–54; lock numerals now live too) and Notes slots
persisted to a CRC-checked block at expdb partition block 0 (save
on `note`, load at bring-up). `test_pda.sh` PASS incl. TZ/alarm
tap peeks and persist-buffer magic+payload asserts (QEMU stub disk
reformats per boot, so cross-reboot persistence is proven on the
next hardware flash). Test image `f3cd1fa5...` supersedes
`1d26a94e...` for that session.

**#47 battery_mv via MT6332 AUXADC BATSNS (host, 2026-12-15):**
stock `PMIC_IMM_GetOneChannelValue` sequence implemented in
`hal/charger_hal.S` (BATSNS_EN, MT6331 AP clock config, CLEAR/SET
request, ADC0 ready poll, `mv = raw*25/16`); `test_battery_aux.sh`
PASS (2572→4018mV/95%, 2048→3200mV/0%, never-ready→unknown);
existing `test_battery.sh` still PASS. Remaining: silicon
comparison vs stock percentage at next TWRP session.
>>>>>>> e1f5e4d (pda: clock screen + notes persistence (#49))

**Tests:** `test_appdemo.sh` PASS (tile launch → orange composite → in-window tap → lime re-composite → up → outside close → relaunch); `test_touch_home`, `test_gui`, `test_lumen_home`, `test_fbhello`, `test_el0`, `test_pda` all PASS.

**Build:** `make PLATFORM=mt6795 kshellimg` — image sha256 `fe0ae3d9f540d0139c7578c3cc0ea94addbc4e73bd72adf5046c34a6222bcf98`, 55,296 B (flat 147,160 B, starts `f4 03 00 aa`). **Not flashed yet:** EL0 exec + FB mapping on MT6795 silicon is the remaining verification (previous p7 `c55c999c...` still live; flash when the phone frees up).