// What the Raspberry Pi 4's firmware (its armstub8) does before it starts a
// kernel, for QEMU's raspi4b, which has no firmware: from EL3, give the
// interrupt controller to the non-secure world, set the counter's frequency,
// and enter the image at EL2 on core 0. A board never runs this.
//
//   qemu-system-aarch64 -machine raspi4b -device loader,force-raw=on,addr=0,file=THIS
//     -global arm_gic.has-security-extensions=on
//     -device loader,force-raw=on,addr=0x10000000,file=agel-os.img

    .global _start
_start:
    mrs     x0, mpidr_el1
    and     x0, x0, #3
    cbnz    x0, park

    ldr     x0, =54000000
    msr     cntfrq_el0, x0

    // The GIC-400: every interrupt in group 1, the CPU interface open to it.
    ldr     x0, =0xff841000
    mov     w1, #3
    str     w1, [x0]                // GICD_CTLR: both groups
    add     x2, x0, #0x80           // GICD_IGROUPR0 to 7
    mov     w1, #-1
    mov     x3, #8
1:  str     w1, [x2], #4
    subs    x3, x3, #1
    b.ne    1b
    add     x0, x0, #0x1000
    mov     w1, #0x1e7
    str     w1, [x0]                // GICC_CTLR
    mov     w1, #0xff
    str     w1, [x0, #4]            // GICC_PMR

    mov     x0, #0x5b1              // non-secure, AArch64 below, HVC on
    msr     scr_el3, x0
    ldr     x0, =0x30c50830         // EL2 with its MMU and caches off
    msr     sctlr_el2, x0
    mov     x0, #0x3c9              // EL2h, exceptions masked
    msr     spsr_el3, x0
    ldr     x0, =0x10000000
    msr     elr_el3, x0
    mov     x0, #0
    eret

park:
    wfe
    b       park
