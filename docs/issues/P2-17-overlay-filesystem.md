# Issue: Overlay Filesystem

**Title:** Overlay filesystem for layered rootfs and updates  
**Priority:** P2 (Nice to have — update mechanism)  
**Labels:** `filesystem`, `updates`, `p2`  
**Target Device:** Production device  
**Status:** Open  

## Problem

AINAOS has no overlay filesystem. The research covers overlays in memory management but not overlay filesystems specifically. AINA-FS is a single-layer filesystem.

## Why This Matters for AINAOS

An overlay FS would allow:
- Read-only base OS image + writable user data layer
- Atomic updates (swap upper layer)
- Factory reset (delete upper layer)

## Acceptance Criteria

- [ ] Overlay mount: lowerdir (read-only OS) + upperdir (writable user data)
- [ ] Copy-on-write: modifications to lowerdir files copied to upperdir
- [ ] Unit test: modify a file in lowerdir, verify it appears in upperdir only

## Related Research

- `reference/os-design-research/Overlays in Memory Management - GeeksforGeeks.html`
- `reference/os-design-research/File Systems in Operating System - GeeksforGeeks.html`

## Dependencies

- Depends on: P0-08 personal data file system
- Blocks: nothing

## Notes for Implementation

- Very low priority — single-user embedded device doesn't need complex layering
- Can be replaced by simple A/B partition updates post-demo
