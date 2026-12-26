# AINAOS top-level build.
#
# The runtime is AArch64 assembly only. Python is tooling.
# See docs/build.md for targets, budgets and gates.

CROSS_COMPILE ?= aarch64-linux-gnu-
CC            := $(CROSS_COMPILE)gcc
LD            := $(CROSS_COMPILE)ld
OBJCOPY       := $(CROSS_COMPILE)objcopy
PYTHON        ?= python3
PLATFORM      ?= qemu
UART_QEMU := 1
UART_MT6795 := 0

ifneq ($(PLATFORM),qemu)
    UART_QEMU := 0
    UART_MT6795 := 1
endif

BUILD   := build
TARGET  := $(BUILD)/ainaos.$(PLATFORM).elf
FLAT    := $(BUILD)/ainaos.$(PLATFORM).bin
NOSYM   := $(BUILD)/ainaos.$(PLATFORM).nosym.elf
SYMTAB  := $(BUILD)/symtab.$(PLATFORM).S
FAULT_ELF    := $(BUILD)/ainaos.$(PLATFORM).fault.elf
FAULT_NOSYM  := $(BUILD)/ainaos.$(PLATFORM).fault.nosym.elf
FAULT_SYMTAB := $(BUILD)/symtab.$(PLATFORM).fault.S
FAULT_EXPDB_ELF    := $(BUILD)/ainaos.$(PLATFORM).fault-expdb.elf
FAULT_EXPDB_NOSYM  := $(BUILD)/ainaos.$(PLATFORM).fault-expdb.nosym.elf
FAULT_EXPDB_SYMTAB := $(BUILD)/symtab.$(PLATFORM).fault-expdb.S
EL0_EXPDB_ELF    := $(BUILD)/ainaos.$(PLATFORM).el0-expdb.elf
EL0_EXPDB_NOSYM  := $(BUILD)/ainaos.$(PLATFORM).el0-expdb.nosym.elf
EL0_EXPDB_SYMTAB := $(BUILD)/symtab.$(PLATFORM).el0-expdb.S
CORE_ELF     := $(BUILD)/ainaos.$(PLATFORM).core.elf
CORE_NOSYM   := $(BUILD)/ainaos.$(PLATFORM).core.nosym.elf
CORE_SYMTAB  := $(BUILD)/symtab.$(PLATFORM).core.S
BUDDY_ELF    := $(BUILD)/ainaos.$(PLATFORM).buddy.elf
BUDDY_NOSYM  := $(BUILD)/ainaos.$(PLATFORM).buddy.nosym.elf
BUDDY_SYMTAB := $(BUILD)/symtab.$(PLATFORM).buddy.S
SOAK_ELF     := $(BUILD)/ainaos.$(PLATFORM).soak.elf
SOAK_NOSYM   := $(BUILD)/ainaos.$(PLATFORM).soak.nosym.elf
SOAK_SYMTAB  := $(BUILD)/symtab.$(PLATFORM).soak.S
SCHED_ELF    := $(BUILD)/ainaos.$(PLATFORM).scheddemo.elf
SCHED_NOSYM  := $(BUILD)/ainaos.$(PLATFORM).scheddemo.nosym.elf
SCHED_SYMTAB := $(BUILD)/symtab.$(PLATFORM).scheddemo.S
SYNC_ELF     := $(BUILD)/ainaos.$(PLATFORM).sync.elf
SYNC_NOSYM   := $(BUILD)/ainaos.$(PLATFORM).sync.nosym.elf
SYNC_SYMTAB  := $(BUILD)/symtab.$(PLATFORM).sync.S
SYNC_SRCS    = $(PAYLOAD_SRCS) tests/unit/sync_selftest.S
PREEMPT_ELF  := $(BUILD)/ainaos.$(PLATFORM).preempt.elf
PREEMPT_NOSYM := $(BUILD)/ainaos.$(PLATFORM).preempt.nosym.elf
PREEMPT_SYMTAB := $(BUILD)/symtab.$(PLATFORM).preempt.S
PREEMPT_SRCS = $(PAYLOAD_SRCS) tests/unit/sched_preempt_selftest.S
THREAD_ELF := $(BUILD)/ainaos.$(PLATFORM).threads.elf
THREAD_NOSYM := $(BUILD)/ainaos.$(PLATFORM).threads.nosym.elf
THREAD_SYMTAB := $(BUILD)/symtab.$(PLATFORM).threads.S
THREAD_SRCS = $(PAYLOAD_SRCS) tests/unit/thread_selftest.S
SMP_SCHED_ELF    := $(BUILD)/ainaos.$(PLATFORM).smpsched.elf
SMP_SCHED_NOSYM  := $(BUILD)/ainaos.$(PLATFORM).smpsched.nosym.elf
SMP_SCHED_SYMTAB := $(BUILD)/symtab.$(PLATFORM).smpsched.S
POLL_ELF     := $(BUILD)/ainaos.$(PLATFORM).polled.elf
POLL_NOSYM   := $(BUILD)/ainaos.$(PLATFORM).polled.nosym.elf
POLL_SYMTAB  := $(BUILD)/symtab.$(PLATFORM).polled.S
KSHELL_ELF     := $(BUILD)/ainaos.$(PLATFORM).kshell.elf
KSHELL_NOSYM   := $(BUILD)/ainaos.$(PLATFORM).kshell.nosym.elf
KSHELL_SYMTAB  := $(BUILD)/symtab.$(PLATFORM).kshell.S
KSHELL_FLAT    := $(BUILD)/ainaos.$(PLATFORM).kshell.bin
# QEMU kernshell tests use the fake PMIC/PWM block; the MT6795 hardware
# image must drive the real DISP_PWM0 registers (pwrself defines this itself).
ifeq ($(PLATFORM),qemu)
KSHELL_TEST_FLAGS := -DPWRKEY_HAL_TEST
else
KSHELL_TEST_FLAGS :=
endif
IRQ_ELF      := $(BUILD)/ainaos.$(PLATFORM).irqself.elf
IRQ_NOSYM    := $(BUILD)/ainaos.$(PLATFORM).irqself.nosym.elf
IRQ_SYMTAB   := $(BUILD)/symtab.$(PLATFORM).irqself.S
SMP_ELF      := $(BUILD)/ainaos.$(PLATFORM).smp.elf
SMP_NOSYM    := $(BUILD)/ainaos.$(PLATFORM).smp.nosym.elf
SMP_SYMTAB   := $(BUILD)/symtab.$(PLATFORM).smp.S
EL0_ELF      := $(BUILD)/ainaos.$(PLATFORM).el0.elf
EL0_NOSYM    := $(BUILD)/ainaos.$(PLATFORM).el0.nosym.elf
EL0_SYMTAB   := $(BUILD)/symtab.$(PLATFORM).el0.S
EXEC_ELF     := $(BUILD)/ainaos.$(PLATFORM).exec.elf
EXEC_NOSYM   := $(BUILD)/ainaos.$(PLATFORM).exec.nosym.elf
EXEC_SYMTAB  := $(BUILD)/symtab.$(PLATFORM).exec.S
FLAT_ELF     := $(BUILD)/flat_hello.elf
FLAT_AINA    := $(BUILD)/flat_hello.aina
APPDEMO_ELF  := $(BUILD)/appdemo.elf
APPDEMO_AINA := $(BUILD)/appdemo.aina
TYPEAHEAD_ELF := $(BUILD)/ainaos.$(PLATFORM).typeahead.elf
PREREQ_ELF    := $(BUILD)/ainaos.$(PLATFORM).prereq.elf
PREREQ_NOSYM  := $(BUILD)/ainaos.$(PLATFORM).prereq.nosym.elf
PREREQ_SYMTAB := $(BUILD)/symtab.$(PLATFORM).prereq.S
LLM_ELF       := $(BUILD)/ainaos.$(PLATFORM).llm.elf
LLM_NOSYM     := $(BUILD)/ainaos.$(PLATFORM).llm.nosym.elf
LLM_SYMTAB    := $(BUILD)/symtab.$(PLATFORM).llm.S
# Buddy/slab allocator acceptance (#168): QEMU build with -DMM_SELFTEST.
MM_ELF        := $(BUILD)/ainaos.qemu.mm.elf
MM_NOSYM      := $(BUILD)/ainaos.qemu.mm.nosym.elf
MM_SYMTAB     := $(BUILD)/symtab.qemu.mm.S
# init-as-PID-1 nested flat images (#53): gc <- svc <- init. Each level
# embeds the next via .incbin (user/init/*_blob.S), then mkainabin wraps it.
GC_ELF        := $(BUILD)/gc.elf
GC_AINA       := $(BUILD)/gc.aina
SVC_ELF       := $(BUILD)/svc.elf
SVC_AINA      := $(BUILD)/svc.aina
INITAPP_ELF   := $(BUILD)/init.elf
INIT_AINA     := $(BUILD)/init.aina
SH_ELF        := $(BUILD)/sh.elf
SH_AINA       := $(BUILD)/sh.aina
# Default-boot init variant (#53): same init app built with
# -DINIT_LOOP_DEFAULT (fallback table is just {sh}, table wraps forever
# instead of PASS+exit). Embedded by the default TARGET only; the
# acceptance images (initelf/initfself) keep the exit-after-PASS variant.
INITDAPP_ELF  := $(BUILD)/initd.elf
INITD_AINA    := $(BUILD)/initd.aina
# Kernel acceptance image (#53): -DINIT_SELFTEST boots init as PID 1.
INIT_ELF      := $(BUILD)/ainaos.$(PLATFORM).init.elf
INIT_NOSYM    := $(BUILD)/ainaos.$(PLATFORM).init.nosym.elf
INIT_SYMTAB   := $(BUILD)/symtab.$(PLATFORM).init.S
# init + AINA-FS syscall acceptance (#53): QEMU build with ainafs.S linked
# and -DINIT_SELFTEST -DFSRAM_SELFTEST (RAM-stub FS image mounted at boot;
# tests/unit/test_ainafs_syscall.sh populates /init.conf host-side).
INIFS_ELF     := $(BUILD)/ainaos.qemu.initfs.elf
INIFS_NOSYM   := $(BUILD)/ainaos.qemu.initfs.nosym.elf
INIFS_SYMTAB  := $(BUILD)/symtab.qemu.initfs.S
OVLFS_NOSYM   := $(BUILD)/ainaos.qemu.initfs.ovl.nosym.elf
OVLFS_SYMTAB  := $(BUILD)/symtab.qemu.initfs.ovl.S
OVLFS_ELF     := $(BUILD)/ainaos.qemu.initfs.ovl.elf
OVL_INITAPP_ELF := $(BUILD)/init.ovl.elf
OVL_INIT_AINA := $(BUILD)/init.ovl.aina
# expdb boot-log acceptance (#108): default QEMU payload (ainafs.S
# excluded, loop-default init blob so the {sh} fallback spawns) built
# with -DINIT_SELFTEST -DINIT_LOOP_DEFAULT -DEXPDB_BOOT_SELFTEST. The
# last define makes start.S point the MMC stub at the harness GPT
# disk before the unconditional boot expdb_init, so boot-stage records
# land in the ring; with ainafs.S absent, init's SYS_AINA_MOUNT fails
# cleanly with -ENODEV (no wild GPT-cache superblock read past the
# RAM-backed image). tests/unit/test_expdb_phase2.sh drives it.
EXPDB_ELF     := $(BUILD)/ainaos.qemu.expdb.elf
EXPDB_NOSYM   := $(BUILD)/ainaos.qemu.expdb.nosym.elf
EXPDB_SYMTAB  := $(BUILD)/symtab.qemu.expdb.S
# Stage-2 boot-wiring acceptance (#105): kernshell sources built with
# -DSTAGE2_BOOT_SELFTEST (start.S pre-sets the MMC stub base to the
# harness GPT disk so the boot-time load_stage2_from_cache finds the
# 'cache' partition, CRC-verifies, and jumps — or falls back).
# tests/unit/test_stage2_boot.sh drives it. QEMU only.
S2BOOT_ELF     := $(BUILD)/ainaos.qemu.stage2boot.elf
S2BOOT_NOSYM   := $(BUILD)/ainaos.qemu.stage2boot.nosym.elf
S2BOOT_SYMTAB  := $(BUILD)/symtab.qemu.stage2boot.S
# MMC fault-injection image (#103): QEMU build that links the real
# hal/mmc_hal.S with -DMMC_SELFTEST (fake MMIO, scripted CRC/timeout/R1
# errors) instead of the RAM stub. PLATFORM=qemu only.
MMC_ELF       := $(BUILD)/ainaos.mmcself.elf
MMC_NOSYM     := $(BUILD)/ainaos.mmcself.nosym.elf
MMC_SYMTAB    := $(BUILD)/symtab.mmcself.S
# AINA-FS write-path self-test image (#34): QEMU build with fs/ainafs/
# ainafs.S linked in (excluded from normal QEMU builds) and -DAFS_SELFTEST.
# Runs afs_write_selftest against a RAM-stub FS image (test_ainafs_write.sh).
AFS_ELF       := $(BUILD)/ainaos.afsself.elf
AFS_NOSYM     := $(BUILD)/ainaos.afsself.nosym.elf
AFS_SYMTAB    := $(BUILD)/symtab.afsself.S
GEN_SYMTAB   := tools/gen_symtab.py
MKAINABIN    := tools/mkainabin.py
LDS     := boot/linker.ld

