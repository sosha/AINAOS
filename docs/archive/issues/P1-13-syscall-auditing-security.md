# Issue: Syscall Auditing & Security Monitoring

**Title:** Add syscall auditing, security logging, and personal data access tracking  
**Priority:** P1 (Important — personal assistant handles sensitive data)  
**Labels:** `security`, `audit`, `syscalls`, `p1`  
**Target Device:** Production device  
**Status:** Open  

## Problem

AINAOS has no syscall auditing or security monitoring. The expdb log exists (`kernel/expdb.S`) but is used for boot stages, not security events. There is no tracking of which processes access personal data, no syscall filtering, and no threat model enforcement.

## Why This Matters for AINAOS

The pitch emphasizes security: *"No telemetry, auditable model, TrustZone enclave for keys, reproducible builds. Because 'no cloud subscription' is only credible if the device can prove it isn't phoning home."* A personal assistant reading contacts and SMS must be auditable.

## Acceptance Criteria

- [ ] Syscall audit log: record pid, syscall number, args, return, timestamp for sensitive syscalls (aina_read, ain_write, ipc_send, ai_start)
- [ ] Personal data access tracking: log when LLM daemon reads contacts/SMS/calendar
- [ ] expdb integration: security events written to expdb ring for persistence
- [ ] No telemetry: audit data stays on device, never transmitted
- [ ] `SYS_EXPDB_LOG` already exists — extend for security events
- [ ] Unit test: trigger a contact read, verify audit record in expdb

## Related Research

- `reference/os-design-research/System Call - GeeksforGeeks.html`
- `reference/os-design-research/Kernel in Operating System - GeeksforGeeks.html`

## Dependencies

- Depends on: kernel/expdb.S (already implemented)
- Depends on: P0-08 personal data file system
- Blocks: production security compliance, user trust

## Notes for Implementation

- Audit only sensitive syscalls to avoid performance impact
- Audit ring is circular in expdb — old events overwritten (bounded storage)
- No network exfiltration of audit data by design
