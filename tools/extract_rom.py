#!/usr/bin/env python3
"""
tools/extract_rom.py - Extract boot-chain files from the Gionee E8 ROM zip
and emit SHA-256 hashes.

Usage:
    python3 tools/extract_rom.py \
        --zip STUFF/ROMS/Gionee_E8_0301_T5391.zip \
        --out reference/firmware \
        --manifest docs/hardware/boot-chain-hashes.txt

The output directory is intended to be gitignored (reference/). The manifest
is a text file suitable for committing.
"""

import argparse
import hashlib
import os
import zipfile
import sys

# Files of interest in the boot chain (from the zip listing)
BOOT_CHAIN = [
    "boot.img",
    "recovery.img",
    "ramdisk.img",
    "ramdisk-recovery.img",
    "lk.bin",
    "preloader_gionee6795_lwt_l1.bin",
    "trustzone.bin",
    "mt6795_atf_release_pad.img",
    "mt6795_tee_release_pad.img",
    "logo.bin",
    "secro.img",
    "Gionee_info.ini",
    "android-info.txt",
    "installed-files.txt",
    "MT6795_Android_scatter.txt",
]


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser(description="Extract and hash Gionee E8 boot-chain files")
    ap.add_argument("--zip", required=True, help="Path to Gionee_E8_0301_T5391.zip")
    ap.add_argument("--out", required=True, help="Directory to extract files into")
    ap.add_argument("--manifest", required=True, help="Path to write SHA-256 manifest")
    args = ap.parse_args()

    os.makedirs(args.out, exist_ok=True)
    os.makedirs(os.path.dirname(args.manifest), exist_ok=True)

    manifest_lines = []
    manifest_lines.append("# Boot-chain SHA-256 hashes from Gionee_E8_0301_T5391.zip")
    manifest_lines.append("# Extracted by tools/extract_rom.py")
    manifest_lines.append("")

    with zipfile.ZipFile(args.zip, "r") as zf:
        # Build a lookup of archive names (strip leading folder)
        name_map = {}
        for info in zf.infolist():
            if info.is_dir():
                continue
            # The zip has a top-level folder "Gionee_E8_0301_T5391/Firmware/<file>"
            base = info.filename.split("/")[-1]
            name_map[base] = info.filename

        for fname in BOOT_CHAIN:
            if fname not in name_map:
                manifest_lines.append(f"# MISSING: {fname}")
                continue
            src = name_map[fname]
            dst = os.path.join(args.out, fname)
            with zf.open(src) as src_f, open(dst, "wb") as dst_f:
                dst_f.write(src_f.read())
            sha = sha256_file(dst)
            size = os.path.getsize(dst)
            manifest_lines.append(f"{sha}  {size:>12}  {fname}")

    with open(args.manifest, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(manifest_lines) + "\n")

    print(f"Extracted {len(BOOT_CHAIN)} files to {args.out}")
    print(f"Manifest written to {args.manifest}")
    for line in manifest_lines[3:]:
        if not line.startswith("#"):
            print(line)


if __name__ == "__main__":
    sys.exit(main())
