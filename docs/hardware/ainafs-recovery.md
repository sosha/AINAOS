# AINA-FS crash recovery and encryption boundary

Status: design boundary for issue #179. AINA-FS v1 is currently a plaintext,
non-journaled format. The mount and block-I/O range checks documented in
`ainafs.md` protect partition boundaries; they do not provide crash recovery.
Do not describe v1 as crash-safe or suitable for private user records.

## Recovery contract

The first journaled format should use metadata-only write-ahead logging with
ordered data writes:

1. Write newly allocated file data and indirect blocks, then issue a storage
   cache flush/barrier before any metadata can reference them.
2. Write a journal transaction containing complete after-images of every
   modified metadata block, with transaction sequence, target FS-block index,
   record length, and per-record CRC. The journal itself has a checksummed
   header and a committed marker written only after all records are durable.
3. Flush the committed journal, copy its metadata after-images to their home
   blocks, flush those writes, then clear the committed marker and flush it.
4. At mount, validate journal bounds and checksums before replay. Replay a
   committed transaction idempotently, flush home blocks, clear the marker,
   and only then permit writable mounts. An incomplete/uncommitted transaction
   is discarded. A bad committed record fails the writable mount and preserves
   the journal for offline repair; it must never be guessed through.

The initial implementation should serialize one filesystem transaction at a
time. Each public create/write/truncate/unlink/rename operation must either
commit all metadata after-images or leave the pre-operation metadata intact.
Data blocks may contain the new bytes before commit, but unreachable blocks
are harmless and reclaimed by a later fsck/recovery pass. Transaction size
must be bounded before any user data is changed; return `-ENOSPC` if a
metadata operation cannot fit in the journal.

### Required format work before journal code

- Introduce a versioned superblock feature flag and explicit journal extent;
  v1 images remain read-only compatible and must not be silently reformatted.
- Reserve journal blocks in the bitmap and validate they do not overlap the
  superblock, inode table, bitmap, or data range.
- Add an MMC flush/barrier primitive with a tested completion/error contract.
  A CPU memory barrier alone does not make eMMC writes durable.
- Add deterministic fault injection after every journal stage, then reboot
  the RAM-backed image and verify old-or-new namespace state, valid CRCs, and
  no bitmap leaks/double allocation.

Until those conditions are met, AINA-FS v1 writes are not crash-atomic.

## Encryption boundary

- Keep the boot/system image and disposable build/test cache plaintext.
- Put personal records in a separately identified user-data volume. Encrypt
  that volume below AINA-FS and above the block device so directory, inode,
  file-data, and journal writes share one authenticated storage boundary.
- Do not invent a software master key or persist a derived key in the
  superblock. Production unlock requires a hardware-backed secret (TEE/secure
  element) or an explicit user credential KDF policy with bounded parameters.
- Authenticate metadata and journal records as well as file data; CRC alone
  detects accidental damage and is not an authenticity check.
- Treat swap/pagefile contents as sensitive user data. If production paging
  is enabled, it must use encrypted swap or avoid persistent swap entirely.
- Keep key rotation, recovery/reprovisioning, and lost-credential behavior
  explicit before making encrypted data the default.

AINA-FS v1 and the demo RAM image remain plaintext and non-journaled. No
encryption claim should be made until the key lifecycle and recovery path are
implemented and tested.
