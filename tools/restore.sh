#!/bin/bash
# tools/restore.sh — flash a verified stock backup back via fastboot (#109).
#
# Safety rules (enforced, not advisory):
#   * The backup must PASS tools/verify_backup.sh first.
#   * preloader / boot0 / boot1 are HARD-REFUSED in all modes (the preloader
#     lives in eMMC boot0 on MT6795; writing it can brick the device).
#   * Partitions holding identity/calibration data (nvram, protect1/2,
#     seccfg, proinfo, secro) trigger an extra warning.
#   * Without --yes, the operator must type the exact partition list.
#
# Usage:
#   tools/restore.sh <backup-dir> --partition <name> [--partition <name>...]
#                    [--yes]
# Partition names may be given with or without the .img suffix.
set -eu
export LC_ALL=C

here="$(cd "$(dirname "$0")" && pwd)"
FASTBOOT="${FASTBOOT:-fastboot}"
dir=""
parts=""
yes=0

usage() { echo "usage: $0 <backup-dir> --partition <name> [...] [--yes]" >&2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --partition) [ $# -ge 2 ] || { usage; exit 2; }
                     p="${2%.img}"
                     case "$p" in
                         *[!A-Za-z0-9_-]*|'')
                             echo "restore.sh: bad partition name: $2" >&2; exit 2 ;;
                     esac
                     parts="$parts $p"; shift 2 ;;
        --yes) yes=1; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "restore.sh: unknown argument: $1" >&2; usage; exit 2 ;;
        *) [ -z "$dir" ] || { usage; exit 2; }; dir="$1"; shift ;;
    esac
done

[ -n "$dir" ] || { usage; exit 2; }
[ -n "$parts" ] || { echo "restore.sh: at least one --partition is required" >&2; exit 2; }
[ -f "$dir/manifest.txt" ] || { echo "restore.sh: no manifest.txt in $dir" >&2; exit 1; }

# Hard deny list: never flash the preloader, in any mode, ever.
for p in $parts; do
    case "$(printf '%s' "$p" | tr 'A-Z' 'a-z')" in
        preloader|boot0|boot1)
            echo "restore.sh: REFUSING to flash '$p' (contains the preloader / boot chain)" >&2
            exit 1 ;;
    esac
done

# Every requested file must be listed in the manifest, and the whole
# backup must verify before anything is written.
for p in $parts; do
    grep -q "  $p.img\$" "$dir/manifest.txt" \
        || { echo "restore.sh: $p.img is not in the backup manifest" >&2; exit 1; }
done
bash "$here/verify_backup.sh" "$dir" >/dev/null \
    || { echo "restore.sh: backup verification FAILED — refusing to flash" >&2; exit 1; }
echo "restore.sh: backup verified OK"

# Extra warning for identity/calibration partitions.
for p in $parts; do
    case "$p" in
        nvram|protect1|protect2|seccfg|proinfo|secro)
            echo "restore.sh: WARNING: '$p' holds IMEI/radio/identity data — flashing replaces it" ;;
    esac
done

command -v "$FASTBOOT" >/dev/null 2>&1 || { echo "restore.sh: fastboot not found (set \$FASTBOOT)" >&2; exit 1; }
devices=$("$FASTBOOT" devices 2>/dev/null || true)
[ -n "$devices" ] || { echo "restore.sh: no device in fastboot mode" >&2; exit 1; }
ndev=$(printf '%s\n' "$devices" | grep -c .)
if [ "$ndev" -gt 1 ]; then
    echo "restore.sh: $ndev devices in fastboot mode — refusing to guess which one to flash" >&2
    echo "restore.sh: disconnect the others, or flash manually with: fastboot -s <serial> flash <part> <img>" >&2
    exit 1
fi

plan=$(printf '%s' "$parts" | tr ' ' ',')
plan=${plan#,}
if [ "$yes" -ne 1 ]; then
    echo "restore.sh: will flash: $plan"
    printf "restore.sh: type the partition list (%s) to confirm: " "$plan"
    read -r answer
    [ "$answer" = "$plan" ] || { echo "restore.sh: confirmation mismatch — aborting" >&2; exit 1; }
fi

for p in $parts; do
    echo "restore.sh: flashing $p ..."
    "$FASTBOOT" flash "$p" "$dir/$p.img"
done
echo "restore.sh: done ($plan). Reboot with: fastboot reboot"
