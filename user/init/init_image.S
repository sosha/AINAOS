// user/init/init_image.S — embed the init flat binary into the kernel image
// (issue #53, INIT_SELFTEST builds: the acceptance images and, with
// INIT_LOOP_DEFAULT, the default boot image).
//
// The init.aina / initd.aina files are produced by tools/mkainabin.py at
// build time; nothing binary is committed. init_selftest_setup
// (kernel/exec/flat.S) boots it as PID 1 via flat_exec. Compiled empty in
// every other build (same pattern as user/exec_blob.S, #52).

#ifdef INIT_SELFTEST

.section .rodata
.balign 8
.global init_image_start
init_image_start:
#ifdef AFS_OVERLAY_SELFTEST
    .incbin "build/init.ovl.aina"
#else
#ifdef INIT_LOOP_DEFAULT
    .incbin "build/initd.aina"
#else
    .incbin "build/init.aina"
#endif
#endif
.global init_image_end
init_image_end:
.balign 8

#endif
