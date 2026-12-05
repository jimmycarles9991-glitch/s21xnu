#!/bin/bash
# dxb runs patches/*.sh from the XNU source root before applying *.patch.
# S21: boot-arg-gated tolerance for fully-zeroed (free) HFS+ B-tree nodes on sweet.
# s21hfsfree=1 treats an all-zero node as a valid empty node instead of
# returning fsBTInvalidHeaderErr/EIO from the BigToHost swap path.  Partial
# corruption is still checked normally.  The same gate also turns the
# HostToBig (UNswap) writeback validation panics (kind/height/record count/
# record offsets) into fsBTInvalidHeaderErr + mark-inconsistent, and the
# matching panic in btree_swap_node (hfs_btreeio.c) into log+mark+skip: a
# node with a garbage descriptor (e.g. kind 116 seen in cloudd/Calendar
# writeback) fails that one write instead of panicking the kernel.  The
# journal still writes the buffer in that last case; the volume is marked
# inconsistent so fsck repairs it on next mount.
set -e

python3 - <<'PY'
from pathlib import Path

header = Path("bsd/sweet_hfs/core/hfs_endian.h")
endian = Path("bsd/sweet_hfs/core/hfs_endian.c")
vfsops = Path("bsd/sweet_hfs/core/hfs_vfsops.c")

hs = header.read_text()
if "sweet_hfs_free_node_enabled" in hs:
    raise SystemExit(0)

def literal_once(text, old, new):
    n = text.count(old)
    assert n == 1, (n, old[:120])
    return text.replace(old, new, 1)

hs = literal_once(
    hs,
    "int sweet_hfs_link_sanitize_enabled(void);\n",
    "int sweet_hfs_link_sanitize_enabled(void);\n"
    "int sweet_hfs_free_node_enabled(void);\n"
    "int sweet_hfs_free_node_note(void);\n",
)

es = endian.read_text()

es = literal_once(
    es,
    "static volatile SInt32 sweet_hfs_link_on = -1;\n",
    "static volatile SInt32 sweet_hfs_link_on = -1;\n"
    "static volatile SInt32 sweet_hfs_free_announced;\n"
    "static volatile SInt32 sweet_hfs_free_on = -1;\n"
    "static volatile SInt32 sweet_hfs_free_notes;\n",
)

old = (
    "\tif (on && OSIncrementAtomic(&sweet_hfs_link_announced) == 1)\n"
    "\t\tprintf(\"S21OPT: hfslink=1\\n\");\n"
    "\treturn on;\n"
    "}\n"
    "#else\n"
)
new = (
    "\tif (on && OSIncrementAtomic(&sweet_hfs_link_announced) == 1)\n"
    "\t\tprintf(\"S21OPT: hfslink=1\\n\");\n"
    "\treturn on;\n"
    "}\n"
    "\n"
    "int\n"
    "sweet_hfs_free_node_enabled(void)\n"
    "{\n"
    "\tint on = (int)sweet_hfs_free_on;\n"
    "\n"
    "\tif (on < 0) {\n"
    "\t\tint arg = 0;\n"
    "\n"
    "\t\tif (PE_parse_boot_argn(\"s21hfsfree\", &arg, sizeof(arg)) && arg != 0)\n"
    "\t\t\targ = 1;\n"
    "\t\tif (OSCompareAndSwap((UInt32)-1, (UInt32)arg, &sweet_hfs_free_on))\n"
    "\t\t\ton = arg;\n"
    "\t\telse\n"
    "\t\t\ton = (int)sweet_hfs_free_on;\n"
    "\t}\n"
    "\tif (on && OSIncrementAtomic(&sweet_hfs_free_announced) == 1)\n"
    "\t\tprintf(\"S21OPT: hfsfree=1\\n\");\n"
    "\treturn on;\n"
    "}\n"
    "\n"
    "int\n"
    "sweet_hfs_free_node_note(void)\n"
    "{\n"
    "\tSInt32 n = OSIncrementAtomic(&sweet_hfs_free_notes);\n"
    "\n"
    "\treturn n <= 8 || (n % 64) == 0;\n"
    "}\n"
    "#else\n"
)
es = literal_once(es, old, new)

es = literal_once(
    es,
    "int sweet_hfs_link_sanitize_enabled(void) { return 0; }\n#endif\n",
    "int sweet_hfs_link_sanitize_enabled(void) { return 0; }\n"
    "int sweet_hfs_free_node_enabled(void) { return 0; }\n"
    "int sweet_hfs_free_node_note(void) { return 0; }\n"
    "#endif\n",
)

