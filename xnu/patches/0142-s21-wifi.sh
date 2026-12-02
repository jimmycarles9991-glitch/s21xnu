#!/bin/bash
# S21 (o1s, SM-G991N) Wi-Fi: the BCM4375 B1 on Exynos 2100 PCIe channel 0.
#
# The chip driver, the station, en0, the Apple80211 answers and the WPA2 handshake come from Jesvi's S20+ port of
# the same BCM4375 B1 (MIT; XNU-derived parts APSL 2.0; brcmfmac-derived parts ISC), pinned to a public commit and
# checked by SHA-256. The S21's own part is bsd/dev/sweet_wifi.c below: the Exynos 2100 PCIe link, the S2MPU grants
# for the DMA pool, and the loader hooks (root-backed /fw files) the Jesvi files expect.
# dxb runs patches/*.sh from the XNU source root before applying *.patch.
set -euo pipefail
[[ "${MACHINE_CONFIG:-}" == SWEET ]] || exit 0
[[ -f bsd/conf/files ]] || exit 1
[[ -f iokit/Kernel/arm/SweetMali.cpp ]] || exit 1   # 0112 runs first; RedwoodWLAN.cpp is appended to it

JESVI_SHA=d16b3b98e34fd625dd931c98f19644f7498aab04
JESVI_RAW=https://raw.githubusercontent.com/jesvi-eulah/Jesvi-iOS/$JESVI_SHA/xnu/files
jesvi_tmp=$(mktemp -d)
trap 'rm -rf "$jesvi_tmp"' EXIT
while read -r sum path; do
	out="$jesvi_tmp/$(basename "$path")"
	for try in 1 2 3 4 5; do
		curl -fsSL --retry 3 -o "$out" "$JESVI_RAW/$path" && break
		sleep $((try * 5))
	done
	got=$(shasum -a 256 "$out" | cut -c1-64)
	[[ "$got" == "$sum" ]] || { echo "Jesvi $path: sha256 $got, want $sum" >&2; exit 1; }
done <<'EOF_SUMS'
4812a300f426fe731e4816e3931ff77df3b8d33b9f0faa6cc722a50555c3b002 bsd/dev/redwood_bcm4375.c
de85ba61e9bc3773adcc8b05124ebe3b39f987c479ddbca86eeb59a5d36b2044 bsd/dev/redwood_sta.c
93417a3be67ad2427dc34ec59c3bf17994dbd9c301b9425ea2bee2d971043e45 bsd/dev/redwood_net.c
78e9cf06a2832a067ad792d95c6247a21f764113e8fd6a9c7404dd10e41bfca1 bsd/dev/redwood_apple80211.c
a3da59228e62ddf3068b2db6c2c993b141865e8a724b87a083f6cd67560d06f8 bsd/dev/lx_wpa.c
7b47913cc422e7d65060a0d6b5720997ae8047deeab6f2cdb50525aa1fbfbec8 bsd/dev/lx_wpa.h
f122714b56d0c22a3b546e67b6ff4d813753652e520b60d1e0c755a0102c3065 bsd/sys/redwood_net.h
43732a5e2dbd81fb7307a45dcd13f2d039405b21a587c68aa037cf668d19d3ec bsd/sys/redwood_sta.h
5b00cd093e1b806c300d17f3d2bd0f4fbd41cb266cdf992756d88c5087ab7b02 bsd/sys/redwood_input.h
350bc1ed1d12723b62d981094e84b20219caa7321e170afe9181312af58ca14b iokit/Kernel/RedwoodWLAN.cpp
EOF_SUMS

for f in redwood_bcm4375.c redwood_sta.c redwood_net.c redwood_apple80211.c lx_wpa.c lx_wpa.h; do
	cp "$jesvi_tmp/$f" bsd/dev/
done
for f in redwood_net.h redwood_sta.h redwood_input.h; do
	cp "$jesvi_tmp/$f" bsd/sys/