RUNTIME_DIRS := boot kernel drivers fs user platform gui hal
PAYLOAD_SRCS := $(shell find $(RUNTIME_DIRS) -type f \( -name '*.S' -o -name '*.s' \) 2>/dev/null)

ifeq ($(PLATFORM),mt6795)
    # Keep all found files including platform/mt6795/platform_init.S,
    # platform/mt6795/fb_lk_reuse.S, hal/mmc_hal.S, fs/ainafs/ainafs.S;
    # the QEMU board file is excluded (exactly one board table per build).
    PAYLOAD_SRCS := $(filter-out platform/qemu/platform_init.S,$(PAYLOAD_SRCS))
else
    # kernel/gpt.S is kept for QEMU: hal/mmc_stub_qemu.S (UART_QEMU-only)
    # serves it a RAM GPT image so tests/unit/test_gpt.sh can exercise the
    # real parser, including corrupt-CRC rejection. overlay.S is excluded
    # too: it calls afs_* helpers that live in the filtered-out ainafs.S.
    PAYLOAD_SRCS := $(filter-out platform/mt6795/platform_init.S platform/mt6795/fb_lk_reuse.S hal/mmc_hal.S fs/ainafs/ainafs.S fs/ainafs/overlay.S,$(PAYLOAD_SRCS))
