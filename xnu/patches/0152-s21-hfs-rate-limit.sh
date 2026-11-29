#!/bin/bash
# dxb runs patches/*.sh from the XNU source root before applying *.patch.
# S21: boot-arg-gated HFS runtime-corruption handling on sweet.
# s21hfsrate=1 keeps the first 8 and every 64th message per site.
# s21hfslink=1 clears invalid B-tree node links instead of panicking on writeback;
# the corruption is still logged and still forces fsck on next mount.
set -e

python3 - <<'PY'
from pathlib import Path
import re

header = Path("bsd/sweet_hfs/core/hfs_endian.h")
endian = Path("bsd/sweet_hfs/core/hfs_endian.c")
vfsops = Path("bsd/sweet_hfs/core/hfs_vfsops.c")

hs = header.read_text()
if "sweet_hfs_bt_note" in hs:
    raise SystemExit(0)

def sub_once(text, pattern, repl, flags=0):
    text, n = re.subn(pattern, repl, text, count=1, flags=flags)
    assert n == 1, pattern
    return text

decls = (
    "\n/* S21: boot-arg-gated runtime-corruption handling (sweet only). */\n"
    "int sweet_hfs_rate_enabled(void);\n"
    "int sweet_hfs_bt_note(void);\n"
    "int sweet_hfs_mark_note(void);\n"
    "int sweet_hfs_link_sanitize_enabled(void);\n"
)
pattern = (
    r"(int  hfs_swap_BTNode \(BlockDescriptor \*src, vnode_t vp, "
    r"enum HFSBTSwapDirection direction,[ \t]*\n[ \t]*u_int8_t allow_empty_node\);\n)"
)
hs = sub_once(hs, pattern, lambda m: m.group(1) + decls)

es = endian.read_text()
includes = (
    "#if defined(ARM64_BOARD_CONFIG_SWEET)\n"
    "#include <pexpert/pexpert.h>\n"
    "#include <libkern/OSAtomic.h>\n"
    "#endif\n\n"
)
es = sub_once(es, r'(#include "BTreesPrivate.h"\n\n)',
              lambda m: m.group(1) + includes)

helpers = "\n".join([
    "",
    "#if defined(ARM64_BOARD_CONFIG_SWEET)",
    "static volatile SInt32 sweet_hfs_bt_notes;",
    "static volatile SInt32 sweet_hfs_mark_notes;",
    "static volatile SInt32 sweet_hfs_rate_announced;",
    "static volatile SInt32 sweet_hfs_rate_on = -1;",
    "static volatile SInt32 sweet_hfs_link_announced;",
    "static volatile SInt32 sweet_hfs_link_on = -1;",
    "",
    "int",
    "sweet_hfs_rate_enabled(void)",
    "{",
    "\tint on = (int)sweet_hfs_rate_on;",
    "",
    "\tif (on < 0) {",
    "\t\tint arg = 0;",
    "",
    "\t\tif (PE_parse_boot_argn(\"s21hfsrate\", &arg, sizeof(arg)) && arg != 0)",
    "\t\t\targ = 1;",
    "\t\tif (OSCompareAndSwap((UInt32)-1, (UInt32)arg, &sweet_hfs_rate_on))",
    "\t\t\ton = arg;",
    "\t\telse",
    "\t\t\ton = (int)sweet_hfs_rate_on;",
    "\t}",
    "\tif (on && OSIncrementAtomic(&sweet_hfs_rate_announced) == 1)",
    "\t\tprintf(\"S21OPT: hfsrate=1\\n\");",
    "\treturn on;",
    "}",
    "",
    "int",
    "sweet_hfs_bt_note(void)",
    "{",
    "\tSInt32 n;",
    "",
    "\tif (!sweet_hfs_rate_enabled())",
    "\t\treturn 1;",
    "\tn = OSIncrementAtomic(&sweet_hfs_bt_notes);",
    "\treturn n <= 8 || (n % 64) == 0;",
    "}",
    "",
    "int",
    "sweet_hfs_mark_note(void)",
    "{",
    "\tSInt32 n;",
    "",
    "\tif (!sweet_hfs_rate_enabled())",
    "\t\treturn 1;",
    "\tn = OSIncrementAtomic(&sweet_hfs_mark_notes);",
    "\treturn n <= 8 || (n % 64) == 0;",
    "}",
    "",
    "int",
    "sweet_hfs_link_sanitize_enabled(void)",
    "{",
    "\tint on = (int)sweet_hfs_link_on;",
    "",
    "\tif (on < 0) {",
    "\t\tint arg = 0;",
    "",
    "\t\tif (PE_parse_boot_argn(\"s21hfslink\", &arg, sizeof(arg)) && arg != 0)",
    "\t\t\targ = 1;",
    "\t\tif (OSCompareAndSwap((UInt32)-1, (UInt32)arg, &sweet_hfs_link_on))",
    "\t\t\ton = arg;",
    "\t\telse",
    "\t\t\ton = (int)sweet_hfs_link_on;",
    "\t}",
    "\tif (on && OSIncrementAtomic(&sweet_hfs_link_announced) == 1)",
    "\t\tprintf(\"S21OPT: hfslink=1\\n\");",
    "\treturn on;",
    "}",
    "#else",
    "int sweet_hfs_rate_enabled(void) { return 0; }",
    "int sweet_hfs_bt_note(void) { return 1; }",
    "int sweet_hfs_mark_note(void) { return 1; }",
    "int sweet_hfs_link_sanitize_enabled(void) { return 0; }",
    "#endif",
    "",
])
es = sub_once(es,
              r"(void hfs_swap_HFSPlusForkData \(HFSPlusForkData \*src\);\n)",
              lambda m: m.group(1) + helpers)