done
# ios-b1lte build 152 diagnosed zeroed BCM4375 messages as an alias between a
# write-combined pool mapping and coherent DMA. Keep the pool cacheable and clean
# every buffer we hand to or receive from the firmware (sweet_wifi.c maps it).
patch -p0 <<'EOF_REDWOOD_COHERENCY'
--- bsd/dev/redwood_bcm4375.c
+++ bsd/dev/redwood_bcm4375.c
@@ -50,0 +51 @@
+extern void FlushPoC_DcacheRegion(vm_offset_t va, size_t length);   /* osfmk/arm64/caches_asm.s; B1LTE build 152 */
@@ -65 +66 @@
-	vm_offset_t pool_virt;          /* ... its first pool_mapped bytes, write-combined */
+	vm_offset_t pool_virt;          /* ... its first pool_mapped bytes, cacheable; explicit FlushPoC */
@@ -474,0 +476,3 @@
+	/* B1LTE build 152: the device reads this pool through a coherent PCIe, so clean
+	 * the zeroed bytes to the point of coherency before handing the address over. */
+	FlushPoC_DcacheRegion((vm_offset_t)(pool + at), size);
@@ -723,0 +728,2 @@
+	/* B1LTE build 152: read indices the firmware wrote through the cacheable pool. */
+	FlushPoC_DcacheRegion((vm_offset_t)(idxbuf + addr), dma_idx_sz);
@@ -736,0 +743,3 @@
+	if (dma_idx_sz != 0) {
+		FlushPoC_DcacheRegion((vm_offset_t)(idxbuf + addr), dma_idx_sz);
+	}
@@ -763,0 +773,10 @@
+/* B1LTE build 152: ring_reserve() has already advanced w_ptr; clean the slot it
+ * just filled before publishing the index and ringing the doorbell. */
+static void
+ring_flush_written(struct ring *r)
+{
+	uint16_t at = r->w_ptr == 0 ? (uint16_t)(r->depth - 1) : (uint16_t)(r->w_ptr - 1);
+
+	FlushPoC_DcacheRegion((vm_offset_t)(r->buf + (size_t)at * r->item_len), r->item_len);
+}
+
@@ -766,0 +786 @@
+	ring_flush_written(r);
@@ -1208,0 +1229,3 @@
+				if (len != 0) {
+					FlushPoC_DcacheRegion((vm_offset_t)(ctl_buf[i] + rx_dataoffset), len);
+				}
@@ -1231,0 +1255,3 @@
+			if (len != 0 && off + len <= RX_BUF_SIZE) {
+				FlushPoC_DcacheRegion((vm_offset_t)(rx_buf[i] + off), len);
+			}
@@ -1331 +1357,5 @@
-				process(r->buf + (size_t)(r->r_ptr + k) * r->item_len);
+				uint8_t *item = r->buf + (size_t)(r->r_ptr + k) * r->item_len;
+
+				/* B1LTE build 152: D2H items arrive through the cacheable pool. */
+				FlushPoC_DcacheRegion((vm_offset_t)item, r->item_len);
+				process(item);
@@ -1528,0 +1559,2 @@
+	/* B1LTE build 152: the firmware must see the ioctl payload, not a stale line. */
+	FlushPoC_DcacheRegion((vm_offset_t)ioctl_in, CTL_BUF_SIZE);
@@ -1559,0 +1592 @@
+		FlushPoC_DcacheRegion((vm_offset_t)ctl_buf[i], CTL_BUF_SIZE);
EOF_REDWOOD_COHERENCY
# The proven b1lte BCM4375 path writes host_cap = version | 0x400 | 0x1000 | 0x800000.
# Ours also set 0x20000 (HOSTCAP_EXTENDED_TRAP_DATA); align it with the working path.
patch -p0 <<'EOF_REDWOOD_HOST_CAP'
--- bsd/dev/redwood_bcm4375.c
+++ bsd/dev/redwood_bcm4375.c
@@ -1928 +1960 @@
-		tcm_w32(shared_addr + SH_HOST_CAP, shared_version | 0x400 | 0x1000 | 0x20000 | 0x800000);
+		tcm_w32(shared_addr + SH_HOST_CAP, shared_version | 0x400 | 0x1000 | 0x800000);
EOF_REDWOOD_HOST_CAP
# b1lte build 151 waited 50 ms after host-ready before posting control buffers and
# sending the first ioctl. Ours posts immediately; give the firmware the same turn.
patch -p0 <<'EOF_REDWOOD_HOSTREADY_DELAY'
--- bsd/dev/redwood_bcm4375.c
+++ bsd/dev/redwood_bcm4375.c
@@ -3228,0 +3229,3 @@
+	/* B1LTE build 151: let the firmware accept host-ready before we post buffers. */
+	delay(50000);
+	blog("host ready: waited 50 ms before posting buffers");
EOF_REDWOOD_HOSTREADY_DELAY
# Proven b1lte build 151 writes cmn_hdr.epoch into byte 3 of every H2D item's first
# word, starting at 1 and rotating through 0..252. Our driver leaves that byte zero,
# so the firmware sees no epoch in the ring requests. This was the only change in
# that candidate; the boot was still negative.
patch -p0 <<'EOF_REDWOOD_EPOCH'
--- bsd/dev/redwood_bcm4375.c
+++ bsd/dev/redwood_bcm4375.c
@@ -265,0 +266 @@
+	uint8_t epoch;                  /* B1LTE build 151: cmn_hdr.epoch */
@@ -785,0 +787,6 @@
+	uint16_t at = r->w_ptr == 0 ? (uint16_t)(r->depth - 1) : (uint16_t)(r->w_ptr - 1);
+	uint8_t *item = r->buf + (size_t)at * r->item_len;
+
+	/* B1LTE build 151: the firmware reads cmn_hdr.epoch in byte 3 of word 0. */
+	item[3] = r->epoch;
+	r->epoch = r->epoch + 1 == 253 ? 0 : (uint8_t)(r->epoch + 1);
@@ -857,0 +865 @@
+		r->epoch = 1;
EOF_REDWOOD_EPOCH
# Keep only the doorbell readback diagnostic. Both the legacy offset change
# (0x140/0x144) and the b1lte magic value (0x12345678) were tested on the device
# and are negative: the firmware still never consumes the control ring. The
# Linux rev-64 offsets 0xa20/0xa24 and the "arbitrary value" writes of 1 stay.
patch -p0 <<'EOF_REDWOOD_DOORBELL_DIAG'
--- bsd/dev/redwood_bcm4375.c
+++ bsd/dev/redwood_bcm4375.c
@@ -1587,0 +1588,3 @@
+		blog("doorbells at %#x/%#x read %#x/%#x; mailbox int/mask %#x/%#x; completion w/r %u/%u",
+		    h2d_mb0, h2d_mb1, pcie2_read(h2d_mb0), pcie2_read(h2d_mb1), pcie2_read(mb_int), pcie2_read(mb_mask),
+		    idx_read(rings[RING_CTRL_COMPLETE].w_idx_addr), idx_read(rings[RING_CTRL_COMPLETE].r_idx_addr));
EOF_REDWOOD_DOORBELL_DIAG
# Ported from p3s rguisantos/s21xnu 0164+0168 (SFHLLC/802.3+LLC-SNAP + trap decode): the p3s BCM4389 got
# working Wi-Fi when frames were sent as 802.3+LLC/SNAP with host_sfhllc; 0164 also fixed SH_ASSERT address
# and EAPOL priority. Adapted to our Jesvi/BCM4375 base (same msgbuf family).
patch -l -p0 <<'EOF_REDWOOD_SFHLLC_TRAP'
--- bsd/dev/redwood_bcm4375.c
+++ bsd/dev/redwood_bcm4375.c
@@ -122,7 +122,8 @@
 #define SH_RINGUPD_LEN          64
 #define SH_RINGUPD_ADDR         68
 #define SH_HOST_CAP             84              /* 0003-bcm4375-host-cap.patch */
-#define SH_ASSERT               0x10            /* PCIE_SHARED_ASSERT (bcmdhd) */
+#define SH_ASSERT               0x200           /* 0164: PCIE_SHARED_ASSERT in bcmpcie.h (0x10 was wrong) */
+#define SH_TRAP_ADDR            4               /* 0164: pciedev_shared_t.trap_addr */
 #define SH_TRAP                 0x400           /* PCIE_SHARED_TRAP */
 #define CFG_SBMBX               0x98            /* BRCMF_PCIE_REG_SBMBX */
 #define D2H_DEV_DS_ENTER_REQ    0x2
@@ -317,6 +318,7 @@
 static uint64_t tx_phys[TX_BUFS];
 static uint64_t tx_busy;                /* a bit a buffer the firmware has */
 static volatile bool flow_up, flow_answered;
+static bool host_sfhllc;                /* 0168: firmware "host_sfhllc" capability */
 static int flow_status;

 /* received frames, handed to en0 once the ring lock is let go */
@@ -1536,6 +1538,52 @@
    return done + n;
 }

+static bool fw_trapped;          /* 0164: after a trap the firmware answers nothing: no more 2 s waits */
+
+/*
+ * 0164: the firmware's trap_t (hnd_trap.h: type, epc, cpsr, spsr, r0..r15) and, for each register or
+ * stack word pointing into its RAM at printable text, that text: the names a trap leaves around.
+ */
+static void
+trap_decode(void)
+{
+   uint32_t at = tcm_r32(shared_addr + SH_TRAP_ADDR), w[20], sp;
+   char line[200];
+   size_t n = 0;
+
+   if (!in_ram(at, sizeof(w))) {
+       blog("trap: trap_t at %#x, not in RAM", at);
+       return;
+   }
+   for (unsigned i = 0; i < 20; i++) {
+       w[i] = tcm_r32(at + 4 * i);
+       n += (size_t)snprintf(line + n, sizeof(line) - n, "%x ", w[i]);
+   }
+   blog("trap: trap_t at %#x: type %u epc %#x | %s", at, w[0], w[1], line);
+   sp = w[4 + 13];
+   for (unsigned i = 0; i < 16 + 48; i++) {
+       uint32_t v = i < 16 ? w[4 + i] : (in_ram(sp + 4 * (i - 16), 4) ? tcm_r32(sp + 4 * (i - 16)) : 0);
+       char text[49];
+       unsigned k = 0;
+
+       if (v == 0 || !in_ram(v, 48)) {
+           continue;
+       }
+       while (k < 48) {
+           uint8_t c = (uint8_t)(tcm_r32((v + k) & ~3u) >> (8u * ((v + k) & 3u)));
+
+           if (c < 0x20 || c > 0x7e) {
+               break;
+           }
+           text[k++] = (char)c;
+       }
+       text[k] = '\0';
+       if (k >= 4) {
+           blog("trap: %s%u %#x -> \"%s\"", i < 16 ? "r" : "sp+", i < 16 ? i : 4 * (i - 16), v, text);
+       }
+   }
+}
+
 /* brcmf_msgbuf_tx_ioctl() [msgbuf]431 and the wait for its completion: 0, or the firmware's error (negative) */
 static int
 ioctl(uint32_t cmd, void *buf, uint32_t len, uint32_t in_len)
@@ -1545,6 +1593,9 @@
    uint64_t deadline;
    int status;

+   if (fw_trapped) {
+       return -1003;
+   }
    lck_mtx_lock(&ioctl_lock);
    ioctl_owner = current_thread();
    lck_mtx_lock(&ring_lock);
@@ -1589,6 +1640,10 @@
            h2d_mb0, h2d_mb1, pcie2_read(h2d_mb0), pcie2_read(h2d_mb1), pcie2_read(mb_int), pcie2_read(mb_mask),
            idx_read(rings[RING_CTRL_COMPLETE].w_idx_addr), idx_read(rings[RING_CTRL_COMPLETE].r_idx_addr));
        console_dump("(an ioctl timed out)");
