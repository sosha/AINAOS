# Agent Harnesses — the harness is the product

**Sources:**
- https://newsletter.maartengrootendorst.com/p/a-visual-guide-to-agent-harnesses (Maarten Grootendorst)
- https://medium.com/data-science-collective/the-harness-is-the-product-how-agents-are-actually-built-in-2026-4b751480f60c (Andrii Tkachuk)
- https://github.com/affaan-m/ECC (issue #140 spells the org `affaanm`; the correct org is `affaan-m`)
- https://www.feynman.is/

**Issue:** #140

---

## The thesis

> "The model brings intelligence. The harness decides whether you can control it, direct it, and trust it in production." — Tkachuk

Both articles converge on the same anatomy: a harness = **model + tools + control loop**
(planning → execution → observation), with the loop doing the parts the model cannot be
trusted to do alone:

| Concept | Meaning | AINAOS analogue |
|---------|---------|-----------------|
| Tools | Bounded, typed actions the model may take | Syscalls (`SYS_*`), shell commands, the Action Harness (#56/#117) |
| Steering | Human/model redirection mid-run | EL1 shell interaction, `harness` screen nav |
| Compaction | Summarising history to fit the context window | KV-cache window management (#68) |
| Memory architecture | What persists across sessions, and where | expdb records (#36/#108), AINA-FS (#34) |

Tkachuk's four design imperatives:

1. **Stop giving the model every tool you own.** Least-privilege tool subsets per role.
2. **Load knowledge progressively.** Inject context just-in-time, not up-front.
3. **Memory needs its own architecture.** Separate episodic store from working context.
4. **Retrieval is only half of context selection.** Selection/ranking policy matters as much as the store.

Grootendorst's visual guide walks this anatomy through **TinyAgent**, **Pi**, compaction,
tools and steering, then compares Pi with OpenCode, Hermes and OpenClaw.

---

## ECC (affaan-m/ECC)

"Your agent can write code, but ECC gives it a coordinated engineering system and toolbox:
it plans before it builds, verifies changes with tests, reviews its own work from a fresh
context, remembers what matters, and turns repeated wins into reusable skills and workflows."

- Workflow: `plan -> test -> implement -> review -> verify -> remember -> improve`
- Slogan: **"Optimize the context window. Persist everything else."**
- Ships 72 agents, 328 skills, 99 legacy command shims, hooks, rules, memory, continuous
  learning, AgentShield security scanning. Native for Claude Code and Codex; adapters for
  Cursor, OpenCode, Gemini, Zed, GitHub Copilot, Antigravity, Qwen. MIT.
- Install: Claude plugin `ecc@ecc`, Codex marketplace, npm `ecc-universal` / `ecc-agentshield`.

AINAOS relevance: the plan/test/review/verify loop is what the QEMU suite + `make test`
gates already enforce mechanically; ECC's "persist everything else" maps to the expdb log
and this `docs/research/` corpus.

---

## Feynman (feynman.is)

An open-source AI **research** agent built on the Pi harness (see
`llm-harness-research.md` for the full docs inventory). Its split — lead agent plus
`researcher` / `reviewer` / `writer` / `verifier` subagents, with a verifier that removes
claims it cannot anchor to a source — is a concrete instance of Tkachuk's "retrieval is
only half of context selection": selection *and* verification policy live in the harness.

---

## Related notes

- `llm-harness-research.md` — inventory of the local dumps
  (`reference/llm-harness-research/`, gitignored) and the projects they cover.
- `llm-asm-reuse.md` — what AINAOS can copy from `alesha-pro/llm.asm` (#99).
- `button-sounds.md` — tactile UI sounds (#139).
