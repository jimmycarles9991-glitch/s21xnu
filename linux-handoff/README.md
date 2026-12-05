# Linux handoff: parked-core Linux sidecar for GPU/Wi-Fi/Bluetooth

Branch: `testing-linux-handoff` (off `testing-mesa-port`). Experimental; the
stock boot path is untouched unless the flags below are passed.

## Idea

XNU keeps everything it is good at (iOS userspace, IOSurface, DECON
framebuffer/panel, input). One CPU core is never given to XNU. Early in boot,
XNU PSCI-`CPU_ON`s that core into a tiny stub in a DRAM carveout; the stub
either parks (phase 1) or branches to a stripped-down Linux kernel built from
`/home/tom/s21` (phase 2+). Linux owns the devices XNU struggles with —
BCM4375 over PCIe (Wi-Fi), BCM4375 UART (Bluetooth), and eventually the Mali
GPU via panfrost — and serves them to XNU over a shared-memory mailbox
(`handoff_mailbox.h`). DECON stays in XNU: it is simple register work, and
the panel/framebuffer already works there; Linux would only ever *supply*
pixels in shared surfaces, never scan out.

## Why this can work on this port (already verified in-tree)

- SMP bring-up is ours and tiny: `SweetCPU` (patches 0018/0065/0078) starts
  secondaries with PSCI `CPU_ON` (`0xC4000003`) to `sweet_secondary_entry`,
  clamped by the `cpus=N` boot-arg (`SWEET_SMP_MAX_CPUS=8`). Parking a core =
  boot with `cpus=7` plus one extra `CPU_ON` whose entry/context we choose.
- `mkpayload.py` already loads arbitrary segments at chosen phys addresses;
  the stub, the Linux Image and its DTB are just more segments.
- `tools/mkadt.py --linux-carveout-mib=32` (this branch) reserves 32 MiB
  under `gpu_scratch` (0x93de00000 on the current map) and excludes it from
  XNU's `dram-size`. Default 0 = stock boot byte-identical.
- The PCIe RC in question (`pcie@113B0000`, DBI 0x113f0000) needs no SysMMU
  (`use-sysmmu=false` in exynos2100.dts) and Linux's S2MPU grant for
  `PCIE_GEN2` is an EL3 call the payload can make itself.

## Phases

1. **Parked core heartbeats (this branch).** XNU hunk (draft below) CPU_ONs
   the topmost A55 (MPIDR-leaf order from `ml_get_topology_info`) into
   `park_stub.S` with context = mailbox phys. Success criterion: heartbeat
   counter in the mailbox advances while XNU boots with 7 cores, indefinitely.
   No Linux yet — proves PSCI-into-carveout + memory exclusion is safe.
2. **Tiny Linux boots on the parked core.** Stripped kernel from
   `/home/tom/s21` (`payload.config` fragment here): 1 CPU, memory = carveout
   only, PCIe host + brcmfmac, mini initramfs. DTB trimmed to that CPU + the
   `pcie@113B0000` node. Payload loaded by mkpayload at
   `carveout+LH_LINUX_OFF`; stub branches to it when `linux_entry_phys != 0`
   (x0 = DTB phys). Success: Linux reaches the mailbox loop, `LH_EV_LINUX_READY`,
   printk tail visible in `log_ring`. XNU must boot `sweetwifi=0 bt=0` in this
   phase so the two kernels never both touch the chip.
3. **Wi-Fi/Bluetooth RPC.** `LH_FN_WIFI_*` / `LH_FN_BT_*` over the mailbox;
   XNU side gets a shim `IOService` matching the existing Wi-Fi user-client
   surface (the MobileConnectivity stand-ins in the ADT `mac-address-*`
   props already keep lsd/SpringBoard happy). BT moves off XNU's UART driver.
4. **GPU (optional, last).** Panfrost in the payload; XNU stops submitting
   (sweetmetal off) and hands job descriptors/surfaces via
   `LH_FN_GPU_SUBMIT`. Both drivers on one Mali is explicitly out: exactly
   one kernel owns the GPU at a time.

## XNU-side hunk (phase 1, to write as patch 0212 on this branch)

In `SweetCPU::startAll` (patch 0065 lineage): if boot-arg `linuxpark=1` and
`linux_carveout=` present, skip the highest A55 in `startAll`'s CPU_ON loop
(`cpus=7` already excludes it from IOCPU registration — verify the topology
count vs `cpus=` clamp interplay in 0078) and instead:

```cpp
sweet_psci_cpu_on(parked_mpidr, carveout_phys + LH_STUB_OFFSET,
                  carveout_phys + LH_MAILBOX_OFF);
```

then soft-reset the mailbox magic, and log heartbeat progression from the
existing periodic stats tick. Guard: only when `cpus=` < topology count, so
stock boots cannot regress.

## Risks / open questions

- ATF PSCI `CPU_ON` entry EL: Samsung EL3 may enter the stub at EL2 if EL2
  is present. The stub is EL2-safe (no EL1-only instructions used besides
  `dsb`/`wfe`, both fine), and arm64 Linux head.S handles EL2 entry natively.
- DVFS/clocks: Linux payload must not reprogram clocks XNU owns. Phase 2+
  runs the parked core at whatever OPP the bootloader left; accept the perf.
- GIC: payload gets no GICR for its core routed by XNU (XNU owns the
  distributor). PCIe MSI is disabled for this RC (`use-msi=false`); the
  payload polls/mailbox-steps. INTx via the RC's map goes to a SPI XNU owns —
  phase 3 may need one SPI steered to the parked core via GICR affinity,
  which needs an XNU-side GIC tweak. Polling first.
- Coherency: mailbox mapped uncached both sides (see header comment); DMA
  buffers for Wi-Fi/BT live inside the carveout so only the payload's own
  flushes matter.
- Thermal: a seventh/eighth core busy in Linux still heats the package;
  TMU steps work in XNU only sees XNU's load. Keep the payload's idle loop
  in WFE (stub already does).

## Files

- `handoff_mailbox.h` — shared ABI (offsets are load-bearing; stub checked
  against them by assembly test).
- `park_stub.S` — phase-1 stub, entry/heartbeat/branch contract above.
- `payload.config` — kernel config fragment to merge over the `/home/tom/s21`
  defconfig when building the phase-2 Image.
- `tools/mkadt.py --linux-carveout-mib=N` — carveout allocator (default off).
