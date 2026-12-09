// user/init/svc_blob.S — embed the grandchild flat binary into the svc
// service image (issue #53).
//
// The gc.aina file is produced by tools/mkainabin.py at build time; nothing
// binary is committed. Only the SVC_USER_BUILD link includes this file;
// kernel builds compile it empty (same pattern as user/exec_blob.S, #52).

#ifdef SVC_USER_BUILD

.section .rodata
.balign 8
.global gc_image_start
gc_image_start:
    .incbin "build/gc.aina"
.global gc_image_end
gc_image_end:
.balign 8

#endif
