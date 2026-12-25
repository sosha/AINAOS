# Virtual Memory & Demand Paging Implementation Design

## Overview
This document describes the implementation of virtual memory with demand paging for AINAOS (Issue #178). The implementation adds:

- Multi-level page tables (3-level, 4KB granule, 39-bit VA)
- Demand paging with page fault handling
- Clock page replacement algorithm
- AINA-FS backed swap file
- `mmap` syscall for mapping weight files
- ASID-tagged TLB entries for efficient context switches

## Verified lazy paging slice

The active task tables use an L1 root cloned from the kernel map. `SYS_MMAP`
currently reserves one anonymous VMA per task without allocating frames.
The first EL0 access is handled by `page_in`: it allocates and zeroes a frame,
splits the kernel-only L1 block for the high mmap range, installs an EL0
read/write PTE, invalidates the VA, and retries the faulting instruction.
`tests/unit/test_mmap_demand_paging.sh` exercises this path in QEMU with two
separate pages and verifies each stored value after its retry. File-backed
mapping, swap-in/out, and clock eviction still need independent verification.

## Current State Analysis

### MMU Configuration (hal/mmu_hal.S)
- Single L1 table with 512 x 1GB block descriptors
- Identity map: VA = PA for all memory
- User space: per-task L1 clone + L2 table at index 256 (0x4000000000)
- TCR_EL1: T0SZ=25 (39-bit VA), 4KB granule, WB cacheable
- Current TLB invalidation: `tlbi vmalle1` on every context switch

### Key Files to Modify
1. `hal/mmu_hal.S` - Page table infrastructure and demand paging
2. `kernel/el0.S` - EL0 fault handler for demand paging
3. `kernel/syscall.S` - SYS_MMAP syscall implementation
4. `kernel/sched/sched.S` - ASID support in context switch
5. `fs/ainafs/ainafs.S` - Swap file management
6. `tests/unit/test_mmap_demand_paging.sh` - Unit test

## Design Decisions

### 1. Page Table Structure: Active L1-rooted 3-Level Hierarchy
```
39-bit VA: | L0[8:0] | L1[8:0] | L2[8:0] | L3[8:0] | offset[11:0] |
            9 bits    9 bits    9 bits    9 bits    12 bits
```

### 2. Page Table Entry Formats (ARMv8-A)

**Table Descriptor (L0/L1/L2 pointing to next level):**
- bits[1:0]   = 0b11 (Table)
- bits[2]     = 0 (ignored)
- bits[5:4]   = AP[2:1] (00 = EL1 RW, EL0 none)
- bits[7:6]   = SH (11 = inner shareable)
- bit[8]      = AF (Access Flag)
- bit[9]      = nG (not global)
- bit[10]     = reserved (0)
- bit[11]     = PXN (Privileged Execute Never)
- bits[47:12] = next table PA[47:12]

### 3. ASID Assignment
- 8-bit ASID (0-255), ASID 0 reserved for kernel
- Task ID 1-7 → ASID = task_id
- TCR_EL1.A1 = 1 (use TTBR0.ASID)
- TTBR0_EL1.ASID = task_id << 48

### 4. Page Frame Metadata
New structure in buddy allocator or separate array:
```c
struct page_frame {
    uint64_t pa;           // physical address
    uint8_t  ref_count;    // reference count
    uint8_t  flags;        // PRESENT | ACCESSED | DIRTY | SWAPPED | FILE_BACKED
    uint32_t swap_offset;  // offset in swap file (if SWAPPED)
    uint32_t file_inode;   // backing file inode (if FILE_BACKED)
    uint32_t file_offset;  // offset in backing file
    uint16_t clock_next;   // next index in clock list
};
```

### 5. Clock Page Replacement
- Circular list of page frame indices
- Clock hand points to next candidate
- On eviction: check ACCESSED flag, if set → clear and advance; if clear → evict
- Eviction writes dirty pages to swap file, updates page table

## Implementation Plan

### Phase 1: Core Page Table Infrastructure (Complete)
1. Add page table constants and descriptors in `hal/mmu_hal.S` (completed)
2. Implement `page_table_walk` - 3-level walk returning L3 entry pointer (completed)
3. Implement `user_map_page(task_id, va, pa, flags)` - map single 4KB page (completed)
4. Implement `user_unmap_page(task_id, va)` - unmap single 4KB page (completed)
5. Add ASID support in `user_space_create` and `task_yield` (completed)

### Phase 2: Page Frame Tracking & Swap (In Progress)
1. Extend buddy allocator with page frame metadata array
2. Implement swap file creation in AINA-FS
3. Implement `page_in(va, fault_addr)` - demand paging fault handler
4. Implement `page_out(victim_frame)` - clock algorithm eviction

### Phase 3: Fault Handler Integration
1. Modify `el0_fault` in `kernel/el0.S` to:
   - Read ESR_EL1 to determine fault type (data abort vs instruction abort)
   - Read FAR_EL1 for faulting address
   - Check if fault is in user space (TTBR0 region)
   - Walk page tables to find PTE
   - If PTE present but not resident → demand page in
   - If PTE not present → kill task (access violation)

### Phase 4: mmap Syscall
1. Add SYS_MMAP = 37 in `syscall.S`
2. Implement `sys_mmap` with VMA tracking
3. Validate arguments, create VMA, map initial pages if MAP_POPULATE

### Phase 5: Context Switch Optimization
1. Add ASID to TCB
2. Modify `task_yield` to use `tlbi vaae1is` instead of `tlbi vmalle1`
3. Update TTBR0 with ASID on context switch

### Phase 6: Unit Test
1. Create `tests/unit/test_mmap_demand_paging.sh`
2. Generate 50 MB test file with `gen_tiny_llm.py --scale large`
3. mmap the file, access pages sequentially, verify page-ins via debug output

## File Changes Summary

### hal/mmu_hal.S
- Add page table descriptor constants
- Add `page_table_walk`, `user_map_page`, `user_unmap_page`
- Add ASID support in `user_space_create`
- Add per-task L0/L1/L2 table pools

### kernel/el0.S
- Modify `el0_fault` for demand paging
- Add fault type detection (translation fault vs permission fault)

### kernel/syscall.S
- Add SYS_MMAP = 37
- Implement `sys_mmap` with VMA tracking

### kernel/sched/sched.S
- Add ASID to TCB
- Modify `task_yield` for ASID-tagged TLB invalidation

### kernel/mm/buddy.S (or new kernel/mm/pageframe.S)
- Add page frame metadata
- Implement clock algorithm
- Implement swap file I/O

### fs/ainafs/ainafs.S
- Ensure swap file can be created/accessed

## Memory Layout

### Kernel Virtual Address Space (TTBR1 not used, TTBR0 split)
```
0x0000000000000000 - 0x0000003FFFFFFFFF : Kernel identity map (1GB blocks)
0x0000004000000000 - 0x00000040001FFFFF : User slab (2MB per task, L1[256])
0x0000004010000000 - 0x000000401FFFFFFFF : User FB window
0x0000004020000000 - 0x000000402FFFFFFF : User private big window
0x0000004030000000 - 0x000000403FFFFFFF : User shared SHM window
0x0000004040000000 - 0x0000007FFFFFFFFF : User mmap region (demand paged)
```

## Acceptance Criteria Mapping

| Criterion | Implementation |
|-----------|----------------|
| Multi-level page tables (4KB, 39-bit) | 3-level L0/L1/L2/L3 in mmu_hal.S |
| Demand paging | el0_fault + page_in handler |
| Page replacement (clock) | Clock algorithm in pageframe.S |
| Swap (AINA-FS file) | /swap/pagefile.swp |
| mmap syscall | SYS_MMAP in syscall.S |
| TLB/ASID management | ASID in TCB, tlbi vaae1is in task_yield |
| Unit test (50MB mmap) | test_mmap_demand_paging.sh |

## Next Steps
1. Complete the page table implementation in hal/mmu_hal.S
2. Add SYS_MMAP = 37 in syscall.S
3. Implement sys_mmap
4. Implement page replacement algorithm
5. Modify el0_fault for demand paging
6. Add ASID support in sched.S
7. Create unit test
