# #178 (Bugfix) — Duplicate `.equ TCB_TASK_ID` and duplicate `str … #TCB_TASK_ID` in sched.S

## Problem
During ASID integration, duplicate equates and stores were introduced in `kernel/sched/sched.S`:

```
.equ TCB_TASK_ID, 136   // line 43 and line 44 (duplicate)
...
str w3, [x5, #TCB_TASK_ID]   // line 450 and line 453 (duplicate)
...
str w22, [x24, #TCB_TASK_ID]   // line 549 and implicit 550
```

This causes duplicate TCB field definitions and potentially wrong offsets for subsequent TCB fields (TCB_STATE, TCB_STACK, TCB_Q0, etc.), which broke the NEON save area alignment check (`stp q20,q21,[x12,#TCB_Q0+320]` error during build).

## Fix
1. Keep a single `.equ TCB_TASK_ID, 136` and remove the duplicate.
2. Keep only one `str w3, [x5, #TCB_TASK_ID]` in task_create task creation path.
3. Keep only one `str w22, [x24, #TCB_TASK_ID]` in task_create_user path.
4. Keep one `str wzr, [x0, #TCB_TASK_ID]` in sched_init for task 0 only.
5. Re‑run build to verify `TCB_STATE`, `TCB_STACK`, `TCB_Q0` offsets are unchanged.

## Files
- `kernel/sched/sched.S`

## Acceptance
- Build succeeds with `make PLATFORM=mt6795`.
- TCB layout offsets are correct and monotonic (TCB_SIZE = 692).
- Task creation/ID assignment uses `TCB_TASK_ID` only once per path.
