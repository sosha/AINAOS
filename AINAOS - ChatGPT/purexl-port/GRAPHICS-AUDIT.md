# Stock graphics audit — 2026-11-04

Input: local graphics-20261104-042611/system collection, BLU V19. Proprietary binaries remain local.

Parsed 946 ELF files. Examined eleven graphics entry points: both architectures of HWC, gralloc, EGL, GLES1 and GLES2, plus 64-bit pvrsrvctl. Every declared library in their recursively resolved stock DT_NEEDED dependency sets was found. Each entry point's strong undefined symbols were present in that stock closure. This is not a complete dynamic-linker simulation: symbol versions, visibility/interposition, dlopen, namespaces, initialization order and runtime HAL ABI are not verified.

The ARM64 HWC imports 88 C++ symbols and spans 43 files in its stock dependency closure; ARM32 imports 92 C++ symbols and spans 49 files. Dependencies include libui, libutils, libui_ext, libgui_ext, libgralloc_extra, libdpframework, libion_mtk, libm4u and libbwc. Imports include GraphicBufferMapper and MediaTek GraphicBufferUtil functions. Both PowerVR architecture sets and the 64-bit pvrsrvctl binary are present.

The examined LineageOS cm-14.1 libs/ui/Android.mk lists its normal libui source files without GraphicBufferUtil. This does not by itself prove a missing symbol, because vendor extension libraries can supply it. A replacement-provider map and target ABI comparison are required before claiming compatibility.

Next development step: classify the closure into source-built Nougat components and retained vendor components, then compare strong imports with exports from the exact target build. Do not copy stock libc/libui/libutils wholesale into Nougat or add no-op shims for unverified graphics semantics. The stock-library inventory is sufficient; no additional phone commands are needed at this stage.

Audit tooling: tools/audit-elf.cjs (Node, no dependencies). Detailed inventory stays in artifacts/graphics-audit.json. Portable summary in graphics-summary.json.

Sources inspected:
- https://github.com/LineageOS/android_frameworks_native/blob/cm-14.1/libs/ui/Android.mk
- https://github.com/MTK-Dev/android_device_mediatek_mt6795-common/blob/cm-14.1/mt6795.mk

No Nougat compilation or device boot test has occurred.
