# llm.asm Reuse Inventory — what AINAOS can copy or adapt

**Source:** `alesha-pro/llm.asm` (MIT License)  
**Direct AArch64 port:** `jpr5/llm.asm` — Linux static ELF + UEFI bare-metal image (~100 KB)  
**Issue:** #99

---

## Licensing

**MIT** — free to copy, modify, merge, publish, distribute, sublicense. Must include copyright notice and permission notice in all copies or substantial portions. If we adopt any code, add an entry in `LICENSE` / `README.md` crediting `alesha-pro/llm.asm` (and `jpr5/llm.asm` for AArch64 code).

---

## Directly usable components

| # | Source | What it is | Maps to AINAOS issues | Port effort |
|---|--------|------------|----------------------|-------------|
| 1 | `shared/math.asm` | Numeric kernels: `rmsnorm_avx2`, `softmax_avx2`, `silu_mul_avx2`, `rope_apply_avx2` (split-half NeoX RoPE), `fast_expf_avx2`, `fast_sincos_f64`, `log_f64`/`exp_f64`, `argmax_f32`, `sample_top_p` | **#67, #68, #69** | Medium — rewrite AVX2/SSE2 → NEON |
| 2 | `shared/transformer.asm` | Full Qwen3 forward pass & loader. **Paged KV cache**: fixed-size blocks, per-context block table, shared free pool, `kv_reserve`/`kv_trim`, zeroing recycled blocks. Multi-turn chat: persistent KV cache across turns, `ctx_shift` drops oldest whole turns in-place. | **#68** KV cache, tokenizer, weight loading; **#69** run model as first process | High — full port of KV cache logic |
| 3 | `shared/tokenizer.asm` + `pretok.asm` | Qwen3 BPE tokenizer (byte-level, no regex pre-tokenizer). ~29% divergence vs HF tokenizer on 83 test prompts. | **#68** | Medium |
| 4 | `shared/matmul.asm` + `matmul_sse2.asm` | INT8 / Q8_0 GEMM kernels (AVX2 + SSE2 fallback). | **#67** | Medium — NEON i8mm different ISA |
| 5 | `shared/ctxshift.asm` | Context shift: drop oldest turns in-place without recomputation. | **#68** | Low — pure logic |
| 6 | `shared/math.asm` + jpr5 `aarch64/loader.s` | Arena allocator model: `alloc`/`free` pattern (`plat_alloc`/`plat_free`). | **#54**, **#67/68** | Medium |
| 7 | `02-baremetal-os/runtime.asm` | Single arena for all activation buffers + KV blocks, aligned allocation. | **#54**, **#67/68** | Low |
| 8 | `02-baremetal-os/fbcon.asm` + `font8x8.inc` | 8×16 framebuffer console with shadow buffer; only-changed-cells repaint. | **#42**, **#38**, **#17** | Low |
| 9 | `02-baremetal-os/drivers.asm` | Serial + keyboard input polled together in a single loop. | **#26**, **#46** | Low |
| 10 | `02-baremetal-os/` `/status` JSON | Exposes uptime, state, frequency as JSON line over serial. | **#23**, **#26** | Low |
| 11 | `06-zero-app-os/` + tiny C compiler + RAM-FS | Tiny C compiler + 16-slot RAM-FS + atomic hot-reload into split-pane framebuffer. | **#55**, **#56**, **#69** | High — design reference only |
| 12 | Split-pane UI model | Left pane = persistent chat; right pane = HUD / launcher / running app at ~22 Hz. | **#42**, **#56**, **#69** | Low |

---

## Design reference only (x86-specific — do NOT copy code)

| Source | Why x86-only | What to take conceptually |
|--------|--------------|---------------------------|
| `02-baremetal-os/boot.asm` | Multiboot, long mode, IDT, GDT | AArch64 EL2/EL1 entry is completely different |
| `02-baremetal-os/smp.asm` (ACPI MADT + LAPIC) | x86 ACPI/LAPIC | MT6795 uses PSCI + GIC; keep only "per-core init + barrier" idea |
| `02-baremetal-os/drivers.asm` (VGA text, PS/2, PIT, ACPI S5) | PC hardware | MT6795 has UART3, GIC timer, PMIC, DSI panel |
| `shared/usb/xhci.asm` | xHCI controller | MT6795 has MUSB (device mode); different IP |
| `00-engine/` GPU/SASS (NVIDIA Ampere) | NVIDIA SASS | MT6795 has Mali; no code reuse |

---

## Cross-architecture caveats

1. **ISA gap**: All upstream code is **x86-64 NASM + SM86 SASS**. AINAOS is **AArch64 assembly for MT6795** (Cortex-A53 × 8, ARMv8-A, NEON, no SVE, no i8mm on A53). NEON ports are mechanical rewrites, not translations.
2. **Tokenizer divergence**: ~29% token divergence vs HF tokenizer. No regex pre-tokenizer.
3. **No batched prefill**: Upstream does not batch prefill; AINAOS may want it for latency.
4. **AArch64 port scope**: jpr5's UEFI image has network drivers (ENA/gVNIC/netvsc) + HTTP API; the Linux port has `engine/linux_abi.s` for svc traps. Neither is directly portable to AINAOS's LK boot + MT6795 PSCI/GIC, but the engine (`aarch64/*.s`) and arena allocator are the best AArch64 reference.
5. **Qwen3 vs Qwen3.5**: Upstream supports both via `.asmbin` v2/v3. AINAOS should pick one model family first (Qwen3-0.6B Q8_0 is smallest verified, ~600 MB).
6. **MT6795 constraints**: 8× Cortex-A53, 2–3 GB RAM, Mali-T860. Model must fit in CPU RAM and run on NEON (no i8mm).

---

## Recommended adoption sequence

| Step | Action | Target issue |
|------|--------|--------------|
| 1 | Port `math.asm` kernels to AArch64 NEON | #67 (P9-01) |
| 2 | Adopt `transformer.asm` paged KV cache design | #68 (P9-02) |
| 3 | Port `fbcon.asm` shadow-buffer console | #42, #38 |
| 4 | Adopt polling-loop input pattern | #26, #46 |
| 5 | Use `runtime.asm` arena allocator | #54, #67/68 |
| 6 | Study jpr5 AArch64 engine + arena allocator | #67 |
| 7 | Later: port tokenizer, weight loader, sampler | #68 |

---

## References

- Upstream: https://github.com/alesha-pro/llm.asm
- AArch64 port: https://github.com/jpr5/llm.asm
- Apple silicon: https://github.com/sapotero/llm.asm-macos
- RISC-V: https://github.com/sidx04/llm.asm
