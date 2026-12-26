# Issue: AINA-FS Journaling & Personal Data Encryption

**Title:** Add journaling and encryption to AINA-FS for personal data safety  
**Priority:** P1 (Important — personal data must survive crashes and be private)  
**Labels:** `filesystem`, `security`, `encryption`, `p1`  
**Target Device:** Production device  
**Status:** Open  

## Problem

AINA-FS has no journaling, no checksums on metadata, and no encryption. Personal data (contacts, SMS, calendar) is stored in plaintext. A crash or power loss can corrupt the filesystem. The research covers file system structure but not journaling or encryption.

## Why This Matters for AINAOS

Personal data on a phone is sensitive. Encryption at rest protects user data if the device is lost. Journaling prevents corruption from unexpected power loss (common on mobile devices).

## Acceptance Criteria

- [ ] Journaling: metadata changes written to journal before committed to main FS
- [ ] Checksums on inode and directory blocks
- [ ] Filesystem recovery on mount (replay journal)
- [ ] Encryption: AES-256-XTS or similar for personal data partitions
- [ ] Key storage: TrustZone/TEE or software key derivation (post-demo: TrustZone enclave per `pitch.md`)
- [ ] Unit test: power-loss simulation during write, verify FS consistency after replay

## Related Research

- `reference/os-design-research/File Systems in Operating System - GeeksforGeeks.html`
- `reference/os-design-research/Secondary Memory - GeeksforGeeks.html`

## Dependencies

- Depends on: P0-08 personal data file system
- Depends on: P0-07 eMMC DMA (encrypted reads/writes need performance)
- Blocks: production device shipping with personal data

## Notes for Implementation

- Do NOT implement for demo — plaintext AINA-FS is acceptable for tuition device
- Encryption keys never leave device (aligns with "no cloud" thesis)
- Journal is small: 4–8 MB on cache partition
