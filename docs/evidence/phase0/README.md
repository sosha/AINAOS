# Phase 0 Evidence Index

## Purpose

This directory holds the phase-0 evidence gathered during the AINAOS
consolidation effort: live device reads, stock DTB extraction, and static LK
disassembly. The captures here are the raw record behind
`docs/hardware/truth/` (MEMORY_MAP.md, PARTITION_MAP.md, boot-entry.md, etc.) and
`docs/evidence/stock-runtime.md`.

## Layout

| Subdirectory | Contents |
|---|---|
| `investigation-01/` | Live memory map (`iomem.md`), kernel cmdline (`cmdline.md`), by-name verification (`by-name.md`), capture log (`capture-log.md`), integrity hashes (`SHA256SUMS.md`) |
| `investigation-02/` | Stock DTB extract (`stock_boot_dtb.dts`), capture log (`capture-log.md`), validation report (`validation-report.md`), integrity hashes (`SHA256SUMS.md`) |
| `investigation-03/` | Static LK disassembly (`lk_full_disasm.txt`, `lk_entry_disasm.txt`, `lk_afl.txt`), address-mapping correction, audit report, final-verification report, provenance container, `SHA256SUMS.txt` |

## Integrity notes (integrity known inconsistencies)

These are documented, not hidden:

- `investigation-01/SHA256SUMS.md`: recorded hashes do not match the current captured files.
- `investigation-02/stock_boot_dtb.dts`: matches its recorded hash **only if a trailing newline is added**; the current file lacks it.
- `investigation-02/` references `investigation-02.log`, which was not captured.
- `investigation-03/SHA256SUMS.txt` references the external `lk.bin` binary only (not committed).

## Safety rules

- **Never commit** serial numbers, IMEIs, NVRAM blobs, or device-unique identifiers. Device serials appear only in local, untracked captures.
- The stock DTB binary (`stock_boot_dtb.dtb`) is **local-only** (`*.dtb` is gitignored); only the decompiled DTS text is tracked here.
- All paths below are relative to the repository root. Host paths (e.g. `[redacted-doc-path]/AINAOS/...`) were removed — evidence was re-copied into this tree.
- See `docs/evidence/README.md` for the full local-store index and never-commit rules.