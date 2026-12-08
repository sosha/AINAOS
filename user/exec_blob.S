// user/exec_blob.S — embed the generated flat test binary (issue #52).
//
// The file is produced by tools/mkainabin.py at build time; nothing binary is
// committed. Only the -DEXEC_SELFTEST image includes it.

#ifdef EXEC_SELFTEST

.section .rodata
.balign 8
.global flat_image_start
flat_image_start:
    .incbin "build/flat_hello.aina"
.global flat_image_end
flat_image_end:
.balign 8

#endif