es = sub_once(es, r"^([ \t]*)int error = 0;[ \t]*$",
              lambda m: m.group(0) + "\n" + m.group(1) + "int bad_note = 1;",
              re.M)

def gate_bt_simple(text, label, arg):
    pattern = (
        r"^([ \t]*)printf\(\"hfs_swap_BTNode: " + re.escape(label) +
        r"\\n\",[ \t]*([^;]+?)\);[ \t]*$"
    )
    def repl(m):
        indent = m.group(1)
        return (indent + "bad_note = sweet_hfs_bt_note();\n" +
                indent + "if (bad_note)\n" +
                indent + "\tprintf(\"hfs_swap_BTNode: " + label +
                "\\n\", " + m.group(2).strip() + ");")
    return sub_once(text, pattern, repl, re.M)

es = gate_bt_simple(es, "invalid node kind (%d)", "srcDesc->kind")
es = gate_bt_simple(es, "invalid node height (%d)", "srcDesc->height")
es = gate_bt_simple(es, "invalid record count (0x%04X)", "srcDesc->numRecords")

pattern = (
    r"(?ms)^([ \t]*)printf\(\"hfs_swap_BTNode: offset #%d invalid "
    r"\(0x%04X\) \(blockSize 0x%x numRecords %d\)\\n\",[ \t]*\n"
    r"[ \t]*i, srcOffs\[i\], src->blockSize, srcDesc->numRecords\);[ \t]*$"
)
def repl_offset(m):
    i = m.group(1)
    return (i + "bad_note = sweet_hfs_bt_note();\n" +
            i + "if (bad_note)\n" +
            i + "\tprintf(\"hfs_swap_BTNode: offset #%d invalid (0x%04X) "
                "(blockSize 0x%x numRecords %d)\\n\",\n" +
            i + "\t       i, srcOffs[i], src->blockSize, srcDesc->numRecords);")
es = sub_once(es, pattern, repl_offset)

pattern = (
    r"(?ms)^([ \t]*)printf\(\"hfs_swap_BTNode: offsets %d and %d out of order "
    r"\(0x%04X, 0x%04X\)\\n\",[ \t]*\n"
    r"[ \t]*i, i-1, srcOffs\[i\], srcOffs\[i-1\]\);[ \t]*$"
)
def repl_order(m):
    i = m.group(1)
    return (i + "bad_note = sweet_hfs_bt_note();\n" +
            i + "if (bad_note)\n" +
            i + "\tprintf(\"hfs_swap_BTNode: offsets %d and %d out of order "
                "(0x%04X, 0x%04X)\\n\",\n" +
            i + "\t       i, i-1, srcOffs[i], srcOffs[i-1]);")
es = sub_once(es, pattern, repl_order)

pattern = (
    r"(?ms)^([ \t]*)printf\(\"hfs: node=%lld fileID=%u volume=%s device=%s"
    r"\\n\", src->blockNum, VTOC\(vp\)->c_fileid,[ \t]*\n"
    r"[ \t]*VTOVCB\(vp\)->vcbVN, vfs_statfs\(vnode_mount\(vp\)\)->f_mntfromname\);[ \t]*$"
)
def repl_detail(m):
    i = m.group(1)
    return (i + "if (bad_note)\n" +
            i + "\tprintf(\"hfs: node=%lld fileID=%u volume=%s device=%s\\n\", "
                "src->blockNum, VTOC(vp)->c_fileid,\n" +
            i + "\t       VTOVCB(vp)->vcbVN, "
                "vfs_statfs(vnode_mount(vp))->f_mntfromname);")
