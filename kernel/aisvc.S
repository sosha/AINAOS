// kernel/aisvc.S — AI runtime supervisor task (#56).
//
// The AI runtime is a set of isolated EL0 services, NOT code running
// inside the shell/PID 1. This kernel task (created by start.S next
// to the shell task) owns their lifecycle: it spawns each service at
// boot and respawns it if it crashes, so a crashed model can never
// wedge the phone, the shell, or the input path. The shell/Harness
// only ever *query* services over IPC (SYS_IPC + SHM mailbox); they
// never spawn or wait on them in the boot path.
//
// Services supervised here (each is a detached EL0 task; new AI
// services register their ensure-spawn here as they land):
//   - aiinfer: the resident LLM daemon (user/llm_daemon.S), spawned
//     via llm_launch_daemon (idempotent: returns the live pid, or
//     relaunches if the slot is UNUSED/EXITED).
//   - aimem: the memory & indexing service (user/memsvc.S), spawned
//     via memsvc_launch (same idempotent pattern; its SHM-resident
//     table survives respawn, #142).
//
// In the initfs acceptance image the EL0 init (PID 1) performs the
// same ensure via SYS_AI_START (user/init/init.S); both paths funnel
// into llm_launch_daemon, so supervision semantics match everywhere.

.section .text
.align 4

// ai_supervisor_entry() — kernel task body (never returns).
// Ensures aiinfer is running, logs each (re)spawn, then re-checks
// every ~20 ms (udelay + yield: no timer-IRQ dependence).
.global ai_supervisor_entry
.type ai_supervisor_entry, @function
ai_supervisor_entry:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, #0                    // last known aiinfer pid
    mov x20, #0                    // last known aimem pid
aisvc_loop:
    bl llm_launch_daemon           // idempotent ensure (spawn/respawn)
    cmp x0, #0
    b.le aisvc_mem
    cmp x0, x19
    b.eq aisvc_mem
    mov x19, x0
    adr x0, msg_aisvc_pid
    bl uart_puts
    mov x0, x19
    bl uart_putdec
    adr x0, msg_aisvc_crlf
    bl uart_puts
aisvc_mem:
    bl memsvc_launch               // #142: memory service ensure
    cmp x0, #0
    b.le aisvc_wait
    cmp x0, x20
    b.eq aisvc_wait
    mov x20, x0
    adr x0, msg_aisvc_mem
    bl uart_puts
    mov x0, x20
    bl uart_putdec
    adr x0, msg_aisvc_crlf
    bl uart_puts
aisvc_wait:
    mov x0, #20000                 // 20 ms between ensure checks
    bl udelay
    bl task_yield
    b aisvc_loop

.section .rodata
msg_aisvc_pid:  .asciz "AISVC: aiinfer pid="
msg_aisvc_mem:  .asciz "AISVC: aimem pid="
msg_aisvc_crlf: .asciz "\r\n"
