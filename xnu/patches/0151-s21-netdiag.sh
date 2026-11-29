#!/bin/bash
# S21: default-off verbose TCP/cputop diagnostics for the Opaline freeze triage.
#
# The final USB-network boot logged 346 completed tcp_connection_summary records
# (two os_log messages each, including so_gencnt) and kernel_task reached 1053%
# in dvfs cputop. Gate the per-connection TCP summaries and state changes behind
# boot-arg s21netdiag=1, and add a bounded kernel_task detail line under the
# same gate. Errors and the periodic cputop line are unchanged by default.
#
# dxb runs patches/*.sh from the XNU source root before applying *.patch.
set -euo pipefail

[[ "${MACHINE_CONFIG:-}" == SWEET ]] || exit 0
[[ -f bsd/netinet/tcp_log.c ]] || exit 1
[[ -f bsd/dev/sweet_cputop.c ]] || exit 1

python3 - <<'PY'
from pathlib import Path

TCP = Path("bsd/netinet/tcp_log.c")
CPUTOP = Path("bsd/dev/sweet_cputop.c")

TCP_MARK = "S21_NETDIAG_TCP_GATE"
CPUTOP_MARK = "S21_NETDIAG_CPUTOP_GATE"

tcp = TCP.read_text()
if TCP_MARK not in tcp:
    inc = "#include <sys/sysctl.h>\n"
    assert tcp.count(inc) == 1, "unexpected tcp_log.c includes"
    tcp = tcp.replace(inc, inc + "#include <pexpert/pexpert.h>\n", 1)

    node = "SYSCTL_NODE(_net_inet_tcp, OID_AUTO, log, CTLFLAG_RW | CTLFLAG_LOCKED, 0,\n"
    assert tcp.count(node) == 1, "unexpected SYSCTL_NODE"
    helper = """/* S21: verbose TCP summaries are opt-in; boot s21netdiag=1 to restore them. */
#define S21_NETDIAG_TCP_GATE 1
static int
s21_netdiag_on(void)
{
\tstatic int on = -1;

\tif (on < 0) {
\t\tint v = 0;
\t\ton = PE_parse_boot_argn("s21netdiag", &v, sizeof(v)) && v ? 1 : 0;
\t}
\treturn on;
}

"""
    tcp = tcp.replace(node, helper + node, 1)

    fn = "tcp_log_connection_summary(struct tcpcb *tp)\n"
    assert tcp.count(fn) == 1, "unexpected tcp_log_connection_summary"
    pos = tcp.index(fn)
    null_block = """\tif (tp == NULL || tp->t_inpcb == NULL || tp->t_inpcb->inp_socket == NULL) {
\t\treturn;
\t}
"""
    idx = tcp.index(null_block, pos)
    gate = """\n\t/* S21: 346 completed-connection summaries in the final USB-net boot. */\n\tif (!s21_netdiag_on()) {\n\t\treturn;\n\t}\n"""
    tcp = tcp[:idx + len(null_block)] + gate + tcp[idx + len(null_block):]

    fn = "tcp_log_state_change(struct tcpcb *tp, int new_state)\n"
    assert tcp.count(fn) == 1, "unexpected tcp_log_state_change"
    pos = tcp.index(fn)
    idx = tcp.index(null_block, pos)
    tcp = tcp[:idx + len(null_block)] + gate + tcp[idx + len(null_block):]

    TCP.write_text(tcp)

cp = CPUTOP.read_text()
if CPUTOP_MARK not in cp:
    anchor = "int sweet_cputop_start(void);\n"
    assert cp.count(anchor) == 1, "unexpected sweet_cputop.c declarations"
    helper = anchor + """
/* S21: extra kernel_task detail only when the freeze diag boot arg is set. */
#define S21_NETDIAG_CPUTOP_GATE 1
static int
s21_cputop_diag_on(void)
{
\tstatic int on = -1;

\tif (on < 0) {
\t\tint v = 0;
\t\ton = PE_parse_boot_argn("s21netdiag", &v, sizeof(v)) && v ? 1 : 0;
\t}
\treturn on;
}
"""
    cp = cp.replace(anchor, helper, 1)

    anchor = "\t\tuint32_t tot_pct = (uint32_t)(tot_ns * 100 / win_ns);\n\t\tif (tot_pct >= 40) {\n"
    assert cp.count(anchor) == 1, "unexpected cputop total block"
    detail = """\t\tif (s21_cputop_diag_on()) {
\t\t\tfor (int k = 0; k < 6 && top[k] >= 0 && ct_lines < 60; k++) {
\t\t\t\tif (strcmp(ct[top[k]].name, "kernel_task")) {
\t\t\t\t\tcontinue;
\t\t\t\t}
\t\t\t\tuint64_t d_ns = 0;
\t\t\t\tabsolutetime_to_nanoseconds(ct[top[k]].delta, &d_ns);
\t\t\t\tuint64_t d_pct = win_ns ? d_ns * 100 / win_ns : 0;
\t\t\t\tif (d_pct >= 200) {
\t\t\t\t\tchar kn[180];
\t\t\t\t\tint knlen = snprintf(kn, sizeof(kn),
\t\t\t\t\t    "dvfs kernel_task: %llu%% %llums in %llus total %u%%",
\t\t\t\t\t    (unsigned long long)d_pct, (unsigned long long)(d_ns / 1000000ULL),
\t\t\t\t\t    (unsigned long long)(win_ns / 1000000000ULL), tot_pct);
\t\t\t\t\tif (knlen > 0 && knlen < (int)sizeof(kn)) {
\t\t\t\t\t\tsweet_mali_log_str(kn);
\t\t\t\t\t\tct_lines++;
\t\t\t\t\t}
\t\t\t\t}
\t\t\t\tbreak;
\t\t\t}
\t\t}
"""
    cp = cp.replace(anchor, detail + anchor, 1)

    CPUTOP.write_text(cp)
PY

echo "0151-s21-netdiag: TCP summary gate and bounded kernel_task detail installed"
