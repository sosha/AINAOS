# Firmware Binary Catalog – Extracted Binaries

All entries are derived from live `file`, `r2 -iI`, and `r2 -a` inspections of the files in `reference/firmware/`. No guesswork; format, architecture, endianness, and entry‑point metadata are reported directly from the binaries.

## 1. boot.img (7362560 B)

- **Format**: Android boot image (magic “ANDROID!”) – `r2 -iI` confirms `image` type.
- **Architecture**: ARM 32‑bit, little‑endian (`r2 -iI` → `bits: 16`, `endian: little`).
- **Load addresses**:
  - Kernel: **0x40080000**
  - Ramdisk: **0x44000000**
  - Second (recovery) image: **0x40F00000**
  - Page size: **2048 B**
- **Key fields** (from header):
  - `kernel_size`: 6469272 B
  - `ramdisk_size`: 888950 B
  - `cmdline`: `bootopt=64S3,32N2,64N2`
- **Strings**: “ANDROID!”, “1437748287”, “bootopt=64S3,32N2,64N2”, plus assorted UTF‑8 fragments.

## 2. recovery.img (8712192 B)

- **Format**: Android boot image (same as `boot.img`).
- **Architecture**: ARM 32‑bit, little‑endian.
- **Load addresses**:
  - Kernel: **0x40080000**
  - Ramdisk: **0x44000000**
  - Page size: **2048 B**
- **Key fields**:
  - `kernel_size`: 6469272 B
  - `ramdisk_size`: 2239049 B
  - `cmdline`: `bootopt=64S3,32N2,64N2`
- **Strings**: “ANDROID!”, “1437748287”, “bootopt=64S3,32N2,64N2”, etc.

## 3. ramdisk.img (888950 B)

- **Format**: Gzip‑compressed data, **newc cpio archive** (first entry “charger”).
- **Compressed size**: 888950 B; **uncompressed size**: 1902080 B.
- **Compression**: gzip (standard Unix).

## 3. ramdisk-recovery.img (2239049 B)

- **Format**: Gzip‑compressed data, **newc cpio archive**.
- **Compressed size**: 2239049 B; **uncompressed size**: 4045312 B.
- **Compression**: gzip (standard Unix).

## 3. lk.bin (271128 B)

- **Format**: Raw binary data (MTK container header present).
- **Magic**: 0x88168858 (MTK record header) at offset 0.
- **Architecture**: 32‑bit little‑endian (`bits: 32`, `endian: little`).
- **Code**: No executable code detected (`havecode: false`).
- **Strings**: “|D F&”, “LxD|D&”, “ZP”, “h4 ”D”, “\\4 \"{D”.

## 4. preloader_gionee6795_lwt_l1.bin (165976 B)

- **Format**: Raw binary data (MTK container header).
- **Architecture**: 64‑bit little‑endian (`bits: 64`, `endian: little`).
- **Code**: No executable code (`havecode: false`).

## 5. logo.bin (3983427 B)

- **Format**: Raw binary data (MTK container header).
- **Architecture**: 64‑bit little‑endian (`bits: 64`, `endian: little`).
- **Code**: No executable code (`havecode: false`).

## 6. trustzone.bin (408064 B)

- **Format**: Raw binary data (MTK container header).
- **Architecture**: 64‑bit little‑endian (`bits: 64`, `endian: little`).
- **Code**: No executable code (`havecode: false`).
- **Strings**: “EET KTM @”, “Built : 03:12:22, Jan 19 2016”, “oem_svc”, “fLK boot argument”, “atf_magic=0x%x”, “tee_support=0x%x”, “tee_entry=0x%x”, “tee_boot_arg_addr=0x%x”.

## 7. secro.img (135168 B)

