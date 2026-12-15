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
            *) echo "uid=0(root) gid=0(root) groups=0(root)" ;;
        esac ;;
    exec-out)
        case "${4:-}" in
            *"/by-name/"*)
                p=$(printf '%s' "$4" | sed 's/.*by-name\///')
                yes "stub-$p" | head -c 8192 | tr -d '\n'; echo ;;
            *mmcblk0boot*) printf 'stub-boot-area' ;;
            *"count=34"*)  printf 'stub-pgpt' ;;
            *"count=33"*)  printf 'stub-sgpt' ;;
            *"/data/nvram"*) printf 'fake-gzip-nvram-data' ;;
            *) exit 1 ;;
        esac ;;
    *) exit 1 ;;
esac
STUB
cat > "$stub/fastboot" <<'STUB'
#!/bin/bash
case "${1:-}" in
    devices) echo "ABC123\tfastboot" ;;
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

rm -rf "$tmp"
if [ "$fail" -ne 0 ]; then
    echo "RESULT: FAIL"
    exit 1
fi
echo "RESULT: PASS (backup/verify/restore #109, stubs only, preloader refused)"
