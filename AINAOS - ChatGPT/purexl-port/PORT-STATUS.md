# Port checkpoint 3: graphics dependency split and first ABI patch

## Result

Mapped 116 architecture-specific files in the eleven graphics entry points' static dependency closures:

- 56 vendor candidates to review for retention.
- 60 platform-library files to replace with target-source builds, subject to module availability.
- 2,552 strong import occurrences across vendor candidates have one or more stock platform providers. These are NOT 2,552 missing Nougat symbols; they are comparison tasks, with repetition across binaries and architectures.

analysis/graphics-plan/dependency-plan.json records each classification and boundary import. The classifications are a proposed integration policy, not a claim that every module already exists in Nougat. vendor-candidates.txt must not be used as an automatic install list. Dynamically loaded libraries still require tracing.

## Concrete signed-usage ABI mismatch

Both architectures' stock hwcomposer.mt6795.so and libui_ext.so import:

    _ZN7android19GraphicBufferMapper4lockEPK13native_handleiRKNS_4RectEPPv

The `i` encodes signed int. The inspected LineageOS cm-14.1 header and implementation use uint32_t usage instead (unsigned int, `j` in the mangled name on ARM Android). The patch patches/0001-legacy-gralloc-lock.patch introduces an int overload that forwards the same usage bits to the uint32_t implementation.

The patch applies cleanly to the inspected reference source. It has NOT been compiled, linked or tested on the device. It only addresses this function signature; it does not establish compatibility of GraphicBufferMapper object layout, singleton construction, gralloc handle layouts or vendor-specific usage flags. Stock blobs also import the constructor/singleton symbols, making object-layout review especially important.

## Corrected finding

GraphicBufferUtil is exported by the stock libui_ext.so (19 exports in the ARM64 file). Its absence from Nougat libui's source list does not mean the symbol is unavailable if a compatible libui_ext is retained. That extension itself depends on platform interfaces requiring review.

## Integration rules

Do not overwrite Nougat libc, libbinder, libui, libutils, libgui or graphics API wrappers with stock Android 5.1 versions. Do not satisfy graphics calls with no-op shims. Retain matching PowerVR user/kernel interfaces only after dependency and runtime testing.

The source trees under reference/ preserve upstream copyright notices. They are review snapshots, not a build tree. Source URLs:

- https://github.com/LineageOS/android_frameworks_native/blob/cm-14.1/include/ui/GraphicBufferMapper.h
- https://github.com/LineageOS/android_frameworks_native/blob/cm-14.1/libs/ui/GraphicBufferMapper.cpp

## Remaining gate

The next decisive check needs ARM/ARM64 ELF exports from the exact Nougat target build, followed by HAL layout/runtime verification. Source inspection alone cannot certify the other imports. No full Android build environment is available to the agent, and the user's source checkout is incomplete. This checkpoint deliberately produces no flashable image.

Phone capture is sufficient for this graphics stage. Proprietary binaries remain under private/, excluded from this checkpoint archive. Existing calibration-backup and preloader-preservation requirements remain unchanged.
