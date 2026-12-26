# expdb persistent log (`kernel/expdb.S`, #108)

A structured, persistent kernel log stored in the eMMC `expdb`
partition. It survives reboot because every record is written to
eMMC synchronously when it is logged, and the sequence number is
recovered on the next boot by scanning the ring.

## Placement

The `expdb` partition is 10 MiB at byte offset `0x4CA0000`
(first LBA 156928, last LBA 177407; see
`device/blu-pure-xl/scatter.txt`). The AINAOS ring occupies the
last 2 MiB of the partition — partition offset **+8 MiB**, as
suggested in docs/archive/PLAN-2026-11-28.md — leaving the first 8 MiB untouched (any
stock MediaTek expdb contents there are preserved):

| Region | Partition offset | LBA (device) | Size |
|---|---|---|---|
| untouched | +0 .. +8 MiB | 156928 .. 173311 | 8 MiB |
| ring slot 0 | +8 MiB | 173312 | 512 B |
| ring slot N | +8 MiB + N×512 | 173312+N | 512 B |
| ring slot 4095 | +10 MiB − 512 | 177407 | 512 B |

`expdb_init` locates the partition with `gpt_partition_range`
(new in `kernel/gpt.S`, #108) and refuses to init (`-ENOSPC`)
unless the partition covers at least the required 20480 blocks
(8 MiB offset + 2 MiB ring), so a truncated GPT entry can never
make the kernel scribble into the neighbouring `tee1` partition.

## Record format (512 bytes = one MMC block)

Little-endian. One record == one block: a torn write damages at
most one record, which the next boot's scan rejects (bad magic
or bad CRC).

| Offset | Type | Field |
|---|---|---|
| `0x00` | u32 | magic `"AXL1"` (`0x314C5841`) |
| `0x04` | u32 | `seq` — monotonic, resumes after reboot |
| `0x08` | u64 | `timestamp_ns` — `timer_uptime_ns()` at log time |
| `0x10` | u32 | `level` — 0=PANIC 1=ERROR 2=WARN 3=INFO 4=DEBUG |
| `0x14` | u16 | `msg_len` — used message bytes (≤448) |
| `0x16` | u16 | `comp_len` — used component bytes (≤32) |
| `0x18` | u32 | `crc32` — CRC-32/ISO-HDLC over all 512 bytes with this field zeroed |
| `0x1C` | u32 | `version` — 1 |
| `0x20` | char[32] | component tag, NUL padded, truncated to 32 |
| `0x40` | char[448] | message bytes, truncated to 448 |

Levels are syslog-flavoured (lower = more severe).
`timestamp_ns` is monotonic *within one boot* (nanoseconds since
timer start), not wall-clock time: it resets every boot, and
`seq` is the cross-boot ordering key. The CRC follows the zlib
convention used elsewhere in the kernel (`gpt_crc32`): compute
CRC-32/ISO-HDLC with the CRC field zeroed, store the complement;
`tools/expdb_decode.py` verifies with `zlib.crc32` the same way.

## Ring behaviour and reboot persistence

- `expdb_init()` = `mmc_init` + `gpt_init` + locate `expdb` +
  size check + **ring scan**. The scan validates
  magic/version/lengths/CRC of all 4096 slots and tracks the
  highest valid `seq`. Next write goes to
  `(slot_of_max_seq + 1) mod 4096` with `seq = max_seq + 1`
  (seq 1 / slot 0 when the ring has no valid record yet).
- Erased (`0xFF…`), zeroed, corrupt and unreadable slots are
  skipped; only CRC-valid records contribute a sequence number,
  so garbage can never poison the resume point.
- `expdb_log*()` builds one record and performs one synchronous
  MMC block write before returning. Seq/slot advance only on a
  successful write. There is no RAM buffering to lose on panic.
- Before a successful `expdb_init`, logging is a cheap no-op:
  `g_expdb_dropped` bumps and the call returns `-ENODEV`. The
  panic path relies on this — it never initialises storage
  implicitly, and a reentrancy guard
  (`g_expdb_in_log`, `-EBUSY`) prevents recursion if a fault
  occurs inside the MMC write itself.

Costs at bring-up scale: one 4096-block scan per `expdb_init`
(a few seconds on real eMMC) and one block write per log call.

## Kernel API (`kernel/expdb.S`)