+       if ((flags & SH_TRAP) && !fw_trapped) {
+           fw_trapped = true;
+           trap_decode();
+       }
        ioctl_owner = THREAD_NULL;
        lck_mtx_unlock(&ioctl_lock);
        return -1001;
@@ -2049,6 +2104,37 @@
    log_text("ver", 256);
    /* the firmware's features: "idsup" (its own WPA2 supplicant), "sae" (WPA3-Personal in the firmware), "mfp" */
    log_text("cap", 1024);
+   {
+       /*
+        * 0168: with "host_sfhllc" in its capabilities, bcmdhd (HOST_SFH_LLC) hands every frame over as
+        * 802.3 + LLC/SNAP and flags the work item BCMPCIE_TXPOST_FLAGS_HOST_SFH_LLC. An Ethernet II frame
+        * on a firmware that expects this conversion can halt in its transmit path.
+        */
+       char *cap = kalloc_data(1024, Z_WAITOK | Z_ZERO);
+
+       if (cap != NULL && iovar(false, "cap", cap, 1023) == 0) {
+           static const char needle[] = "host_sfhllc";
+           const size_t nlen = sizeof(needle) - 1;
+           size_t i;
+
+           cap[1023] = '\0';
+           host_sfhllc = false;
+           for (i = 0; i + nlen <= 1023 && cap[i] != '\0'; i++) {
+               size_t j;
+
+               for (j = 0; j < nlen && cap[i + j] == needle[j]; j++) {
+               }
+               if (j == nlen) {
+                   host_sfhllc = true;
+                   break;
+               }
+           }
+       }
+       if (cap != NULL) {
+           kfree_data(cap, 1024);
+       }
+       blog("host_sfhllc: %s", host_sfhllc ? "firmware has it: frames go out as 802.3 + LLC/SNAP" : "not offered");
+   }
    err = iovar(false, "cur_etheraddr", mac, sizeof(mac));
    blog("cur_etheraddr: %d %02x:%02x:%02x:%02x:%02x:%02x", err, mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
    clm_load();
@@ -3038,15 +3110,54 @@
    return n;
 }

