// user/init/sh_blob.S — embed the EL0 shell flat binary into the init
// image (issue #53).
//
// The sh.aina file is produced by tools/mkainabin.py at build time; nothing
// binary is committed. Only the INIT_USER_BUILD link includes this file;
// kernel builds compile it empty (same pattern as user/init/svc_blob.S).
// init execs this image for service-table entries named "sh".

#ifdef INIT_USER_BUILD

.section .rodata
.balign 8
.global sh_image_start
sh_image_start:
    .incbin "build/sh.aina"
.global sh_image_end
sh_image_end:
.balign 8

#endif
