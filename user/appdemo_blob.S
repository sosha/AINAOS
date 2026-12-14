// user/appdemo_blob.S — embed the generated windowed demo app (#56).
//
// The file is produced by tools/mkainabin.py at build time (make
// appdemo); nothing binary is committed. kernel/win.S execs it
// windowed from the APP.DEMO capability (HOME "AppDemo" tile).

.section .rodata
.balign 8
.global appdemo_blob_start
appdemo_blob_start:
    .incbin "build/appdemo.aina"
.global appdemo_blob_end
appdemo_blob_end:
.balign 8
