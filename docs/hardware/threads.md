# User threads

Issue #170. The current one-to-one model represents each user thread as a
schedulable task with its own TCB, kernel stack, user stack pointer, saved
integer/NEON context, and exit status. Sibling threads share the creator's
TTBR0 and process-group identity.

## API

`SYS_THREAD_CREATE` (38) takes `x0=entry`, `x1=user_stack_top`, and `x2=arg`;
it validates the entry and stack against the caller's mapped user windows and
returns a thread ID. The first user instruction sees `x0=arg`. The caller must
provide a distinct, mapped stack for each thread.

`aina_thread_create`, `aina_thread_yield`, `aina_thread_exit`, and
`aina_thread_join` are wrappers in `user/lib/libaina.S`. Yield and exit use the
existing syscalls 2 and 0. Join uses `SYS_WAIT` (15) on the child thread ID and
can write its exit status to a shared user address.

## Shared process state

The scheduler's `g_task_group_id` maps each thread ID to its process group.
Threads report the group ID through `getpid`, share AINA-FS descriptor ownership
and the process IPC mailbox, and use the same group mappings for framebuffer,
shared-memory, and mmap windows. Child thread TCBs retain the creating thread ID
as their parent so that it can join them.

## Verification and limits

`make PLATFORM=qemu threadelf` builds the dedicated image. The scheduler test
starts two sibling threads with separate stacks; they check their shared
process ID, increment one shared counter under an atomic user mutex, exit, and
are joined with status checks. The test prints `THREADS_PASS` on success.

Thread priorities inherit the creator's effective priority. Thread-local
storage setup, process-wide exit semantics, and splitting LLM inference across
threads remain future work. The thread test demonstrates shared state and
scheduling; it does not claim LLM parallel speedup.