endif

# The AFS write-path self-test is linked only into its dedicated test image.
PAYLOAD_SRCS := $(filter-out fs/ainafs/ainafs_selftest.S,$(PAYLOAD_SRCS))

# Ensure start.S (entry point) is linked first so the flat binary starts at _start, not panic
PAYLOAD_SRCS := boot/start.S $(sort $(filter-out boot/start.S,$(PAYLOAD_SRCS)))
# MMC fault-injection source list (#103): real driver restored for QEMU.
MMC_SRCS      := $(filter-out hal/mmc_hal.S,$(PAYLOAD_SRCS)) hal/mmc_hal.S
# AFS self-test source list (#34): QEMU payload (ainafs.S filtered out) +
# fs/ainafs/ainafs.S and its test-only write-path self-test. Keep stub MMC
# (RAM image), not real driver.
AFS_SRCS      := $(PAYLOAD_SRCS) fs/ainafs/ainafs.S fs/ainafs/overlay.S fs/ainafs/ainafs_selftest.S

AARCH64_FLAGS := -nostdlib -nostartfiles -static -no-pie -Wl,--build-id=none
ifeq ($(UART_QEMU),1)
    AARCH64_FLAGS += -DUART_QEMU
endif
ifeq ($(UART_MT6795),1)
    AARCH64_FLAGS += -DUART_MT6795 -DPLATFORM_MT6795
endif
# Direct-to-frontbuffer stage markers (MMC hang bisection, #105/#137).
# OFF by default: marker draws fight the normal backbuffer repaint and
# corrupt the dashboard capture on device. Enable with S2_MARKERS=1.
ifeq ($(S2_MARKERS),1)
    AARCH64_FLAGS += -DS2_MARKERS
endif
# Ring-visible MMC/loader stage notes with dashboard repaint after each
# stage (MMC hang bisection, #105/#137). OFF by default; enable with
# MMC_STAGE_NOTES=1 on the MT6795 diag build only.
ifeq ($(MMC_STAGE_NOTES),1)
    AARCH64_FLAGS += -DMMC_STAGE_NOTES
endif
# Direct-to-frontbuffer shell_run stage markers (kernshell HW hang bisection).
# OFF by default. Enable with SHELL_MARKERS=1 on the MT6795 diag build only.
ifeq ($(SHELL_MARKERS),1)
    AARCH64_FLAGS += -DSHELL_MARKERS
endif
# Expdb-only shell markers (no FB draw/flush side-effects; Build A bisection).
ifeq ($(SHELL_EXPDB_ONLY),1)
    AARCH64_FLAGS += -DSHELL_EXPDB_ONLY
endif
# start.S boot-branch expdb checkpoints only (Build A1 bisection vs shell logs).
ifeq ($(START_MARKERS),1)
    AARCH64_FLAGS += -DSTART_MARKERS
endif

.PHONY: all build qemu bootimg stage2 stage2full test size check check-no-c check-no-blobs clean help selftest resetself pwrself usbself faultelf faultexpdbelf el0expdbelf coreelf buddyelf soakelf scheddemo syncelf preemptelf threadelf smpsched smpschedelf shellpoll kernshell kshellimg llmfself fbhello irqself smpelf el0elf execelf typeaheadelf prereqelf llmelf mmcselfelf afsselfelf initelf initfself expdbelf stage2bootelf timer-soak log batauxelf ledelf

all: check
	@if [ -n "$(PAYLOAD_SRCS)" ]; then \
		$(MAKE) --no-print-directory build; \
	else \
		echo "AINAOS: no payload sources yet."; \
		echo "Skeleton is valid. Next: issue #11 (boot/start.S)."; \
	fi

build: $(TARGET)

