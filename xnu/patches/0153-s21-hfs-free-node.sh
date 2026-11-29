#!/bin/bash
# dxb runs patches/*.sh from the XNU source root before applying *.patch.
# S21: boot-arg-gated tolerance for fully-zeroed (free) HFS+ B-tree nodes on sweet.
# s21hfsfree=1 treats an all-zero node as a valid empty node instead of
# returning fsBTInvalidHeaderErr/EIO from the BigToHost swap path.  Partial
# corruption is still checked normally.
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
    "int sweet_hfs_free_node_enabled(void);\n",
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

header.write_text(hs)
endian.write_text(es)
vfsops.write_text(vs)
print("s21-hfs-free-node: applied")
PY
