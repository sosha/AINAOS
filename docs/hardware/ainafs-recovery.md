# AINA-FS crash recovery and encryption boundary

AINA-FS v2 uses a two-block tail journal for single-block metadata redo. The
first block is a checksummed commit header; the second stores a complete 4 KiB
after-image. Writes are serialized. The writer flushes the payload, writes and
flushes the commit header, copies the after-image to its home block and flushes,
then clears and flushes the header. Mount validates the target and both CRCs,
replays a committed after-image idempotently, and exposes the filesystem only
after recovery succeeds. An invalid committed record fails the mount.

File data is written before metadata that exposes it. A successful metadata
commit flushes pending data writes first. v1 images are still mounted with
direct writes and have no crash-recovery guarantee. v2 is a single-block redo
log: each metadata block update is protected, but a multi-block create, unlink,
or rename is not one atomic transaction. A crash between its separate block
commits may leave a partially completed operation. Hardware cache flush
behavior and reboot persistence still need validation on the target eMMC.

The journal occupies the final two filesystem blocks and the v2 formatter marks
them allocated in the bitmap. The implementation reserves a single after-image
slot; it does not support multi-record transactions or online fsck.

The implementation serializes one block write at a time. It protects each
metadata after-image with a commit record and performs ordered file-data writes.
It does not group all metadata touched by create, write, unlink, or rename into
one transaction; a power cut between block commits can leave a partial
operation. Deterministic reboot-stage injection and hardware eMMC persistence
validation remain follow-up work.

## Encryption boundary

- Keep the boot/system image and disposable build/test cache plaintext.
- Put personal records in a separately identified user-data volume. Encrypt
  that volume below AINA-FS and above the block device so directory, inode,
  file-data, and journal writes share one authenticated storage boundary.
- Production unlock requires a hardware-backed secret or an explicit user
  credential KDF policy with bounded parameters. Do not persist a derived key
  in the superblock.
- Authenticate metadata and journal records as well as file data; CRC alone
  detects accidental damage and is not an authenticity check.
- Treat swap/pagefile contents as sensitive user data. Production paging must
  use encrypted swap or avoid persistent swap.
- Define key rotation, recovery/reprovisioning, and lost-credential behavior
  before encrypted data becomes the default.

AINA-FS v1 and v2 and the demo RAM image remain plaintext. No encryption claim
is made until the key lifecycle and recovery path are implemented and tested.