# Default boot (#53): PID 1 init + EL0 shell service. The default TARGET
# is built with -DINIT_SELFTEST -DINIT_LOOP_DEFAULT so boot/start.S boots
# the embedded loop-forever init (initd.aina) as task 1 instead of the EL1
# kernel shell. The kernel shell remains available via `make kernshell`
# (and the polled variant via `make shellpoll`).
$(TARGET): $(PAYLOAD_SRCS) $(LDS) $(SYMTAB) $(INITD_AINA) $(APPDEMO_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DINIT_SELFTEST -DINIT_LOOP_DEFAULT -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(SYMTAB)
	$(OBJCOPY) -O binary $@ $(FLAT)
	@echo "built $@ and $(FLAT)"

# Two-pass link for the fault symbol table: link once without it, read the
# text addresses with nm, then link the same sources plus the table. The table
# lives in .rodata after .text, so text addresses do not move between passes.
$(NOSYM): $(PAYLOAD_SRCS) $(LDS) $(INITD_AINA) $(APPDEMO_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DINIT_SELFTEST -DINIT_LOOP_DEFAULT -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(SYMTAB): $(NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(NOSYM) --out $@

# Fault self-test image (issue #21): same sources, plus -DFAULT_SELFTEST.
$(FAULT_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DFAULT_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(FAULT_SYMTAB): $(FAULT_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(FAULT_NOSYM) --out $@

$(FAULT_ELF): $(PAYLOAD_SRCS) $(LDS) $(FAULT_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DFAULT_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(FAULT_SYMTAB)

faultelf: $(FAULT_ELF)

# Fault logging acceptance image (#225): initialize expdb before running the
# fault self-test so guarded and panic-path records can be decoded from the ring.
$(FAULT_EXPDB_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DFAULT_SELFTEST -DFAULT_EXPDB_SELFTEST -DEXPDB_BOOT_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(FAULT_EXPDB_SYMTAB): $(FAULT_EXPDB_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(FAULT_EXPDB_NOSYM) --out $@

$(FAULT_EXPDB_ELF): $(PAYLOAD_SRCS) $(LDS) $(FAULT_EXPDB_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DFAULT_SELFTEST -DFAULT_EXPDB_SELFTEST -DEXPDB_BOOT_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(FAULT_EXPDB_SYMTAB)

faultexpdbelf: $(FAULT_EXPDB_ELF)

# Core acceptance self-test image (#23 timer, #24 scheduler).
$(CORE_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DCORE_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(CORE_SYMTAB): $(CORE_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(CORE_NOSYM) --out $@

$(CORE_ELF): $(PAYLOAD_SRCS) $(LDS) $(CORE_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DCORE_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(CORE_SYMTAB)

coreelf: $(CORE_ELF)

# Buddy allocator self-test image (#168): tests allocation, freeing, and slab layer.
$(BUDDY_NOSYM): $(PAYLOAD_SRCS) $(LDS) $(APPDEMO_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DBUDDY_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(BUDDY_SYMTAB): $(BUDDY_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(BUDDY_NOSYM) --out $@

$(BUDDY_ELF): $(PAYLOAD_SRCS) $(LDS) $(BUDDY_SYMTAB) $(APPDEMO_AINA)
	$(CC) $(AARCH64_FLAGS) -DBUDDY_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(BUDDY_SYMTAB)

buddyelf: $(BUDDY_ELF)

# 10-minute tick-stability soak. Opt-in: not part of `make test`.
$(SOAK_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DCORE_SELFTEST -DTIMER_SOAK -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(SOAK_SYMTAB): $(SOAK_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(SOAK_NOSYM) --out $@

$(SOAK_ELF): $(PAYLOAD_SRCS) $(LDS) $(SOAK_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DCORE_SELFTEST -DTIMER_SOAK -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(SOAK_SYMTAB)

soakelf: $(SOAK_ELF)

# Sync primitive self-test (issue #171): atomic ops, spinlocks, mutex, sem.
$(SYNC_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DSYNC_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(SYNC_SYMTAB): $(SYNC_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(SYNC_NOSYM) --out $@

$(SYNC_ELF): $(PAYLOAD_SRCS) $(LDS) $(SYNC_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DSYNC_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(SYNC_SYMTAB)

syncelf: $(SYNC_ELF)

# T1/T2 scheduler demo image (issue #24 acceptance: visible alternation).
$(SCHED_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DSCHED_DEMO -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(SCHED_SYMTAB): $(SCHED_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(SCHED_NOSYM) --out $@

$(SCHED_ELF): $(PAYLOAD_SRCS) $(LDS) $(SCHED_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DSCHED_DEMO -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(SCHED_SYMTAB)

scheddemo: $(SCHED_ELF)

# Synchronization primitive acceptance (#212), including blocked sem_wait wake.
$(SYNC_NOSYM): $(SYNC_SRCS) $(LDS) $(APPDEMO_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DSYNC_SELFTEST -T $(LDS) -o $@ $(SYNC_SRCS)

$(SYNC_SYMTAB): $(SYNC_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(SYNC_NOSYM) --out $@

$(SYNC_ELF): $(SYNC_SRCS) $(LDS) $(SYNC_SYMTAB) $(APPDEMO_AINA)
	$(CC) $(AARCH64_FLAGS) -DSYNC_SELFTEST -T $(LDS) -o $@ $(SYNC_SRCS) $(SYNC_SYMTAB)

syncelf: $(SYNC_ELF)

# Dedicated EL0 timer-preemption acceptance image.
$(PREEMPT_NOSYM): $(PREEMPT_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DSCHED_PREEMPT_SELFTEST -T $(LDS) -o $@ $(PREEMPT_SRCS)

$(PREEMPT_SYMTAB): $(PREEMPT_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(PREEMPT_NOSYM) --out $@

$(PREEMPT_ELF): $(PREEMPT_SRCS) $(LDS) $(PREEMPT_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DSCHED_PREEMPT_SELFTEST -T $(LDS) -o $@ $(PREEMPT_SRCS) $(PREEMPT_SYMTAB)

preemptelf: $(PREEMPT_ELF)

# User-thread creation, shared address space, synchronization and join test.
$(THREAD_NOSYM): $(THREAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DTHREAD_SELFTEST -T $(LDS) -o $@ $(THREAD_SRCS)

$(THREAD_SYMTAB): $(THREAD_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(THREAD_NOSYM) --out $@

$(THREAD_ELF): $(THREAD_SRCS) $(LDS) $(THREAD_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DTHREAD_SELFTEST -T $(LDS) -o $@ $(THREAD_SRCS) $(THREAD_SYMTAB)

threadelf: $(THREAD_ELF)

# SMP scheduler / load-balancing acceptance image (#182): four CPU-bound
# kernel tasks spread across four cores. QEMU only (-smp 4).
$(SMP_SCHED_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DSMP_SCHED -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(SMP_SCHED_SYMTAB): $(SMP_SCHED_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(SMP_SCHED_NOSYM) --out $@

$(SMP_SCHED_ELF): $(PAYLOAD_SRCS) $(LDS) $(SMP_SCHED_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DSMP_SCHED -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(SMP_SCHED_SYMTAB)

smpschedelf: $(SMP_SCHED_ELF)
smpsched: $(SMP_SCHED_ELF)

# Polled-RX shell image: exercises the uart_getc_nb hardware fallback used on
# MT6795 until its UART IRQ is wired. Built from the same kernel sources.
$(POLL_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DSHELL_POLLED -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(POLL_SYMTAB): $(POLL_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(POLL_NOSYM) --out $@

$(POLL_ELF): $(PAYLOAD_SRCS) $(LDS) $(POLL_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DSHELL_POLLED -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(POLL_SYMTAB)

shellpoll: $(POLL_ELF)

# Kernel-shell boot image (#53): the pre-init-switch default — EL1 kernel
# shell as task 1 (interrupt-driven RX). The kernel-shell acceptance tests
# (test_shell/test_gui/test_llm/test_gpt/test_fb/test_expdb/test_storage)
# build this target explicitly now that the default boot is init+EL0 sh.
$(KSHELL_NOSYM): $(PAYLOAD_SRCS) $(LDS) $(APPDEMO_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) $(KSHELL_TEST_FLAGS) -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(KSHELL_SYMTAB): $(KSHELL_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(KSHELL_NOSYM) --out $@

$(KSHELL_ELF): $(PAYLOAD_SRCS) $(LDS) $(KSHELL_SYMTAB) $(APPDEMO_AINA)
	$(CC) $(AARCH64_FLAGS) $(KSHELL_TEST_FLAGS) -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(KSHELL_SYMTAB)

kernshell: $(KSHELL_ELF)

# Flashable kernshell boot image: the linker output is an ELF and LK jumps to
# the first byte of the decompressed payload, so an ELF header boots nothing.
# Flatten with objcopy first, then wrap it like `bootimg` (2026-12-14 no-boot:
# an ELF was packaged instead of the flat binary).
$(KSHELL_FLAT): $(KSHELL_ELF)
	$(OBJCOPY) -O binary $< $@

kshellimg: $(KSHELL_FLAT)
ifeq ($(UART_MT6795),1)
	$(PYTHON) tools/mkbootimg.py --mtk-gz-dtb --kernel $(KSHELL_FLAT) --out $(BUILD)/boot-kshell.img
else
	$(PYTHON) tools/mkbootimg.py --kernel $(KSHELL_FLAT) --out $(BUILD)/boot-kshell.img
endif

# LLM AINA-FS load test image (#68): kernshell sources + fs/ainafs with
# -DFSRAM_SELFTEST (RAM FS image at 0x46000000 mounted at boot), for
# the shell `llm load <path>` weights-from-disk path.
LLMFS_ELF     := $(BUILD)/ainaos.$(PLATFORM).llmfs.elf
LLMFS_NOSYM   := $(BUILD)/ainaos.$(PLATFORM).llmfs.nosym.elf
LLMFS_SYMTAB  := $(BUILD)/symtab.$(PLATFORM).llmfs.S

$(LLMFS_NOSYM): $(AFS_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DFSRAM_SELFTEST -T $(LDS) -o $@ $(AFS_SRCS)

$(LLMFS_SYMTAB): $(LLMFS_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(LLMFS_NOSYM) --out $@

$(LLMFS_ELF): $(AFS_SRCS) $(LDS) $(LLMFS_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DFSRAM_SELFTEST -T $(LDS) -o $@ $(AFS_SRCS) $(LLMFS_SYMTAB)

llmfself: $(LLMFS_ELF)

# Reset fallback test image (#48): full payload + hal/reset_hal.S with
# -DRESET_HAL_TEST (fake TOPRGU register file). Used by
# tests/unit/test_reset.sh to force the shell `reboot --fallback`
# path without EL3.
RESET_ELF     := $(BUILD)/ainaos.$(PLATFORM).resetself.elf
RESET_NOSYM  := $(BUILD)/ainaos.$(PLATFORM).resetself.nosym.elf
RESET_SYMTAB := $(BUILD)/symtab.$(PLATFORM).resetself.S

$(RESET_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DRESET_HAL_TEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(RESET_SYMTAB): $(RESET_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(RESET_NOSYM) --out $@

$(RESET_ELF): $(PAYLOAD_SRCS) $(LDS) $(RESET_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DRESET_HAL_TEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(RESET_SYMTAB)

resetself: $(RESET_ELF)

# AUXADC battery test image (#47): full payload + hal/charger_hal.S with
# -DBAT_AUXADC_TEST (fake PMIC register file + scripted ADC0 raw), used
# by tests/unit/test_battery_aux.sh to drive battery_mv's MT6332
# BATSNS sequence on QEMU.
BATAUX_ELF     := $(BUILD)/ainaos.$(PLATFORM).batauxelf.elf
BATAUX_NOSYM   := $(BUILD)/ainaos.$(PLATFORM).batauxelf.nosym.elf
BATAUX_SYMTAB  := $(BUILD)/symtab.$(PLATFORM).batauxelf.S

$(BATAUX_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DBAT_AUXADC_TEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(BATAUX_SYMTAB): $(BATAUX_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(BATAUX_NOSYM) --out $@

$(BATAUX_ELF): $(PAYLOAD_SRCS) $(LDS) $(BATAUX_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DBAT_AUXADC_TEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(BATAUX_SYMTAB)

batauxelf: $(BATAUX_ELF)

# LED/vibrator blink-channel test image (#18): full payload +
# hal/led_hal.S with -DLED_HAL_TEST (fake PMIC regfile; CON12 EN
# writes logged as a transition sequence). Used by
# tests/unit/test_led.sh (`ledtest` shell command).
LED_ELF     := $(BUILD)/ainaos.$(PLATFORM).ledelf.elf
LED_NOSYM   := $(BUILD)/ainaos.$(PLATFORM).ledelf.nosym.elf
LED_SYMTAB  := $(BUILD)/symtab.$(PLATFORM).ledelf.S

$(LED_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DLED_HAL_TEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(LED_SYMTAB): $(LED_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(LED_NOSYM) --out $@

$(LED_ELF): $(PAYLOAD_SRCS) $(LDS) $(LED_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DLED_HAL_TEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(LED_SYMTAB)

ledelf: $(LED_ELF)

# Power-key/backlight test image (#46): full payload + hal/pwrkey_hal.S
# and hal/pwm_hal.S with -DPWRKEY_HAL_TEST (fake PMIC status and fake
# DISP_PWM0 register file). Used by tests/unit/test_pwrkey.sh to drive
# the shell `pwrkey` command without a PMIC or panel.
PWR_ELF     := $(BUILD)/ainaos.$(PLATFORM).pwrself.elf
PWR_NOSYM  := $(BUILD)/ainaos.$(PLATFORM).pwrself.nosym.elf
PWR_SYMTAB := $(BUILD)/symtab.$(PLATFORM).pwrself.S

$(PWR_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DPWRKEY_HAL_TEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(PWR_SYMTAB): $(PWR_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(PWR_NOSYM) --out $@

$(PWR_ELF): $(PAYLOAD_SRCS) $(LDS) $(PWR_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DPWRKEY_HAL_TEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(PWR_SYMTAB)

pwrself: $(PWR_ELF)

# USB EP0 test image (#58): full payload + hal/usb_ep0.S with
# -DUSB_EP0_TEST (fake MUSB HDRC regfile + FIFO capture). Used by
# tests/unit/test_usb_ep0.sh to drive the EP0 state machine.
USB_ELF     := $(BUILD)/ainaos.$(PLATFORM).usbself.elf
USB_NOSYM  := $(BUILD)/ainaos.$(PLATFORM).usbself.nosym.elf
USB_SYMTAB := $(BUILD)/symtab.$(PLATFORM).usbself.S

$(USB_NOSYM): $(PAYLOAD_SRCS) $(LDS) $(APPDEMO_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DUSB_EP0_TEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(USB_SYMTAB): $(USB_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(USB_NOSYM) --out $@

$(USB_ELF): $(PAYLOAD_SRCS) $(LDS) $(USB_SYMTAB) $(APPDEMO_AINA)
	$(CC) $(AARCH64_FLAGS) -DUSB_EP0_TEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(USB_SYMTAB)

usbself: $(USB_ELF)

# Unknown/spurious IRQ self-test image (issue #22).
$(IRQ_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DIRQ_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(IRQ_SYMTAB): $(IRQ_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(IRQ_NOSYM) --out $@

$(IRQ_ELF): $(PAYLOAD_SRCS) $(LDS) $(IRQ_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DIRQ_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(IRQ_SYMTAB)

irqself: $(IRQ_ELF)

# SMP bring-up image (issue #25): start the secondaries via PSCI CPU_ON.
$(SMP_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DSMP_BRINGUP -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(SMP_SYMTAB): $(SMP_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(SMP_NOSYM) --out $@

$(SMP_ELF): $(PAYLOAD_SRCS) $(LDS) $(SMP_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DSMP_BRINGUP -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(SMP_SYMTAB)

smpelf: $(SMP_ELF)

# EL0 / syscall acceptance image (#51): one embedded user program runs at EL0.
$(EL0_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DEL0_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(EL0_SYMTAB): $(EL0_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(EL0_NOSYM) --out $@

$(EL0_ELF): $(PAYLOAD_SRCS) $(LDS) $(EL0_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DEL0_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(EL0_SYMTAB)

el0elf: $(EL0_ELF)

# EL0 fault persistence acceptance image (#225): run the existing EL0
# isolation probe with expdb backed by the harness-provided RAM GPT disk.
$(EL0_EXPDB_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DEL0_SELFTEST -DEXPDB_BOOT_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(EL0_EXPDB_SYMTAB): $(EL0_EXPDB_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(EL0_EXPDB_NOSYM) --out $@

$(EL0_EXPDB_ELF): $(PAYLOAD_SRCS) $(LDS) $(EL0_EXPDB_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DEL0_SELFTEST -DEXPDB_BOOT_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(EL0_EXPDB_SYMTAB)

el0expdbelf: $(EL0_EXPDB_ELF)

# Flat AINA user binary (#52): linked at the fixed user window, wrapped by
# tools/mkainabin.py, then embedded into the loader acceptance image.
$(FLAT_ELF): user/flat_hello.S user/lib/libaina.S user/flat.ld
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DFLAT_USER_BUILD -DLIBAINA_BUILD -T user/flat.ld -o $@ user/flat_hello.S user/lib/libaina.S

$(FLAT_AINA): $(FLAT_ELF) $(MKAINABIN)
	$(PYTHON) $(MKAINABIN) --elf $(FLAT_ELF) --out $@

# EL0 framebuffer example (#56): draws via SYS_FB_INFO mapped FB +
# SYS_FB_FLUSH, self-verifies by readback. Exercised as an init
# service by tests/unit/test_fbhello.sh.
FBHELLO_ELF  := $(BUILD)/fbhello.elf
FBHELLO_AINA := $(BUILD)/fbhello.aina

$(FBHELLO_ELF): user/fbhello.S user/lib/libaina.S user/flat.ld
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DFLAT_USER_BUILD -DLIBAINA_BUILD -T user/flat.ld -o $@ user/fbhello.S user/lib/libaina.S

$(FBHELLO_AINA): $(FBHELLO_ELF) $(MKAINABIN)
	$(PYTHON) $(MKAINABIN) --elf $(FBHELLO_ELF) --out $@

fbhello: $(FBHELLO_AINA)

# Windowed EL0 demo app (#56): draws into its compositor surface
# (SYS_FB_INFO window geometry) and loops on SYS_TOUCH_READ. Embedded
# into the kernel images via user/appdemo_blob.S; launched by touch
# from the HOME AppDemo tile (APP.DEMO capability, kernel/win.S).
$(APPDEMO_ELF): user/appdemo.S user/lib/libaina.S user/flat.ld
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DFLAT_USER_BUILD -DLIBAINA_BUILD -T user/flat.ld -o $@ user/appdemo.S user/lib/libaina.S

$(APPDEMO_AINA): $(APPDEMO_ELF) $(MKAINABIN)
	$(PYTHON) $(MKAINABIN) --elf $(APPDEMO_ELF) --out $@

appdemo: $(APPDEMO_AINA)

$(EXEC_NOSYM): $(PAYLOAD_SRCS) $(LDS) $(FLAT_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DEXEC_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(EXEC_SYMTAB): $(EXEC_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(EXEC_NOSYM) --out $@

$(EXEC_ELF): $(PAYLOAD_SRCS) $(LDS) $(EXEC_SYMTAB) $(FLAT_AINA)
	$(CC) $(AARCH64_FLAGS) -DEXEC_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(EXEC_SYMTAB)

execelf: $(EXEC_ELF)

# Boot-time type-ahead image (#100): the default shell image plus a ~300 ms
# hold after uart_init enables RX. That gives the host test a deterministic
# window to deliver input before the shell exists, without weakening the check
# (bytes are still dropped if RX is disabled during boot).
$(TYPEAHEAD_ELF): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DUART_RX_HOLD -T $(LDS) -o $@ $(PAYLOAD_SRCS)

typeaheadelf: $(TYPEAHEAD_ELF)

# Combined #112/#118 prerequisites acceptance image (NEON, >2MB slabs, IPC, FB, reap).
$(PREREQ_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DPREREQ_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(PREREQ_SYMTAB): $(PREREQ_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(PREREQ_NOSYM) --out $@

$(PREREQ_ELF): $(PAYLOAD_SRCS) $(LDS) $(PREREQ_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DPREREQ_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(PREREQ_SYMTAB)

prereqelf: $(PREREQ_ELF)

# Resident background LLM runtime & harness acceptance image (#67, #68, #69).
$(LLM_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DLLM_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(LLM_SYMTAB): $(LLM_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(LLM_NOSYM) --out $@

$(LLM_ELF): $(PAYLOAD_SRCS) $(LDS) $(LLM_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DLLM_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(LLM_SYMTAB)

llmelf: $(LLM_ELF)

# Buddy/slab allocator acceptance image (#168): QEMU/virt only.
$(MM_NOSYM): $(PAYLOAD_SRCS) $(LDS) $(APPDEMO_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DMM_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(MM_SYMTAB): $(MM_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(MM_NOSYM) --out $@

$(MM_ELF): $(PAYLOAD_SRCS) $(LDS) $(MM_SYMTAB) $(APPDEMO_AINA)
	$(CC) $(AARCH64_FLAGS) -DMM_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(MM_SYMTAB)

mmelf: $(MM_ELF)

# Power-button self-test image (#188/#192): QEMU/virt only, builds a
# kernel with the fake PMIC/PWM register block so test_settings.sh can
# exercise the Settings screen (brightness/volume taps, pwm_set_level).
# (Target handled by the parameterized $(PWR_ELF)/$(PWR_SYMTAB) rules above.)

# MMC fault-injection image (#103): real MSDC driver + fake MMIO. The
# -DMMC_SELFTEST build swaps mmc_reg_read/write for a scripted register
# block and runs mmc_fault_selftest during boot (tests/unit/test_mmc.sh).
# QEMU/virt only: PLATFORM=mt6795 would also run platform_init first.
$(MMC_NOSYM): $(MMC_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DMMC_SELFTEST -T $(LDS) -o $@ $(MMC_SRCS)

$(MMC_SYMTAB): $(MMC_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(MMC_NOSYM) --out $@

$(MMC_ELF): $(MMC_SRCS) $(LDS) $(MMC_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DMMC_SELFTEST -T $(LDS) -o $@ $(MMC_SRCS) $(MMC_SYMTAB)

mmcselfelf: $(MMC_ELF)

# AINA-FS write-path self-test image (#34): QEMU build with fs/ainafs/ainafs.S
# linked in and -DAFS_SELFTEST. boot/start.S points the MMC stub at the RAM
# image (0x46000000) and runs afs_write_selftest (mount/create/write/read/
# unlink incl. direct/ind1/ind2). tests/unit/test_ainafs_write.sh drives it.
# QEMU/virt only.
$(AFS_NOSYM): $(AFS_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DAFS_SELFTEST -T $(LDS) -o $@ $(AFS_SRCS)

$(AFS_SYMTAB): $(AFS_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(AFS_NOSYM) --out $@

$(AFS_ELF): $(AFS_SRCS) $(LDS) $(AFS_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DAFS_SELFTEST -T $(LDS) -o $@ $(AFS_SRCS) $(AFS_SYMTAB)

afsselfelf: $(AFS_ELF)

# init-as-PID-1 nested flat images (#53): gc (grandchild) <- svc (service)
# <- init (PID 1). Each binary embeds the next via .incbin, so SYS_EXEC from
# EL0 hands flat_exec a complete image out of the caller's own slab. The EL0
# shell (user/sh/sh.S) is a sibling service image embedded into init the
# same way; init execs it for table entries named "sh".
$(GC_ELF): user/init/gc.S user/flat.ld
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DGC_USER_BUILD -T user/flat.ld -o $@ user/init/gc.S

$(GC_AINA): $(GC_ELF) $(MKAINABIN)
	$(PYTHON) $(MKAINABIN) --elf $(GC_ELF) --out $@

$(SVC_ELF): user/init/svc.S user/init/svc_blob.S user/flat.ld $(GC_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DSVC_USER_BUILD -T user/flat.ld -o $@ user/init/svc.S user/init/svc_blob.S

$(SVC_AINA): $(SVC_ELF) $(MKAINABIN)
	$(PYTHON) $(MKAINABIN) --elf $(SVC_ELF) --out $@

$(SH_ELF): user/sh/sh.S user/flat.ld
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DSH_USER_BUILD -T user/flat.ld -o $@ user/sh/sh.S

$(SH_AINA): $(SH_ELF) $(MKAINABIN)
	$(PYTHON) $(MKAINABIN) --elf $(SH_ELF) --out $@

$(INITAPP_ELF): user/init/init.S user/init/init_blob.S user/init/sh_blob.S user/flat.ld $(SVC_AINA) $(SH_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DINIT_USER_BUILD -T user/flat.ld -o $@ user/init/init.S user/init/init_blob.S user/init/sh_blob.S

$(INIT_AINA): $(INITAPP_ELF) $(MKAINABIN)
	$(PYTHON) $(MKAINABIN) --elf $(INITAPP_ELF) --out $@

# Default-boot init variant (#53): -DINIT_LOOP_DEFAULT (fallback {sh},
# wrap/respawn forever, never PASS+exit). Used only by the default TARGET.
$(INITDAPP_ELF): user/init/init.S user/init/init_blob.S user/init/sh_blob.S user/flat.ld $(SVC_AINA) $(SH_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DINIT_USER_BUILD -DINIT_LOOP_DEFAULT -T user/flat.ld -o $@ user/init/init.S user/init/init_blob.S user/init/sh_blob.S

$(INITD_AINA): $(INITDAPP_ELF) $(MKAINABIN)
	$(PYTHON) $(MKAINABIN) --elf $(INITDAPP_ELF) --out $@

# Kernel acceptance image (#53): same payload plus the embedded init image
# (user/init/init_image.S) and -DINIT_SELFTEST, which boots init as PID 1.
# tests/unit/test_init53.sh drives it.
$(INIT_NOSYM): $(PAYLOAD_SRCS) $(LDS) $(INIT_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DINIT_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(INIT_SYMTAB): $(INIT_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(INIT_NOSYM) --out $@

$(INIT_ELF): $(PAYLOAD_SRCS) $(LDS) $(INIT_SYMTAB) $(INIT_AINA)
	$(CC) $(AARCH64_FLAGS) -DINIT_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(INIT_SYMTAB)

initelf: $(INIT_ELF)

# init + AINA-FS syscall acceptance (#53): AFS sources (ainafs.S restored)
# with -DINIT_SELFTEST -DFSRAM_SELFTEST. tests/unit/test_ainafs_syscall.sh
# loads a host-populated FS image at 0x46000000; init must mount-report,
# open/read/close /init.conf through the new syscalls, then supervise.
$(INIFS_NOSYM): $(AFS_SRCS) $(LDS) $(INIT_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DINIT_SELFTEST -DFSRAM_SELFTEST -T $(LDS) -o $@ $(AFS_SRCS)

$(INIFS_SYMTAB): $(INIFS_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(INIFS_NOSYM) --out $@

$(INIFS_ELF): $(AFS_SRCS) $(LDS) $(INIFS_SYMTAB) $(INIT_AINA)
	$(CC) $(AARCH64_FLAGS) -DINIT_SELFTEST -DFSRAM_SELFTEST -T $(LDS) -o $@ $(AFS_SRCS) $(INIFS_SYMTAB)

initfself: $(INIFS_ELF)

# Overlay syscall runtime scenario (#184): same AINA-FS RAM harness with a
# host-populated lower tree and PID 1 mounting inode 4 as the upper root.
$(OVL_INITAPP_ELF): user/init/init.S user/init/init_blob.S user/init/sh_blob.S user/flat.ld $(SVC_AINA) $(SH_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DINIT_USER_BUILD -DAFS_OVERLAY_SELFTEST -T user/flat.ld -o $@ user/init/init.S user/init/init_blob.S user/init/sh_blob.S

$(OVL_INIT_AINA): $(OVL_INITAPP_ELF) $(MKAINABIN)
	$(PYTHON) $(MKAINABIN) --elf $(OVL_INITAPP_ELF) --out $@

$(OVLFS_NOSYM): $(AFS_SRCS) $(LDS) $(OVL_INIT_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DINIT_SELFTEST -DFSRAM_SELFTEST -DAFS_OVERLAY_SELFTEST -T $(LDS) -o $@ $(AFS_SRCS)

$(OVLFS_SYMTAB): $(OVLFS_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(OVLFS_NOSYM) --out $@

$(OVLFS_ELF): $(AFS_SRCS) $(LDS) $(OVLFS_SYMTAB) $(OVL_INIT_AINA)
	$(CC) $(AARCH64_FLAGS) -DINIT_SELFTEST -DFSRAM_SELFTEST -DAFS_OVERLAY_SELFTEST -T $(LDS) -o $@ $(AFS_SRCS) $(OVLFS_SYMTAB)

initovlfself: $(OVLFS_ELF)

# expdb boot-log acceptance (#108): default payload + loop-default
# init blob with -DEXPDB_BOOT_SELFTEST (stub base set pre-expdb_init,
# no afs_mount; ainafs.S absent so mount ENODEVs cleanly). The harness
# GPT disk at 0x46000000 yields boot seq1/2, init falls back to {sh},
# and the EL0 `log` command appends seq3 via SYS_EXPDB_LOG.
$(EXPDB_NOSYM): $(PAYLOAD_SRCS) $(LDS) $(INITD_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DINIT_SELFTEST -DINIT_LOOP_DEFAULT -DEXPDB_BOOT_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(EXPDB_SYMTAB): $(EXPDB_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(EXPDB_NOSYM) --out $@

$(EXPDB_ELF): $(PAYLOAD_SRCS) $(LDS) $(EXPDB_SYMTAB) $(INITD_AINA)
	$(CC) $(AARCH64_FLAGS) -DINIT_SELFTEST -DINIT_LOOP_DEFAULT -DEXPDB_BOOT_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(EXPDB_SYMTAB)

expdbelf: $(EXPDB_ELF)

# Stage-2 boot-wiring acceptance (#105): kernshell sources with
# -DSTAGE2_BOOT_SELFTEST (see S2BOOT_* above).
$(S2BOOT_NOSYM): $(PAYLOAD_SRCS) $(LDS)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -DSTAGE2_BOOT_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS)

$(S2BOOT_SYMTAB): $(S2BOOT_NOSYM) $(GEN_SYMTAB)
	$(PYTHON) $(GEN_SYMTAB) --elf $(S2BOOT_NOSYM) --out $@

$(S2BOOT_ELF): $(PAYLOAD_SRCS) $(LDS) $(S2BOOT_SYMTAB)
	$(CC) $(AARCH64_FLAGS) -DSTAGE2_BOOT_SELFTEST -T $(LDS) -o $@ $(PAYLOAD_SRCS) $(S2BOOT_SYMTAB)

stage2bootelf: $(S2BOOT_ELF)

timer-soak: $(SOAK_ELF)
	bash tests/soak/timer_soak.sh $(SOAK_ELF)

qemu:
	@if [ -z "$(PAYLOAD_SRCS)" ]; then \
		echo "No payload yet; running the toolchain smoke test instead."; \
		bash tests/toolchain/run.sh; \
	else \
		$(MAKE) --no-print-directory build; \
		timeout 10 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
			-nographic -nic none -kernel $(TARGET); \
		code=$$?; [ $$code -eq 124 ] || exit $$code; \
	fi

bootimg:
	@if [ ! -f tools/mkbootimg.py ]; then \
		echo "tools/mkbootimg.py is not implemented yet (issue #14)."; \
		exit 1; \
	fi
	@test -f $(FLAT) || { echo "No $(FLAT); run 'make' first."; exit 1; }
ifeq ($(UART_MT6795),1)
	$(PYTHON) tools/mkbootimg.py --mtk-gz-dtb --kernel $(FLAT) --out $(BUILD)/boot.img
else
	$(PYTHON) tools/mkbootimg.py --kernel $(FLAT) --out $(BUILD)/boot.img
endif

stage2:
	@test -f tools/stage2.py || { echo "tools/stage2.py is missing (issue #105)."; exit 1; }
	$(PYTHON) tools/stage2.py --out $(BUILD)/stage2.bin

# Full-kernel stage-2 image (#105 task 2): link the payload at the
# stage-2 load address (boot/stage2full.ld), flatten it, and wrap it
# with tools/stage2.py --text so the stage-1 loader copies it to
# S2_LOAD_ADDR (0x46200000) and jumps to entry 0.
# NOTE: deliberately NOT the default boot image — no INIT_SELFTEST
# defines and no symtab pass, so it reaches the EL1 kernel shell with
# symtab_empty (test_stage2full expects the shell). Aligning it with
# $(TARGET) is a decision for whoever needs init-as-PID-1 via stage 2.
S2FULL_ELF  := $(BUILD)/ainaos.$(PLATFORM).stage2full.elf
S2FULL_FLAT := $(BUILD)/ainaos.$(PLATFORM).stage2full.bin

$(S2FULL_ELF): $(PAYLOAD_SRCS) boot/stage2full.ld $(INITD_AINA)
	@mkdir -p $(BUILD)
	$(CC) $(AARCH64_FLAGS) -T boot/stage2full.ld -o $@ $(PAYLOAD_SRCS)

$(S2FULL_FLAT): $(S2FULL_ELF)
	$(OBJCOPY) -O binary $< $@

stage2full: $(S2FULL_FLAT)
	@test -f tools/stage2.py || { echo "tools/stage2.py is missing (issue #105)."; exit 1; }
	$(PYTHON) tools/stage2.py --text $(S2FULL_FLAT) --out $(BUILD)/stage2full.bin

# Decode a raw expdb dump (#108): dump the expdb partition read-only
# (TWRP dd / mtkclient — see docs/hardware/expdb.md), then:
#   make log EXPDB_DUMP=expdb.bin
EXPDB_DUMP ?= expdb.bin
log:
	@test -f $(EXPDB_DUMP) || { echo "No $(EXPDB_DUMP); dump the expdb partition first (see docs/hardware/expdb.md)."; exit 1; }
	$(PYTHON) tools/expdb_decode.py $(EXPDB_DUMP)

# AINAOS_KNOWN_FAILING: space-separated test basenames that are allowed to fail,
# each tracked by an open issue. Empty by default so `make test` is a real gate;
# CI passes the list so one pre-existing bug does not hide every other failure.
# Every skipped test is printed in the summary - do not let the list grow stale.
# Build the selected platform flavor first: this catches assembler/linker
# regressions (e.g. an unencodable immediate) that a smoke-only run misses.
test: check build
	bash tests/toolchain/run.sh
	@passed=0; failed=0; known=0; failed_list=; known_list=; \
	for t in tests/unit/*.sh; do \
		[ -e "$$t" ] || continue; \
		echo "== $$t =="; \
		if bash "$$t" </dev/null; then \
			passed=$$((passed+1)); \
		elif echo " $(AINAOS_KNOWN_FAILING) " | grep -q " $$(basename $$t .sh) "; then \
			known=$$((known+1)); known_list="$$known_list $$t"; \
		else \
			failed=$$((failed+1)); failed_list="$$failed_list $$t"; \
		fi; \
	done; \
	echo "== summary: $$passed passed, $$known known-failing, $$failed failed =="; \
	if [ -n "$$known_list" ]; then echo "known-failing (tracked, not gate failures):$$known_list"; fi; \
	if [ "$$failed" -ne 0 ]; then echo "failed:$$failed_list"; exit 1; fi; \
	exit 0

SELFTEST_LOG := /tmp/ainaos_selftest.log

# Capture QEMU output through a file rather than command substitution, which
# newer QEMU versions fail to fill even though the guest writes the serial port
# (issue #95).
selftest: build
	@rm -f "$(SELFTEST_LOG)"
	@timeout 10 qemu-system-aarch64 -M virt -cpu cortex-a53 -m 512M \
		-nographic -nic none -kernel $(TARGET) </dev/null >"$(SELFTEST_LOG)" 2>&1; \
	code=$$?; \
	echo "=== selftest serial output (code=$$code; 124 = QEMU timeout expected) ==="; \
	cat "$(SELFTEST_LOG)" 2>/dev/null || true; \
	echo "=== end ==="

size:
	bash tools/check_size.sh "$(FLAT)"

check: check-no-c check-no-blobs

check-no-c:
	bash tools/check_no_c.sh

check-no-blobs:
	bash tools/check_no_blobs.sh

clean:
	rm -rf $(BUILD)

help:
	@echo "Targets:"
	@echo "  make            check the tree and build the payload if sources exist"
	@echo "  make build      build build/ainaos.elf and build/ainaos.bin"
	@echo "  make qemu       build and run under qemu-system-aarch64 (or smoke test)"
	@echo "  make bootimg    package build/boot.img (needs tools/mkbootimg.py)"
	@echo "  make test       checks + toolchain smoke test + tests/unit/*.sh"
	@echo "  make size       enforce the size budgets"
	@echo "  make check      no-C and no-blob gates"
	@echo "  make faultelf   build the fault self-test image (issue #21)"
	@echo "  make coreelf    build the timer/scheduler self-test image (#23/#24)"
	@echo "  make buddyelf   build the buddy allocator self-test image (#168)"
	@echo "  make syncelf    build the sync primitive self-test image (#171)"
	@echo "  make scheddemo  build the T1/T2 scheduler demo image (#24)"
	@echo "  make syncelf    build the synchronization self-test image (#212)"
	@echo "  make shellpoll  build the polled-RX shell image (MT6795 fallback)"
	@echo "  make kernshell  build the EL1 kernel-shell ELF (#53 pre-switch default)"
	@echo "  make kshellimg  package the kernshell flat binary as a boot image"
	@echo "  make irqself    build the unknown/spurious IRQ self-test image (#22)"
	@echo "  make smpelf     build the SMP secondary bring-up image (#25)"
	@echo "  make el0elf     build the EL0/syscall acceptance image (#51)"
	@echo "  make execelf    build the flat-binary loader acceptance image (#52)"
	@echo "  make typeaheadelf build the boot-time type-ahead test image (#100)"
	@echo "  make initelf    build the init-as-PID-1 acceptance image (#53)"
	@echo "  make initfself  init + AINA-FS syscall acceptance image (#53)"
	@echo "  make timer-soak run the 10-minute tick-stability soak (opt-in)"
	@echo "  make log        decode an expdb dump (EXPDB_DUMP=file, default expdb.bin)"
	@echo "  make clean      remove build/"

