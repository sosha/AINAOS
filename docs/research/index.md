# Research notes

Short, durable summaries of external research the project draws on. Raw dumps
live in `reference/` (gitignored, local-only); these notes are the committed
record.

## Committed research notes

| Note | Issue | Topic |
|------|-------|-------|
| [llm-asm-reuse.md](llm-asm-reuse.md) | #99 | `alesha-pro/llm.asm` reuse inventory — what AINAOS can copy or adapt |
| [agent-harnesses.md](agent-harnesses.md) | #140 | Agent harness design: "the harness is the product" (Grootendorst, Tkachuk, ECC, Feynman) |
| [llm-harness-research.md](llm-harness-research.md) | #140 | Inventory of the local `reference/llm-harness-research/` dumps (PocketStrike, fastsh, tatara, Feynman docs) |
| [button-sounds.md](button-sounds.md) | #139 | Tactile UI button sounds (joshwcomeau.com) — multi-sample randomization design |
| [stock-driver-re.md](stock-driver-re.md) | #119 | Reverse engineer MT6795/BLU Pure XL stock drivers via morluto/rea — research plan, evidence inventory, subsystem gating (post-demo, needs-hardware) |

## Local `reference/` shelf map (gitignored, never committed)

The raw research material that the notes above summarize is stored locally
under `reference/`. Nothing in this shelf is tracked by git; hashes and
summaries of what was used live in the committed notes and in
`docs/evidence/`.

| Shelf | Contents |
|---|---|
| `reference/device-tree/` | Stock DTB/DTS extracts and decompilations for the Pure XL panel/touch/CCCI nodes |
| `reference/firmware/` | Stock `boot.img`, `lk.bin`, preloader images, and the Gionee E8 factory scatter (`MT6795_Android_scatter.txt`) — hashes in `docs/evidence/boot-chain-hashes.txt` |
| `reference/gui-design/` | Windows Phone 7 Metro / Lumen visual-language references for the GUI spec |
| `reference/lineage-device-tree/` | LineageOS device tree for the MT6795 platform (appended DTB, panel init) |
| `reference/lineage-kernel/` | LineageOS 3.10 kernel source (drivers, DSI, I2C, USB MU3D references) — see `docs/hardware/lineage-kernel.md` |
| `reference/lineage-vendor/` | LineageOS vendor blobs for the Pure XL |
| `reference/llm-harness-research/` | LLM harness dumps: PocketStrike, fastsh, tatara, Feynman docs — inventoried in [llm-harness-research.md](llm-harness-research.md) |
| `reference/os-design-research/` | OS design references (schedulers, file systems, memory management) |
| `reference/reverse-engineer-anything/` | REA (reverse-engineer-anything) tooling docs and methodology for the stock-driver RE plan |

Other local-only stores (all gitignored; see `docs/evidence/README.md` for
the never-commit rules):

| Store | Contents |
|---|---|
| `backups/` | Full device backups from 2026-11-30 (`stock-20261130/`), device-verify images, dmesg captures |
| `device-snapshot/` | Raw device snapshot captures |
| `STUFF/` | Local flash toolkit: SP Flash Tool, VCOM drivers, platform-tools, TWRP candidates, ROM zips |
| `device/` | **Tracked**: the two scatter files (`device/blu-pure-xl/scatter.txt`, `scatter_spft.txt`) that are the verified write map |