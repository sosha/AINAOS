// include/syscall_abi.inc — Single source of truth for AINAOS syscall numbers.
// Shared between kernel/syscall* and user/lib/libaina.S.

.ifndef AINAOS_SYSCALL_ABI_INC
.equ AINAOS_SYSCALL_ABI_INC, 1

.equ SYS_EXIT,               0
.equ SYS_WRITE,              1
.equ SYS_YIELD,              2
.equ SYS_PEEK,               3
.equ SYS_POKE,               4
.equ SYS_READ,               5
.equ SYS_SLEEP,              6
.equ SYS_GETPID,             7
.equ SYS_TIME,               8
.equ SYS_FB_INFO,            9
.equ SYS_FB_FLUSH,          10
.equ SYS_INPUT_READ,        11
.equ SYS_IPC_SEND,          12
.equ SYS_IPC_RECV,          13
.equ SYS_SHM_MAP,           14
.equ SYS_WAIT,              15
.equ SYS_EXEC,              16
.equ SYS_KILL,              17
.equ SYS_MOUNT,             18
.equ SYS_AINA_MOUNT,        19
.equ SYS_AINA_OPEN,         20
.equ SYS_AINA_READ,         21
.equ SYS_AINA_WRITE,        22
.equ SYS_AINA_CLOSE,        23
.equ SYS_AINA_LSEEK,        24
.equ SYS_AINA_FSTAT,        25
.equ SYS_AINA_UNLINK,       26
.equ SYS_REBOOT,            27
.equ SYS_POWEROFF,          28
.equ SYS_AINA_MKDIR,        29
.equ SYS_AINA_RENAME,       30
.equ SYS_AINA_READDIR,      31
.equ SYS_AINA_STATFS,       32
.equ SYS_TASK_LIST,         33
.equ SYS_EXPDB_LOG,         34
.equ SYS_TOUCH_READ,        35
.equ SYS_AI_START,          36
.equ SYS_MMAP,              37
.equ SYS_THREAD_CREATE,     38
.equ SYS_AINA_OVERLAY_MOUNT,39
.equ SYS_AINA_RMDIR,        40

.endif