old = (
    "        /* Don't swap srcDesc->reserved */\n"
    "    \n"
    "        srcDesc->numRecords\t= SWAP_BE16 (srcDesc->numRecords);\n"
    "        \n"
    "        /*\n"
    "         * Swap the node offsets (including the free space one!).\n"
    "         */\n"
)
new = (
    "        /* Don't swap srcDesc->reserved */\n"
    "    \n"
    "        srcDesc->numRecords\t= SWAP_BE16 (srcDesc->numRecords);\n"
    "\n"
    "        /*\n"
    "         * S21/SWEET: a completely zeroed node is a free B-tree node.\n"
    "         * Free nodes are legitimately reached on non-hint reads during\n"
    "         * split/insert/free-list updates.  Return success for the whole\n"
    "         * buffer being zero; partially populated nodes take the normal\n"
    "         * checks below.\n"
    "         */\n"
    "        if (sweet_hfs_free_node_enabled() && srcDesc->numRecords == 0) {\n"
    "\t        u_int8_t *zscan = (u_int8_t *)src->buffer;\n"
    "\t        u_int32_t zleft = src->blockSize;\n"
    "\t        int is_free_node = 1;\n"
    "\n"
    "\t        while (zleft--) {\n"
    "\t\t        if (*zscan++) {\n"
    "\t\t\t        is_free_node = 0;\n"
    "\t\t\t        break;\n"
    "\t\t        }\n"
    "\t        }\n"
    "\t        if (is_free_node) {\n"
    "\t\t        if (sweet_hfs_free_node_note())\n"
    "\t\t\t        printf(\"S21: hfs_swap_BTNode: tolerated free node block=%lld fileID=%u\\n\",\n"
    "\t\t\t               src->blockNum, VTOC(vp)->c_fileid);\n"
    "\t\t        return 0;\n"
    "\t        }\n"
    "        }\n"
    "\n"
    "        /*\n"
    "         * Swap the node offsets (including the free space one!).\n"
    "         */\n"
)
es = literal_once(es, old, new)

es = literal_once(es, '\t\tif (srcDesc->kind < kBTLeafNode || srcDesc->kind > kBTMapNode) {\n\t\t\tpanic("hfs_UNswap_BTNode: invalid node kind (%d)\\n", srcDesc->kind);\n\t\t\terror = fsBTInvalidHeaderErr;\n\t\t\tgoto fail;\n\t\t}\n',
                '\t\tif (srcDesc->kind < kBTLeafNode || srcDesc->kind > kBTMapNode) {\n\t\t\tif (sweet_hfs_free_node_enabled()) {\n\t\t\t\tif (sweet_hfs_free_node_note())\n\t\t\t\t\tprintf("S21: hfs_UNswap_BTNode: invalid node kind (%d) node=%lld fileID=%u; failing writeback\\n",\n\t\t\t\t\t       srcDesc->kind, src->blockNum, VTOC(vp)->c_fileid);\n\t\t\t\tif (sweet_hfs_mark_note())\n\t\t\t\t\thfs_mark_inconsistent(VTOVCB(vp), HFS_INCONSISTENCY_DETECTED);\n\t\t\t\terror = fsBTInvalidHeaderErr;\n\t\t\t\tgoto fail;\n\t\t\t}\n\t\t\tpanic("hfs_UNswap_BTNode: invalid node kind (%d)\\n", srcDesc->kind);\n\t\t\terror = fsBTInvalidHeaderErr;\n\t\t\tgoto fail;\n\t\t}\n')

es = literal_once(es, '\t\tif (srcDesc->height > kMaxTreeDepth) {\n\t\t\tpanic("hfs_UNswap_BTNode: invalid node height (%d)\\n", srcDesc->height);\n\t\t\terror = fsBTInvalidHeaderErr;\n\t\t\tgoto fail;\n\t\t}\n',
                '\t\tif (srcDesc->height > kMaxTreeDepth) {\n\t\t\tif (sweet_hfs_free_node_enabled()) {\n\t\t\t\tif (sweet_hfs_free_node_note())\n\t\t\t\t\tprintf("S21: hfs_UNswap_BTNode: invalid node height (%d) node=%lld fileID=%u; failing writeback\\n",\n\t\t\t\t\t       srcDesc->height, src->blockNum, VTOC(vp)->c_fileid);\n\t\t\t\tif (sweet_hfs_mark_note())\n\t\t\t\t\thfs_mark_inconsistent(VTOVCB(vp), HFS_INCONSISTENCY_DETECTED);\n\t\t\t\terror = fsBTInvalidHeaderErr;\n\t\t\t\tgoto fail;\n\t\t\t}\n\t\t\tpanic("hfs_UNswap_BTNode: invalid node height (%d)\\n", srcDesc->height);\n\t\t\terror = fsBTInvalidHeaderErr;\n\t\t\tgoto fail;\n\t\t}\n')

es = literal_once(es, '            panic("hfs_UNswap_BTNode: invalid record count (0x%04X)\\n", srcDesc->numRecords);\n            error = fsBTInvalidHeaderErr;\n            goto fail;\n',
                '            if (sweet_hfs_free_node_enabled()) {\n            \tif (sweet_hfs_free_node_note())\n            \t\tprintf("S21: hfs_UNswap_BTNode: invalid record count (0x%04X) node=%lld fileID=%u; failing writeback\\n",\n            \t\t       srcDesc->numRecords, src->blockNum, VTOC(vp)->c_fileid);\n            \tif (sweet_hfs_mark_note())\n            \t\thfs_mark_inconsistent(VTOVCB(vp), HFS_INCONSISTENCY_DETECTED);\n            \terror = fsBTInvalidHeaderErr;\n            \tgoto fail;\n            }\n            panic("hfs_UNswap_BTNode: invalid record count (0x%04X)\\n", srcDesc->numRecords);\n            error = fsBTInvalidHeaderErr;\n            goto fail;\n')

