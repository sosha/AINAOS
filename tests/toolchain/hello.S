// AINAOS toolchain smoke test.
// Prints on the QEMU virt PL011 UART, then halts.
//
// Build (see run.sh):
//   aarch64-linux-gnu-gcc -nostdlib -nostartfiles -static -no-pie \
//     -Wl,--build-id=none -Wl,-Ttext=0x40080000 -o hello.elf hello.S

.section .text
.global _start
_start:
    ldr x0, =0x09000000        // PL011 data register (QEMU virt)
    adr x1, msg
1:
    ldrb w2, [x1], #1
    cbz w2, 2f
    strb w2, [x0]
    b 1b
2:
    wfi
    b 2b

.section .rodata
msg:
    .asciz "AINAOS toolchain OK\n"
