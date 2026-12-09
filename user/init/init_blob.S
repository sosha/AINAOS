// user/init/init_blob.S — embed the svc service flat binary into the init
// image (issue #53).
//
// The svc.aina file is produced by tools/mkainabin.py at build time; nothing
// binary is committed. Only the INIT_USER_BUILD link includes this file;
// kernel builds compile it empty (same pattern as user/exec_blob.S, #52).

#ifdef INIT_USER_BUILD

.section .rodata
.balign 8
.global svc_image_start
svc_image_start:
    .incbin "build/svc.aina"
.global svc_image_end
svc_image_end:
.balign 8

#endif
