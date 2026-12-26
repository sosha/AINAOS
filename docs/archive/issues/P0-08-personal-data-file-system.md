# Issue: Personal Data File System Access (Contacts, SMS, Calendar, Photos)

**Title:** Expose personal phone data to the LLM assistant via AINA-FS  
**Priority:** P0 (Critical — personal assistant needs access to phone data)  
**Labels:** `filesystem`, `personal-data`, `llm`, `p0`  
**Target Device:** BLU Pure XL (MT6795), then production device  
**Status:** Open  

## Problem

AINA-FS exists (`fs/ainafs/ainafs.S`) but is a blank filesystem with no personal data. The LLM assistant is supposed to be a personal intelligence device leveraging *"data usually found in a personal cellphone"* — contacts, SMS messages, calendar events, photos, call logs, app data. None of this is accessible.

The research documents cover file systems, directories, inodes, and secondary memory — AINA-FS implements the basics but has no data migration or personal data integration.

## Why This Matters for AINAOS

The core thesis of AINAOS: *"The model is PID 1... No cloud inference. No subscription. Weights resident on the device."* A personal assistant that can't read your contacts, messages, or calendar is not a personal assistant. The OS must expose personal data securely to the LLM daemon.

## Acceptance Criteria

- [ ] AINA-FS mounts on `cache` or `userdata` partition at boot
- [ ] Data import from stock Android partitions (if accessible) or synthetic personal data for demo
  - `contacts.aina` — name, phone, email
  - `sms.aina` — thread-based messages
  - `calendar.aina` — events with time/title/location
  - `photos/` — image files with metadata
- [ ] LLM daemon can read personal files via `aina_open`/`aina_read` syscalls
- [ ] File permissions: personal data readable only by LLM daemon and PID 1 (init)
- [ ] `aina_statfs` reports free/used space on userdata partition
- [ ] Search/indexing: basic full-text index of contacts/SMS for LLM queries
- [ ] Unit test: LLM daemon reads `contacts.aina` and answers "Who is Alice?" via IPC

## Related Research

- `reference/os-design-research/File Systems in Operating System - GeeksforGeeks.html`
- `reference/os-design-research/Secondary Memory - GeeksforGeeks.html`
- `reference/os-design-research/Implementing Directory Management using Shell Script - GeeksforGeeks.html`

## Dependencies

- Depends on: P0-05 complete hardware drivers (eMMC must be fully working)
- Depends on: P0-01 buddy allocator (file buffers, index structures)
- Blocks: LLM personal assistant features, Demo MVP value proposition

## Notes for Implementation

- AINA-FS is simple: 4 KB blocks, inodes, directories, direct/indirect blocks, bitmap
- Do NOT implement journaling or complex permissions initially — keep it embedded-simple
- Personal data can be staged as flat files converted to AINA-FS images at build time
- Security: no network exposure of personal data (LLM is local-only by design)
