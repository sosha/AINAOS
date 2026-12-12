# Button Sounds — tactile SFX for UI actions

**Sources:**
- https://buttons.joshwcomeau.com/ ("Button Sounds — tactile SFX for your UI"; a browsable "Sound Playground")
- npm package `button-sounds` (v1.0.2, MIT, publisher joshwcomeau)
- https://github.com/joshwcomeau/button-sounds

**Issue:** #139

---

## Why it exists

Most UI sound effects are one-shots; playing the exact same sample on every click feels
robotic. Josh Comeau's approach: record *dozens* of samples, keep a handful of winners,
and pick one at random on each trigger so repeated clicks always sound a little different.

## Design ideas

- **Multi-sample randomization** — the core idea: record many takes of each click/toggle,
  keep the best few, randomize per trigger. This is what makes the sounds feel tactile
  rather than canned.
- **Recording method** — acoustically-treated room, Zoom H4 recorder, noise reduction in
  Adobe Audition. 50+ professionally-recorded, multi-sampled clicks and toggles.
- **Formats** — 48 kHz `.wav` or 192 kbps MP3, all stereo.
- **Playback level** — play quietly (typically 25–50% of max volume); UI sounds are
  garnish, not announcements.
- **Opt-out** — users must be able to mute; there is no standard preference today, so
  ship a mute toggle.
- **No guarantee** — browser media-engagement heuristics mean sounds triggered by direct
  user action are more likely to play, but 100% is impossible; button sounds are a
  nice-to-have, never load-bearing feedback.

## Usage

- Same package serves vanilla JS and React (React bindings tree-shake; only bundled if
  imported). Docs cover raw audio files, vanilla JS, React, and self-hosting (avoid CDN).
- The npm package is MIT-licensed; raw files can also be vendored directly.

## AINAOS relevance

When action sounds land (audio codec work, #65), the multi-sample random-pick approach is
the design to copy — a small set of recorded clicks/toggles with randomized selection,
played quietly, behind a mute setting. On a bare-metal payload the "record dozens" step
means capturing samples on a host machine and embedding the winners as data; the
random-pick-per-trigger logic fits naturally in the GUI/input path (and never in
`fb_ui_logic.S`/`home_screen.S`/`tab_bar.S` without care — those are the frozen files).

---

## Related notes

- `agent-harnesses.md` — harness design research (#140).
- `llm-harness-research.md` — local dumps inventory (#140).