es = literal_once(es, '            \tpanic("hfs_UNswap_BTNode: offset #%d invalid (0x%04X) (blockSize 0x%x numRecords %d)\\n",\n\t\t\t\t\t  i, srcOffs[i], src->blockSize, srcDesc->numRecords);\n            \terror = fsBTInvalidHeaderErr;\n            \tgoto fail;\n',
                '            \tif (sweet_hfs_free_node_enabled()) {\n            \t\tif (sweet_hfs_free_node_note())\n            \t\t\tprintf("S21: hfs_UNswap_BTNode: offset #%d invalid (0x%04X) (blockSize 0x%x numRecords %d) node=%lld fileID=%u; failing writeback\\n",\n            \t\t\t       i, srcOffs[i], src->blockSize, srcDesc->numRecords, src->blockNum, VTOC(vp)->c_fileid);\n            \t\tif (sweet_hfs_mark_note())\n            \t\t\thfs_mark_inconsistent(VTOVCB(vp), HFS_INCONSISTENCY_DETECTED);\n            \t\terror = fsBTInvalidHeaderErr;\n            \t\tgoto fail;\n            \t}\n            \tpanic("hfs_UNswap_BTNode: offset #%d invalid (0x%04X) (blockSize 0x%x numRecords %d)\\n",\n\t\t\t\t\t  i, srcOffs[i], src->blockSize, srcDesc->numRecords);\n            \terror = fsBTInvalidHeaderErr;\n            \tgoto fail;\n')

es = literal_once(es, '            \tpanic("hfs_UNswap_BTNode: offsets %d and %d out of order (0x%04X, 0x%04X)\\n",\n            \t    i+1, i, srcOffs[i+1], srcOffs[i]);\n            \terror = fsBTInvalidHeaderErr;\n            \tgoto fail;\n',
                '            \tif (sweet_hfs_free_node_enabled()) {\n            \t\tif (sweet_hfs_free_node_note())\n            \t\t\tprintf("S21: hfs_UNswap_BTNode: offsets %d and %d out of order (0x%04X, 0x%04X) node=%lld fileID=%u; failing writeback\\n",\n            \t\t\t       i+1, i, srcOffs[i+1], srcOffs[i], src->blockNum, VTOC(vp)->c_fileid);\n            \t\tif (sweet_hfs_mark_note())\n            \t\t\thfs_mark_inconsistent(VTOVCB(vp), HFS_INCONSISTENCY_DETECTED);\n            \t\terror = fsBTInvalidHeaderErr;\n            \t\tgoto fail;\n            \t}\n            \tpanic("hfs_UNswap_BTNode: offsets %d and %d out of order (0x%04X, 0x%04X)\\n",\n            \t    i+1, i, srcOffs[i+1], srcOffs[i]);\n            \terror = fsBTInvalidHeaderErr;\n            \tgoto fail;\n')

vs = vfsops.read_text()
vs = literal_once(
    vs,
    "\t(void)sweet_hfs_link_sanitize_enabled(); "
    "/* prints S21OPT once when s21hfslink=1 */\n",
    "\t(void)sweet_hfs_link_sanitize_enabled(); "
    "/* prints S21OPT once when s21hfslink=1 */\n"
    "\t(void)sweet_hfs_free_node_enabled(); "
    "/* prints S21OPT once when s21hfsfree=1 */\n",
)

btreeio = Path("bsd/sweet_hfs/core/hfs_btreeio.c")
bi = btreeio.read_text()
bi = literal_once(bi, '    retval = hfs_swap_BTNode (&block, vp, kSwapBTNodeHostToBig, true);\n    if (retval)\n    \tpanic("hfs: btree_swap_node: about to write corrupt node!\\n");\n', '    retval = hfs_swap_BTNode (&block, vp, kSwapBTNodeHostToBig, true);\n    if (retval) {\n    \t/* S21: with s21hfsfree=1 a node UNswap rejected above (garbage kind/links) must not panic\n    \t * here either: log, mark the volume inconsistent (fsck repairs on next mount) and skip\n    \t * the panic. The journal still writes the buffer; the volume is already flagged. */\n    \tif (sweet_hfs_free_node_enabled()) {\n    \t\tif (sweet_hfs_free_node_note())\n    \t\t\tprintf("S21: hfs: btree_swap_node: corrupt node writeback skipped (err %d) block=%lld; volume marked inconsistent\\n",\n    \t\t\t       retval, (long long)block.blockNum);\n    \t\thfs_mark_inconsistent(VTOHFS(vp), HFS_INCONSISTENCY_DETECTED);\n    \t\treturn;\n    \t}\n    \tpanic("hfs: btree_swap_node: about to write corrupt node!\\n");\n    }\n')

header.write_text(hs)
endian.write_text(es)
vfsops.write_text(vs)
btreeio.write_text(bi)
print("s21-hfs-free-node: applied")
PY