es = sub_once(es, pattern, repl_detail)

def literal_once(text, old, new):
    n = text.count(old)
    assert n == 1, (n, old[:100])
    return text.replace(old, new, 1)

# Host-to-disk writeback used to panic on a bad node link.  With s21hfslink=1,
# clear just the link, report the corruption and force fsck on next mount.
old = (
    "\t\tif (srcDesc->fLink >= btcb->totalNodes) {\n"
    "\t\t\tpanic(\"hfs_UNswap_BTNode: invalid forward link (0x%08X)\\n\", srcDesc->fLink);\n"
    "\t\t\terror = fsBTInvalidHeaderErr;\n"
    "\t\t\tgoto fail;\n"
    "\t\t}\n"
)
new = (
    "\t\tif (srcDesc->fLink >= btcb->totalNodes) {\n"
    "\t\t\tif (sweet_hfs_link_sanitize_enabled()) {\n"
    "\t\t\t\tprintf(\"S21: hfs_UNswap_BTNode: invalid forward link (0x%08X) node=%lld totalNodes=0x%08X; clearing link\\n\",\n"
    "\t\t\t\t       srcDesc->fLink, src->blockNum, (unsigned)btcb->totalNodes);\n"
    "\t\t\t\tif (sweet_hfs_mark_note())\n"
    "\t\t\t\t\thfs_mark_inconsistent(VTOVCB(vp), HFS_INCONSISTENCY_DETECTED);\n"
    "\t\t\t\tsrcDesc->fLink = 0;\n"
    "\t\t\t} else {\n"
    "\t\t\t\tpanic(\"hfs_UNswap_BTNode: invalid forward link (0x%08X)\\n\", srcDesc->fLink);\n"
    "\t\t\t\terror = fsBTInvalidHeaderErr;\n"
    "\t\t\t\tgoto fail;\n"
    "\t\t\t}\n"
    "\t\t}\n"
)
es = literal_once(es, old, new)

old = (
    "\t\tif ((src->blockNum != 0) && (srcDesc->fLink == (u_int32_t) src->blockNum)) {\n"
    "\t\t\tpanic (\"hfs_UNswap_BTNode: invalid forward link (0x%08x == 0x%08x)\\n\", \n"
    "\t\t\t\t\tsrcDesc->fLink, (u_int32_t) src->blockNum);\n"
    "\t\t\terror = fsBTInvalidHeaderErr;\n"
    "\t\t\tgoto fail;\n"
    "\t\t}\n"
)
new = (
    "\t\tif ((src->blockNum != 0) && (srcDesc->fLink == (u_int32_t) src->blockNum)) {\n"
    "\t\t\tif (sweet_hfs_link_sanitize_enabled()) {\n"
    "\t\t\t\tprintf(\"S21: hfs_UNswap_BTNode: forward link self-reference (0x%08X == 0x%08X); clearing link\\n\",\n"
    "\t\t\t\t       srcDesc->fLink, (u_int32_t)src->blockNum);\n"
    "\t\t\t\tif (sweet_hfs_mark_note())\n"
    "\t\t\t\t\thfs_mark_inconsistent(VTOVCB(vp), HFS_INCONSISTENCY_DETECTED);\n"
    "\t\t\t\tsrcDesc->fLink = 0;\n"
    "\t\t\t} else {\n"
    "\t\t\t\tpanic (\"hfs_UNswap_BTNode: invalid forward link (0x%08x == 0x%08x)\\n\", \n"
    "\t\t\t\t\t\tsrcDesc->fLink, (u_int32_t) src->blockNum);\n"
    "\t\t\t\terror = fsBTInvalidHeaderErr;\n"
    "\t\t\t\tgoto fail;\n"
    "\t\t\t}\n"
    "\t\t}\n"
)
es = literal_once(es, old, new)

