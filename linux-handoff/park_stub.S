/*
 * Park stub for the linux-handoff parked core (phase 1), entered via the
 * lowmem trampoline (patch 0108 pattern) from PSCI CPU_ON.
 *
 * PSCI context MUST be 0 on this ATF ("non-zero never proven on H-Arx",
 * patch 0108), so the stub cannot be handed the mailbox address. It
 * self-locates instead: the mailbox page is at a fixed +0x10000 from the
 * stub entry (LH_MAILBOX_OFF), and with MMU off PC == phys, so `adr` works.
 *
 * Behaviour: publish LH_MAGIC, bump heartbeat_linux, WFE until XNU sets
 * doorbell_xnu_to_linux, clear it, then either park again
 * (linux_entry_phys == 0, phase 1) or branch to the Linux payload with
 * x0 = linux_dtb_phys (phase 2 arm64 Image convention). No stack is used.
 * Offsets must match handoff_mailbox.h: entry=8 dtb=16 heartbeat=24 doorbell=40.
 */
    .text
    .globl _lh_park_stub
    .type _lh_park_stub, %function
_lh_park_stub:
    adr     x19, _lh_park_stub
    add     x19, x19, #0x10000          /* mailbox page */
    mov     w1, #0x4c48
    movk    w1, #0x4f46, lsl #16        /* LH_MAGIC "LHOF" */
    str     w1, [x19]                   /* magic */
    dsb     sy
1:  ldr     x1, [x19, #24]              /* heartbeat_linux */
    add     x1, x1, #1
    str     x1, [x19, #24]
    dsb     sy
    ldr     w1, [x19, #40]              /* doorbell_xnu_to_linux */
    cbnz    w1, 2f
    wfe
    b       1b
2:  str     wzr, [x19, #40]             /* clear doorbell */
    dsb     sy
    ldr     x1, [x19, #8]               /* linux_entry_phys */
    cbz     x1, 1b                      /* phase 1: stay parked */
    ldr     x0, [x19, #16]              /* linux_dtb_phys -> x0 */
    mov     x2, xzr
    mov     x3, xzr
    br      x1
    .size _lh_park_stub, .-_lh_park_stub
