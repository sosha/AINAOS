# LLM Harness Research — local dumps inventory

**Issue:** #140

The raw material for this note lives in `reference/llm-harness-research/` — 28 HTML
SingleFile dumps. `/reference/` is gitignored (local-only), so this note is the durable
record: what each dump is, where it came from, and the ideas worth keeping.

---

## Root dumps (5)

| Dump | Source | Summary |
|------|--------|---------|
| A Visual Guide to Agent Harnesses — Maarten Grootendorst | https://newsletter.maartengrootendorst.com/p/a-visual-guide-to-agent-harnesses | Visual taxonomy of agent harnesses: TinyAgent, Pi, compaction, tools, steering; comparing Pi, OpenCode, Hermes, OpenClaw. See `agent-harnesses.md`. |
| The Harness Is the Product — Andrii Tkachuk | https://medium.com/data-science-collective/the-harness-is-the-product-how-agents-are-actually-built-in-2026-4b751480f60c | Model vs harness thesis + four design imperatives. See `agent-harnesses.md`. |
| PocketStrike (AbuZar-Ansarii) | https://github.com/AbuZar-Ansarii/PocketStrike | Privacy-first mobile AI workstation (Flutter): 100% offline on-device GGUF inference (llama.cpp ARM NEON bridge), frontier cloud LLMs, autonomous ReAct agent with safety gates, MCP servers, Hermes self-evolving memory (`USER.md`/`MEMORY.md`/`SOUL.md`), image generation, Telegram relay. MIT. |
| fastsh (QwinkleTee) | https://github.com/QwinkleTee/fastsh | Fast native Windows command runner + MCP server in one Rust `.exe`. Kills per-command shell spawn (~150 ms each) and pipe-hang stalls (25–60 s); 59 built-in commands with a live 64 MB output cache; `run_batch` parallel batching; compact output maps (<8.8 KB inline, ~54× compression); strict 3-tool MCP surface; 22 AI clients. |
| tatara (rsh3khar) | https://github.com/rsh3khar/tatara | Inference engine for Qwen3.6-35B-A3B (affine Q4, group 64) on Apple silicon, C++/Metal from scratch. OpenAI-compatible serving; concurrent requests token-identical to solo serving (lossless); speculative decoding with exact verification (opt-in); fail-closed config. Apache-2.0. |

Ideas worth stealing:

- **fastsh's output distillation**: a harness that returns <8.8 KB summaries instead of raw
  command output is the same lesson as ECC's "optimize the context window" — relevant to
  how the LLM daemon (#69) should receive tool results.
- **tatara's exact-verification speculative decoding**: speed without output drift; the
  pattern to prefer if #67 ever considers speculative sampling.
- **PocketStrike's offline-first GGUF + NEON bridge**: closest existing prior art for
  on-device inference UX (#67–#69); its ReAct + safety-gate loop mirrors the Action
  Harness goals (#117).

---

## Feynman docs dumps (23, `feynman/` subdir)

All dumps of https://www.feynman.is/docs/ — Feynman is an open-source AI research agent
built on stock Pi. Grouped by area:

| Area | Pages | One-line each |
|------|-------|---------------|
| Agent | Feynman home; Researcher; Reviewer; Writer; Verifier | Lead agent + evidence-gathering, skeptical-review, writing and claim-verification subagents. Verifier removes unanchorable claims (adds a "Removed Unsupported Claims" section) and never says "verified" without evidence. |
| Tools | AlphaXiv; Hugging Face Hub; Web Search; Preview | arXiv search/read/ask (`@companion-ai/alpha-hub`); read-only HF Hub grounding; `pi-web-access` search with 1 h page cache; artifacts are Markdown (convert with pandoc to preview). |
| Workflows | Autoresearch; Deep Research; Draft Writing; Literature Review; Biomedical Literature Review; Code Audit; ML Training Recipe; Replication; Research Review; Source Comparison | Bounded experiment loop (change → benchmark → record → keep/revert); cited research briefs with provenance; paper-style drafts; field maps with agreements/disagreements/open questions; claims-vs-codebase audits; ranked ML recipes; source-backed replication plans; source-grounded comparison matrices. |
| Reference | CLI Commands; Configuration; Package Stack; Slash Commands | CLI surface (model management, MCP, workflows, REPL hotkeys); config under `~/.feynman/` (`agent/settings.json`, `models.json`, `mcp.json`, `sessions/` JSONL); Feynman is a Pi package launching Pi with `PI_CODING_AGENT_DIR=~/.feynman/agent`; REPL command map. |

The transferable pattern is the **subagent split with a verifier gate**: gather → critique →
write → verify, with the verifier empowered to delete unsupported claims. That is the same
shape as AINAOS's `plan -> test -> implement -> review -> verify` loop, enforced by the test
suite rather than by prompts.

---

## Related notes

- `agent-harnesses.md` — the harness thesis (Grootendorst, Tkachuk, ECC, Feynman).
- `llm-asm-reuse.md` — `alesha-pro/llm.asm` reuse inventory (#99).
- `button-sounds.md` — tactile UI sounds (#139).
