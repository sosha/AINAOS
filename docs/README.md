# AINAOS Documentation

## Navigation

- **docs/**: Main documentation directory
  - **architecture/**: System architecture documentation
  - **evidence/**: Evidence files, phase0-3, boot-chain-hashes, device-backup-manifest, stock-runtime
  - **gui/**: GUI specification, toolkit, screens documentation
  - **hardware/**: Hardware documentation, truth, subsystem docs
  - **llm/**: LLM documentation and benchmarks
  - **operations/**: Build, toolchain, bringup documentation
  - **research/**: Research notes and references (moved from original research/)
  - **evidence/**: Evidence files and phase0-3 documentation
  - **archive/**: Historical and superseded documentation
  - **issues/**: Archived issue documentation
  - **safety.md**: Safety guidelines and best practices
  - **STATUS.md**: Current capabilities and gaps

## Key Documentation

### [STATUS.md](docs/STATUS.md) - Current capabilities and gaps

### [docs/evidence/README.md](docs/evidence/README.md) - Index of evidence files and safety rules

### [docs/decisions/] - Architectural Decision Records (ADRs)

### [docs/architect/] - System architecture documentation
- **ainafs.md**, **el0.md**, **expdb.md**, **faults.md**, **flat-bin.md**, **init.md**, **panic.md**, **scheduler.md**, **security.md**, **shell.md**, **smp.md**, **threads.md**, **ainafs-recovery.md**

### [docs/gui/] - GUI documentation
- **spec.md**: GUI specification (WP7 Metro, Lumen HOME screen 6)
- **toolkit.md**: GUI primitives and windowed EL0
- **screens.md**: Screen definitions (Lumen HOME, START, Diagnostics)

### [docs/hardware/] - Hardware documentation
- **truth/**: Device truth documentation (MEMORY_MAP.md, device-recon-20261218.md, etc.)
- **usb-scoping.md**, **mt6795-mu3d-sources.md**: USB documentation (merged into usb.md)
- **stock-runtime.md**, **stock-runtime/** - Stock runtime evidence

### [docs/operations/] - Operations documentation
- **build.md**: Build targets and Makefile
- **toolchain.md**: Toolchain setup and configuration
- **bringup/README.md**, **bringup/log.md**: Bring-up pack and chronology

### [docs/research/] - Research documentation
- **index.md**: Index of research references (moved from original location)
- **llm-asm-reuse.md**, **llm-harness-research.md**: LLM-related research

## Important Notes

- **Serial Numbers**: Do not commit serial numbers (e.g., FAQCJZGYSGQW6HEA). They are redacted in all documentation.
- **Device Paths**: Host paths like `%USERPROFILE%\AINAOS-nvram-second-copy\` are local-only and should not be referenced in shared docs.
- **STUFF/**: Local flash toolkit (untracked), contains IMEIs and sensitive data - must be quarantined from shared location.
- **backups/**, **reference/**, **device-snapshot/**, **STUFF/**: Local-only directories, never commit.
- **docs/**: Canonical documentation tree, must maintain clean structure.