old = (
    "\t\tif (srcDesc->bLink >= btcb->totalNodes) {\n"
    "\t\t\tpanic(\"hfs_UNswap_BTNode: invalid backward link (0x%08X)\\n\", srcDesc->bLink);\n"
    "\t\t\terror = fsBTInvalidHeaderErr;\n"
    "\t\t\tgoto fail;\n"
    "\t\t}\n"
)
new = (
    "\t\tif (srcDesc->bLink >= btcb->totalNodes) {\n"
    "\t\t\tif (sweet_hfs_link_sanitize_enabled()) {\n"
    "\t\t\t\tprintf(\"S21: hfs_UNswap_BTNode: invalid backward link (0x%08X) node=%lld totalNodes=0x%08X; clearing link\\n\",\n"
    "\t\t\t\t       srcDesc->bLink, src->blockNum, (unsigned)btcb->totalNodes);\n"
    "\t\t\t\tif (sweet_hfs_mark_note())\n"
    "\t\t\t\t\thfs_mark_inconsistent(VTOVCB(vp), HFS_INCONSISTENCY_DETECTED);\n"
    "\t\t\t\tsrcDesc->bLink = 0;\n"
    "\t\t\t} else {\n"
    "\t\t\t\tpanic(\"hfs_UNswap_BTNode: invalid backward link (0x%08X)\\n\", srcDesc->bLink);\n"
    "\t\t\t\terror = fsBTInvalidHeaderErr;\n"
    "\t\t\t\tgoto fail;\n"
    "\t\t\t}\n"
    "\t\t}\n"
)
es = literal_once(es, old, new)

old = (
    "\t\tif ((src->blockNum != 0) && (srcDesc->bLink == (u_int32_t) src->blockNum)) {\n"
    "\t\t\tpanic (\"hfs_UNswap_BTNode: invalid backward link (0x%08x == 0x%08x)\\n\", \n"
    "\t\t\t\t\tsrcDesc->bLink, (u_int32_t) src->blockNum);\n"
    "\t\t\terror = fsBTInvalidHeaderErr;\n"
    "\t\t\tgoto fail;\n"
    "\t\t}\n"
)
new = (
    "\t\tif ((src->blockNum != 0) && (srcDesc->bLink == (u_int32_t) src->blockNum)) {\n"
    "\t\t\tif (sweet_hfs_link_sanitize_enabled()) {\n"
    "\t\t\t\tprintf(\"S21: hfs_UNswap_BTNode: backward link self-reference (0x%08X == 0x%08X); clearing link\\n\",\n"
    "\t\t\t\t       srcDesc->bLink, (u_int32_t)src->blockNum);\n"
    "\t\t\t\tif (sweet_hfs_mark_note())\n"
    "\t\t\t\t\thfs_mark_inconsistent(VTOVCB(vp), HFS_INCONSISTENCY_DETECTED);\n"
    "\t\t\t\tsrcDesc->bLink = 0;\n"
    "\t\t\t} else {\n"
    "\t\t\t\tpanic (\"hfs_UNswap_BTNode: invalid backward link (0x%08x == 0x%08x)\\n\", \n"
    "\t\t\t\t\t\tsrcDesc->bLink, (u_int32_t) src->blockNum);\n"
    "\t\t\t\terror = fsBTInvalidHeaderErr;\n"
    "\t\t\t\tgoto fail;\n"
    "\t\t\t}\n"
    "\t\t}\n"
)
es = literal_once(es, old, new)

vs = vfsops.read_text()
vs = sub_once(vs, r"(\tu_int32_t cmdflags;\n\n)",
              lambda m: m.group(1) +
              "\t(void)sweet_hfs_rate_enabled(); "
              "/* prints S21OPT once when s21hfsrate=1 */\n"
              "\t(void)sweet_hfs_link_sanitize_enabled(); "
              "/* prints S21OPT once when s21hfslink=1 */\n\n")

for msg in (
    "hfs_mark_inconsistent: Runtime corruption detected on %s, fsck will be forced on next mount.",
    "hfs_mark_inconsistent: Failed to roll back; volume `%s' might be inconsistent; fsck will be forced on next mount.",
    "hfs_mark_inconsistent: Failed to complete operation; volume `%s' might be inconsistent; fsck will be forced on next mount.",
    "hfs_mark_inconsistent: fsck requested for `%s'; fsck will be forced on next mount.",
):
    pattern = (
        r"(?ms)^([ \t]*)printf\(\"" + re.escape(msg) +
        r"\\n\",[ \t]*\n[ \t]*hfsmp->vcbVN\);[ \t]*$"
    )
    def repl_mark(m, msg=msg):
        i = m.group(1)
        return (i + "if (sweet_hfs_mark_note())\n" +
                i + "\tprintf(\"" + msg + "\\n\",\n" +
                i + "\t       hfsmp->vcbVN);")
    vs = sub_once(vs, pattern, repl_mark)

header.write_text(hs)
endian.write_text(es)
vfsops.write_text(vs)
print("s21-hfs-rate-limit: applied")
PY
