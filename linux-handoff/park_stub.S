/*
 * Phase-1 park stub for the linux-handoff parked core.
 *
 * Entry convention (defined by the XNU-side hunk in README.md):
 *   PSCI CPU_ON(target=parked MPIDR, entry=stub_phys, context=mailbox_phys)
 *   -> stub entered at EL1, MMU off, x0 = mailbox_phys.
 *
 * Behaviour: bump heartbeat_linux, WFE until XNU sets doorbell_xnu_to_linux,
 * clear it, then either bounce back to sleep (linux_entry_phys == 0, phase 1)
 * or jump to the Linux payload with x0 = DTB phys, x1-x3 = 0 (phase 2 arm64
 * Image convention). The mailbox page is DRAM; with MMU off the accesses are
 * effectively uncached, which matches the uncached mapping on both sides.
 * No stack is used, so no SP setup is required before the branch to Linux
 * (Linux head.S sets up its own stack).
 */
    .text
    .globl _lh_park_stub
    .type _lh_park_stub, %function
_lh_park_stub:
    /* x0 = mailbox phys. Offsets must match handoff_mailbox.h. */
    mov     x19, x0
1:  ldr     x1, [x19, #24]        /* heartbeat_linux */
    add     x1, x1, #1
    str     x1, [x19, #24]
    dsb     sy
    ldr     w1, [x19, #40]        /* doorbell_xnu_to_linux */
    cbnz    w1, 2f
    wfe
    b       1b
2:  str     wzr, [x19, #40]       /* clear doorbell */
    dsb     sy
    ldr     x1, [x19, #8]         /* linux_entry_phys */
    cbz     x1, 1b                /* phase 1: stay parked, keep heartbeating */
    ldr     x0, [x19, #16]        /* linux_dtb_phys -> x0 for Image entry */
    mov     x2, xzr
    mov     x3, xzr
    br      x1
    .size _lh_park_stub, .-_lh_park_stub