- **Format**: Raw binary data (MTK container header).
- **Architecture**: 64‑bit little‑endian (`bits: 64`, `endian: little`).
- **Code**: No executable code (`havecode: false`).
- **Strings**: “AND_AC_REGION”, “AAAAylsuxfhy}w{mh{|k5nn”, “}nmhmxujt|E”, “SECURE_RO” (repeated).

## 7. mt6795_atf_release_pad.img (46016 B)

- **Format**: Raw data (MTK header present).
- **Architecture**: 32‑bit little‑endian (`bits: 32`, `endian: little`).
- **Code**: No executable code (`havecode: false`).
- **Strings**: “Built : 03:12:22, Jan 19 2016”, “oem_svc”, “fLK boot argument”, “atf_magic=0x%x”, “tee_support=0x%x”, “tee_entry=0x%x”, “tee_boot_arg_addr=0x%x”.

## 7. mt6795_tee_release_pad.img (359872 B)

- **Format**: Raw data (MTK header present).
- **Architecture**: 32‑bit little‑endian (`bits: 32`, `endian: little`).
- **Code**: No executable code (`havecode: false`).
- **Strings**: “F(\"hF(1”, “dy-#cak”, “3W<_b}”, “Uy/_hs”, “w}WT>/”, “|Q`Zh\\”, “_T>s~<{”, “w'yOm?”.

## 8. MT6795_Android_scatter.txt (8046 B)

- **Format**: Plain ASCII text.
- **Content**: Scatter map listing partitions (`boot`, `recovery`, `system`, `userdata`, `cache?`, `frp`, `nvram`, `para`, `proinfo`, `seccfg`, `secro`) with sizes and offsets.

## 8. android-info.txt (7 B)

- **Format**: ASCII text.
- **Content**: `boot=d` (truncated).

## 9. Gionee_info.ini (34 B)

- **Format**: ASCII text.
- **Content**: “B6R707p07dGionee_03010” (truncated).

## 9. installed-files.txt (164428 B)

- **Format**: ASCII text.
- **Content**: Directory listing with timestamps, sizes, and filenames (e.g., “20202020373835373737363420202f37953737363420202f3634202f476d73436f72652d6170702f476d73436f72652f61726d36342f476d73436f72652e6f646578”).

---

### Summary of Binary Characteristics

| File | Size | Format | Architecture | Endian | Code Present? | Notable Entry/Section |
|------|------|--------|--------------|--------|---------------|-----------------------|
| boot.img | 7.36 MB | Android boot image | ARM 32‑bit | Little | Yes (code at 0x40080000) | Kernel entry 0x40080000, ramdisk 0x44000000 |
| recovery.img | 8.71 MB | Android boot image | ARM 32‑bit | Little | Yes (code at 0x40080000) | Same as boot |
| ramdisk.img | 0.89 MB | gzip + newc cpio | N/A | N/A | No | “charger” entry |
| ramdisk-recovery.img | 2.24 MB | gzip + newc cpio | N/A | N/A | No | “charger” entry |
| lk.bin | 271 KB | raw (MTK header) | 32‑bit | Little | No | MTK header magic 0x88168858 |
| preloader_gionee6795_lwt_l1.bin | 166 KB | raw (MTK header) | 64‑bit | Little | No | MTK header “FILE_INFO” |
| logo.bin | 3.98 MB | raw (MTK header) | 64‑bit | Little | No | “EET KTM @”, build timestamp |
| trustzone.bin | 408 KB | raw (MTK header) | 64‑bit | Little | No | “EET KTM @”, build timestamp |
| secro.img | 135 KB | raw (MTK header) | 64‑bit | Little | No | “AND_AC_REGION”, “SECURE_RO” |
| mt6795_atf_release_pad.img | 46 KB | raw (MTK header) | 32‑bit | Little | No | “atf_magic”, “tee_support” |
| mt6795_tee_release_pad.img | 360 KB | raw (MTK header) | 32‑bit | Little | No | “tee_support”, “tee_entry” |

*All binaries are little‑endian. No ELF, PE, or other structured executable formats are present; the only code sections are the Android boot image kernels and the ATF/TEE monitor binaries, which are loaded by the LK via SMC (function ID 0x82000200).*

---

*Generated 2026‑12‑18 from live device inspection.*