| Function | Behaviour |
|---|---|
| `expdb_init()` → 0 / <0 | locate + size-check + scan; sets `g_expdb_valid` only on full success (cleared on entry, so a failed re-init disables logging), resets written/write-error counters |
| `expdb_log(level, comp, msg, msg_len)` → 0 / <0 | `comp` NUL-terminated ASCII or NULL (≤32 B copied); `msg` raw bytes (≤448 B copied); NULL msg = empty. `-ENODEV` not init, `-EBUSY` reentrant, MMC error / `-EIO` on write failure |
| `expdb_log_str(level, comp, msg_cstr)` → 0 / <0 | NUL-terminated convenience wrapper (boot stages, panic, shell) |
| `expdb_record_valid(buf)` → 1/0 | magic+version+lengths+CRC check (exported for tests) |
| `expdb_print_info()` | one UART status line (below) |
| `expdb_dump_hex()` → count | prints each valid record as an `EXPDBREC` hex line (debug/host-transfer path) |

Counters exported in BSS for the shell/tests: `g_expdb_valid`,
`g_expdb_base_lba`, `g_expdb_part_first/last`, `g_expdb_next_seq`,
`g_expdb_next_slot`, `g_expdb_written`, `g_expdb_write_errors`,
`g_expdb_dropped`, `g_expdb_valid_records`, `g_expdb_scan_errors`.

Shell commands (QEMU takes an optional RAM-image base, ignored on
MT6795 — same pattern as `gpt`):

```
expdb [base]       init ring, append INFO "expdb shell command"
                   (comp=shell), print:
                   expdb: valid=1 base=173312 seq=2 slot=1 records=0 written=1 werr=0 dropped=2
expdbdump [base]   re-init, print EXPDBREC slot=<d> seq=<d> hex=<1024 hex> per valid record,
                   then expdbdump: records=<d>
```

(`dropped=2` above is the bare-QEMU count: the two boot-stage
records dropped before the shell set a stub base. On MT6795 with a
successful boot init it is 0.)

