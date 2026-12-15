#!/bin/bash
# Unit test: tools/backup.sh / verify_backup.sh / restore.sh (#109).
#
# Hermetic: stub adb/fastboot binaries on PATH serve deterministic fake
# partition data and record fastboot flashes. Verifies the backup manifest
# hashes, corruption detection, restore confirmation, and — critically —
# that preloader/boot0 restores are refused in every mode.
set -u

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

echo "== test_backup109 =="
fail=0
ok()  { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fail=1; }

tmp=$(mktemp -d)
stub="$tmp/stub"
mkdir -p "$stub"
export FASTBOOT_LOG="$tmp/fastboot.log"
: > "$FASTBOOT_LOG"

cat > "$stub/adb" <<'STUB'
#!/bin/bash
case "${1:-}" in
    get-state) echo device ;;
    shell)
        case "$*" in
            *mmcblk0/size*) echo 122142720 ;;
            *mmcblk0boot*)  echo 4096 ;;
            *by-name/*)     echo 8192 ;;
            *) echo "uid=0(root) gid=0(root) groups=0(root)" ;;
        esac ;;
    exec-out)
        case "${4:-}" in
            *"/by-name/"*)
                p=$(printf '%s' "$4" | sed 's/.*by-name\///')
                if [ "${ADB_TRUNCATE:-}" = "boot" ] && [ "$p" = "boot" ]; then
                    head -c 4096 /dev/zero | tr '\0' 'x'
                else
                    head -c 8192 /dev/zero | tr '\0' 'x'
                fi ;;
            *mmcblk0boot*)   head -c 4096  /dev/zero | tr '\0' 'b' ;;
            *"count=34"*)    head -c 17408 /dev/zero | tr '\0' 'p' ;;
            *"count=33"*)    head -c 16896 /dev/zero | tr '\0' 's' ;;
            *"/data/nvram"*) printf 'fake-nvram-data' | gzip -c ;;
            *) exit 1 ;;
        esac ;;
    *) exit 1 ;;
esac
STUB
cat > "$stub/fastboot" <<'STUB'
#!/bin/bash
case "${1:-}" in
    devices)
        if [ "${FAKE_FASTBOOT_COUNT:-1}" = "2" ]; then
            printf 'ABC123\tfastboot\nDEF456\tfastboot\n'
        else
            printf 'ABC123\tfastboot\n'
        fi ;;
    flash)
        [ -f "${3:-}" ] || { echo "stub fastboot: no such file: ${3:-}" >&2; exit 1; }
        echo "FLASH $2 $3" >> "$FASTBOOT_LOG" ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$stub/adb" "$stub/fastboot"
export PATH="$stub:$PATH"

bk="$tmp/bk"
if bash tools/backup.sh --out "$bk" --partitions boot,nvram,logo,boot0,pgpt,sgpt >"$tmp/backup.log" 2>&1; then
    ok "backup.sh captured stub partitions"
else
    bad "backup.sh failed (see log)"; cat "$tmp/backup.log"
fi

for f in boot.img nvram.img logo.img boot0.img pgpt.img sgpt.img data-nvram.tar.gz manifest.txt; do
    [ -f "$bk/$f" ] && ok "backup contains $f" || bad "backup missing $f"
done

want=$(sha256sum "$bk/boot.img" | cut -d' ' -f1)
if grep -q "^$want  .*  boot.img\$" "$bk/manifest.txt"; then
    ok "manifest sha256 matches boot.img"
else
    bad "manifest sha256 mismatch for boot.img"
fi

if bash tools/verify_backup.sh "$bk" >/dev/null 2>&1; then
    ok "verify_backup.sh passes on a fresh backup"
else
    bad "verify_backup.sh failed on a fresh backup"
fi

printf 'X' >> "$bk/logo.img"
if bash tools/verify_backup.sh "$bk" >/dev/null 2>&1; then
    bad "verify_backup.sh missed corruption"
else
    ok "verify_backup.sh detects corruption"
fi
bash tools/backup.sh --out "$bk" --partitions boot,nvram,logo --force >/dev/null 2>&1

rm -f "$bk/nvram.img"
if bash tools/verify_backup.sh "$bk" >/dev/null 2>&1; then
    bad "verify_backup.sh missed a missing file"
else
    ok "verify_backup.sh detects a missing file"
fi
bash tools/backup.sh --out "$bk" --partitions boot,nvram,logo --force >/dev/null 2>&1

# Restore: happy path (--yes).
if bash tools/restore.sh "$bk" --partition boot --yes >/dev/null 2>&1 \
   && grep -q "FLASH boot $bk/boot.img" "$FASTBOOT_LOG"; then
    ok "restore.sh --yes flashes boot from the verified backup"
else
    bad "restore.sh --yes did not flash boot"
fi

# Restore: interactive confirmation (wrong answer aborts, right one flashes).
before=$(wc -l < "$FASTBOOT_LOG")
printf 'wrong\n' | bash tools/restore.sh "$bk" --partition boot >/dev/null 2>&1
after=$(wc -l < "$FASTBOOT_LOG")
[ "$before" = "$after" ] && ok "restore.sh aborts on wrong confirmation" \
                        || bad "restore.sh flashed despite wrong confirmation"
printf 'boot\n' | bash tools/restore.sh "$bk" --partition boot >/dev/null 2>&1
after=$(wc -l < "$FASTBOOT_LOG")
[ "$after" -gt "$before" ] && ok "restore.sh flashes on correct confirmation" \
                           || bad "restore.sh did not flash on correct confirmation"

# Restore: hard refusals (preloader in boot0 on MT6795) — every mode.
for p in preloader boot0 boot1 PRELOADER; do
    before=$(wc -l < "$FASTBOOT_LOG")
    if bash tools/restore.sh "$bk" --partition "$p" --yes >/dev/null 2>&1; then
        bad "restore.sh accepted --partition $p"
    else
        ok "restore.sh refuses --partition $p"
    fi
    after=$(wc -l < "$FASTBOOT_LOG")
    [ "$before" = "$after" ] || bad "restore.sh flashed something for --partition $p"
done

# Restore: partition not present in this backup is refused.
if bash tools/restore.sh "$bk" --partition system --yes >/dev/null 2>&1; then
    bad "restore.sh flashed a partition absent from the backup"
else
    ok "restore.sh refuses a partition absent from the backup"
fi

# --- Hardening checks (round 2) ---

# Default partition set is complete (no --partitions): every partition
# the issue lists must be captured, plus the nvram tarball.
bkfull="$tmp/bkfull"
if bash tools/backup.sh --out "$bkfull" >/dev/null 2>&1; then
    missing=0
    for f in boot boot0 boot1 expdb flashinfo frp lk logo nvram para pgpt \
             proinfo protect1 protect2 recovery seccfg secro sgpt tee1 tee2; do
        [ -f "$bkfull/$f.img" ] || { bad "default backup missing $f.img"; missing=1; }
    done
    [ "$missing" -eq 0 ] && ok "default backup covers all 20 partitions"
    [ -f "$bkfull/data-nvram.tar.gz" ] \
        && ok "default backup includes data-nvram.tar.gz" \
        || bad "default backup missing data-nvram.tar.gz"
    bash tools/verify_backup.sh "$bkfull" >/dev/null 2>&1 \
        && ok "verify passes on the full default backup" \
        || bad "verify failed on the full default backup"
else
    bad "default backup.sh run failed"
fi

# Truncated capture is rejected: the stub serves half of boot.img while
# the device-side size query still reports the full partition.
if ADB_TRUNCATE=boot bash tools/backup.sh --out "$tmp/bktrunc" --partitions boot >/dev/null 2>&1; then
    bad "backup.sh accepted a truncated capture"
else
    ok "backup.sh rejects a truncated capture (device size check)"
fi

# Same-size corruption (the hash path, not the size path): flip one
# byte in place, size unchanged.
printf 'Z' | dd of="$bk/boot.img" bs=1 seek=100 conv=notrunc 2>/dev/null
if bash tools/verify_backup.sh "$bk" >"$tmp/vflip.log" 2>&1; then
    bad "verify_backup.sh missed same-size corruption"
elif grep -q "HASH-DIFF boot.img" "$tmp/vflip.log"; then
    ok "verify_backup.sh detects same-size corruption (HASH-DIFF)"
else
    bad "verify failed but not via HASH-DIFF (see log)"; cat "$tmp/vflip.log"
fi

# Restore refuses a corrupt backup even with --yes.
before=$(wc -l < "$FASTBOOT_LOG")
if bash tools/restore.sh "$bk" --partition boot --yes >/dev/null 2>&1; then
    bad "restore.sh flashed from a corrupt backup"
else
    ok "restore.sh refuses a corrupt backup"
fi
after=$(wc -l < "$FASTBOOT_LOG")
[ "$before" = "$after" ] || bad "restore.sh flashed something from the corrupt backup"
bash tools/backup.sh --out "$bk" --partitions boot,nvram,logo --force >/dev/null 2>&1

# Refusals also cover the .img suffix form and mixed case.
for p in boot0.img Boot1; do
    before=$(wc -l < "$FASTBOOT_LOG")
    if bash tools/restore.sh "$bk" --partition "$p" --yes >/dev/null 2>&1; then
        bad "restore.sh accepted --partition $p"
    else
        ok "restore.sh refuses --partition $p"
    fi
    after=$(wc -l < "$FASTBOOT_LOG")
    [ "$before" = "$after" ] || bad "restore.sh flashed something for --partition $p"
done

# Legacy 2-field manifest with CRLF endings (the shape of the golden
# 2026-11-30 MANIFEST.sha256) still verifies.
cp -r "$bk" "$tmp/bklegacy"
awk '{print $1"  "$3}' "$bk/manifest.txt" > "$tmp/bklegacy/manifest.txt"
sed -i 's/$/\r/' "$tmp/bklegacy/manifest.txt"
bash tools/verify_backup.sh "$tmp/bklegacy" >/dev/null 2>&1 \
    && ok "verify accepts legacy CRLF 2-field manifest" \
    || bad "verify rejected legacy CRLF 2-field manifest"

# Multiple fastboot devices: refuse to guess which one to flash.
before=$(wc -l < "$FASTBOOT_LOG")
if FAKE_FASTBOOT_COUNT=2 bash tools/restore.sh "$bk" --partition boot --yes >/dev/null 2>&1; then
    bad "restore.sh flashed with two fastboot devices attached"
else
    ok "restore.sh refuses ambiguous multi-device fastboot"
fi
after=$(wc -l < "$FASTBOOT_LOG")
[ "$before" = "$after" ] || bad "restore.sh flashed something with two devices attached"

# --force overwrite drops stale captures from a previous backup.
: > "$bk/stale.img"
bash tools/backup.sh --out "$bk" --partitions boot --force >/dev/null 2>&1
[ ! -f "$bk/stale.img" ] && ok "backup.sh --force drops stale captures" \
                        || bad "backup.sh --force left stale.img behind"

rm -rf "$tmp"
if [ "$fail" -ne 0 ]; then
    echo "RESULT: FAIL"
    exit 1
fi
echo "RESULT: PASS (backup/verify/restore #109, stubs only, preloader refused)"
