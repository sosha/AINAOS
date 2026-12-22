# Issue: On-Device Telemetry & Diagnostics (/proc-style)

**Title:** Add /proc-style telemetry and diagnostics for device monitoring  
**Priority:** P1 (Important — operate and debug the device)  
**Labels:** `telemetry`, `diagnostics`, `shell`, `p1`  
**Target Device:** BLU Pure XL and production device  
**Status:** Open  

## Problem

AINAOS has a shell with `peek`/`poke` and basic commands, but no structured telemetry. No `/proc`-style interface for memory, CPU, processes, battery, or LLM stats. The `cap_fn_sys` in `kernel/cap.S` provides SYS.INFO telemetry but it's a one-off capability, not a general diagnostics subsystem.

## Why This Matters for AINAOS

A personal intelligence device needs to be operable: check battery, memory, LLM token rate, task list, uptime. This is also essential for debugging the bring-up process on the BLU Pure XL.

## Acceptance Criteria

- [x] `meminfo`: total/free/used RAM, buddy allocator stats
- [x] `tasklist`: running tasks, priorities, CPU time
- [x] `llmstats`: tokens/sec, KV cache size, queue depth
- [x] `battery`: percentage, voltage, charging state
- [x] `uptime`: boot time, idle time
- [x] Shell commands: `mem`, `tasks`, `llm`, `battery`, `uptime`
- [x] expdb log accessible via shell `expdb` command (already partially implemented)
- [x] Unit test: shell `mem` command prints accurate memory stats

## Related Research

- `reference/os-design-research/System Call - GeeksforGeeks.html`
- `reference/os-design-research/Kernel in Operating System - GeeksforGeeks.html`

## Dependencies

- Depends on: P0-01 buddy allocator (for memory stats)
- Depends on: P0-02 scheduler (for task stats)
- Blocks: device operations, bring-up debugging

## Notes for Implementation

- Simple text files under a virtual `/proc`-like namespace, or shell builtins
- Keep it assembly: parse and format in `kernel/lib/`
- No network telemetry — all data local only