EL0 access (#108): `SYS_EXPDB_LOG` (34) —
`expdb_log(level=x0, comp=x1, msg=x2)`. Both strings are validated
byte-wise (`user_range_ok`, caps comp=32/msg=448) before
`expdb_log_str` dereferences them; the level is clamped to 0..4
(unknown → INFO). Returns 0 or −errno (`-EFAULT` bad pointer,
`-ENODEV` ring not initialised). The EL0 shell exposes it as
`log <text>` (INFO, comp `sh`); bare `log` prints usage.

Boot integration: `boot/start.S` calls `expdb_init`
unconditionally right after `platform_init` (best-effort on every
platform) and logs INFO/boot `"AINAOS boot: platform_init done"`,
then INFO/sched `"AINAOS boot: scheduler initialised"` after
`sched_init`. On bare QEMU the MMC stub base is unset, the GPT
probe fails fast, and both records just bump `g_expdb_dropped`
(UART stays the log channel); in the `expdbelf` test image
(`-DEXPDB_BOOT_SELFTEST`) the stub base is pre-set so both records
land in the ring. `boot/panic.S` attempts a PANIC/panic record
after the UART banner (no-op until init succeeded). Stages before
storage init (MMU, GIC, timer) are UART-only — there is nowhere
persistent to put them yet.

## Host decoder (`tools/expdb_decode.py`)

```
python3 tools/expdb_decode.py <dump>            # text lines + summary
python3 tools/expdb_decode.py <dump> --json     # {"summary","records","corrupt"}
python3 tools/expdb_decode.py <dump> --strict   # exit 3 on corruption/gaps/torn tail
make log EXPDB_DUMP=expdb.bin                   # same, via the Makefile
```

Exit codes: 0 = ≥1 valid record (and clean under `--strict`);
1 = I/O/usage error; 2 = no valid records; 3 = `--strict` found
corruption, sequence gaps/duplicates, or a torn truncated tail. Text
lines look like:

```
seq=1 ts=2500ms level=ERROR comp=mmc offset=0x800000 msg="msdc timeout"
```

Records are emitted sorted by `seq`; sequence gaps and duplicate
seqs are reported in the summary. Non-record blocks are skipped
(so a whole-partition dump works), magic-matching blocks that
fail validation are reported as `CORRUPT offset=. seq=. version=.
msg_len=. comp_len=. reason=. crc=.` - the safe header fields are
kept so a bad version/length/CRC can be diagnosed without
re-reading the raw bytes. A bad block never contributes a sequence
number.

A trailing partial block (< 512 B) is reported as `TRUNCATED` with
its size, character and nonzero byte count. `summary` adds
`tail_state=none|zero|erased|nonzero`, plus
`truncated_tail_magic` / `truncated_tail_partial_magic` when the
tail begins with the `AXL1` magic (or a short magic prefix) - the
signature of a capture cut mid-record. Zero and `0xFF` padding are
benign; a magic-prefixed or otherwise nonzero tail is a torn record
and makes `--strict` exit 3, so a truncated dump cannot be mistaken
for a clean log. `tests/fixtures/expdb/` generates the host fixture
matrix used by `tests/unit/test_expdb.sh` (clean, corrupt header
variants, zero/erased/torn tails, gap + duplicate).

Getting a dump off the phone (read-only; do not write `expdb`
from the host):

- TWRP/recovery shell:
  `dd if=/dev/block/platform/soc/11230000.mmc/by-name/expdb of=/sdcard/expdb.bin`
  (exact by-name path varies by recovery build).
- mtkclient: read the `expdb` partition to a file.
- Or capture `expdbdump` UART output and extract the hex
  payloads into a binary file at `slot×512` offsets — this is
  what `tests/unit/test_expdb.sh` does under QEMU.

## Testing (`tests/unit/test_expdb.sh` + `test_expdb_phase2.sh`, part of `make test`)

QEMU virt has no eMMC, so the test boots with a sparse RAM disk
image (real 19-entry GPT, `expdb` at LBA 156928) served by
`hal/mmc_stub_qemu.S` (which gained `mmc_write_block` for
this). It asserts: first `expdb` logs seq 1 at ring base LBA
173312; a second `expdb` re-scan resumes at seq 2 (the same code
path a reboot takes — persistence is a property of the on-disk
scan); `expdbdump` hex reconstructs into records the **real
decoder** accepts with matching seq/level/component/message;
a flipped message byte is caught by CRC (`--strict` exits 3);
synthetic wrapped seqs (4097, 4098, 4100) sort correctly with
gap 4099 reported, other-blocks skipped and a truncated tail
counted; an empty dump exits 2.

`test_expdb_phase2.sh` covers the other two producers in one boot
(`make expdbelf`): the stub base is pre-set
(`-DEXPDB_BOOT_SELFTEST`, no `afs_mount` — with `ainafs.S` absent,
init's `SYS_AINA_MOUNT` returns `-ENODEV` and the `{sh}` fallback
spawns), so the unconditional boot path writes seq 1 (boot) and
seq 2 (sched) with no shell involved; EL0 `log
phase2-marker-text` appends seq 3 via `SYS_EXPDB_LOG`. The ring
is read back out of guest RAM with a QEMU monitor `memsave`
(physical `0x4b4a0000`, 2 MiB) and decoded: all three records
clean under `--strict`, and a flipped byte in seq 3 is caught by
CRC while seq 1/2 stay valid. (An earlier draft used the
FSRAM/INIFS image and hit a real hazard: with `ainafs.S` linked,
init's mount follows the GPT `cache` partition to a superblock
read past the RAM-backed stub image and panics — the ENODEV
short-circuit build avoids it.)

## On-device verification (done 2026-12-11)

Via TWRP (no interactive shell on device yet): flash `boot` only
(`make PLATFORM=mt6795 bootimg`; never `preloader`), boot, then
dump the partition read-only (`dd` of `mmcblk0p13`, 10 MiB) and
decode host-side with `python3 tools/expdb_decode.py <dump>`:

- Valid stage-2 cache boot: jumps to the payload before
  `expdb_init`, ring unchanged (`valid=0`) — expected.
- Corrupt-cache boot (falls back to the built-in payload):
  `valid=2 corrupt=0` — seq 1 `boot` "AINAOS boot: platform_init
  done" (ts 4594 ms), seq 2 `sched` "AINAOS boot: scheduler
  initialised" (ts 4597 ms).

That is the two-boot criterion for #108 met on hardware: the ring
survives reboot and resumes its sequence instead of restarting
at 1.

## Limitations

- Timestamps are per-boot monotonic nanoseconds, not wall time.
- `seq` is u32: wraps after 2³² records (~2 MiB ring would have
  wrapped ~1M times by then; not a practical concern).
- Component/message truncation is silent (field lengths in the
  record always tell the truth about what is stored).
- One synchronous block write per record — fine for bring-up
  logging rates, not a high-volume tracebuffer.
- No integrity beyond CRC: anyone who can write eMMC can forge
  records. This is a debug log, not a secure audit trail.