+/*
+ * 0168: the data part of a transmit work item. Without host_sfhllc as before (brcmfmac): the Ethernet header
+ * in the item, the payload after it. With it as dhd_prot_txdata() under HOST_SFH_LLC: the item keeps the
+ * Ethernet II header, the buffer becomes DA SA length | AA AA 03 OUI type | payload and the whole of it goes,
+ * flag 0x10 (BCMPCIE_TXPOST_FLAGS_HOST_SFH_LLC).
+ */
+static void
+tx_fill(uint8_t *item, unsigned slot, size_t length, uint8_t flags)
+{
+   uint8_t *f = tx_buf[slot];
+   uint16_t data_len;
+
+   memcpy(item + 8, f, 14);
+   if (host_sfhllc) {
+       uint16_t type = (uint16_t)(f[12] << 8 | f[13]);
+       uint16_t plen = (uint16_t)(length - 14 + 8);
+
+       memmove(f + 22, f + 14, length - 14);
+       f[12] = (uint8_t)(plen >> 8);
+       f[13] = (uint8_t)plen;
+       f[14] = 0xaa;
+       f[15] = 0xaa;
+       f[16] = 0x03;
+       f[17] = 0x00;
+       f[18] = 0x00;
+       f[19] = (type == 0x80f3 || type == 0x8137) ? 0xf8 : 0x00;
+       f[20] = (uint8_t)(type >> 8);
+       f[21] = (uint8_t)type;
+       item[22] = flags | 0x10;        /* BCMPCIE_TXPOST_FLAGS_HOST_SFH_LLC */
+       put_addr(item + 32, tx_phys[slot]);
+       data_len = (uint16_t)(length + 8);
+   } else {
+       item[22] = flags;
+       put_addr(item + 32, tx_phys[slot] + 14);
+       data_len = (uint16_t)(length - 14);
+   }
+   item[23] = 1;
+   memcpy(item + 42, &data_len, 2);
+}
+
 /* one frame out on the flow ring, from a buffer of ours (the handshake's replies) */
 static bool
 tx_raw(const uint8_t *frame, size_t length, unsigned *slot_out)
 {
    uint8_t *item;
    unsigned slot;
-   uint16_t data_len;

-   if (!flow_up || length < 14 || length > TX_BUF_SIZE) {
+   if (!flow_up || length < 14 || length > TX_BUF_SIZE - 8) {
        return false;
    }
    lck_mtx_lock(&ring_lock);
@@ -3061,12 +3172,7 @@
    memcpy(tx_buf[slot], frame, length);
    tx_busy |= 1ULL << slot;
    put_hdr(item, MSG_TX_POST, PKTID_TX(slot));
-   memcpy(item + 8, tx_buf[slot], 14);
-   item[22] = 0x01 | (7 << 5);             /* 802.3, priority 7 (brcmf sends EAPOL at the highest) */
-   item[23] = 1;
-   put_addr(item + 32, tx_phys[slot] + 14);
-   data_len = (uint16_t)(length - 14);
-   memcpy(item + 42, &data_len, 2);
+   tx_fill(item, slot, length, 0x01);     /* 0164: priority 0, as the flow ring (tid 0) */
    ring_commit(&flow);
    lck_mtx_unlock(&ring_lock);
    *slot_out = slot;
@@ -3122,9 +3228,8 @@
 {
    uint8_t *item;
    unsigned slot;
-   uint16_t data_len;

-   if (!flow_up || length < 14 || length > TX_BUF_SIZE) {
+   if (!flow_up || length < 14 || length > TX_BUF_SIZE - 8) {
        tx_dropped++;
        return false;
    }
@@ -3147,12 +3252,7 @@
    /* struct msgbuf_tx_msghdr: the Ethernet header 8, flags 22, seg_cnt 23, metadata 24, data 32, metadata_len 40,
     * data_len 42 */
    put_hdr(item, MSG_TX_POST, PKTID_TX(slot));
-   memcpy(item + 8, tx_buf[slot], 14);
-   item[22] = 0x01;                        /* BRCMF_MSGBUF_PKT_FLAGS_FRAME_802_3, priority 0 */
-   item[23] = 1;
-   put_addr(item + 32, tx_phys[slot] + 14);
-   data_len = (uint16_t)(length - 14);
-   memcpy(item + 42, &data_len, 2);
+   tx_fill(item, slot, length, 0x01);     /* 0168: host_sfhllc converts when offered */
    ring_commit(&flow);
    tx_frames++;
    lck_mtx_unlock(&ring_lock);
EOF_REDWOOD_SFHLLC_TRAP
# Their printf lines (wifid's Apple80211 requests, en0's events) go to the console, which this kernel does not keep:
# routed to sweet_wifi_printf (bsd/dev/sweet_wifi.c: the persistent log, the first 150 lines kept)
for f in redwood_net.c redwood_apple80211.c; do
	perl -pi -e 's/\bprintf\(/sweet_wifi_printf(/g' "bsd/dev/$f"
	perl -0pi -e 's/\A/int sweet_wifi_printf(const char *, ...) __attribute__((format(printf, 1, 2)));\n/' "bsd/dev/$f"
done
# the IOKit objects iOS finds the interface by: compiled as part of SweetMali.cpp (adding a line to files.arm64 here
# breaks every later patch of that list, see 0127); its file-local helper renamed so it cannot clash
{
	printf '\n/* ---- Jesvi iokit/Kernel/RedwoodWLAN.cpp (MIT), appended by 0142-s21-wifi.sh ---- */\n'
	printf 'extern "C" int sweet_wifi_printf(const char *, ...) __attribute__((format(printf, 1, 2)));\n'
	perl -pe 's/\bpublish\(/rw_publish(/g; s/\bIOLog\(/sweet_wifi_printf(/g' "$jesvi_tmp/RedwoodWLAN.cpp"
} >> iokit/Kernel/arm/SweetMali.cpp

cat > bsd/dev/sweet_wifi.c <<'EOF_SWEET_SRC'
/*
 * S21 (o1s, Exynos 2100) Wi-Fi: PCIe channel 0 to the Broadcom BCM4375 B1, from S-Boot's state (no Linux before us).
 * Nothing is touched unless boot-arg sweetwifi=N asks:
 *
 *   1  survey, reads only: PMU (PHY isolation, TCXO_FAR), HSI1 sysreg, the pins (WLAN_REG_ON gpp12-2, CLKREQ gpf0-0,
 *      PERST# gpf0-1). No register of the PCIe block itself.
 *   2  + power and link: WLAN_REG_ON high, 200 ms, pins, TCXO_FAR, PHY isolation off, PHY power-down clear, the
 *      Gen2 PHY tables, soft core reset, PERST# released, root port set-up, LTSSM to L0 (3 tries), the iATU (CFG0 +
 *      memory window), the endpoint's id and BAR sizes. Want 14e4:4475.
 *   3  + the DMA pool (0x92400000, 8 MiB, below 4 GB: nothing of XNU's and no reserved-memory region of the vendor DT)
 *      granted to the PCIE_GEN2 S2MPU subsystem through Samsung's documented hypervisor call (HVC 0xC6000100,
 *      exynos_set_dev_stage2_ap(): subsystem 7, 32 KiB granules, read-write), as Samsung's own PCIe driver does
 *      before the chip may DMA. The S2MPU table at 0xC1800000 is a vendor reserved region XNU never uses.
 *   4  + the chip: redwood_bcm4375_run() (Jesvi's BCM4375 driver): firmware, NVRAM and CLM from /fw on the root
 *      (with a /usr/local/etc/wifi fallback), the rings, an escan, then the station behind en0 for iOS's Wi-Fi.
 *
 * sweetwifi_wait=S: seconds before the work starts (default 2; the firmware needs the root mounted, waited for).
 * Register facts (offsets, values, order) from Samsung's GPL Exynos 2100 sources (pcie-exynos-host-v0.c,
 * pcie-exynos2100-v0-cal.c, exynos-s2mpu.c, the o1s device tree) and this repository's 0109 port of them; no GPL code.
 * Every line goes to the kept log ("wifi: ..."). Every wait is bounded; an MMIO access that never completes is the one
 * thing that cannot be, so blocks are touched in Samsung's order only.
 */
#if defined(ARM64_BOARD_CONFIG_SWEET)
#include <sys/param.h>
#include <sys/systm.h>
#include <sys/errno.h>
#include <sys/kauth.h>
#include <sys/sysctl.h>
#include <sys/vnode.h>
#include <sys/vnode_internal.h>
#include <kern/clock.h>
#include <kern/kalloc.h>
#include <kern/thread.h>
#include <kern/sched_prim.h>
#include <kern/locks.h>
#include <machine/machine_routines.h>
#include <vm/memory_types.h>
#include <pexpert/pexpert.h>
#include <libkern/libkern.h>
#include <stdarg.h>

extern vm_offset_t ml_io_map(vm_offset_t, vm_size_t);
extern vm_offset_t ml_io_map_unmappable(vm_offset_t phys_addr, vm_size_t size, unsigned int flags);
extern void sweet_mali_log_str(const char *s);
int sweet_wifi_start(void);

/* what redwood_bcm4375.c (Jesvi) takes: the same layout as its struct */
struct redwood_bcm_bus {
	volatile uint8_t *cfg;
	volatile uint8_t *dbi;
	uint32_t mem_phys, mem_size;
	uint64_t bar0_size, bar2_size;
	bool bar0_wide, bar2_wide;
	uint64_t pool_phys;
	vm_offset_t pool_virt;
	size_t pool_mapped;
};
void redwood_bcm4375_run(const struct redwood_bcm_bus *bus);

/* ---- log ------------------------------------------------------------------------------------------------- */
static void
wlog(const char *fmt, ...)
{
	char line[190];
	va_list ap;
	strlcpy(line, "wifi: ", sizeof(line));
	va_start(ap, fmt);
	vsnprintf(line + 6, sizeof(line) - 6, fmt, ap);
	va_end(ap);
	sweet_mali_log_str(line);
}

/* Jesvi's loader log: their lines already begin "wifi: " and end in a newline */
void loader_log_line(const char *line);
void
loader_log_line(const char *line)
{
	char b[190];
	size_t n;
	strlcpy(b, line, sizeof(b));
	n = strlen(b);
	while (n && (b[n - 1] == '\n' || b[n - 1] == '\r')) {
		b[--n] = 0;
	}
	if (strncmp(b, "wifi", 4) != 0) {
		char c[190];
		snprintf(c, sizeof(c), "wifi: %s", b);
		sweet_mali_log_str(c);
		return;
	}
	sweet_mali_log_str(b);
}

int redwood_wifi_tell(const char *format, ...) __printflike(1, 2);
int
redwood_wifi_tell(const char *format, ...)
{
	char b[190];
	va_list ap;
	va_start(ap, format);
	vsnprintf(b, sizeof(b), format, ap);
	va_end(ap);
	loader_log_line(b);
	return 0;
}

/* no network given to the kernel: iOS's Settings joins one (redwood_bcm4375.c asks once at start) */
bool redwood_wifi_network(uint8_t *name, unsigned *name_length, uint8_t *passphrase, unsigned *passphrase_length);
bool
redwood_wifi_network(uint8_t *name, unsigned *name_length, uint8_t *passphrase, unsigned *passphrase_length)
{
	(void)name; (void)name_length; (void)passphrase; (void)passphrase_length;
	return false;
}

/*
 * Jesvi's drivers ask redwood_image_file("fw", NAME, ...) for firmware: on the S20+ that is a file in the small
 * APFS image. Here the files live on the mounted iOS root under /fw (old layouts: /usr/local/etc/wifi). A load is
 * kept for the life of the boot: the chip driver asks for the CLM twice and keeps the station firmware itself, and
 * a second vnode read of a file that may since have been evicted is not worth the saved megabytes.
 */
#define WF_MAX      (4U * 1024 * 1024)
#define WF_SLOTS    10
struct sweet_fw {
	char            name[80];
	const uint8_t  *data;
	uint64_t        size;
};
static struct sweet_fw fw_slot[WF_SLOTS];
static LCK_GRP_DECLARE(fw_grp, "sweet-fw");
static LCK_MTX_DECLARE(fw_mtx, &fw_grp);

static const uint8_t *
fw_cached(const char *name, uint64_t *size)
{
	const struct sweet_fw *f;

	for (unsigned i = 0; i < WF_SLOTS; i++) {
		f = &fw_slot[i];
		if (f->data != NULL && strncmp(f->name, name, sizeof(f->name)) == 0) {
			*size = f->size;
			return f->data;
		}
	}
	return NULL;
}

static const uint8_t *
fw_read(const char *path, const char *name, uint64_t *size)
{
	vfs_context_t ctx = vfs_context_kernel();
	vnode_t vp = NULLVP;
	struct vnode_attr va;
	uint8_t *data;
	int left = 0, err;

	if (rootvnode == NULLVP) {
		return NULL;
	}
	if (vnode_lookup(path, 0, &vp, ctx) != 0) {
		return NULL;
	}
	VATTR_INIT(&va);
	VATTR_WANTED(&va, va_data_size);
	if (vnode_getattr(vp, &va, ctx) != 0 || va.va_data_size == 0 || va.va_data_size > WF_MAX) {
		vnode_put(vp);
		return NULL;
	}
	data = kalloc_data((size_t)va.va_data_size, Z_WAITOK);
	if (data == NULL) {
		vnode_put(vp);
		return NULL;
	}
	err = vn_rdwr(UIO_READ, vp, (caddr_t)data, (int)va.va_data_size, 0, UIO_SYSSPACE, 0, vfs_context_ucred(ctx), &left,
	    vfs_context_proc(ctx));
	vnode_put(vp);
	if (err != 0 || left != 0) {
		wlog("%s: read error %d, %d left", path, err, left);
		kfree_data(data, (size_t)va.va_data_size);
		return NULL;
	}
	lck_mtx_lock(&fw_mtx);
	for (unsigned i = 0; i < WF_SLOTS; i++) {
		if (fw_slot[i].data == NULL) {
			strlcpy(fw_slot[i].name, name, sizeof(fw_slot[i].name));
			fw_slot[i].data = data;
			fw_slot[i].size = va.va_data_size;
			break;
		}
	}
	lck_mtx_unlock(&fw_mtx);
	*size = va.va_data_size;
	wlog("%s: %llu bytes", path, va.va_data_size);
	return data;
}

static const uint8_t *
fw_file(const char *name, uint64_t *size)
{
	char path[128];
	const uint8_t *data;

	lck_mtx_lock(&fw_mtx);
	data = fw_cached(name, size);
	lck_mtx_unlock(&fw_mtx);
	if (data != NULL) {
		return data;
	}
	snprintf(path, sizeof(path), "/fw/%s", name);
	data = fw_read(path, name, size);
	if (data == NULL) {
		snprintf(path, sizeof(path), "/usr/local/etc/wifi/%s", name);
		data = fw_read(path, name, size);
	}
	if (data == NULL) {
		wlog("no firmware %s (/fw or /usr/local/etc/wifi)", name);
	}
	return data;
}

const uint8_t *redwood_image_file(const char *dir, const char *name, uint64_t *size, int *disk_out);
const uint8_t *
redwood_image_file(const char *dir, const char *name, uint64_t *size, int *disk_out)
{
	(void)dir;   /* the S20+'s small APFS image; the S21 reads the mounted root */
	if (disk_out) {
		*disk_out = 0;
	}
	return fw_file(name, size);
}

const uint8_t *redwood_adsp_fw_file(const char *name, uint64_t *size);
const uint8_t *
redwood_adsp_fw_file(const char *name, uint64_t *size)
{
	return fw_file(name, size);
}

/* fw_file() keeps every buffer; a caller that thinks it owns one must not free it under a later request. */
void redwood_adsp_fw_free(const uint8_t *data, uint64_t size);
void
redwood_adsp_fw_free(const uint8_t *data, uint64_t size)
{
	(void)data; (void)size;
}

/* Jesvi's Wi-Fi and net threads take these two from the SoC's power-management driver, which this port has not got. */
int redwood_battery_external(void);
int
redwood_battery_external(void)
{
	struct sweet_batt_info {
		int valid;
		unsigned soc_x10;
		unsigned mv;
		int ma, chgin, charging, full;
		unsigned dtls01, mode;
		int temp_x10;
	} b;

	extern void sweet_max77705_get(struct sweet_batt_info *o);

	bzero(&b, sizeof(b));
	sweet_max77705_get(&b);
	return b.valid ? (b.chgin ? 1 : 0) : -1;
}

volatile int redwood_display_is_on = 1;
SYSCTL_NODE(_kern, OID_AUTO, redwood, CTLFLAG_RW | CTLFLAG_LOCKED, 0, "redwood phone bits");

/* printf of redwood_net.c / redwood_apple80211.c / RedwoodWLAN.cpp (0142 renames their calls): lines assembled across
 * calls, the first 150 as "wifi: " (kept for the recovery replay), later ones "wnet: " (persistent ring only) */
static LCK_GRP_DECLARE(wp_grp, "sweet-wifi-printf");
static LCK_MTX_DECLARE(wp_mtx, &wp_grp);
static char wp_buf[180];
static size_t wp_len;
static unsigned wp_lines;
int sweet_wifi_printf(const char *fmt, ...) __printflike(1, 2);
int
sweet_wifi_printf(const char *fmt, ...)
{
	char tmp[180];
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(tmp, sizeof(tmp), fmt, ap);
	va_end(ap);
	lck_mtx_lock(&wp_mtx);
	for (const char *c = tmp; *c; c++) {
		if (*c != '\n' && wp_len < sizeof(wp_buf) - 1) {
			wp_buf[wp_len++] = *c;
		}
		if (*c == '\n' || wp_len >= sizeof(wp_buf) - 1) {
			char line[192];
			wp_buf[wp_len] = 0;
			snprintf(line, sizeof(line), "%s %s", wp_lines < 150 ? "wifi:" : "wnet:", wp_buf);
			wp_lines++;
			wp_len = 0;
			sweet_mali_log_str(line);
		}
	}
	lck_mtx_unlock(&wp_mtx);
	return 0;
}

void redwood_virtio_net_init(void);
void
redwood_virtio_net_init(void)
{
}

/* ---- the SoC --------------------------------------------------------------------------------------------- */
#define PA_ELBI         0x113b0000ULL
#define PA_PHY          0x113e0000ULL
#define PA_SYSREG_PG    0x11021000ULL   /* HSI1 sysreg: +0x044 PCS_HS, +0x050 PHY_CONTROL, +0x064 NCLK_OFF */
#define PA_DBI          0x113f0000ULL
#define PA_PCS          0x113d0000ULL
#define PA_CFG          0x20ffe000ULL   /* CFG0 window (vendor DT "config") */
#define PA_MEM          0x20000000U     /* outbound memory window, PCI address = CPU address (DT ranges) */
#define SZ_MEM          0x00ff0000U
#define PA_PMU          0x15860000ULL
#define PMU_PHY_ISO     0x71c           /* DT pmu-offset; bit 0 = 1: PHY out of isolation */
#define PMU_TCXO_FAR    0x3e10
#define PA_GPIO_HSI1    0x11040000ULL   /* gpf0 at +0x00 */
#define PA_GPIO_PERIC1  0x10730000ULL   /* gpp12 at +0x60 */
#define GPF0            0x00
#define GPP12           0x60
#define G_CON           0x0             /* 4 bits a pin */
#define G_DAT           0x4
#define G_PUD           0x8             /* 4 bits a pin, 3 = pull-up */
#define G_DRV           0xc

#define SYS_PCS_HS      0x044
#define SYS_PHY_CTRL    0x050
#define  PCS_LANE0_EN   (1U << 12)
#define SYS_NCLK        0x064

#define ELBI_IRQ_EN_PULSE   0x00c
#define ELBI_IRQ_EN_LEVEL   0x010
#define ELBI_IRQ_EN_SPECIAL 0x014
#define ELBI_SW_WAKE        0x018
#define ELBI_LTSSM_EN       0x02c
#define ELBI_TOE_PULSE2     0x034
#define ELBI_TOE_LEVEL      0x038
#define ELBI_RDLH_LINKUP    0x074
#define ELBI_APP_REQ_L1     0x0f4
#define ELBI_LINKDOWN_SEL   0x1b8
#define ELBI_SOFT_RESET     0x1d0
#define ELBI_HISTORY        0x274
#define ELBI_PHY_RST_288    0x288
#define ELBI_PHY_RST_28C    0x28c
#define ELBI_PHY_RST_290    0x290
#define ELBI_PHY_RST_294    0x294
#define ELBI_POWER_S        0x2bc
#define ELBI_POWER_M        0x2c0
#define ELBI_QCH_SEL        0x2c8

#define DBI_CMD         0x004
#define DBI_CLASS_REV   0x008
#define DBI_BAR0        0x010
#define DBI_BAR1        0x014
#define DBI_BUSES       0x018
#define DBI_CAP_PTR     0x034
#define DBI_INTR        0x03c
#define DBI_PLC         0x710
#define DBI_LWS         0x80c
#define DBI_MISC1       0x8bc
#define DBI_AUX_CLK     0xb40
#define DBI_L1SUB       0xb44
#define ATU_VIEWPORT    0x900
#define ATU_CR1         0x904
#define ATU_CR2         0x908
#define ATU_LBASE       0x90c
#define ATU_UBASE       0x910
#define ATU_LIMIT       0x914
#define ATU_LTARGET     0x918
#define ATU_UTARGET     0x91c

#define POOL_PHYS       0x92400000ULL
#define POOL_SIZE       0x00800000ULL
#define S2MPU_HVC       0xC6000100ULL   /* HVC_FID_SET_S2MPU */
#define S2MPU_PCIE_GEN2 7ULL            /* index in the vendor DT's s2mpu subsystem-names */
#define S2MPU_GRANULE   0x8000ULL
#define S2MPU_RW        3ULL

static volatile uint8_t *elbi, *phy, *sysr, *dbi, *pcs, *cfgw, *pmu, *ghsi1, *gperic1;
static struct redwood_bcm_bus bus;

static inline uint32_t rd(volatile uint8_t *b, uint32_t o) { return *(volatile uint32_t *)(b + o); }
static inline void wr(volatile uint8_t *b, uint32_t o, uint32_t v) { *(volatile uint32_t *)(b + o) = v; }
static inline void rmw(volatile uint8_t *b, uint32_t o, uint32_t clr, uint32_t set) { wr(b, o, (rd(b, o) & ~clr) | set); }

static void
udly(uint32_t us)
{
	uint64_t t0 = mach_absolute_time(), d;
	nanoseconds_to_absolutetime((uint64_t)us * 1000ULL, &d);
	while (mach_absolute_time() - t0 < d) {
	}
}
static void msleep_(uint32_t ms) { delay((int)(ms * 1000)); }

static volatile uint8_t *
mapr(uint64_t pa, uint64_t sz)
{
	uint64_t base = pa & ~0x3fffULL, off = pa - base, len = (off + sz + 0x3fffULL) & ~0x3fffULL;
	vm_offset_t v = ml_io_map((vm_offset_t)base, (vm_size_t)len);
	return v ? (volatile uint8_t *)(v + off) : NULL;
}

static void
pin_set(volatile uint8_t *bank, unsigned pin, uint32_t func, int pud, int drv, int dat)
{
	uint32_t sh = pin * 4;
	if (dat >= 0) {
		rmw(bank, G_DAT, 1U << pin, (uint32_t)dat << pin);
	}
	if (pud >= 0) {
		rmw(bank, G_PUD, 0xfU << sh, (uint32_t)pud << sh);
	}
	if (drv >= 0) {
		rmw(bank, G_DRV, 0xfU << sh, (uint32_t)drv << sh);
	}
	rmw(bank, G_CON, 0xfU << sh, func << sh);
}

static void
survey(const char *when)
{
	volatile uint8_t *f = ghsi1 + GPF0, *p = gperic1 + GPP12;
	wlog("%s: pmu iso %08x tcxo %08x | sysreg hs %08x phy %08x nclk %08x | gpf0 con %08x dat %02x pud %08x | gpp12 con %08x dat %02x pud %08x",
	    when, rd(pmu, PMU_PHY_ISO), rd(pmu, PMU_TCXO_FAR), rd(sysr, SYS_PCS_HS), rd(sysr, SYS_PHY_CTRL), rd(sysr, SYS_NCLK),
	    rd(f, G_CON), rd(f, G_DAT) & 0xff, rd(f, G_PUD), rd(p, G_CON), rd(p, G_DAT) & 0xff, rd(p, G_PUD));
}

/* Samsung pcie-exynos2100-v0-cal.c, channel 0, 26 MHz reference, Gen2 */
static const uint8_t cmn_cfg[48] = {
	0x01, 0xE1, 0x05, 0x00, 0x88, 0x88, 0x88, 0x0C, 0x91, 0x45, 0x65, 0x24, 0x33, 0x18, 0xE3, 0xFC,
	0xD8, 0x05, 0xE6, 0x80, 0x00, 0x00, 0x00, 0x00, 0x60, 0x11, 0x01, 0xA0, 0x10, 0x04, 0x27, 0x88,
	0xC0, 0xFF, 0x9B, 0x52, 0x22, 0x30, 0x4F, 0xDC, 0x40, 0x00, 0x00, 0x00, 0x00, 0x0B, 0x00, 0x80,
};
static const uint8_t trsv_cfg[80] = {
	0x31, 0x40, 0x37, 0x99, 0x85, 0x00, 0xC0, 0xFF, 0xFF, 0x3F, 0x8C, 0xC8, 0x02, 0x01, 0x88, 0x80,
	0x06, 0x90, 0x6C, 0x66, 0x09, 0x60, 0x42, 0x48, 0xC8, 0x50, 0x0E, 0x33, 0x58, 0xE7, 0x20, 0x22,
	0x80, 0x38, 0x05, 0x85, 0x00, 0x00, 0x00, 0x7E, 0x00, 0x00, 0x55, 0x15, 0xAC, 0xAA, 0x3E, 0x00,
	0x00, 0x00, 0x20, 0x3F, 0x00, 0x03, 0x40, 0x00, 0x10, 0x07, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x05, 0x85, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00,
};

static void
phy_config(void)
{
	int i;
	rmw(sysr, SYS_PCS_HS, 0, 1U << 1);
	wr(sysr, SYS_PHY_CTRL, (((rd(sysr, SYS_PHY_CTRL) & ~(0xfU << 4)) & ~(0xfU << 2)) | (0x3U << 2)) & ~(1U << 1));
	rmw(sysr, SYS_PHY_CTRL, 0, PCS_LANE0_EN);
	wr(elbi, ELBI_PHY_RST_288, 1); wr(elbi, ELBI_PHY_RST_290, 1); wr(elbi, ELBI_PHY_RST_294, 1); wr(elbi, ELBI_PHY_RST_28C, 1);
	udly(10);
	wr(elbi, ELBI_PHY_RST_288, 0); wr(elbi, ELBI_PHY_RST_290, 0); wr(elbi, ELBI_PHY_RST_294, 0); wr(elbi, ELBI_PHY_RST_28C, 0);
	udly(10);
	wr(elbi, ELBI_PHY_RST_288, 1);
	for (i = 0; i < (int)sizeof(cmn_cfg); i++) {
		wr(phy, (uint32_t)i * 4, cmn_cfg[i]);
	}
	for (i = 0; i < (int)sizeof(trsv_cfg); i++) {
		wr(phy, (uint32_t)(0x30 + i) * 4, trsv_cfg[i]);
	}
	wr(pcs, 0xf8, 0x70);
	wr(pcs, 0x100, 0x87);
	wr(pcs, 0x104, 0x50);
	rmw(pcs, 0x0c, 1U << 1, 1U << 4);
	udly(1000);
	wr(elbi, ELBI_PHY_RST_290, 1); wr(elbi, ELBI_PHY_RST_294, 1); wr(elbi, ELBI_PHY_RST_28C, 1);
	udly(5000);
}

static uint32_t
dbi_pcie_cap(void)
{
	uint32_t p = rd(dbi, DBI_CAP_PTR) & 0xff;
	for (int n = 0; p && n < 48; n++) {
		uint32_t h = rd(dbi, p & ~3U);
		if ((h & 0xff) == 0x10) {
			return p;
		}
		p = (h >> 8) & 0xff;
	}
	return 0;
}

/* dw_pcie_setup_rc() + exynos_pcie_setup_rc() as far as a polled Gen1 x1 link needs */
static void
rc_setup(void)
{
	uint32_t v, cap;
	v = rd(dbi, DBI_PLC);
	v &= ~((1U << 7) | (0x3fU << 16));
	v |= (1U << 5) | (1U << 16);
	wr(dbi, DBI_PLC, v);
	rmw(dbi, DBI_LWS, 0x1fU << 8, 1U << 8);
	rmw(dbi, DBI_MISC1, 0, 1);
	cap = dbi_pcie_cap();
	if (cap) {
		rmw(dbi, cap + 0x0c, 0xf | (0x3fU << 4), 1 | (1U << 4));   /* LNKCAP: Gen1 (DT max-link-speed 1), x1 */
		rmw(dbi, cap + 0x30, 0xf, 1);                               /* LNKCTL2 target speed */
	}
	rmw(dbi, DBI_CLASS_REV, 0xffffff00U, 0x06040000U);
	rmw(dbi, DBI_INTR, 0xff00U, 0x0100U);
	rmw(dbi, DBI_MISC1, 1, 0);
	wr(dbi, DBI_BAR0, 0);
	wr(dbi, DBI_BAR1, 0);
	wr(dbi, DBI_BUSES, 0x00ff0100);
	rmw(dbi, DBI_CMD, 0xffff, 0x0106);
	wr(dbi, DBI_AUX_CLK, 0x1a);
	wr(dbi, DBI_L1SUB, 0xea);
}

static int
atu_out(uint32_t idx, uint32_t type, uint64_t cpu, uint64_t pci, uint64_t size)
{
	wr(dbi, ATU_VIEWPORT, idx);
	wr(dbi, ATU_LBASE, (uint32_t)cpu);
	wr(dbi, ATU_UBASE, (uint32_t)(cpu >> 32));
	wr(dbi, ATU_LIMIT, (uint32_t)(cpu + size - 1));
	wr(dbi, ATU_LTARGET, (uint32_t)pci);
	wr(dbi, ATU_UTARGET, (uint32_t)(pci >> 32));
	wr(dbi, ATU_CR1, type);
	wr(dbi, ATU_CR2, 1U << 31);
	for (int i = 0; i < 5; i++) {
		if (rd(dbi, ATU_CR2) & (1U << 31)) {
			return 0;
		}
		udly(1000);
	}
	return -1;
}

static uint64_t
bar_size(uint32_t reg, bool *wide)
{
	uint32_t old = rd(cfgw, reg), v, hi = 0xffffffffU;
	uint64_t mask;
	*wide = false;
	if (old & 1) {
		return 0;
	}
	wr(cfgw, reg, 0xffffffffU);
	v = rd(cfgw, reg);
	wr(cfgw, reg, old);
	if ((v & ~0xfU) == 0 || v == 0xffffffffU) {
		return 0;
	}
	if (((v >> 1) & 3) == 2) {
		uint32_t oh = rd(cfgw, reg + 4);
		*wide = true;
		wr(cfgw, reg + 4, 0xffffffffU);
		hi = rd(cfgw, reg + 4);
		wr(cfgw, reg + 4, oh);
	}
	mask = (v & ~0xfULL) | ((uint64_t)hi << 32);
	return ~mask + 1;
}

static int
link_once(int attempt)
{
	uint32_t v = 0;
	int i;

	rmw(pcs, 0xec, 1U << 3, 1U << 3);          /* ignore RX electrical idle while the DBI is set up */
	phy_config();
	rmw(elbi, ELBI_SW_WAKE, 1U << 1, 0);        /* bus number enable */
	wr(elbi, ELBI_SOFT_RESET, 0);
	udly(20);
	wr(elbi, ELBI_SOFT_RESET, 1);
	udly(2200);
	pin_set(ghsi1 + GPF0, 1, 1, -1, 3, 1);       /* PERST# released */
	msleep_(20);
	rmw(elbi, ELBI_APP_REQ_L1, 0, (1U << 0) | (1U << 4));
	wr(elbi, ELBI_LINKDOWN_SEL, 1U << 1);
	rmw(elbi, ELBI_QCH_SEL, 0xfff, 0);
	wr(elbi, ELBI_IRQ_EN_PULSE, 0);
	wr(elbi, ELBI_IRQ_EN_LEVEL, 0);
	wr(elbi, ELBI_IRQ_EN_SPECIAL, 0);
	wr(elbi, ELBI_TOE_PULSE2, 0);
	wr(elbi, ELBI_TOE_LEVEL, 0);
	rc_setup();
	rmw(pcs, 0xec, 1U << 3, 0);
	wr(elbi, ELBI_LTSSM_EN, 1);
	for (i = 0; i < 12000; i++) {
		v = rd(elbi, ELBI_RDLH_LINKUP);
		if ((v & 0x1f) == 0x11) {
			wlog("link up (L0) try %d after %d us, raw %08x, PLL %02x", attempt, i * 10, v, rd(phy, 0xbc));
			return 0;
		}
		udly(10);
	}
	wlog("link try %d: LTSSM %02x raw %08x PLL %02x pcs ec %08x", attempt, v & 0x1f, v, rd(phy, 0xbc), rd(pcs, 0xec));
	pin_set(ghsi1 + GPF0, 1, 1, -1, 3, 0);       /* PERST# again before the next try */
	wr(elbi, ELBI_LTSSM_EN, 0);
	msleep_(5);
	return -1;
}

static int
power_and_link(void)
{
	uint32_t id = 0, cls;
	int i;

	/* WLAN_REG_ON (gpp12-2, o1s overlay cfg_wlanen: output, no pull, drive 3), then the chip's power-on time */
	pin_set(gperic1 + GPP12, 2, 1, 0, 3, 1);
	msleep_(200);
	/* pinctrl "active": gpf0-0 CLKREQ (function 2, pull-up), gpf0-1 PERST# (output, drive 3) held low */
	pin_set(ghsi1 + GPF0, 1, 1, -1, 3, 0);
	pin_set(ghsi1 + GPF0, 0, 2, 3, 3, -1);
	rmw(pmu, PMU_TCXO_FAR, 0, 1U << 3);
	rmw(sysr, SYS_NCLK, 1U << 1, 0);             /* exynos_gen4_nclkoff() */
	rmw(pmu, PMU_PHY_ISO, 0, 1);
	survey("powered");
	/* phy_all_pwrdn_clear */
	rmw(sysr, SYS_PHY_CTRL, 0, PCS_LANE0_EN);
	rmw(pcs, 0x100, 1U << 6, 0);
	rmw(pcs, 0x104, 1U << 7, 0);
	wr(phy, 0x20 * 4, 0xc0);
	wr(phy, 0x57 * 4, 0x7e);
	rmw(sysr, SYS_PHY_CTRL, 0, PCS_LANE0_EN);
	udly(100);
	wlog("PHY %02x, elbi linkup %08x, history %08x", rd(phy, 0xbc), rd(elbi, ELBI_RDLH_LINKUP), rd(elbi, ELBI_HISTORY));
	wr(elbi, ELBI_HISTORY, 0);
	wr(elbi, ELBI_HISTORY, 3);
	wr(elbi, ELBI_POWER_S, 0x200000);
	wr(elbi, ELBI_POWER_M, 0xffffffff);
	for (i = 1; i <= 3; i++) {
		if (link_once(i) == 0) {
			break;
		}
	}
	if (i > 3) {
		wlog("W2 FAIL: no link");
		return -1;
	}
	if (atu_out(0, 0x4 /* CFG0 */, PA_CFG, 1ULL << 24, 0x1000) || atu_out(1, 0x0 /* MEM */, PA_MEM, PA_MEM, SZ_MEM)) {
		wlog("W2 FAIL: iATU");
		return -1;
	}
	msleep_(100);
	for (i = 0; i < 100; i++) {
		id = rd(cfgw, 0x00);
		if (id != 0xffffffffU && (id & 0xffff) != 0x0001) {
			break;
		}
		msleep_(10);
	}
	cls = rd(cfgw, 0x08);
	wlog("endpoint %04x:%04x (want 14e4:4475) class %06x rev %02x subsys %08x", id & 0xffff, id >> 16, cls >> 8, cls & 0xff,
	    rd(cfgw, 0x2c));
	if (id != 0x447514e4U) {
		return -1;
	}
	bus.bar0_size = bar_size(0x10, &bus.bar0_wide);
	bus.bar2_size = bar_size(0x18, &bus.bar2_wide);
	wlog("W2 PASS: BAR0 %llu KB%s BAR2 %llu KB%s", bus.bar0_size >> 10, bus.bar0_wide ? " 64-bit" : "",
	    bus.bar2_size >> 10, bus.bar2_wide ? " 64-bit" : "");
	return 0;
}

static uint64_t
hvc5(uint64_t f, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t a4)
{
	register uint64_t x0 __asm__("x0") = f;
	register uint64_t x1 __asm__("x1") = a1;
	register uint64_t x2 __asm__("x2") = a2;
	register uint64_t x3 __asm__("x3") = a3;
	register uint64_t x4 __asm__("x4") = a4;
	__asm__ volatile ("dsb sy\n\thvc #0\n\tdsb sy" : "+r"(x0), "+r"(x1), "+r"(x2), "+r"(x3), "+r"(x4) : :
	    "x5", "x6", "x7", "x8", "x9", "x10", "x11", "x12", "x13", "x14", "x15", "x16", "x17", "cc", "memory");
	return x0;
}

static int
dma_pool(void)
{
	uint64_t at, r, first = 0;
	unsigned ok = 0, bad = 0;
	for (at = 0; at < POOL_SIZE; at += S2MPU_GRANULE) {
		r = hvc5(S2MPU_HVC, S2MPU_PCIE_GEN2, POOL_PHYS + at, S2MPU_GRANULE, S2MPU_RW);
		if (r == 0) {
			ok++;
		} else {
			if (!bad) {
				first = r;
			}
			bad++;
			if (bad >= 4) {
				break;
			}
		}
	}
	bus.pool_phys = POOL_PHYS;
	bus.pool_mapped = POOL_SIZE;
	/* B1LTE build 152: cacheable, with explicit FlushPoC in redwood_bcm4375.c.
	 * A write-combined alias of the cacheable pool gave zeroed messages both ways. */
	bus.pool_virt = ml_io_map_unmappable((vm_offset_t)POOL_PHYS, (vm_size_t)POOL_SIZE, VM_WIMG_DEFAULT);
	wlog("W3 %s: pool %llx size %llx mapped %lx: %u granted, %u refused (first answer %llx)", bad ? "FAIL" : "PASS",
	    POOL_PHYS, POOL_SIZE, (unsigned long)bus.pool_virt, ok, bad, first);
	return bad || !bus.pool_virt ? -1 : 0;
}

static uint32_t wifi_level;

static void
wifi_thread(void *arg, wait_result_t wr_)
{
	uint32_t wait_s = 2;
	(void)arg; (void)wr_;
	PE_parse_boot_argn("sweetwifi_wait", &wait_s, sizeof(wait_s));
	if (wait_s > 120) {
		wait_s = 120;
	}
	delay((int)(wait_s * 1000000));
	elbi = mapr(PA_ELBI, 0x1000);
	phy = mapr(PA_PHY, 0x1000);
	sysr = mapr(PA_SYSREG_PG, 0x100);
	dbi = mapr(PA_DBI, 0x1000);
	pcs = mapr(PA_PCS, 0x200);
	cfgw = mapr(PA_CFG, 0x2000);
	pmu = mapr(PA_PMU, 0x4000);
	ghsi1 = mapr(PA_GPIO_HSI1, 0x100);
	gperic1 = mapr(PA_GPIO_PERIC1, 0x100);
	if (!elbi || !phy || !sysr || !dbi || !pcs || !cfgw || !pmu || !ghsi1 || !gperic1) {
		wlog("map failed");
		return;
	}
	survey("S-Boot left");
	if (wifi_level < 2 || power_and_link() != 0) {
		wlog("done at level %u", wifi_level);
		return;
	}
	if (wifi_level < 3 || dma_pool() != 0) {
		wlog("done at level %u", wifi_level);
		return;
	}
	if (wifi_level < 4) {
		wlog("done at level %u", wifi_level);
		return;
	}
	for (int i = 0; i < 600 && rootvnode == NULLVP; i++) {
		delay(100000);
	}
	bus.cfg = cfgw;
	bus.dbi = dbi;
	bus.mem_phys = PA_MEM;
	bus.mem_size = SZ_MEM;
	wlog("W4: chip driver (Jesvi BCM4375), root %s", rootvnode ? "mounted" : "missing");
	redwood_bcm4375_run(&bus);
}

int
sweet_wifi_start(void)
{
	static int started;
	thread_t th;
	if (started) {
		return 0;
	}
	started = 1;
	PE_parse_boot_argn("sweetwifi", &wifi_level, sizeof(wifi_level));
	PE_parse_boot_argn("wifi_display", &redwood_display_is_on, sizeof(redwood_display_is_on));
	if (!wifi_level) {
		return 0;
	}
	wlog("start, level %u", wifi_level);
	if (kernel_thread_start(wifi_thread, NULL, &th) == KERN_SUCCESS) {
		thread_deallocate(th);
	}
	return 0;
}
#endif /* ARM64_BOARD_CONFIG_SWEET */
EOF_SWEET_SRC

for f in sweet_wifi.c redwood_bcm4375.c redwood_sta.c redwood_net.c redwood_apple80211.c lx_wpa.c; do
	grep -q "bsd/dev/$f" bsd/conf/files || printf 'bsd/dev/%s\t\tstandard\n' "$f" >> bsd/conf/files
done
# Diagnostic only (no behaviour change): p3s 0162 says shared v6/7 offsets 64..75
# are host_scb_addr/size, while our scratch_init() still writes a 1024-byte ring-update
# buffer there. Read flags2 and the firmware's host_scb_size before we overwrite it,
# then log what we actually wrote. The next candidate depends on these values.
patch -p0 <<'EOF_REDWOOD_HOST_SCB_DIAG'
--- bsd/dev/redwood_bcm4375.c
+++ bsd/dev/redwood_bcm4375.c
@@ -123,0 +124,4 @@
+#define SH_HOST_SCB_ADDR        64              /* diagnostic: version 6/7 bcmpcie host_scb_addr */
+#define SH_HOST_SCB_SIZE        72              /* diagnostic: firmware-written host_scb_size */
+#define SH_FLAGS2               80              /* diagnostic: pciedev_shared.flags2 */
+#define SH2_HSCB                0x800           /* diagnostic: PCIE_SHARED2_HSCB */
@@ -907,0 +911,3 @@
+	blog("scratch diag after writes: shared+64 %#x, +68 %#x, +72 %#x; host_cap %#x",
+	    tcm_r32(shared_addr + SH_HOST_SCB_ADDR), tcm_r32(shared_addr + SH_HOST_SCB_ADDR + 4),
+	    tcm_r32(shared_addr + SH_HOST_SCB_SIZE), tcm_r32(shared_addr + SH_HOST_CAP));
@@ -2027,0 +2034,4 @@
+		blog("shared2 diag: flags2 %#x, host scb %#x%08x size %u, hscb %s",
+		    tcm_r32(shared_addr + SH_FLAGS2), tcm_r32(shared_addr + SH_HOST_SCB_ADDR + 4),
+		    tcm_r32(shared_addr + SH_HOST_SCB_ADDR), tcm_r32(shared_addr + SH_HOST_SCB_SIZE),
+		    (tcm_r32(shared_addr + SH_FLAGS2) & SH2_HSCB) ? "asked" : "not asked");
EOF_REDWOOD_HOST_SCB_DIAG
