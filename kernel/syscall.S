// kernel/syscall.S — AArch64 system calls for AINAOS.
//
// Issue #51 [P6-01]: the EL0 ABI.
//
// Calling convention (AAPCS64):
//   svc #0
//   x8 = syscall number
//   x0-x5 = arguments, result in x0
//
// A syscall that fails returns -errno in x0:
//   -9  EBADF    bad file descriptor
//   -14 EFAULT   pointer outside the calling task's user address space
//   -38 ENOSYS   unknown syscall
//
// Implemented syscalls:
//   0: exit   (x0 = exit code)
//   1: write  (x0 = fd, x1 = buf, x2 = count) -> x0 = bytes written
//   2: yield  (no arguments)
//   3: peek   (x0 = register/index)             [monitor placeholder]
//   4: poke   (x0 = register/index, x1 = value) [monitor placeholder]
//   5: read   (x0 = fd, x1 = buf, x2 = count) -> x0 = bytes read
//   6: sleep  (x0 = milliseconds)
//   7: getpid     () -> x0 = process/address-space group id
//   8: time       () -> x0 = monotonic nanoseconds since boot
//   9: fb_info    (x0 = out_buf{va,w,h,stride,fmt}) -> 0 / -ENODEV / -EFAULT
//  10: fb_flush   () -> 0
//  11: input_read (x0 = nonblock) -> byte (0..255) / -EAGAIN
//  12: ipc_send   (x0 = dst_pid, x1 = buf, x2 = len) -> bytes / -errno
//  13: ipc_recv   (x0 = out_src_pid_or_0, x1 = buf, x2 = maxlen, x3 = nonblock) -> len / -errno
//  14: shm_map    (x0 = region_id, x1 = size_bytes) -> VA / -EINVAL
//  15: wait       (x0 = pid or -1, x1 = status_ptr_or_0) -> reaped pid / -ECHILD  (#53)
//  16: exec       (x0 = image, x1 = len, x2 = argv0_or_0) -> child pid / -errno   (#53)
//  17: kill       (x0 = pid) -> 0 / -ESRCH / -EPERM                                 (#53)
//  18: mount      (reserved) -> -ENODEV until the AINA-FS syscall surface lands     (#53)
//  19: aina_mount () -> 0 / -errno  (mount AINA-FS from "cache" partition)          (#53)
//  20: aina_open  (x0 = path, x1 = flags) -> fd >= 3 / -errno                        (#53)
//  21: aina_read  (x0 = fd, x1 = buf, x2 = count) -> bytes / -errno                  (#53)
//  22: aina_write (x0 = fd, x1 = buf, x2 = count) -> bytes / -errno                  (#53)
//  23: aina_close (x0 = fd) -> 0 / -EBADF                                            (#53)
//  24: aina_lseek (x0 = fd, x1 = offset, x2 = whence) -> new pos / -errno           (#53)
//  25: aina_fstat (x0 = fd, x1 = out{inode,size,mode,flags}) -> 0 / -errno         (#53)
//  26: aina_unlink(x0 = path) -> 0 / -errno                                         (#53)
//  27: reboot   () -> -EPERM unless PID 1; PSCI SYSTEM_RESET, -EIO if refused    (#53)
//  28: poweroff () -> -EPERM unless PID 1; PSCI SYSTEM_OFF, -EIO if refused      (#53)
//  29: aina_mkdir(x0 = path, x1 = mode) -> 0 / -errno                          (#53)
//  30: aina_rename(x0 = oldpath, x1 = newpath) -> 0 / -errno                  (#53)
//  35: touch_read(x0 = out{type,x,y,seq}, x1 = nonblock) -> 0 / -errno        (#56 windowed apps)
//  36: ai_start   () -> daemon pid / -EPERM unless PID 1 (#56 supervision)
//  38: thread_create(x0=entry, x1=user_stack_top, x2=arg) -> thread id/-errno (#170)
//  39: aina_overlay_mount(x0=lower root inode, x1=upper root inode) -> 0 / -errno

// System call numbers (must match PLAN.md §3.6 and docs/hardware/el0.md)
.equ SYS_EXIT,       0
.equ SYS_WRITE,      1
.equ SYS_YIELD,      2
.equ SYS_PEEK,       3
.equ SYS_POKE,       4
.equ SYS_READ,       5
.equ SYS_SLEEP,      6
.equ SYS_GETPID,     7
.equ SYS_TIME,       8
.equ SYS_FB_INFO,    9
.equ SYS_FB_FLUSH,   10
.equ SYS_INPUT_READ, 11
.equ SYS_IPC_SEND,   12
.equ SYS_IPC_RECV,   13
.equ SYS_SHM_MAP,    14
.equ SYS_WAIT,       15
.equ SYS_EXEC,       16
.equ SYS_KILL,       17
.equ SYS_MOUNT,      18
.equ SYS_AINA_MOUNT, 19
.equ SYS_AINA_OPEN,  20
.equ SYS_AINA_READ,  21
.equ SYS_AINA_WRITE, 22
.equ SYS_AINA_CLOSE, 23
.equ SYS_AINA_LSEEK, 24
.equ SYS_AINA_FSTAT, 25
.equ SYS_AINA_UNLINK, 26
.equ SYS_REBOOT,     27
.equ SYS_POWEROFF,   28
.equ SYS_AINA_MKDIR, 29
.equ SYS_AINA_RENAME, 30
.equ SYS_AINA_READDIR, 31
.equ SYS_AINA_STATFS,  32
.equ SYS_TASK_LIST,    33
.equ SYS_EXPDB_LOG,    34
.equ SYS_TOUCH_READ,   35
.equ SYS_AI_START,     36
.equ SYS_MMAP,         37
.equ SYS_THREAD_CREATE, 38
.equ SYS_AINA_OVERLAY_MOUNT, 39
.equ SYS_AINA_RMDIR, 40
.equ SYS_TEST_EVICT,  63          // EL0_SELFTEST only

.equ EPERM,   -1
.equ ENOENT,  -2
.equ ESRCH,   -3
.equ EIO,     -5
.equ ECHILD,  -10
.equ EBADF,  -9
.equ EAGAIN, -11
.equ ENOMEM, -12
.equ EFAULT, -14
.equ ENODEV, -19
.equ EISDIR, -21
.equ EINVAL, -22
.equ EMFILE, -24
.equ ENOSYS, -38

.equ MAX_TASKS,      8
.equ IPC_SLOTS,      4
.equ IPC_MSG_MAX,    128
.equ IPC_SLOT_SIZE,  136             // src_pid(4), len(4), data[128]

// AINA-FS fd table (#53): process-visible fds start at 3 (0/1/2 are the
// console stdin/stdout/stderr handled by sys_read/sys_write). 16 slots;
// each slot is 32 bytes: valid(4), owner_pid(4), inode(8), pos(8),
// access(4: 0=RDONLY 1=WRONLY 2=RDWR), pad(4).
.equ FS_FD_COUNT,    16
.equ FS_FD_SIZE,     32
.equ FS_FD_BASE,     3
.equ FS_O_RDONLY,    0
.equ FS_O_WRONLY,    1
.equ FS_O_RDWR,      2
.equ FS_O_CREAT,     0x40
.equ FS_O_TRUNC,     0x200

// TCB state values and offsets (from kernel/sched/sched.S, issue #53)
.equ ST_UNUSED, 0
.equ ST_EXITED, 4
.equ TCB_STATE, 140
.equ TCB_PPID,  680
.equ TCB_SIZE,  688

// User virtual window (see kernel/mm/mmu.S).
.equ USER_VA_BASE, 0x0000004000000000
.equ USER_VA_END,  0x0000004000200000

.section .bss
.balign 8
ipc_mailboxes:
    .zero MAX_TASKS * IPC_SLOTS * IPC_SLOT_SIZE
ipc_head:
    .zero MAX_TASKS * 4
ipc_tail:
    .zero MAX_TASKS * 4
ipc_count:
    .zero MAX_TASKS * 4
fs_fd_table:
    .zero FS_FD_COUNT * FS_FD_SIZE

.section .text
.align 4

.global syscall_dispatch
.type syscall_dispatch, @function
syscall_dispatch:
    // Save frame, LR, and callee-saved x19-x24 (syscalls may yield).
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!

    cmp x8, #SYS_EXIT
    b.eq sys_exit
    cmp x8, #SYS_WRITE
    b.eq sys_write
    cmp x8, #SYS_YIELD
    b.eq sys_yield
    cmp x8, #SYS_PEEK
    b.eq sys_peek
    cmp x8, #SYS_POKE
    b.eq sys_poke
    cmp x8, #SYS_READ
    b.eq sys_read
    cmp x8, #SYS_SLEEP
    b.eq sys_sleep
    cmp x8, #SYS_GETPID
    b.eq sys_getpid
    cmp x8, #SYS_TIME
    b.eq sys_time
    cmp x8, #SYS_FB_INFO
    b.eq sys_fb_info
    cmp x8, #SYS_FB_FLUSH
    b.eq sys_fb_flush
    cmp x8, #SYS_INPUT_READ
    b.eq sys_input_read
    cmp x8, #SYS_IPC_SEND
    b.eq sys_ipc_send
    cmp x8, #SYS_IPC_RECV
    b.eq sys_ipc_recv
    cmp x8, #SYS_SHM_MAP
    b.eq sys_shm_map
    cmp x8, #SYS_WAIT
    b.eq sys_wait
    cmp x8, #SYS_EXEC
    b.eq sys_exec
    cmp x8, #SYS_KILL
    b.eq sys_kill
    cmp x8, #SYS_MOUNT
    b.eq sys_mount
    cmp x8, #SYS_AINA_MOUNT
    b.eq sys_aina_mount
    cmp x8, #SYS_AINA_OPEN
    b.eq sys_aina_open
    cmp x8, #SYS_AINA_READ
    b.eq sys_aina_read
    cmp x8, #SYS_AINA_WRITE
    b.eq sys_aina_write
    cmp x8, #SYS_AINA_CLOSE
    b.eq sys_aina_close
    cmp x8, #SYS_AINA_LSEEK
    b.eq sys_aina_lseek
    cmp x8, #SYS_AINA_FSTAT
    b.eq sys_aina_fstat
    cmp x8, #SYS_AINA_UNLINK
    b.eq sys_aina_unlink
    cmp x8, #SYS_REBOOT
    b.eq sys_reboot
    cmp x8, #SYS_POWEROFF
    b.eq sys_poweroff
    cmp x8, #SYS_AINA_MKDIR
    b.eq sys_aina_mkdir
    cmp x8, #SYS_AINA_RENAME
    b.eq sys_aina_rename
    cmp x8, #SYS_AINA_READDIR
    b.eq sys_aina_readdir
    cmp x8, #SYS_AINA_STATFS
    b.eq sys_aina_statfs
    cmp x8, #SYS_TASK_LIST
    b.eq sys_task_list
    cmp x8, #SYS_EXPDB_LOG
    b.eq sys_expdb_log
    cmp x8, #SYS_TOUCH_READ
    b.eq sys_touch_read
    cmp x8, #SYS_AI_START
    b.eq sys_ai_start
    cmp x8, #SYS_MMAP
    b.eq sys_mmap
    cmp x8, #SYS_THREAD_CREATE
    b.eq sys_thread_create
    cmp x8, #SYS_AINA_OVERLAY_MOUNT
    b.eq sys_aina_overlay_mount
    cmp x8, #SYS_AINA_RMDIR
    b.eq sys_aina_rmdir
#ifdef EL0_SELFTEST
    cmp x8, #SYS_TEST_EVICT        // test-only forced page eviction
    b.eq sys_test_evict
#endif

    mov x0, #ENOSYS
    b sys_return

// sys_cstr_ok(x0 = user ptr, x1 = max scan length) -> x0 = 0 if a NUL
// terminator exists within maxlen validated bytes (or maxlen mapped
// bytes with no NUL — expdb truncates), else -EFAULT. Byte-wise
// user_range_ok so a string straddling the user-window end fails
// cleanly instead of faulting the kernel on a direct load (#52 idiom).
sys_cstr_ok:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x0                      // ptr
    mov x20, x1                      // maxlen
    mov x21, #0                      // i (callee-saved: user_range_ok clobbers x9-x13)
1:
    cmp x21, x20
    b.hs 2f                        // cap reached, all mapped: ok
    mov x0, x19
    add x0, x0, x21
    mov x1, #1
    bl user_range_ok
    cbnz x0, 3f                    // preserve -EFAULT in x19 below
    ldrb w10, [x19, x21]
    cbz w10, 2f                    // NUL found within mapped bytes
    add x21, x21, #1
    b 1b
2:
    mov x0, #0
    b 4f
3:
    mov x19, x0                    // -EFAULT from user_range_ok
    mov x0, x19
4:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// expdb_log(level=x0, comp=x1, msg=x2) -> 0 / -errno (#108)
// Best-effort persistent structured log for EL0 callers. Both strings
// are validated byte-wise up to the record field caps (comp 32, msg
// 448) before expdb_log_str dereferences them; the level is clamped
// to the known range 0..4 (decoder level names).
sys_expdb_log:
    mov x19, x0                      // level
    mov x20, x1                      // comp ptr
    mov x21, x2                      // msg ptr
    cmp x19, #4
    b.ls 1f
    mov x19, #3                      // unknown level -> INFO
1:
    mov x0, x20
    mov x1, #32                    // EXPDB_COMP_MAX
    bl sys_cstr_ok
    cbnz x0, sys_return            // -EFAULT
    mov x0, x21
    mov x1, #448                   // EXPDB_MSG_MAX
    bl sys_cstr_ok
    cbnz x0, sys_return            // -EFAULT
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl expdb_log_str               // 0 ok / -ENODEV if ring not init
    b sys_return

// exit(x0 = exit code) — mark the current task EXITED and yield away.
sys_exit:
    mov x19, x0                      // user exit code
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x0, [x9, x10, lsl #3]
    mov x1, x19                      // task_exit(id=x0, code=x1) (#53)
    bl task_exit
    bl task_yield
    b .                              // an EXITED task is never resumed

// write(fd=x0, buf=x1, count=x2) -> x0 = bytes written
sys_write:
    cmp x0, #1
    b.eq 1f
    cmp x0, #2                       // stderr is the same UART
    b.ne sys_bad_fd
1:
    mov x19, x1                      // buf
    mov x20, x2                      // count
    mov x21, #0                      // bytes written

    mov x0, x1
    mov x1, x2
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT

    cbz x20, write_done
write_loop:
    ldrb w1, [x19], #1
    cbz w1, write_done               // keep the legacy NUL-terminated stop
    bl uart_putc                     // clobbers x0/x2/x4
    add x21, x21, #1
    sub x20, x20, #1
    cbnz x20, write_loop

write_done:
    mov x0, x21
    b sys_return

// read(fd=x0, buf=x1, count=x2) -> x0 = bytes read
// Blocking, byte at a time. Used by the shell/init later; the EL0 test does not
// call it, so an empty serial input simply spins.
sys_read:
    cbnz x0, sys_bad_fd              // only fd 0 (stdin) is readable

    mov x19, x1                      // buf
    mov x20, x2                      // count
    mov x21, #0                      // bytes read

    mov x0, x1
    mov x1, x2
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT

    cbz x20, read_done
read_wait:
    bl uart_getc_nb
    cmn w0, #1
    b.ne 1f                          // got a byte
    bl task_yield                    // yield CPU while waiting (#112)
    b read_wait
1:
    strb w0, [x19], #1
    add x21, x21, #1
    sub x20, x20, #1
    cbnz x20, read_wait

read_done:
    mov x0, x21
    b sys_return

// yield()
sys_yield:
    bl task_yield
    mov x0, #0
    b sys_return

// sleep(ms=x0)
sys_sleep:
    bl task_sleep
    mov x0, #0
    b sys_return

// thread_create(entry=x0, user_stack_top=x1, arg=x2) -> tid / -errno.
// Entry and stack are validated against the caller's mapped user windows.
sys_thread_create:
    mov x19, x0
    mov x20, x1
    mov x21, x2
    tst x19, #3
    b.ne sys_inval
    mov x0, x19
    mov x1, #4
    bl user_range_ok
    cbnz x0, sys_return
    cbz x20, sys_inval
    tst x20, #15
    b.ne sys_inval
    sub x0, x20, #1
    mov x1, #1
    bl user_range_ok
    cbnz x0, sys_return
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl thread_create_user
    b sys_return

// getpid() -> process/address-space group id (same for sibling threads)
sys_getpid:
    bl sched_current_group
    b sys_return

// time() -> monotonic nanoseconds
sys_time:
    bl timer_uptime_ns
    b sys_return

// peek(x0 = register/index) -> placeholder
sys_peek:
    mov x0, #0
    b sys_return

// poke(x0 = register/index, x1 = value) -> placeholder
sys_poke:
    mov x0, #1
    b sys_return

// fb_info(x0 = out_buf{u64 va, u32 w, u32 h, u32 stride, u32 fmt}) -> 0 / -ENODEV / -EFAULT
sys_fb_info:
    mov x19, x0
    mov x1, #24
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT

    // Windowed app (#56): map the compositor surface + window geometry
    // instead of the shared framebuffer when the caller owns the window.
    bl sched_current_group
    mov x1, x0
    mov x0, x19
    bl win_fb_info                   // x0 = 0 ok / 1 not-owner / -ENODEV
    cmp x0, #1
    b.ne sys_return

    bl sched_current_group
    bl user_map_fb
    mov x20, x0                      // mapped user VA (0 if no FB)
    mov x0, #0
    bl fb_info                       // x1=w, x2=h, x3=stride
    str x20, [x19, #0]
    str w1,  [x19, #8]
    str w2,  [x19, #12]
    str w3,  [x19, #16]
    mov w4, #1                       // fmt = RGBA8888 (0xAABBGGRR)
    str w4,  [x19, #20]
    mov x0, #0
    cbnz x20, sys_return
    mov x0, #ENODEV
    b sys_return

// fb_flush() -> 0. Windowed apps composite their surface into the
// frontbuffer first (kernel/win.S), then the usual cache-clean +
// scanout trigger runs for everyone.
sys_fb_flush:
    bl win_flush_current
    bl fb_flush
    mov x0, #0
    b sys_return

// touch_read(x0 = out{type,x,y,seq}, x1 = nonblock) -> 0 / -errno (#56).
// Owner-only; implementation (queue + blocking yield loop) in win.S.
sys_touch_read:
    bl win_touch_read
    b sys_return

// ai_start() -> daemon pid / -EPERM (#56): PID 1 (init) owns the AI
// runtime lifecycle. Spawns (or returns) the resident EL0 LLM daemon
// via llm_launch_daemon; init supervises + respawns it on exit. The
// shell never spawns it -- queries resolve the running pid instead.
sys_ai_start:
    bl sched_current_group
    cmp x0, #1
    b.ne 1f
    bl llm_launch_daemon
    cmp x0, #0
    b.le sys_return                  // -1: spawn failed, passthrough
    // Detach (ppid = 0): init supervises by ensuring liveness each
    // loop (SYS_AI_START is idempotent), NOT via waitpid -- an
    // immortal daemon child would block init's SYS_WAIT(-1) drain.
    stp x19, xzr, [sp, #-16]!
    mov x19, x0
    adrp x9, g_tcb_array
    add x9, x9, :lo12:g_tcb_array
    mov x10, #688                    // TCB_SIZE (sched.S)
    mul x10, x19, x10
    add x9, x9, x10
    str wzr, [x9, #680]              // TCB_PPID = 0
    mov x0, x19
    ldp x19, xzr, [sp], #16
    b sys_return
1:
    mov x0, #EPERM
    b sys_return

// sys_mmap(va=x0, flags=x1, fd=x2, len=x3) -> mapped VA / -errno (#178)
//   Creates a VMA and maps pages via page_table_walk/user_map_page. Lazy
//   demand paging is performed by el0_fault -> page_in on first access.
//   Builds without PLATFORM_MT6795/AFS_SELFTEST return -ENODEV.
sys_mmap:
    mov x19, x0                      // va
    mov x22, x3                      // len
// Validate: va must be within USER_MMAP_BASE..USER_MMAP_END
    bl sched_current_group
    mov x9, x0                       // address-space group id
    mov x25, x9                      // save task id in callee-saved x25
    cbz x22, sys_mm_inval
    tst x19, #0xFFF
    b.ne sys_mm_inval
    tst x22, #0xFFF
    b.ne sys_mm_inval
    // Anonymous mappings only for now; file-backed mmap is not implemented.
    cbnz x2, sys_mm_inval

    // Validate the complete non-wrapping range inside USER_MMAP_BASE..END.
    movz x10, #0x4000, lsl #16
    movk x10, #0x0040, lsl #32
    cmp x19, x10
    b.lo sys_mm_inval
    adds x23, x19, x22
    b.cs sys_mm_inval
    movz x10, #0x0080, lsl #32
    cmp x23, x10
    b.hi sys_mm_inval

    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x9, [x9, x10, lsl #3]        // current task id
    cbz x22, sys_mm_inval
    tst x19, #0xFFF
    b.ne sys_mm_inval
    tst x22, #0xFFF
    b.ne sys_mm_inval
    // Anonymous mappings only for now; file-backed mmap is not implemented.
    cbnz x2, sys_mm_inval

    // Validate the complete non-wrapping range inside USER_MMAP_BASE..END.
    movz x10, #0x4000, lsl #16
    movk x10, #0x0040, lsl #32
    cmp x19, x10
    b.lo sys_mm_inval
    adds x23, x19, x22
    b.cs sys_mm_inval
    movz x10, #0x0080, lsl #32
    cmp x23, x10
    b.hi sys_mm_inval

    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x9, [x9, x10, lsl #3]        // current task id
    cbz x9, sys_mm_inval             // kernel task cannot mmap
    cmp x9, #8
    b.hs sys_mm_inval
    mov x24, x9                      // task id
    adrp x9, g_user_vma_base
    add x9, x9, :lo12:g_user_vma_base
    ldr x10, [x9, x24, lsl #3]
    cbnz x10, sys_mm_inval           // one anonymous VMA per task for now
    str x19, [x9, x24, lsl #3]
    adrp x9, g_user_vma_length
    add x9, x9, :lo12:g_user_vma_length
    str x22, [x9, x24, lsl #3]
    mov x0, x19
    b sys_return
sys_mm_inval:
    mov x0, #EINVAL
    b sys_return

#ifdef EL0_SELFTEST
// Test-only syscall: evict the calling task's mapping at VA x0.
sys_test_evict:
    mov x19, x0
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x20, [x9, x10, lsl #3]
    adrp x21, mm_page_frames
    add x21, x21, :lo12:mm_page_frames
    mov x22, #0
1:
    cmp x22, #0x6000
    b.hs 3f
    mov x9, #40
    madd x10, x22, x9, x21
    ldr w11, [x10, #28]
    cmp w11, w20
    b.ne 2f
    ldr x11, [x10, #32]
    cmp x11, x19
    b.ne 2f
    mov x0, x22
    bl page_out
    cbz x0, 3f
    mov x0, #0
    b sys_return
2:  add x22, x22, #1
    b 1b
3:  mov x0, #ENOMEM
    b sys_return
#endif

// input_read(x0 = nonblock) -> byte (0..255) or -EAGAIN
sys_input_read:
    mov x19, x0
1:
    bl uart_getc_nb
    cmn w0, #1
    b.ne sys_return                  // byte in w0 (0..255)
    cbnz x19, 2f
    bl task_yield
    b 1b
2:
    mov x0, #EAGAIN
    b sys_return

// ipc_post_msg(x0 = dst_pid, x1 = src_pid, x2 = buf, x3 = len) -> len or -errno.
// Shared kernel helper used by both sys_ipc_send (EL0) and kernel harnesses.
.global ipc_post_msg
.type ipc_post_msg, @function
ipc_post_msg:
    cbz x0, 91f
    cmp x0, #MAX_TASKS
    b.hs 91f
    cmp x3, #IPC_MSG_MAX
    b.hi 91f

    adrp x9, ipc_count
    add x9, x9, :lo12:ipc_count
    ldr w10, [x9, x0, lsl #2]
    cmp w10, #IPC_SLOTS
    b.hs 92f                         // mailbox full

    adrp x11, ipc_tail
    add x11, x11, :lo12:ipc_tail
    ldr w12, [x11, x0, lsl #2]       // tail 0..3

    lsl x13, x0, #2
    add x13, x13, x12
    mov x14, #IPC_SLOT_SIZE
    mul x13, x13, x14
    adrp x15, ipc_mailboxes
    add x15, x15, :lo12:ipc_mailboxes
    add x15, x15, x13                // slot_ptr

    str w1, [x15, #0]                // src_pid
    str w3, [x15, #4]                // len
    add x14, x15, #8
    mov x13, #0
1:
    cmp x13, x3
    b.hs 2f
    ldrb w4, [x2, x13]
    strb w4, [x14, x13]
    add x13, x13, #1
    b 1b
2:
    add w12, w12, #1
    and w12, w12, #(IPC_SLOTS - 1)
    str w12, [x11, x0, lsl #2]
    add w10, w10, #1
    str w10, [x9, x0, lsl #2]
    mov x0, x3
    ret
91:
    mov x0, #EINVAL
    ret
92:
    mov x0, #EAGAIN
    ret

// ipc_send(x0 = dst_pid, x1 = buf, x2 = len) -> bytes_sent or -errno
sys_ipc_send:
    cbz x0, sys_inval
    cmp x0, #MAX_TASKS
    b.hs sys_inval
    cmp x2, #IPC_MSG_MAX
    b.hi sys_inval
    mov x19, x0                      // dst_pid
    mov x20, x1                      // user buf
    mov x21, x2                      // len

    mov x0, x20
    mov x1, x21
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT

    bl sched_current_group
    mov x1, x0                      // shared process/mailbox id
    mov x0, x19
    mov x2, x20
    mov x3, x21
    bl ipc_post_msg
    b sys_return

// ipc_recv(x0 = out_src_pid_or_0, x1 = buf, x2 = maxlen, x3 = nonblock) -> len or -errno
sys_ipc_recv:
    mov x19, x0                      // out_src_pid_or_0
    mov x20, x1                      // user buf
    mov x21, x2                      // maxlen
    mov x22, x3                      // nonblock

    mov x0, x20
    mov x1, x21
    bl user_range_ok
    cbnz x0, sys_return
    cbz x19, 1f
    mov x0, x19
    mov x1, #4
    bl user_range_ok
    cbnz x0, sys_return
1:
    bl sched_current_group
    mov x23, x0                      // shared process/mailbox id
    adrp x24, ipc_count
    add x24, x24, :lo12:ipc_count
recv_wait:
    ldr w9, [x24, x23, lsl #2]
    cbnz w9, recv_pop
    cbnz x22, sys_again
    mov x0, #1                       // block briefly; don't monopolize by priority
    bl task_sleep
    b recv_wait
recv_pop:
    adrp x10, ipc_head
    add x10, x10, :lo12:ipc_head
    ldr w11, [x10, x23, lsl #2]      // head slot 0..3

    lsl x12, x23, #2
    add x12, x12, x11
    mov x13, #IPC_SLOT_SIZE
    mul x12, x12, x13
    adrp x14, ipc_mailboxes
    add x14, x14, :lo12:ipc_mailboxes
    add x14, x14, x12                // slot_ptr

    ldr w12, [x14, #0]               // src_pid
    ldr w13, [x14, #4]               // msg_len
    cmp x13, x21
    csel x15, x13, x21, lo           // copy_len = min(msg_len, maxlen)

    add x14, x14, #8
    mov x0, #0
2:
    cmp x0, x15
    b.hs 3f
    ldrb w1, [x14, x0]
    strb w1, [x20, x0]
    add x0, x0, #1
    b 2b
3:
    cbz x19, 4f
    str w12, [x19]                   // write *out_src_pid
4:
    add w11, w11, #1
    and w11, w11, #(IPC_SLOTS - 1)
    str w11, [x10, x23, lsl #2]
    sub w9, w9, #1
    str w9, [x24, x23, lsl #2]

    mov x0, x15                      // return copied byte length
    b sys_return

// shm_map(x0 = region_id, x1 = size_bytes) -> user VA or -EINVAL
sys_shm_map:
    mov x19, x0                      // region_id
    mov x20, x1                      // size_bytes
    cbz x20, sys_inval
    movz x9, #0x0100, lsl #16        // 16 MiB window max
    cmp x20, x9
    b.hi sys_inval
    bl sched_current_group
    mov x21, x0                      // address-space group id
    cbz x21, sys_inval
    cbnz x19, shm_region_other
    // region 0: buddy-backed private >2MB slab (#168)
    mov x0, x21
    bl user_unmap_big                // free any previous slab first
    movz x21, #0x20, lsl #16         // 2 MiB
    sub x22, x21, #1                 // 0x1FFFFF
    add x9, x20, x22
    lsr x9, x9, #21                  // nblocks = ceil(size/2MiB)
    lsl x22, x9, #21                 // alloc_size, multiple of 2 MiB
    mov x0, x22
    bl buddy_alloc
    cbz x0, sys_inval
    mov x23, x0                      // buddy PA
    bl sched_current_group
    mov x1, #0                       // region 0
    mov x2, x23                      // buddy-backed PA
    mov x3, x22                      // size
    bl user_map_shm
    cbz x0, shm_big_fail
    b sys_return
shm_big_fail:
    mov x0, x23
    bl buddy_free
    b sys_inval
shm_region_other:
    cmp x19, #1
    b.ne sys_inval
    bl sched_current_group
    mov x1, #1                       // region 1 shared window
    movz x2, #0x5800, lsl #16        // USER_SHM_PA 0x58000000
    mov x3, x20
    bl user_map_shm
    cbz x0, sys_inval
    b sys_return

// wait(pid=x0 (-1 = any child), status_ptr=x1 or 0) -> reaped pid / -errno (#53)
// Blocks (yield loop, like sys_read) until a matching child is EXITED, then
// reaps it via task_reap and optionally stores its exit status as a 32-bit
// int at *status_ptr. -ECHILD when pid is not (or is no longer) our child,
// or -1 with no children at all. Orphans adopted by PID 1 have ppid = 1, so
// init's wait(-1) reaps them too (issue #53 acceptance: no orphan buildup).
sys_wait:
    mov x19, x1                      // status_ptr
    mov x22, x0                      // wanted pid
    cbz x19, 1f
    mov x0, x19
    mov x1, #4
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT
1:
    adrp x20, g_current_task
    add x20, x20, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x20, [x20, x10, lsl #3]                   // x20 = current pid (the parent)
    cmn x22, #1
    b.eq wait_loop                   // -1: any child
    cmp x22, #1
    b.lt sys_inval                   // pid 0 / other negatives: -EINVAL
    cmp x22, #MAX_TASKS
    b.ge sys_inval
    // Specific pid: must currently be our child.
    adrp x23, g_tcb_array
    add x23, x23, :lo12:g_tcb_array
    mov x9, #TCB_SIZE
    mul x9, x22, x9
    add x23, x23, x9                 // x23 = target TCB
    ldr w9, [x23, #TCB_STATE]
    cbz w9, sys_echild               // UNUSED: not a (live) child
    ldr w9, [x23, #TCB_PPID]
    cmp w9, w20
    b.ne sys_echild                  // not our child
wait_loop:
    cmn x22, #1
    b.eq wait_any_scan
    // Specific pid: EXITED yet?
    adrp x23, g_tcb_array
    add x23, x23, :lo12:g_tcb_array
    mov x9, #TCB_SIZE
    mul x9, x22, x9
    add x23, x23, x9
    ldr w9, [x23, #TCB_STATE]
    cmp w9, #ST_EXITED
    b.eq wait_reap                   // x22 = pid to reap
    cbz w9, sys_echild               // slot reclaimed underneath us
    bl task_yield
    b wait_loop
wait_any_scan:
    // x24 = first EXITED child found (0 = none), x21 = any-child flag.
    mov x24, #0
    mov x21, #0
    adrp x23, g_tcb_array
    add x23, x23, :lo12:g_tcb_array
    mov x9, #0                       // i
1:
    cmp x9, #MAX_TASKS
    b.ge 3f
    mov x10, #TCB_SIZE
    mul x11, x9, x10
    add x11, x23, x11
    ldr w12, [x11, #TCB_STATE]
    cbz w12, 2f                      // UNUSED
    ldr w13, [x11, #TCB_PPID]
    cmp w13, w20
    b.ne 2f                          // not our child
    mov x21, #1                      // has a child
    cmp w12, #ST_EXITED
    b.ne 2f
    cbnz x24, 2f                     // first EXITED child wins
    mov x24, x9
2:
    add x9, x9, #1
    b 1b
3:
    cbnz x24, wait_reap_any
    cbz x21, sys_echild              // no children at all
    bl task_yield
    b wait_any_scan
wait_reap_any:
    mov x22, x24                     // pid to reap
wait_reap:
    mov x0, x22
    bl task_reap                     // x0 = exit status
    mov x23, x0
    cbz x19, 1f
    str w23, [x19]                   // *status_ptr = exit status
1:
    mov x0, x22                      // return the reaped pid
    b sys_return

// exec(image=x0, len=x1, argv0=x2 or 0) -> child pid / -errno (#53)
// Validates the user image (and argv0 string) before handing the pointers to
// flat_exec: the syscall runs on the caller's TTBR0, so user VAs are directly
// readable at EL1, and flat_exec only dereferences them after these checks.
// Kernel stack is auto-allocated by task_create_user (x2 = 0); the child's
// ppid is set to the caller there, which is what makes init (PID 1) the
// parent of everything it spawns.
sys_exec:
    mov x19, x0                      // image
    mov x20, x1                      // len
    mov x21, x2                      // argv0
    mov x0, x19
    mov x1, x20
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT
    cbz x21, 3f
    // argv0: validate [ptr, NUL) byte-wise (1-byte ranges), capped at 256
    // bytes, so a string straddling the window end fails with -EFAULT
    // instead of faulting the kernel on a direct load.
    mov x22, #0                      // i
1:
    cmp x22, #256
    b.hs 2f                          // no NUL within 256 bytes
    mov x0, x21
    add x0, x0, x22
    mov x1, #1
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT
    ldrb w9, [x21, x22]
    cbz w9, 3f                       // NUL found: fully inside the window
    add x22, x22, #1
    b 1b
2:
    mov x0, #EINVAL
    b sys_return
3:
    mov x0, x19
    mov x1, x20
    mov x2, #0                       // auto-allocated kernel stack
    mov x3, x21
    bl flat_exec
    b sys_return                     // pid > 0, or a negative errno from flat_exec

// kill(pid=x0) -> 0 / -ESRCH / -EPERM / -EINVAL (#53)
// Only the parent (or PID 1, or the task itself) may kill. Self-kill behaves
// like exit(137) and never returns; killing others goes through task_kill
// (status 137) so the dying task's children are reparented to PID 1.
sys_kill:
    mov x19, x0                      // target pid
    cmp x19, #1
    b.lt sys_inval                   // 0 / negatives (no process groups yet)
    cmp x19, #MAX_TASKS
    b.ge sys_inval
    adrp x20, g_current_task
    add x20, x20, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x20, [x20, x10, lsl #3]                   // x20 = current pid
    cmp x19, x20
    b.ne 1f
    mov x0, x19
    mov x1, #137                     // self-kill == exit(137)
    bl task_exit
    bl task_yield
    b .                              // unreachable: an EXITED task is not run
1:
    adrp x21, g_tcb_array
    add x21, x21, :lo12:g_tcb_array
    mov x9, #TCB_SIZE
    mul x9, x19, x9
    add x21, x21, x9
    ldr w9, [x21, #TCB_STATE]
    cbz w9, sys_esrch                // UNUSED
    cmp w9, #ST_EXITED
    b.eq sys_esrch                   // already a zombie: nothing to kill
    cmp x20, #1
    b.eq 2f                          // PID 1 supervises everything
    ldr w9, [x21, #TCB_PPID]
    cmp w9, w20
    b.ne sys_eperm
2:
    mov x0, x19
    bl task_kill                     // 0 ok / -1 vanished under us
    cmn x0, #1
    b.ne sys_return                  // 0
    mov x0, #ESRCH
    b sys_return

// reboot() / poweroff() -> -EPERM unless PID 1 (#53 shutdown IPC path).
// Only init may reset/power off the machine. Services ask via IPC (12) and
// init calls these after polling its mailbox (see user/init/init.S); the EL0
// shell has no direct PSCI access. On success the PSCI call never returns
// (system reset / off); if the firmware refuses (e.g. a bare LK payload with
// no PSCI), the handler tries the TOPRGU watchdog fallback (#48); on
// hardware that resets and never returns. If even that fails to reset
// (mock build), it returns -EIO so init can log and keep supervising.
// Conduit mirrors the SMP CPU_ON path in smp.S: SMC to EL3 on MT6795
// (LK hands over at EL1NS), HVC under QEMU (SMC is UNDEFINED when the
// guest runs without EL3). Function IDs match the EL1 shell's
// do_reboot/do_poweroff.
sys_reboot:
    bl sched_current_group
    mov x9, x0
    cmp w9, #1
    b.ne sys_eperm                  // only PID 1 (init) may reboot
    movz x0, #0x0009
    movk x0, #0x8400, lsl #16       // PSCI SYSTEM_RESET (0x84000009)
#ifdef UART_MT6795
    smc #0
#else
    hvc #0
#endif
    bl platform_reset_fallback
    // RESET_HAL_TEST (mock build): the fallback returned without a
    // reset; report -EIO so init can log and keep supervising.
    mov x0, #EIO                    // PSCI refused and no fallback reset
    b sys_return

sys_poweroff:
    bl sched_current_group
    mov x9, x0
    cmp w9, #1
    b.ne sys_eperm                  // only PID 1 (init) may power off
    movz x0, #0x0008
    movk x0, #0x8400, lsl #16       // PSCI SYSTEM_OFF (0x84000008)
#ifdef UART_MT6795
    smc #0
#else
    hvc #0
#endif
    bl platform_poweroff_fallback   // PMIC RTC BBPU pull-low (#48)
    // RESET_HAL_TEST (mock build): the fallback returned without a
    // power-off; report -EIO so init can log and keep supervising.
    mov x0, #EIO                    // PSCI refused and no fallback reset
    b sys_return

// mount(...) -> -ENODEV (#53): reserved number. The AINA-FS syscall surface
// (mount/open/read/write) lands with the FS slice; init probes this at
// startup so its log reports the FS state honestly on every boot.
sys_mount:
    mov x0, #ENODEV
    b sys_return

// aina_mount() -> 0 / -errno (#53 FS surface).
// Mounts the AINA-FS filesystem from the "cache" GPT partition.
// Only PID 1 (init) may call this. Idempotent: if already mounted, returns 0.
// Steps: ensure MMC+GPT ready, look up partition range, call afs_mount.
// Returns -ENODEV on builds without ainafs.S linked (plain QEMU).
sys_aina_mount:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    // (real handler: ainafs.S is linked in these builds)
    // Only PID 1 may mount (supervision policy).
    bl sched_current_group
    mov x19, x0
    cmp x19, #1
    b.ne sys_eperm                 // only init can mount

    // Already mounted? Return success (idempotent).
    adrp x20, g_fs_mounted
    add x20, x20, :lo12:g_fs_mounted
    ldr x20, [x20]
    cbnz x20, aina_mount_ok

    // Ensure MMC is initialized.
    bl mmc_init
    cmp x0, #0
    b.lt sys_return                // propagate -errno from mmc_init

    // Ensure GPT is parsed.
    bl gpt_init
    cmp x0, #0
    b.lt sys_return                // propagate -errno from gpt_init

    // Look up "cache" partition (AINA-FS lives here on MT6795).
    adr x0, aina_part_cache
    mov x1, #5                     // strlen("cache")
    bl gpt_partition_range
    cmp x0, #0
    b.lt sys_return                // ENOENT/EINVAL from GPT layer
    mov x19, x0                    // first_lba (sectors)
    mov x20, x1                    // last_lba (sectors, inclusive)

    // Compute block count in sectors for afs_mount's second arg.
    sub x21, x20, x19
    add x21, x21, #1               // block_count = last - first + 1

    // Mount AINA-FS: afs_mount(partition_lba_sectors, partition_blocks_unused)
    mov x0, x19
    mov x1, x21
    bl afs_mount
    cbnz x0, sys_return
    mov x0, #0
    bl afs_swap_init                // swap is optional; mount stays successful
    mov x0, #0
    b sys_return

aina_mount_ok:
    mov x0, #0
    b sys_return
#else
    mov x0, #ENODEV
    b sys_return
#endif

// aina_overlay_mount(lower_root_inode=x0, upper_root_inode=x1) -> 0 / -errno.
// PID 1 configures an AINA-FS root overlay; root-level writes use copy-up.
// Returns -ENODEV on builds without ainafs.S linked (plain QEMU).
sys_aina_overlay_mount:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    adrp x9, g_current_task
    add x9, x9, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x9, [x9, x10, lsl #3]
    cmp x9, #1
    b.ne sys_eperm
    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    ldar x9, [x9]
    cbnz x9, 1f
    mov x0, #ENODEV
    b sys_return
1:
    bl afs_overlay_mount
    b sys_return
#else
    mov x0, #ENODEV
    b sys_return
#endif

// ---- AINA-FS file syscalls (#53): open/read/write/close --------------------
// fd table slots are owner-checked (fs_fd_lookup) and carry the file
// position. Paths are copied to a kernel buffer first (byte-wise range
// validation like sys_exec's argv0), then walked component by component
// from the root inode with afs_lookup; "." components are skipped and a
// missing final component is created when FS_O_CREAT is set. Buffers for
// read/write go straight to afs_read_file/afs_write_file: the syscall
// runs on the caller's TTBR0, so the validated user buffer is directly
// addressable (the same pattern sys_read/sys_write use for the console).
// Builds without ainafs.S linked return -ENODEV.

// fs_fd_lookup(x0 = fd) -> x0 = slot ptr, or -EBADF (bad fd / wrong owner).
// Clobbers x9-x13 only; preserves x19-x24.
fs_fd_lookup:
    sub x9, x0, #FS_FD_BASE
    cmp x9, #FS_FD_COUNT
    b.hs fd_lookup_bad
    adrp x10, fs_fd_table
    add x10, x10, :lo12:fs_fd_table
    mov x11, #FS_FD_SIZE
    mul x12, x9, x11
    add x10, x10, x12                // slot ptr
    ldr w11, [x10, #0]
    cbz w11, fd_lookup_bad
    adrp x12, g_current_task
    add x12, x12, :lo12:g_current_task
    mrs x13, mpidr_el1
    and x13, x13, #0xff
    ldr x12, [x12, x13, lsl #3]      // current TID
    adrp x13, g_task_group_id
    add x13, x13, :lo12:g_task_group_id
    ldr x12, [x13, x12, lsl #3]      // shared fd owner id
    ldr w11, [x10, #4]               // owner pid
    cmp w11, w12
    b.ne fd_lookup_bad
    mov x0, x10
    ret
fd_lookup_bad:
    mov x0, #EBADF
    ret

// aina_open(path=x0, flags=x1) -> fd (>=3) / -errno (#53)
// flags: access mode in bits 0-1 (0=RDONLY 1=WRONLY 2=RDWR), FS_O_CREAT
// creates a missing final component, FS_O_TRUNC zeroes size on an
// existing file opened for writing. Directories -> -EISDIR.
sys_aina_open:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    mov x19, x1                      // flags
    mov x24, x0                      // user path ptr (temp)
    sub sp, sp, #304                 // path (256), parent, overlay result
    mov x20, sp                      // buf
    and x9, x19, #3                  // access mode must be 0..2
    cmp x9, #3
    b.ne fs_open_acc_ok
    mov x0, #EINVAL
    b fs_open_out
fs_open_acc_ok:
    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    ldr x9, [x9]
    cbnz x9, fs_open_mounted
    mov x0, #ENODEV
    b fs_open_out
fs_open_mounted:
    mov x21, #0                      // i / path len
fs_open_copy:
    cmp x21, #256
    b.hs fs_open_toolong
    mov x0, x24
    add x0, x0, x21
    mov x1, #1
    bl user_range_ok
    cbnz x0, fs_open_out             // -EFAULT
    ldrb w9, [x24, x21]
    cbz w9, fs_open_copied
    strb w9, [x20, x21]
    add x21, x21, #1
    b fs_open_copy
fs_open_toolong:
    mov x0, #EINVAL
    b fs_open_out
fs_open_enoent:
    mov x0, #ENOENT
    b fs_open_out
fs_open_copied:
    cbz x21, fs_open_enoent          // empty path
    strb wzr, [x20, x21]
    // x21 = path len, x20 = buf, x19 = flags, x22 = dir inode, x23 = cursor
    adrp x9, g_fs_root_inode
    add x9, x9, :lo12:g_fs_root_inode
    ldr x22, [x9]
    cbnz x22, fs_resolve_start
    mov x22, #2                      // mkfs root is always inode 2
fs_resolve_start:
    mov x25, #0                      // overlay lower parent, if mounted
    mov x26, #0                      // overlay upper parent, if mounted
    adrp x9, g_ovl_mounted
    add x9, x9, :lo12:g_ovl_mounted
    ldar x9, [x9]
    cbz x9, fs_resolve_cursor
    adrp x9, g_ovl_lower_root
    add x9, x9, :lo12:g_ovl_lower_root
    ldr x25, [x9]
    adrp x9, g_ovl_upper_root
    add x9, x9, :lo12:g_ovl_upper_root
    ldr x26, [x9]
    mov x22, x25
fs_resolve_cursor:
    mov x23, #0
fs_resolve_loop:
    cmp x23, x21
    b.hs fs_resolve_done             // no more components: inode = x22
    ldrb w9, [x20, x23]
    cmp w9, #0x2F
    b.ne fs_comp_start
    add x23, x23, #1
    b fs_resolve_loop
fs_comp_start:
    mov x24, x23                     // component start
    mov x9, x24                      // scan to component end
fs_scan1:
    cmp x9, x21
    b.hs fs_comp_scanned
    ldrb w10, [x20, x9]
    cmp w10, #0x2F
    b.eq fs_comp_scanned
    add x9, x9, #1
    b fs_scan1
fs_comp_scanned:
    sub x10, x9, x24                 // component length
    cmp x10, #1
    b.ne fs_lookup_comp
    ldrb w10, [x20, x24]
    cmp w10, #0x2E
    b.ne fs_lookup_comp
    mov x23, x9                      // "." component: stay in this dir
    b fs_resolve_loop
fs_lookup_comp:
    str x22, [x20, #256]             // parent dir (for FS_O_CREAT)
    adrp x11, g_ovl_mounted
    add x11, x11, :lo12:g_ovl_mounted
    ldar x11, [x11]
    cbz x11, fs_lookup_plain
    mov x27, x9                      // component end
    sub x28, x27, x24                // component length
    str x26, [x20, #296]             // paired upper parent across helper calls
    mov x0, x20
    add x0, x0, x24
    mov x1, x26                      // upper parent
    mov x2, x0                       // component name
    mov x3, x28
    mov x0, x25                      // lower parent
    add x4, x20, #264                // {visible, origin, lower, upper}
    bl afs_overlay_lookup_at
    cbnz x0, fs_overlay_lookup_error
    ldr x22, [x20, #264]
    ldr w11, [x20, #272]
    ldr x12, [x20, #280]             // corresponding lower child
    ldr x13, [x20, #288]             // corresponding upper child
    mov x9, x27
fs_overlay_final_scan:
    cmp x27, x21
    b.hs fs_overlay_maybe_copyup
    ldrb w14, [x20, x27]
    cmp w14, #0x2F
    b.ne fs_overlay_final_scan_end
    add x27, x27, #1
    b fs_overlay_final_scan
fs_overlay_final_scan_end:
    // Intermediate directories retain paired lower/upper parents.
    cmp x27, x21
    b.lo fs_overlay_intermediate
    cbz w11, fs_overlay_found         // upper hit
    b fs_overlay_maybe_copyup
fs_overlay_intermediate:
    mov x25, x12
    cbnz x13, fs_overlay_have_upper_dir
    mov x26, #0
    cbz x12, fs_overlay_found
    and x14, x19, #3
    cbz x14, fs_overlay_found         // read-only traversal needs no upper dir
    and x14, x19, #FS_O_CREAT
    cbz x14, fs_overlay_found
    cbz x25, fs_overlay_found
    ldr x1, [x20, #296]
    cbz x1, fs_overlay_ensure_fail
    mov x0, x25
    mov x2, x20
    add x2, x2, x24
    mov x3, x28
    bl afs_overlay_ensure_dir_at
    cmp x0, #0
    b.lt fs_open_out
    mov x13, x0
    b fs_overlay_have_upper_dir
fs_overlay_ensure_fail:
    mov x0, #-30                     // upper counterpart unavailable
    b fs_open_out
fs_overlay_have_upper_dir:
    mov x26, x13
fs_overlay_found:
    mov x0, x22
    b fs_lookup_found
fs_overlay_maybe_copyup:
    and x14, x19, #3
    cbz x14, fs_overlay_found        // read-only open stays on lower inode
    cbz x26, fs_overlay_ensure_fail
    mov x0, x12
    mov x1, x26
    mov x2, x20
    add x2, x2, x24
    mov x3, x28
    bl afs_overlay_copy_up_at
    cmp x0, #0
    b.lt fs_open_out
    mov x22, x0
    b fs_lookup_found
fs_overlay_lookup_error:
    cmp x0, #ENOENT
    b.ne fs_open_out
    // O_CREAT may create a missing final path in upper, never an intermediate.
    // x27 still holds this component's end across the overlay lookup.
fs_overlay_create_scan:
    cmp x27, x21
    b.hs fs_overlay_create_final
    ldrb w11, [x20, x27]
    cmp w11, #0x2F
    b.ne fs_open_out
    add x27, x27, #1
    b fs_overlay_create_scan
fs_overlay_create_final:
    and x11, x19, #FS_O_CREAT
    cbz x11, fs_open_out
    cbz x26, fs_overlay_ensure_fail
    mov x22, x26
    str x26, [x20, #256]
    b fs_open_create_missing
fs_lookup_plain:
    mov x0, x22
    add x1, x20, x24
    sub x2, x9, x24
    bl afs_lookup
    cmp x0, #0
    b.ge fs_lookup_found
    cmp x0, #ENOENT
    b.ne fs_open_out                 // propagate ENOTDIR/EIO/...
    and x10, x19, #FS_O_CREAT
    cbz x10, fs_open_out             // x0 = -ENOENT
fs_open_create_missing:
    // Create only works for the final component: rescan end of this one.
    mov x9, x24
fs_scan2:
    cmp x9, x21
    b.hs fs_scan2_done
    ldrb w10, [x20, x9]
    cmp w10, #0x2F
    b.eq fs_scan2_done
    add x9, x9, #1
    b fs_scan2
fs_scan2_done:
    mov x10, x9
fs_scan2_peek:
    cmp x10, x21
    b.hs fs_create_now
    ldrb w11, [x20, x10]
    cmp w11, #0x2F
    b.ne fs_open_out                 // more components: x0 = -ENOENT
    add x10, x10, #1
    b fs_scan2_peek
fs_create_now:
    ldr x0, [x20, #256]              // parent dir
    add x1, x20, x24
    sub x2, x9, x24
    movz x3, #0x81A4                 // IFREG | 0644
    bl afs_create
    cmp x0, #0
    b.lt fs_open_out                 // propagate create error
    mov x22, x0                      // new inode
    b fs_resolve_done
fs_lookup_found:
    mov x22, x0                      // found inode (final, or next dir)
    mov x9, x24
fs_scan3:
    cmp x9, x21
    b.hs fs_scan3_done
    ldrb w10, [x20, x9]
    cmp w10, #0x2F
    b.eq fs_scan3_done
    add x9, x9, #1
    b fs_scan3
fs_scan3_done:
    mov x23, x9                      // cursor past this component
    mov x10, x23
fs_scan3_peek:
    cmp x10, x21
    b.hs fs_resolve_done             // final component: x22 is the inode
    ldrb w11, [x20, x10]
    cmp w11, #0x2F
    b.ne fs_resolve_loop             // more: next afs_lookup enforces dir
    add x10, x10, #1
    b fs_scan3_peek
fs_resolve_done:
    // x22 = inode. Reject directories; buf is reused as inode scratch.
    mov x0, x22
    mov x1, x20
    bl afs_read_inode
    cbnz x0, fs_open_out
    ldrh w9, [x20, #0x1C]            // inode flags (1 = directory)
    cmp w9, #1
    b.ne fs_not_dir
    mov x0, #EISDIR
    b fs_open_out
fs_not_dir:
    and x9, x19, #FS_O_TRUNC
    cbz x9, fs_alloc_fd
    and x9, x19, #3
    cbz x9, fs_alloc_fd              // RDONLY: TRUNC is a no-op
    str wzr, [x20, #0x04]            // size = 0
    str wzr, [x20, #0x18]            // blocks count = 0
    mov x0, x22
    mov x1, x20
    bl afs_write_inode
    cbnz x0, fs_open_out
fs_alloc_fd:
    adrp x9, fs_fd_table
    add x9, x9, :lo12:fs_fd_table
    mov x10, #0                      // slot index
fs_alloc_loop:
    cmp x10, #FS_FD_COUNT
    b.hs fs_open_emfile
    mov x11, #FS_FD_SIZE
    mul x12, x10, x11
    add x12, x9, x12                 // slot ptr
    ldr w13, [x12, #0]
    cbz w13, fs_alloc_found
    add x10, x10, #1
    b fs_alloc_loop
fs_open_emfile:
    mov x0, #EMFILE
    b fs_open_out
fs_alloc_found:
    mov w13, #1
    str w13, [x12, #0]               // valid
    mov x14, x10                     // slot index: sched_current_group clobbers x10
    bl sched_current_group
    mov x13, x0
    str w13, [x12, #4]               // owner pid
    str x22, [x12, #8]               // inode
    str xzr, [x12, #16]              // pos = 0
    and w13, w19, #3
    str w13, [x12, #24]              // access mode
    add x0, x14, #FS_FD_BASE         // fd = slot + 3
fs_open_out:
    add sp, sp, #304
    b sys_return
#else
    mov x0, #ENODEV
    b sys_return
#endif

// aina_read(fd=x0, buf=x1, count=x2) -> bytes / -errno (#53)
sys_aina_read:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    mov x19, x0                      // fd
    mov x20, x1                      // buf
    mov x21, x2                      // count
    mov x0, x19
    bl fs_fd_lookup
    cmp x0, #0
    b.lt sys_return                  // -EBADF
    mov x22, x0                      // slot ptr
    ldr w9, [x22, #24]               // access mode
    cmp w9, #1                       // WRONLY cannot read
    b.eq sys_bad_fd
    cbz x21, fs_read_zero
    mov x0, x20
    mov x1, x21
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT
    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    ldr x9, [x9]
    cbnz x9, fs_read_go
    mov x0, #ENODEV
    b sys_return
fs_read_go:
    ldr x0, [x22, #8]                // inode
    ldr x1, [x22, #16]               // pos
    mov x2, x20
    mov x3, x21
    bl afs_read_file
    cmp x0, #0
    b.lt sys_return                  // propagate -errno, pos unchanged
    ldr x9, [x22, #16]
    add x9, x9, x0
    str x9, [x22, #16]               // pos += bytes read
    b sys_return
fs_read_zero:
    mov x0, #0
    b sys_return
#else
    mov x0, #ENODEV
    b sys_return
#endif

// aina_write(fd=x0, buf=x1, count=x2) -> bytes / -errno (#53)
sys_aina_write:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    mov x19, x0                      // fd
    mov x20, x1                      // buf
    mov x21, x2                      // count
    mov x0, x19
    bl fs_fd_lookup
    cmp x0, #0
    b.lt sys_return                  // -EBADF
    mov x22, x0                      // slot ptr
    ldr w9, [x22, #24]               // access mode
    cmp w9, #0                       // RDONLY cannot write
    b.eq sys_bad_fd
    cbz x21, fs_write_zero
    mov x0, x20
    mov x1, x21
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT
    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    ldr x9, [x9]
    cbnz x9, fs_write_go
    mov x0, #ENODEV
    b sys_return
fs_write_go:
    ldr x0, [x22, #8]                // inode
    ldr x1, [x22, #16]               // pos
    mov x2, x20
    mov x3, x21
    bl afs_write_file
    cmp x0, #0
    b.lt sys_return                  // propagate -errno, pos unchanged
    ldr x9, [x22, #16]
    add x9, x9, x0
    str x9, [x22, #16]               // pos += bytes written
    b sys_return
fs_write_zero:
    mov x0, #0
    b sys_return
#else
    mov x0, #ENODEV
    b sys_return
#endif

// aina_close(fd=x0) -> 0 / -EBADF (#53)
sys_aina_close:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    bl fs_fd_lookup
    cmp x0, #0
    b.lt sys_return                  // -EBADF
    str wzr, [x0, #0]                // valid = 0
    str wzr, [x0, #4]                // owner = 0
    mov x0, #0
    b sys_return
#else
    mov x0, #ENODEV
    b sys_return
#endif

// aina_lseek(fd=x0, offset=x1, whence=x2) -> new position / -errno (#53)
// whence: 0=SEEK_SET, 1=SEEK_CUR, 2=SEEK_END (needs the inode size).
// Negative resulting positions are rejected with -EINVAL.
sys_aina_lseek:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    mov x19, x0                      // fd
    mov x20, x1                      // offset (signed)
    mov x21, x2                      // whence
    mov x0, x19
    bl fs_fd_lookup
    cmp x0, #0
    b.lt sys_return                  // -EBADF
    mov x22, x0                      // slot ptr
    cmp x21, #0
    b.eq fs_lseek_set
    cmp x21, #1
    b.eq fs_lseek_cur
    cmp x21, #2
    b.ne fs_lseek_inval
    // SEEK_END: base = inode size.
    sub sp, sp, #256
    mov x23, sp                      // inode scratch
    ldr x0, [x22, #8]
    mov x1, x23
    bl afs_read_inode
    cbnz x0, fs_lseek_end_err
    ldr w9, [x23, #4]                // size (u32)
    add sp, sp, #256
    add x9, x9, x20
    b fs_lseek_apply
fs_lseek_end_err:
    add sp, sp, #256
    b sys_return                     // x0 = -errno from afs_read_inode
fs_lseek_set:
    mov x9, x20
    b fs_lseek_apply
fs_lseek_cur:
    ldr x9, [x22, #16]               // pos
    add x9, x9, x20
fs_lseek_apply:
    cmp x9, #0
    b.lt fs_lseek_inval
    str x9, [x22, #16]               // pos = new position
    mov x0, x9
    b sys_return
fs_lseek_inval:
    mov x0, #EINVAL
    b sys_return
#else
    mov x0, #ENODEV
    b sys_return
#endif

// aina_fstat(fd=x0, out=x1) -> 0 / -errno (#53)
// out layout (24 bytes): +0 u64 inode, +8 u64 size, +16 u32 mode, +20 u32 flags.
// Stat-by-path is open+fstat+close from userland (no separate resolver).
sys_aina_fstat:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    mov x19, x0                      // fd
    mov x20, x1                      // out ptr
    mov x0, x19
    bl fs_fd_lookup
    cmp x0, #0
    b.lt sys_return                  // -EBADF
    mov x22, x0                      // slot ptr
    mov x0, x20
    mov x1, #24
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT
    sub sp, sp, #256
    mov x23, sp                      // inode scratch
    ldr x0, [x22, #8]
    mov x1, x23
    bl afs_read_inode
    cbnz x0, fs_fstat_err
    ldr x9, [x22, #8]
    str x9, [x20, #0]                // inode
    ldr w9, [x23, #4]
    str x9, [x20, #8]                // size (zero-extended u32)
    ldrh w9, [x23, #0]
    str w9, [x20, #16]               // mode
    ldrh w9, [x23, #0x1C]
    str w9, [x20, #20]               // flags
    add sp, sp, #256
    mov x0, #0
    b sys_return
fs_fstat_err:
    add sp, sp, #256
    b sys_return                     // x0 = -errno
#else
    mov x0, #ENODEV
    b sys_return
#endif

// aina_unlink(path=x0) -> 0 / -errno (#53)
// Slim resolver: copies/validates the path like aina_open, walks all but
// the final component, rejects a directory final component with -EISDIR
// (afs_unlink itself does not), then afs_unlink(parent, name, len).
sys_aina_unlink:
    mov x18, #0                      // file unlink mode
    b fs_unlink_entry
sys_aina_rmdir:
    mov x18, #1                      // directory removal mode
fs_unlink_entry:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    mov x19, x0                      // user path ptr (temp)
    sub sp, sp, #560                 // path, parent/end, inode scratch, overlay pair
    mov x20, sp                      // buf
    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    ldr x9, [x9]
    cbnz x9, fs_unlink_mounted
    mov x0, #ENODEV
    b fs_unlink_out
fs_unlink_mounted:
    mov x21, #0                      // i / path len
fs_unlink_copy:
    cmp x21, #256
    b.hs fs_unlink_toolong
    mov x0, x19
    add x0, x0, x21
    mov x1, #1
    bl user_range_ok
    cbnz x0, fs_unlink_out           // -EFAULT
    ldrb w9, [x19, x21]
    cbz w9, fs_unlink_copied
    strb w9, [x20, x21]
    add x21, x21, #1
    b fs_unlink_copy
fs_unlink_toolong:
    mov x0, #EINVAL
    b fs_unlink_out
fs_unlink_copied:
    cbz x21, fs_unlink_enoent
    strb wzr, [x20, x21]
    adrp x9, g_fs_root_inode
    add x9, x9, :lo12:g_fs_root_inode
    ldr x22, [x9]
    cbnz x22, fs_unlink_resolve
    mov x22, #2
fs_unlink_resolve:
    mov x25, #0                      // paired lower directory
    mov x26, #0                      // paired upper directory
    adrp x9, g_ovl_mounted
    add x9, x9, :lo12:g_ovl_mounted
    ldar x9, [x9]
    cbz x9, fs_unlink_cursor
    adrp x9, g_ovl_lower_root
    add x9, x9, :lo12:g_ovl_lower_root
    ldr x25, [x9]
    adrp x9, g_ovl_upper_root
    add x9, x9, :lo12:g_ovl_upper_root
    ldr x26, [x9]
    mov x22, x25
fs_unlink_cursor:
    mov x23, #0                      // cursor
fs_unlink_loop:
    cmp x23, x21
    b.hs fs_unlink_enoent            // no final component (root dir)
    ldrb w9, [x20, x23]
    cmp w9, #0x2F
    b.ne fs_unlink_comp
    add x23, x23, #1
    b fs_unlink_loop
fs_unlink_comp:
    mov x24, x23                     // component start
    mov x9, x24
fs_unlink_scan:
    cmp x9, x21
    b.hs fs_unlink_scanned
    ldrb w10, [x20, x9]
    cmp w10, #0x2F
    b.eq fs_unlink_scanned
    add x9, x9, #1
    b fs_unlink_scan
fs_unlink_scanned:
    sub x10, x9, x24                 // component length
    cmp x10, #1
    b.ne fs_unlink_lookup
    ldrb w10, [x20, x24]
    cmp w10, #0x2E
    b.ne fs_unlink_lookup
    mov x23, x9                      // "." component: skip
    b fs_unlink_loop
fs_unlink_lookup:
    str x9, [x20, #264]              // remember component end across calls
    mov x10, x9
fs_unlink_peek:
    cmp x10, x21
    b.hs fs_unlink_final
    ldrb w11, [x20, x10]
    cmp w11, #0x2F
    b.ne fs_unlink_intermediate
    add x10, x10, #1
    b fs_unlink_peek
fs_unlink_intermediate:
    adrp x9, g_ovl_mounted
    add x9, x9, :lo12:g_ovl_mounted
    ldar x9, [x9]
    cbz x9, fs_unlink_plain_intermediate
    str x26, [x20, #520]             // upper parent for optional directory copy-up
    mov x0, x25
    mov x1, x26
    add x2, x20, x24
    ldr x9, [x20, #264]
    sub x3, x9, x24
    add x4, x20, #528
    bl afs_overlay_lookup_at
    cbnz x0, fs_unlink_out
    ldr x22, [x20, #528]
    ldr x25, [x20, #544]
    ldr x26, [x20, #552]
    cbnz x26, fs_unlink_intermediate_done
    cbz x25, fs_unlink_intermediate_done
    ldr x1, [x20, #520]
    cbz x1, fs_unlink_intermediate_done
    mov x0, x25
    add x2, x20, x24
    ldr x9, [x20, #264]
    sub x3, x9, x24
    bl afs_overlay_ensure_dir_at
    cmp x0, #0
    b.lt fs_unlink_out
    mov x26, x0
fs_unlink_intermediate_done:
    ldr x23, [x20, #264]
    b fs_unlink_loop
fs_unlink_plain_intermediate:
    mov x0, x22                      // current dir
    add x1, x20, x24
    ldr x9, [x20, #264]
    sub x2, x9, x24
    bl afs_lookup
    cmp x0, #0
    b.lt fs_unlink_out               // propagate ENOENT/ENOTDIR/EIO
    mov x22, x0
    ldr x23, [x20, #264]             // cursor past this component
    b fs_unlink_loop
fs_unlink_final:
    adrp x9, g_ovl_mounted
    add x9, x9, :lo12:g_ovl_mounted
    ldar x9, [x9]
    cbz x9, fs_unlink_plain_final
    mov x0, x25
    mov x1, x26
    add x2, x20, x24
    ldr x9, [x20, #264]
    sub x3, x9, x24
    cbz x18, 1f
    bl afs_overlay_rmdir_at
    b fs_unlink_out
1:
    bl afs_overlay_unlink_at
    b fs_unlink_out
fs_unlink_plain_final:
    str x22, [x20, #256]             // parent dir
    // Reject directories (afs_unlink would free them silently).
    mov x0, x22
    add x1, x20, x24
    ldr x9, [x20, #264]
    sub x2, x9, x24
    bl afs_lookup
    cmp x0, #0
    b.lt fs_unlink_out               // -ENOENT etc.
    str x0, [x20, #512]              // child inode across afs_read_inode
    add x1, x20, #272                // inode scratch
    bl afs_read_inode
    cbnz x0, fs_unlink_out
    add x13, x20, #272
    ldrh w9, [x13, #0x1C]
    cmp w9, #1
    b.ne fs_unlink_do
    cbz x18, fs_unlink_isdir
    ldr x0, [x20, #512]
    add x1, x20, #272
    mov x2, #64
    bl afs_read_dir
    cmp x0, #0
    b.lt fs_unlink_out
    cbz x0, fs_unlink_do
    mov x0, #-39                     // -ENOTEMPTY
    b fs_unlink_out
fs_unlink_isdir:
    mov x0, #EISDIR
    b fs_unlink_out
fs_unlink_do:
    ldr x0, [x20, #256]              // parent dir
    add x1, x20, x24
    ldr x9, [x20, #264]
    sub x2, x9, x24
    bl afs_unlink
    b fs_unlink_out                  // propagate 0 / -errno
fs_unlink_enoent:
    mov x0, #ENOENT
fs_unlink_out:
    add sp, sp, #560
    b sys_return
#else
    mov x0, #ENODEV
    b sys_return
#endif

// aina_readdir(path=x0, buf=x1, cap=x2) -> bytes / -errno (#35)
// Resolves the full path, then enumerates the directory with afs_read_dir
// (64-byte records: name[56], inode u32, type u32). Path resolution walks
// all components via afs_lookup, "." components skipped, ".." resolved as
// a stored name.
sys_aina_readdir:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    mov x19, x0                      // user path ptr (temp)
    mov x24, x1                      // out buf
    mov x25, x2                      // cap
    cmp x25, #64
    b.hs fs_rd_cap_ok
    mov x0, #EINVAL
    b sys_return
fs_rd_cap_ok:
    sub sp, sp, #304                 // path, paired dirs, overlay result
    mov x20, sp
    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    ldr x9, [x9]
    cbnz x9, fs_rd_mounted
    mov x0, #ENODEV
    b fs_rd_out
fs_rd_mounted:
    mov x21, #0                      // path len
fs_rd_copy:
    cmp x21, #256
    b.hs fs_rd_toolong
    mov x0, x19
    add x0, x0, x21
    mov x1, #1
    bl user_range_ok
    cbnz x0, fs_rd_out               // -EFAULT
    ldrb w9, [x19, x21]
    cbz w9, fs_rd_copied
    strb w9, [x20, x21]
    add x21, x21, #1
    b fs_rd_copy
fs_rd_toolong:
    mov x0, #EINVAL
    b fs_rd_out
fs_rd_copied:
    cbz x21, fs_rd_enoent
    strb wzr, [x20, x21]
    adrp x9, g_fs_root_inode
    add x9, x9, :lo12:g_fs_root_inode
    ldr x22, [x9]
    cbnz x22, fs_rd_resolve
    mov x22, #2                      // mkfs root is always inode 2
fs_rd_resolve:
    str xzr, [sp, #256]              // lower directory
    str xzr, [sp, #264]              // upper directory
    adrp x9, g_ovl_mounted
    add x9, x9, :lo12:g_ovl_mounted
    ldar x9, [x9]
    cbz x9, fs_rd_loop_start
    adrp x9, g_ovl_lower_root
    add x9, x9, :lo12:g_ovl_lower_root
    ldr x10, [x9]
    str x10, [sp, #256]
    adrp x9, g_ovl_upper_root
    add x9, x9, :lo12:g_ovl_upper_root
    ldr x10, [x9]
    str x10, [sp, #264]
fs_rd_loop_start:
    mov x23, #0                      // cursor
fs_rd_loop:
    cmp x23, x21
    b.hs fs_rd_resolved
    ldrb w9, [x20, x23]
    cmp w9, #0x2F
    b.ne fs_rd_comp
    add x23, x23, #1
    b fs_rd_loop
fs_rd_comp:
    mov x26, x23                     // component start
    mov x27, x23                     // component scan cursor
fs_rd_scan:
    cmp x27, x21
    b.hs fs_rd_scanned
    ldrb w10, [x20, x27]
    cmp w10, #0x2F
    b.eq fs_rd_scanned
    add x27, x27, #1
    b fs_rd_scan
fs_rd_scanned:
    sub x10, x27, x26                // component length
    cmp x10, #1
    b.ne fs_rd_lookup
    ldrb w10, [x20, x26]
    cmp w10, #0x2E                   // "." component: skip
    b.ne fs_rd_lookup
    mov x23, x27
    b fs_rd_loop
fs_rd_lookup:
    adrp x9, g_ovl_mounted
    add x9, x9, :lo12:g_ovl_mounted
    ldar x9, [x9]
    cbz x9, fs_rd_lookup_plain
    // The component end stays in x27: the overlay result buffer occupies
    // sp+272..sp+303 and would clobber any spill slot here.
    ldr x0, [sp, #256]
    ldr x1, [sp, #264]
    add x2, x20, x26
    sub x3, x27, x26
    add x4, sp, #272
    bl afs_overlay_lookup_at
    cbnz x0, fs_rd_out
    ldr x22, [sp, #272]
    ldr x9, [sp, #288]
    str x9, [sp, #256]
    ldr x9, [sp, #296]
    str x9, [sp, #264]
    mov x23, x27
    b fs_rd_loop
fs_rd_lookup_plain:
    mov x0, x22                      // current dir
    add x1, x20, x26
    sub x2, x27, x26
    bl afs_lookup
    cmp x0, #0
    b.lt fs_rd_out                   // propagate -ENOENT/-ENOTDIR/-EIO
    mov x22, x0
    mov x23, x27
    b fs_rd_loop
fs_rd_resolved:
    mov x0, x24
    mov x1, x25
    bl user_range_ok
    cbnz x0, fs_rd_out               // -EFAULT
    adrp x9, g_ovl_mounted
    add x9, x9, :lo12:g_ovl_mounted
    ldar x9, [x9]
    cbz x9, fs_rd_plain_call
    ldr x0, [sp, #256]
    ldr x1, [sp, #264]
    mov x2, x24
    mov x3, x25
    bl afs_overlay_read_dir
    b fs_rd_out
fs_rd_plain_call:
    mov x0, x22
    mov x1, x24
    mov x2, x25
    bl afs_read_dir                  // -ENOTDIR if not a directory
fs_rd_out:
    add sp, sp, #304
    b sys_return
fs_rd_enoent:
    mov x0, #ENOENT
    b fs_rd_out
#else
    mov x0, #ENODEV
    b sys_return
#endif

// -------------------------------------------------------------------
// STATFS handler (issue #55) - filesystem statistics
// -------------------------------------------------------------------
// sys_aina_statfs(x0 = out_buf) -> 0 / -errno
// out_buf layout (64 bytes):
//   +0  u64 f_bsize   = 4096
//   +8  u64 f_frsize  = 4096
//   +16 u64 f_blocks  = total blocks
//   +24 u64 f_bfree   = free blocks
//   +32 u64 f_files   = total inodes
//   +40 u64 f_ffree   = free inodes
//   +48 u64 f_bavail  = free blocks (same as f_bfree)
//   +56 reserved (8 bytes)
sys_aina_statfs:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    mov x19, x0                      // out_buf
    mov x20, #64                     // size
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT

    // Check if mounted
    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    ldr x9, [x9]
    cbnz x9, statfs_mounted
    mov x0, #ENODEV
    b sys_return

statfs_mounted:
    // Prepare statfs buffer on stack (64 bytes)
    sub sp, sp, #64
    mov x21, sp                      // kernel statfs buffer

    // f_bsize = 4096
    mov x0, #4096
    str x0, [x21, #0]
    // f_frsize = 4096
    str x0, [x21, #8]

    // f_blocks = total_blocks
    adrp x0, g_fs_total_blocks
    add x0, x0, :lo12:g_fs_total_blocks
    ldr x0, [x0]
    str x0, [x21, #16]               // f_blocks

    // f_bfree = count free blocks from bitmap
    // bitmap_lba = g_fs_block_bitmap_lba (sector LBA)
    // bitmap_blocks = g_fs_block_bitmap_blocks (number of FS-blocks in bitmap)
    // Each FS-block = 4096 bytes = 32768 bits
    // We read each bitmap FS-block and count zero bits (free)
    adrp x0, g_fs_block_bitmap_blocks
    add x0, x0, :lo12:g_fs_block_bitmap_blocks
    ldr w0, [x0]                     // bitmap_blocks (u32 in the superblock;
                                     // mount stores it with str w26 — a 64-bit
                                     // load here would pull in the adjacent
                                     // BSS word and inflate the scan bound)
    mov x22, x0                      // x22 = bitmap_blocks

    adrp x0, g_fs_block_bitmap_lba
    add x0, x0, :lo12:g_fs_block_bitmap_lba
    ldr x0, [x0]                     // bitmap_lba (sector)
    mov x23, x0                      // x23 = bitmap_lba

    mov x24, #0                      // free_blocks = 0
    mov x25, #0                      // block_index = 0

statfs_bm_loop:
    cmp x25, x22
    b.hs statfs_bm_done

    // Read one bitmap FS-block (4096 bytes = 8 sectors).
    // g_fs_block_bitmap_lba is an FS-block index relative to the partition
    // start (same convention afs_alloc_block/afs_read_inode use), so
    // fsblk = bitmap_lba + block_index.
    mov x0, x23
    add x0, x0, x25                  // fsblk = bitmap_lba + block_index
    sub sp, sp, #4096                // temp buffer
    mov x1, sp
    bl afs_read_fs_block
    cmp x0, #0
    b.lt statfs_bm_err

    // Scan 4096 bytes for zero bits
    mov x26, sp                      // buffer ptr
    mov x27, #4096                   // bytes remaining
    mov x28, #0                      // free in this block

statfs_bm_scan:
    cmp x27, #0
    b.eq statfs_bm_block_done
    ldrb w29, [x26], #1            // w29 = byte value
    // Count zero bits: iterate through all 8 bits
    mov w30, w29                     // w30 = byte value
    mov x9, #0                       // free count for this byte
    mov x10, #8                      // bits remaining
1:
    tbnz w30, 0, 2f                  // bit 0 set (used)
    add x9, x9, #1                   // bit is 0 (free)
2:
    lsr w30, w30, #1                 // check next bit
    sub x10, x10, #1
    cbnz x10, 1b                     // if not zero, continue
    add x28, x28, x9                 // add free count to block total
    sub x27, x27, #1                 // bytes remaining--
    b statfs_bm_scan

statfs_bm_block_done:
    add x24, x24, x28                // free_blocks += free_in_this_block
    add sp, sp, #4096                // free temp buffer
    add x25, x25, #1                 // block_index++
    b statfs_bm_loop

statfs_bm_err:
    // Error reading bitmap block, just use what we have
    b statfs_bm_done

statfs_bm_done:
    // Clamp free blocks to the filesystem size (bitmap tail bits past
    // total_blocks may read as free).
    ldr x0, [x21, #16]               // total blocks
    cmp x24, x0
    b.ls 1f
    mov x24, x0
1:
    str x24, [x21, #24]              // f_bfree

    // f_files = inode_count
    adrp x0, g_fs_inode_count
    add x0, x0, :lo12:g_fs_inode_count
    ldr x0, [x0]
    str x0, [x21, #32]               // f_files

    // f_ffree = count of inodes with mode == 0. Scan the inode table one
    // FS-block at a time (16 inodes of 256 bytes per block), stopping at
    // inode_count. g_fs_inode_table_lba is an FS-block index (cf.
    // afs_read_inode). On a read error, keep the count so far.
    adrp x0, g_fs_inode_table_lba
    add x0, x0, :lo12:g_fs_inode_table_lba
    ldr x22, [x0]                    // x22 = inode table fsblk base

    adrp x0, g_fs_inode_count
    add x0, x0, :lo12:g_fs_inode_count
    ldr w23, [x0]                    // x23 = inode_count

    add x24, x23, #15
    lsr x24, x24, #4                 // x24 = ceil(inode_count / 16) blocks
    mov x25, #0                      // free_inodes = 0
    mov x26, #0                      // block = 0

statfs_ino_bloop:
    cmp x26, x24
    b.hs statfs_inode_done

    mov x0, x22
    add x0, x0, x26                  // fsblk = table_base + block
    sub sp, sp, #4096
    mov x1, sp
    bl afs_read_fs_block
    cmp x0, #0
    b.lt statfs_ino_err

    mov x27, #0                      // j (inode within block)
statfs_ino_iloop:
    cmp x27, #16
    b.hs statfs_ino_bdone
    mov x28, x26
    lsl x28, x28, #4                 // block * 16
    add x28, x28, x27                // global inode index
    cmp x28, x23
    b.hs statfs_ino_bdone            // past inode_count
    mov x29, x27
    lsl x29, x29, #8                 // j * 256
    ldrh w30, [sp, x29]              // inode mode
    cbnz w30, statfs_ino_used
    add x25, x25, #1                 // free_inodes++
statfs_ino_used:
    add x27, x27, #1
    b statfs_ino_iloop

statfs_ino_bdone:
    add sp, sp, #4096
    add x26, x26, #1
    b statfs_ino_bloop

statfs_ino_err:
    add sp, sp, #4096                // partial count kept

statfs_inode_done:
    str x25, [x21, #40]              // f_ffree

    // f_bavail = f_bfree
    ldr x0, [x21, #24]
    str x0, [x21, #48]

    // Copy 64-byte statfs to user space
    mov x0, x19                      // user dst
    mov x1, x21                      // kernel src
    mov x2, #64
    bl copy_to_user
    add sp, sp, #64                  // drop statfs scratch before sys_return pops
    b sys_return

#else
    mov x0, #ENODEV
    b sys_return
#endif

// -------------------------------------------------------------------
// TASK LIST handler (issue #55) - list all tasks
// -------------------------------------------------------------------
// sys_task_list(x0 = out_buf) -> task_count
// out_buf layout: array of struct { u32 pid; u32 state; u32 ppid; } (12 bytes each)
// MAX_TASKS entries = 96 bytes total
sys_task_list:
    mov x19, x0                      // out_buf
    mov x20, #96                     // MAX_TASKS * 12
    bl user_range_ok
    cbnz x0, sys_return              // -EFAULT

    // Prepare output buffer on stack
    sub sp, sp, #96
    mov x21, sp                      // kernel buffer

    mov x22, #0                      // task_index
    mov x23, #0                      // task_count

task_list_loop:
    cmp x22, #8                      // MAX_TASKS = 8
    b.ge task_list_done

    // Check task state
    adrp x24, g_tcb_array
    add x24, x24, :lo12:g_tcb_array
    mov x25, #TCB_SIZE
    mul x25, x22, x25                // x25 = x22 * TCB_SIZE
    add x24, x24, x25                // x24 = TCB address

    ldr w26, [x24, #TCB_STATE]       // state
    cmp w26, #ST_UNUSED
    beq task_list_next

    // Task is active, get pid and ppid
    // pid = task_index (since PID == TCB index)
    // But wait: pid is stored in the TCB? Or is it just the index?
    // In sys_getpid: g_current_task holds the PID. So pid = index.
    // ppid is at TCB_PPID offset
    ldr w27, [x24, #TCB_PPID]        // ppid

    // Write entry to kernel buffer
    // offset = task_count * 12 (pid/state/ppid, 4 bytes each)
    mov x28, x23
    add x28, x28, x23                // 2*count
    add x28, x28, x23                // 3*count
    lsl x28, x28, #2                 // 12*count
    add x28, x21, x28                // kernel buffer + task_count * 12

    str w22, [x28], #4               // pid
    str w26, [x28], #4               // state
    str w27, [x28], #4               // ppid

    add x23, x23, #1                 // task_count++

task_list_next:
    add x22, x22, #1
    b task_list_loop

task_list_done:
    // Copy kernel buffer to user space
    mov x0, x19                      // user dst
    mov x1, x21                      // kernel src
    mov x2, #96
    bl copy_to_user
    add sp, sp, #96                  // drop scratch before sys_return pops

    mov x0, x23                      // return task_count
    b sys_return

// ---- AINA-FS path helpers for mkdir/rename (#53) --------------------------
// fs_copy_path(x0 = user ptr, x1 = kernel buf(256)) -> x0 = 0 / -EFAULT /
// -EINVAL (path >= 256 bytes incl. NUL room), x1 = length (excl. NUL).
// Byte-at-a-time validated copy, same rules as aina_open's inline copy.
// The loop counter lives in x21 (callee-saved): user_range_ok clobbers
// x9-x13. Preserves x19-x21.
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
fs_copy_path:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, xzr, [sp, #-16]!
    mov x19, x0                      // user ptr
    mov x20, x1                      // kernel buf
    mov x21, #0                      // i
fcp_loop:
    cmp x21, #256
    b.hs fcp_toolong
    mov x0, x19
    add x0, x0, x21
    mov x1, #1
    bl user_range_ok                 // clobbers x9-x13 only
    cbnz x0, fcp_ret                 // -EFAULT
    ldrb w10, [x19, x21]
    cbz w10, fcp_done
    strb w10, [x20, x21]
    add x21, x21, #1
    b fcp_loop
fcp_done:
    strb wzr, [x20, x21]
    mov x1, x21                      // length
    mov x0, #0
    b fcp_ret
fcp_toolong:
    mov x0, #EINVAL
fcp_ret:
    ldp x21, xzr, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fs_resolve_parent(x0 = buf, x1 = len, x2 = root inode) ->
//   x0 = parent dir inode of the final component, x1 = final component
//   start offset, x2 = final component length; or x0 = -ENOENT (path has
//   no final component) / -errno from afs_lookup. Empty components and
//   "." are skipped; a trailing '/' still makes the last named component
//   final. ".." is resolved as a stored name (works where the directory
//   carries a ".." entry, e.g. host-created or mkdir-created dirs).
//   Preserves x19-x24.
fs_resolve_parent:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    mov x19, x0                      // buf
    mov x20, x1                      // len
    mov x21, x2                      // current dir
    mov x22, #0                      // cursor
frp_loop:
    cmp x22, x20
    b.hs frp_enoent                  // no final component (root dir)
    ldrb w9, [x19, x22]
    cmp w9, #0x2F                    // '/'
    b.ne frp_comp
    add x22, x22, #1
    b frp_loop
frp_comp:
    mov x23, x22                     // component start
    mov x9, x23
frp_scan:
    cmp x9, x20
    b.hs frp_scanned
    ldrb w10, [x19, x9]
    cmp w10, #0x2F
    b.eq frp_scanned
    add x9, x9, #1
    b frp_scan
frp_scanned:
    sub x10, x9, x23                 // component length
    cmp x10, #1
    b.ne frp_peek_init
    ldrb w10, [x19, x23]
    cmp w10, #0x2E                   // '.'
    b.ne frp_peek_init
    mov x22, x9                      // "." component: skip
    b frp_loop
frp_peek_init:
    mov x24, x9                      // component end
    mov x10, x9
frp_peek:
    cmp x10, x20
    b.hs frp_final
    ldrb w11, [x19, x10]
    cmp w11, #0x2F
    b.ne frp_intermediate
    add x10, x10, #1
    b frp_peek
frp_intermediate:
    mov x0, x21                      // current dir
    add x1, x19, x23
    sub x2, x24, x23
    bl afs_lookup
    cmp x0, #0
    b.lt frp_ret                     // propagate -ENOENT/-ENOTDIR/-EIO
    mov x21, x0
    mov x22, x24                     // cursor past this component
    b frp_loop
frp_final:
    mov x0, x21                      // parent dir inode
    mov x1, x23                      // final component start
    sub x2, x24, x23                 // final component length
    b frp_ret
frp_enoent:
    mov x0, #ENOENT
frp_ret:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// fs_resolve_overlay_parent(buf=x0,len=x1,lower_root=x2,upper_root=x3)
// -> lower_parent=x0, upper_parent=x1, final name offset=x2, len=x3.
// Writable parent directories are materialized in upper while walking.
fs_resolve_overlay_parent:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    sub sp, sp, #304                 // lookup out (32) + dirs + 256-byte inode scratch
    mov x19, x0                      // path
    mov x20, x1                      // path length
    str x2, [sp, #32]                // current lower dir
    str x3, [sp, #40]                // current upper dir
    mov x21, #0                      // cursor
fr_op_loop:
    cmp x21, x20
    b.hs fr_op_missing
    ldrb w9, [x19, x21]
    cmp w9, #0x2F
    b.ne fr_op_component
    add x21, x21, #1
    b fr_op_loop
fr_op_component:
    mov x22, x21                     // component start
    mov x23, x21                     // scan end
fr_op_scan:
    cmp x23, x20
    b.hs fr_op_scanned
    ldrb w9, [x19, x23]
    cmp w9, #0x2F
    b.eq fr_op_scanned
    add x23, x23, #1
    b fr_op_scan
fr_op_scanned:
    sub x24, x23, x22                // component length
    cmp x24, #1
    b.ne fr_op_peek
    ldrb w9, [x19, x22]
    cmp w9, #'.'
    b.eq fr_op_dot
fr_op_peek:
    mov x25, x23
fr_op_peek_loop:
    cmp x25, x20
    b.hs fr_op_final
    ldrb w9, [x19, x25]
    cmp w9, #0x2F
    b.ne fr_op_intermediate
    add x25, x25, #1
    b fr_op_peek_loop
fr_op_intermediate:
    ldr x0, [sp, #32]
    ldr x1, [sp, #40]
    add x2, x19, x22
    mov x3, x24
    mov x4, sp
    bl afs_overlay_lookup_at
    cbnz x0, fr_op_done
    ldr x26, [sp]                    // visible inode
    ldr x27, [sp, #16]               // lower child
    ldr x28, [sp, #24]               // upper child
    cbz x26, fr_op_missing
    mov x0, x26
    add x1, sp, #48
    bl afs_read_inode
    cbnz x0, fr_op_done
    ldrh w9, [sp, #48 + 0x1C]
    cmp w9, #1
    b.ne fr_op_notdir
    cbz x28, fr_op_ensure
    str x27, [sp, #32]
    str x28, [sp, #40]
    b fr_op_advance
fr_op_ensure:
    cbz x27, fr_op_upper_only
    ldr x1, [sp, #40]
    mov x0, x27
    add x2, x19, x22
    mov x3, x24
    bl afs_overlay_ensure_dir_at
    cmp x0, #0
    b.lt fr_op_done
    mov x28, x0
    str x27, [sp, #32]
    str x28, [sp, #40]
    b fr_op_advance
fr_op_upper_only:
    str xzr, [sp, #32]
    str x28, [sp, #40]
fr_op_advance:
    mov x21, x23
    b fr_op_loop
fr_op_dot:
    mov x21, x23
    b fr_op_loop
fr_op_final:
    ldr x0, [sp, #32]
    ldr x1, [sp, #40]
    mov x2, x22
    mov x3, x24
    b fr_op_done
fr_op_missing:
    mov x0, #ENOENT
    b fr_op_done
fr_op_notdir:
    mov x0, #-20                     // -ENOTDIR
fr_op_done:
    add sp, sp, #304
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
#endif

// aina_mkdir(path=x0, mode=x1) -> 0 / -errno (#53)
// Mode permission bits come from x1 (0 -> 0755); S_IFDIR is forced.
// afs_create does the exists/parent checks (-EEXIST/-ENOTDIR); on success
// "." and ".." entries are added to the new directory (mirrors the host
// tool) so traversal and ".." resolution work.
sys_aina_mkdir:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    mov x19, x0                      // user path ptr
    and x9, x1, #0xFFF               // permission bits
    cmp x9, #0
    b.ne fs_mkdir_mode_ok
    mov x9, #0x1ED                   // default 0755
fs_mkdir_mode_ok:
    orr x9, x9, #0x4000              // IFDIR
    sub sp, sp, #288                 // buf(256) + parent(8) + mode(8) + dot strs
    mov x20, sp                      // buf
    str x9, [x20, #264]              // mode
    mov w9, #0x2E                    // '.'
    strb w9, [x20, #272]
    strb wzr, [x20, #273]
    strb w9, [x20, #274]
    strb w9, [x20, #275]
    strb wzr, [x20, #276]
    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    ldr x9, [x9]
    cbnz x9, fs_mkdir_mounted
    mov x0, #ENODEV
    b fs_mkdir_out
fs_mkdir_mounted:
    mov x0, x19
    mov x1, x20
    bl fs_copy_path                  // x0 = 0/-err, x1 = len
    cbnz x0, fs_mkdir_out
    cbz x1, fs_mkdir_enoent
    adrp x9, g_fs_root_inode
    add x9, x9, :lo12:g_fs_root_inode
    ldr x9, [x9]
    cbnz x9, 1f
    mov x9, #2                       // root inode fallback (as in unlink)
1:
    mov x2, x9
    mov x0, x20
    bl fs_resolve_parent             // x0 = parent / -err, x1 = start, x2 = len
    cmp x0, #0
    b.lt fs_mkdir_out
    str x0, [x20, #256]              // parent dir
    add x1, x20, x1                  // final component name (x2 = length)
    ldr x3, [x20, #264]              // mode
    bl afs_create                    // x0 = new inode / -errno (-EEXIST ...)
    cmp x0, #0
    b.lt fs_mkdir_out
    mov x24, x0                      // new directory inode
    // "." -> the new directory itself
    mov x0, x24
    add x1, x20, #272
    mov x2, #1
    mov x3, x24
    bl afs_add_dir_entry
    cbnz x0, fs_mkdir_out
    // ".." -> parent directory
    mov x0, x24
    add x1, x20, #274
    mov x2, #2
    ldr x3, [x20, #256]
    bl afs_add_dir_entry
    b fs_mkdir_out                   // propagate 0 / -errno
fs_mkdir_enoent:
    mov x0, #ENOENT
fs_mkdir_out:
    add sp, sp, #288
    b sys_return
#else
    mov x0, #ENODEV
    b sys_return
#endif

// aina_rename(oldpath=x0, newpath=x1) -> 0 / -errno (#53)
// Resolves both parents, verifies the old entry exists, rejects moving a
// directory into itself (-EINVAL), then afs_rename (which refuses an
// existing destination with -EEXIST: no replace semantics in this slice).
// NOTE: ".." entries inside a renamed directory keep pointing at the old
// parent (same limitation as the host tool); deeper ancestor moves are
// not rejected (traversal still terminates: paths are finite strings).
sys_aina_rename:
#if defined(PLATFORM_MT6795) || defined(AFS_SELFTEST) || defined(FSRAM_SELFTEST)
    mov x19, x0                      // old user ptr (copy phase)
    mov x22, x1                      // new user ptr (survives all callees)
    sub sp, sp, #832                 // oldbuf(256) newbuf(256) slots(64) scratch(256)
    mov x20, sp                      // frame base
    adrp x9, g_fs_mounted
    add x9, x9, :lo12:g_fs_mounted
    ldr x9, [x9]
    cbnz x9, fs_ren_mounted
    mov x0, #ENODEV
    b fs_rename_out
fs_ren_mounted:
    mov x0, x19
    mov x1, x20
    bl fs_copy_path                  // old path
    cbnz x0, fs_rename_out
    cbz x1, fs_rename_enoent
    str x1, [x20, #632]              // old path length
    adrp x9, g_ovl_mounted
    add x9, x9, :lo12:g_ovl_mounted
    ldar x9, [x9]
    cbnz x9, fs_rename_overlay
fs_rename_plain_old:
    adrp x9, g_fs_root_inode
    add x9, x9, :lo12:g_fs_root_inode
    ldr x9, [x9]
    cbnz x9, 1f
    mov x9, #2
1:
    mov x2, x9
    mov x0, x20
    bl fs_resolve_parent             // x0 = old parent, x1 = start, x2 = len
    cmp x0, #0
    b.lt fs_rename_out
    str x0, [x20, #512]              // old_parent
    str x1, [x20, #528]              // old_start
    str x2, [x20, #536]              // old component length
    // Look up the old child (existence + data for the dir-into-itself guard)
    ldr x0, [x20, #512]
    ldr x9, [x20, #528]
    add x1, x20, x9
    ldr x2, [x20, #536]
    bl afs_lookup
    cmp x0, #0
    b.lt fs_rename_out               // -ENOENT etc.
    str x0, [x20, #544]              // child inode
    add x1, x20, #576                // inode scratch
    bl afs_read_inode
    cbnz x0, fs_rename_out
    ldrh w9, [x20, #604]             // scratch + 0x1C (flags)
    cmp w9, #1                       // IFLAG_DIR
    cset x9, eq
    str x9, [x20, #552]              // is_dir
    // Copy + resolve the new path
    mov x0, x22
    add x1, x20, #256
    bl fs_copy_path
    cbnz x0, fs_rename_out
    cbz x1, fs_rename_enoent
    adrp x9, g_fs_root_inode
    add x9, x9, :lo12:g_fs_root_inode
    ldr x9, [x9]
    cbnz x9, 1f
    mov x9, #2
1:
    mov x2, x9
    add x0, x20, #256
    bl fs_resolve_parent             // x0 = new parent, x1 = start, x2 = len
    cmp x0, #0
    b.lt fs_rename_out
    str x0, [x20, #520]              // new_parent
    str x1, [x20, #560]              // new_start
    str x2, [x20, #568]              // new component length
    // Reject moving a directory into itself (direct child only).
    ldr x9, [x20, #552]
    cbz x9, fs_rename_do
    ldr x10, [x20, #544]             // child inode
    ldr x11, [x20, #520]             // new parent
    cmp x10, x11
    b.ne fs_rename_do
    mov x0, #EINVAL
    b fs_rename_out
fs_rename_do:
    ldr x0, [x20, #512]              // old_dir
    ldr x9, [x20, #528]
    add x1, x20, x9                  // old_name
    ldr x2, [x20, #536]              // old_len
    ldr x3, [x20, #520]              // new_dir
    ldr x9, [x20, #560]
    add x4, x20, #256
    add x4, x4, x9                   // new_name
    ldr x5, [x20, #568]              // new_len
    bl afs_rename                    // 0 / -ENOENT / -EEXIST / -EIO
    b fs_rename_out
fs_rename_overlay:
    mov x0, x22
    add x1, x20, #256
    bl fs_copy_path
    cbnz x0, fs_rename_out
    cbz x1, fs_rename_enoent
    str x1, [x20, #640]              // new path length
    adrp x9, g_ovl_lower_root
    add x9, x9, :lo12:g_ovl_lower_root
    ldr x2, [x9]
    adrp x9, g_ovl_upper_root
    add x9, x9, :lo12:g_ovl_upper_root
    ldr x3, [x9]
    mov x0, x20
    ldr x1, [x20, #632]
    bl fs_resolve_overlay_parent
    cmp x0, #0
    b.lt fs_rename_out
    str x0, [x20, #704]
    str x1, [x20, #712]
    add x9, x20, x2
    str x9, [x20, #720]
    str x3, [x20, #728]
    adrp x9, g_ovl_lower_root
    add x9, x9, :lo12:g_ovl_lower_root
    ldr x2, [x9]
    adrp x9, g_ovl_upper_root
    add x9, x9, :lo12:g_ovl_upper_root
    ldr x3, [x9]
    add x0, x20, #256
    ldr x1, [x20, #640]
    bl fs_resolve_overlay_parent
    cmp x0, #0
    b.lt fs_rename_out
    str x0, [x20, #736]
    str x1, [x20, #744]
    add x9, x20, #256
    add x9, x9, x2
    str x9, [x20, #752]
    str x3, [x20, #760]
    add x0, x20, #704
    bl afs_overlay_rename_at
    b fs_rename_out
fs_rename_enoent:
    mov x0, #ENOENT
fs_rename_out:
    add sp, sp, #832
    b sys_return
#else
    mov x0, #ENODEV
    b sys_return
#endif

sys_again:
    mov x0, #EAGAIN
    b sys_return

sys_inval:
    mov x0, #EINVAL
    b sys_return

sys_esrch:
    mov x0, #ESRCH
    b sys_return

sys_eperm:
    mov x0, #EPERM
    b sys_return

sys_echild:
    mov x0, #ECHILD
    b sys_return

sys_bad_fd:
    mov x0, #EBADF
sys_return:
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size syscall_dispatch, . - syscall_dispatch


// ---- user pointer validation -------------------------------------------
// user_range_ok(x0 = ptr, x1 = len) -> x0 = 0 if [ptr, ptr+len) lies entirely
// inside one of the calling task's mapped user windows, or -EFAULT otherwise.
.global user_range_ok
.type user_range_ok, @function
user_range_ok:
    add x11, x0, x1                  // end = ptr + len
    cmp x11, x0
    b.lo ur_bad                      // 64-bit wrap

    // 1. Default 2 MB slab: [0x4000000000, 0x4000200000)
    movz x9, #0x40, lsl #32
    cmp x0, x9
    b.lo ur_bad
    movz x10, #0x40, lsl #32
    movk x10, #0x20, lsl #16
    cmp x11, x10
    b.ls ur_ok

    adrp x12, g_current_task
    add x12, x12, :lo12:g_current_task
    mrs x10, mpidr_el1
    and x10, x10, #0xff
    ldr x12, [x12, x10, lsl #3]
    adrp x13, g_task_group_id
    add x13, x13, :lo12:g_task_group_id
    ldr x12, [x13, x12, lsl #3]
    cmp x12, #MAX_TASKS
    b.hs ur_bad

    // 2. Mapped FB window: [0x4010000000, user_task_fb_end[cur])
    adrp x13, user_task_fb_end
    add x13, x13, :lo12:user_task_fb_end
    ldr x10, [x13, x12, lsl #3]
    cbz x10, 1f
    movz x9, #0x40, lsl #32
    movk x9, #0x1000, lsl #16
    cmp x0, x9
    b.lo 1f
    cmp x11, x10
    b.ls ur_ok
1:
    // 3. Large private >2MB slab: [0x4020000000, user_task_big_end[cur])
    adrp x13, user_task_big_end
    add x13, x13, :lo12:user_task_big_end
    ldr x10, [x13, x12, lsl #3]
    cbz x10, 2f
    movz x9, #0x40, lsl #32
    movk x9, #0x2000, lsl #16
    cmp x0, x9
    b.lo 2f
    cmp x11, x10
    b.ls ur_ok
2:
    // 4. Shared IPC/weights window: [0x4030000000, user_task_shm_end[cur])
    adrp x13, user_task_shm_end
    add x13, x13, :lo12:user_task_shm_end
    ldr x10, [x13, x12, lsl #3]
    cbz x10, ur_bad
    movz x9, #0x40, lsl #32
    movk x9, #0x3000, lsl #16
    cmp x0, x9
    b.lo ur_bad
    cmp x11, x10
    b.hi ur_bad
ur_ok:
    mov x0, #0
    ret
ur_bad:
    mov x0, #EFAULT
    ret
.size user_range_ok, . - user_range_ok


// ---- copy helpers ------------------------------------------------------
// copy_from_user(x0 = kernel dst, x1 = user src, x2 = len) -> x0 = 0/-EFAULT
.global copy_from_user
.type copy_from_user, @function
copy_from_user:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0
    mov x20, x1
    mov x21, x2                      // len
    mov x0, x1
    mov x1, x2
    bl user_range_ok
    cbnz x0, cfu_done

    cbz x21, cfu_ok
cfu_loop:
    ldrb w9, [x20], #1
    strb w9, [x19], #1
    subs x21, x21, #1
    b.ne cfu_loop
cfu_ok:
    mov x0, #0
cfu_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size copy_from_user, . - copy_from_user

// copy_to_user(x0 = user dst, x1 = kernel src, x2 = len) -> x0 = 0/-EFAULT
.global copy_to_user
.type copy_to_user, @function
copy_to_user:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!

    mov x19, x0
    mov x20, x1
    mov x21, x2                      // len
    mov x1, x2
    bl user_range_ok
    cbnz x0, ctu_done

    cbz x21, ctu_ok
ctu_loop:
    ldrb w9, [x20], #1
    strb w9, [x19], #1
    subs x21, x21, #1
    b.ne ctu_loop
ctu_ok:
    mov x0, #0
ctu_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.size copy_to_user, . - copy_to_user

.section .rodata
aina_part_cache:
    .asciz "cache"
