#!/bin/bash
# tools/backup.sh — read-only stock backup of the BLU Pure XL over ADB (#109).
#
# Pulls every GPT partition (plus /data/nvram as a tarball) from the rooted
# device with `adb exec-out su -c cat /dev/block/by-name/<part>` and writes
# a SHA-256 manifest in the same format as
# docs/hardware/device-backup-manifest.txt. NOTHING is ever written to the
# device: the only device commands are `adb get-state`, `su -c id`, and
# read-only `cat`/`tar` streams.
#
# Usage:
#   tools/backup.sh [--out DIR] [--partitions a,b,c] [--force]
#
# Defaults: --out backups/stock-YYYYMMDD, all 16 GPT partitions +
# boot0/boot1 + pgpt/sgpt + nvram tar. Every capture is size-checked
# against the device (`wc -c` on the source) so a truncated USB read
# aborts instead of silently recording a short file in the manifest.
# Requires: adb in PATH (override with $ADB), device rooted (Magisk),
#           sha256sum. Aborts if the output dir exists and is non-empty
#           unless --force is given (which first drops stale captures
#           from a previous backup in the same dir).
set -eu
export LC_ALL=C

ADB="${ADB:-adb}"
out=""
force=0
parts="boot boot0 boot1 expdb flashinfo frp lk logo nvram para pgpt \
proinfo protect1 protect2 recovery seccfg secro sgpt tee1 tee2"

usage() { echo "usage: $0 [--out DIR] [--partitions a,b,c] [--force]" >&2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --out) [ $# -ge 2 ] || { usage; exit 2; }; out="$2"; shift 2 ;;
        --partitions) [ $# -ge 2 ] || { usage; exit 2; }
                      parts=$(printf '%s' "$2" | tr ',' ' '); shift 2 ;;
        --force) force=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "backup.sh: unknown argument: $1" >&2; usage; exit 2 ;;
    esac
done

[ -n "$out" ] || out="backups/stock-$(date +%Y%m%d)"

command -v "$ADB" >/dev/null 2>&1 || { echo "backup.sh: adb not found (set \$ADB)" >&2; exit 1; }
command -v sha256sum >/dev/null 2>&1 || { echo "backup.sh: sha256sum not found" >&2; exit 1; }

if [ -d "$out" ] && [ -n "$(ls -A "$out" 2>/dev/null)" ] && [ "$force" -ne 1 ]; then
    echo "backup.sh: $out exists and is non-empty (use --force to overwrite)" >&2
    exit 1
fi

# Device must be online and rooted. Read-only probes only.
state=$("$ADB" get-state 2>/dev/null || true)
[ "$state" = "device" ] || { echo "backup.sh: no device (adb get-state: '$state')" >&2; exit 1; }
uid=$("$ADB" shell su -c id 2>/dev/null || true)
case "$uid" in
    *uid=0*) ;;
    *) echo "backup.sh: device is not rooted (su -c id: '$uid')" >&2; exit 1 ;;
esac

mkdir -p "$out"
if [ "$force" -eq 1 ] && [ -f "$out/manifest.txt" ]; then
    # Overwriting a previous backup in this dir: drop stale captures so
    # files outside the new partition set cannot linger (verify only
    # warns about them as UNLISTED, and restore must never guess).
    rm -f "$out"/*.img "$out"/*.tar.gz
fi
manifest="$out/manifest.txt"
{
    echo "# AINAOS stock backup manifest (#109)"
    echo "# captured: $(date -u +%Y-%m-%dT%H:%M:%SZ) over ADB as root (read-only)"
    echo "# format: sha256  bytes  file"
} > "$manifest"

record() { # record <file>
    local f="$1" h s
    h=$(sha256sum "$f" | cut -d' ' -f1)
    s=$(wc -c < "$f" | tr -d ' ')
    [ "$s" -gt 0 ] || { echo "backup.sh: empty capture: $f" >&2; exit 1; }
    printf '%s  %s  %s\n' "$h" "$s" "$(basename "$f")" >> "$manifest"
    echo "  ok: $(basename "$f") ($s bytes)"
}

capture_part() { # capture_part <part> <outfile>
    # GPT partitions live at by-name symlinks; the eMMC boot-area
    # partitions (boot0/boot1) and the GPT header copies (pgpt/sgpt,
    # raw disk head/tail) do not, so they need explicit paths.
    case "$1" in
        boot0) "$ADB" exec-out su -c "cat /dev/block/mmcblk0boot0" > "$2" ;;
        boot1) "$ADB" exec-out su -c "cat /dev/block/mmcblk0boot1" > "$2" ;;
        pgpt)  "$ADB" exec-out su -c "dd if=/dev/block/mmcblk0 bs=512 count=34" > "$2" ;;
        sgpt)
            _total=$("$ADB" shell su -c "cat /sys/block/mmcblk0/size")
            case "$_total" in *[!0-9]*|'') echo "backup.sh: bad sector count: '$_total'" >&2; exit 1 ;; esac
            _skip=$((_total - 33))
            "$ADB" exec-out su -c "dd if=/dev/block/mmcblk0 bs=512 skip=$_skip count=33" > "$2" ;;
        *)     "$ADB" exec-out su -c "cat /dev/block/by-name/$1" > "$2" ;;
    esac
}

device_size() { # device_size <part> -> source size in bytes
    # pgpt/sgpt sizes are exact by construction (our dd counts);
    # everything else is measured on the device so a short USB
    # capture is caught by comparison, not by faith in adb's exit code.
    case "$1" in
        pgpt)  echo 17408 ;;  # bs=512 count=34
        sgpt)  echo 16896 ;;  # bs=512 count=33
        boot0) "$ADB" shell su -c "wc -c < /dev/block/mmcblk0boot0" 2>/dev/null ;;
        boot1) "$ADB" shell su -c "wc -c < /dev/block/mmcblk0boot1" 2>/dev/null ;;
        *)     "$ADB" shell su -c "wc -c < /dev/block/by-name/$1" 2>/dev/null ;;
    esac
}

echo "backup.sh: capturing to $out"
for p in $parts; do
    # Reject anything that is not a plain partition name.
    case "$p" in *[!A-Za-z0-9_-]*|'') echo "backup.sh: bad partition name: $p" >&2; exit 1 ;; esac
    echo "  $p ..."
    capture_part "$p" "$out/$p.img" \
        || { echo "backup.sh: capture failed for $p (adb error)" >&2; exit 1; }
    want=$(device_size "$p" | tr -d ' \r' || true)
    case "$want" in
        *[!0-9]*|'') echo "backup.sh: could not measure device size for $p ('$want')" >&2; exit 1 ;;
    esac
    got=$(wc -c < "$out/$p.img" | tr -d ' ')
    [ "$got" = "$want" ] \
        || { echo "backup.sh: TRUNCATED capture for $p (device $want bytes, got $got)" >&2; exit 1; }
    record "$out/$p.img"
done

if printf '%s' "$parts" | grep -qw nvram; then
    echo "  data-nvram ..."
    "$ADB" exec-out su -c "tar czf - /data/nvram" > "$out/data-nvram.tar.gz" \
        || { echo "backup.sh: capture failed for data-nvram (adb error)" >&2; exit 1; }
    gzip -t "$out/data-nvram.tar.gz" 2>/dev/null \
        || { echo "backup.sh: data-nvram.tar.gz failed gzip integrity check" >&2; exit 1; }
    record "$out/data-nvram.tar.gz"
fi

echo "backup.sh: done. Verify with: tools/verify_backup.sh $out"
