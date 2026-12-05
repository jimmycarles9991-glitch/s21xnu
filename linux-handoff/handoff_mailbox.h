/*
 * linux-handoff shared mailbox -- the contract between XNU and the parked-core
 * Linux payload. This header is freestanding (no kernel headers either side).
 *
 * Physical layout inside the carveout (see README.md):
 *   +0x000000  park stub entry (park_stub.S), copied by mkpayload
 *   +0x010000  this mailbox page (4 KiB used, rest reserved)
 *   +0x200000  Linux arm64 Image (phase 2+), DTB immediately after it
 *
 * The mailbox page MUST be mapped uncached/device on both sides: the BCM4375
 * RC is use-cache-coherency=false (exynos2100.dts) and the parked core runs
 * with its own MMU; cacheable mailboxes would need constant FlushPoC/DC civac
 * choreography. Uncached + DSB is simpler and fast enough at RPC rates.
 */
#ifndef LINUX_HANDOFF_MAILBOX_H
#define LINUX_HANDOFF_MAILBOX_H

#include <stdint.h>

#define LH_MAGIC        0x4c484f46u     /* "LHOF" */
#define LH_VERSION      1u
#define LH_STUB_OFFSET  0x00000000u
#define LH_MAILBOX_OFF  0x00010000u
#define LH_LINUX_OFF    0x00200000u     /* 2 MiB: arm64 Image placement */
#define LH_CARVEOUT_DEFAULT_MIB 32u

/* Synchronous RPC: one outstanding request. XNU writes req, dsb, sets
 * doorbell_xnu_to_linux; Linux consumes, writes resp, dsb, sets
 * doorbell_linux_to_xnu; XNU polls (IPI-less: the parked core has no XNU
 * interrupt route, and polling at RPC rates is fine). */
struct lh_req {
    uint32_t fn;            /* LH_FN_* */
    uint32_t seq;
    uint64_t arg0, arg1, arg2;
    uint64_t buf_phys;      /* shared buffer in carveout or XNU RAM */
    uint32_t buf_len;
    uint32_t reserved;
};
struct lh_resp {
    uint32_t seq;
    int32_t  status;        /* 0 ok, negative errno-style */
    uint64_t ret0, ret1;
};
/* Unsolicited Linux -> XNU events (Wi-Fi assoc state, BT RX, Linux panic). */
struct lh_event {
    uint32_t kind;          /* LH_EV_* */
    uint32_t len;
    uint64_t arg0, arg1;
    uint64_t buf_phys;
};

struct lh_mailbox {
    uint32_t magic;                 /* LH_MAGIC once Linux/stub is alive */
    uint32_t version;
    uint64_t linux_entry_phys;      /* arm64 Image entry (0 = stub only) */
    uint64_t linux_dtb_phys;
    uint64_t heartbeat_linux;       /* bumped by stub/Linux idle loop */
    uint64_t heartbeat_xnu;
    uint32_t doorbell_xnu_to_linux; /* set by XNU, cleared by consumer */
    uint32_t doorbell_linux_to_xnu; /* set by Linux, cleared by XNU */
    uint32_t event_head;            /* Linux writes, XNU reads */
    uint32_t event_tail;
    struct lh_req  req;
    struct lh_resp resp;
    struct lh_event events[8];
    char     log_ring[4096];        /* Linux printk tail; XNU forwards to IOLog */
    uint32_t log_head;
    uint32_t log_tail;
};

/* Function ids. Phase 1 implements NOP only (stub echo). */
enum {
    LH_FN_NOP              = 0,
    LH_FN_WIFI_UP          = 1,     /* arg0 = nvram phys, arg1 = nvram len */
    LH_FN_WIFI_ASSOC       = 2,     /* arg0 = ssid phys, arg1 = ssid len ... */
    LH_FN_WIFI_STATUS      = 3,     /* ret0 = state, ret1 = ipv4 */
    LH_FN_WIFI_DOWN        = 4,
    LH_FN_BT_SEND          = 5,     /* buf_phys/buf_len = HCI packet */
    LH_FN_BT_RECV          = 6,     /* poll: status 0 + ret0=len when queued */
    LH_FN_GPU_SUBMIT       = 10,    /* phase 3: panfrost job descriptor phys */
    LH_FN_SHUTDOWN         = 0xff,  /* Linux parks itself; core stays off XNU */
};
enum {
    LH_EV_NONE             = 0,
    LH_EV_WIFI_STATE       = 1,     /* arg0: 0 down 1 associng 2 up */
    LH_EV_BT_RX            = 2,
    LH_EV_LINUX_PANIC      = 3,
    LH_EV_LINUX_READY      = 4,     /* arg0 = linux version string phys */
};

#endif /* LINUX_HANDOFF_MAILBOX_H */
