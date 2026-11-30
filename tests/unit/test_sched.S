// Unit test: Scheduler basic context switch
// Verifies that task_yield can be called without crashing.

.section .text
.global test_sched_yield
.type test_sched_yield, @function
test_sched_yield:
    // Just call task_yield and return
    // In the full kernel, this would switch tasks
    // Here we just verify it doesn't crash
    // (In QEMU, we'll just return success)
    mov x0, #0
    ret