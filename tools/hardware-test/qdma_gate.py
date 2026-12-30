#!/usr/bin/env python3
"""Strict CPM5 QDMA error-register gate. Nothing is ever written to, cleared or masked.

  qdma_gate.py snapshot-bar0 BDF OUT     (root, no driver bound) the QDMA CSR BAR via sysfs
  qdma_gate.py snapshot-sysfs FILE OUT   the bound Coyote driver's QDMA debug dump
  qdma_gate.py check SNAPSHOT [--label L] [--json OUT]
      every sticky error register must be zero
  qdma_gate.py delta BEFORE AFTER [--label L] [--json OUT]
      AFTER has no bit BEFORE lacked and no sticky register is non-zero

The QDMA CSR BAR is the second present PCI BAR (Coyote's bar[BAR_DMA_CONFIG]);
offsets follow the CPM5 QDMA PF register map (PG347). A bound driver blocks the
BAR read, which is recorded as "SKIPPED bound <driver>" and reported as skipped,
never as a pass. Exit 0 pass or skipped, 1 QDMA fault, 2 unreadable snapshot.
"""

import json
import sys
import mmap
import os
import re

REGISTERS = [
    ("CFG_MISC_CTL", 0x04C),
    ("GLBL2_DBG_FAB0", 0x1D0),
    ("GLBL2_DBG_FAB1", 0x1D4),
    ("GLBL_DSC_ERR_STS", 0x254),
    ("GLBL_TRQ_ERR_STS", 0x264),
    ("GLBL_ERR_STAT", 0x248),
    ("FAB_THR_LOG", 0x314),
    ("C2H_ERR_STAT", 0xAF0),
    ("C2H_FATAL_ERR_STAT", 0xAF8),
    ("H2C_ERR_STAT", 0xE00),
    ("H2C_FIRST_ERR_QID", 0xE08),
]
# Names in the driver's dump (QDMA_<name> (<offset>): <value>) and the offset each must carry.
SYSFS = {
    "C2H_ERR_STAT": 0xAF0,
    "C2H_FATAL_ERR_STAT": 0xAF8,
    "RAM_SBE_STS_A": 0xF4,
    "RAM_DBE_STS_A": 0xFC,
    "C2H_MM_Error_Code": 0x1058,
    "H2C_MM_Error_Code": 0x1258,
    "GLBL_TRQ_ERR_STS": 0x264,
    "GLBL_DSC_ERR_STS": 0x254,
    "GLBL_ERR_STAT": 0x248,
    "FAB_THR_LOG": 0x314,
}
SYSFS_LINE = re.compile(r"^QDMA_(\w+) \((0x[0-9A-Fa-f]+)\): (0x[0-9A-Fa-f]+)$")
ANSI = re.compile(r"\x1b\[[0-9;]*m")


def dma_csr_resource(table):
    """sysfs 'resource' table -> the resource file the driver uses as bar[BAR_DMA_CONFIG]."""
    present = [
        i
        for i, line in enumerate(table.splitlines()[:6])
        if int(line.split()[0], 16) or int(line.split()[1], 16)
    ]
    if len(present) < 2:
        raise SystemExit(f"fewer than two present BARs ({present}); no QDMA CSR BAR")
    return f"resource{present[1]}"


def bar0(bdf):
    base = f"/sys/bus/pci/devices/{bdf}/"
    if os.path.islink(base + "driver"):
        print(f"SKIPPED bound {os.path.basename(os.path.realpath(base + 'driver'))}")
        return 0
    if open(base + "vendor").read().strip() != "0x10ee":
        raise SystemExit("not a Xilinx endpoint")
    res = dma_csr_resource(open(base + "resource").read())
    fd = os.open(base + res, os.O_RDONLY | os.O_SYNC)
    m = mmap.mmap(fd, 0x2000, mmap.MAP_SHARED, mmap.PROT_READ)
    try:

        def rd(off):
            return int.from_bytes(m[off : off + 4], "little")

        ident = rd(0)
        print("SOURCE bar0")
        print(f"DMA_CSR_BAR {res}")
        print(f"REG CONFIG_ID 0x0000 0x{ident:08x}")
        if ident >> 20 != 0x1FD:
            raise SystemExit("DMA CSR identifier mismatch; stopping")
        for name, off in REGISTERS:
            print(f"REG {name} 0x{off:04x} 0x{rd(off):08x}")
    finally:
        m.close()
        os.close(fd)
    return 0


def parse_sysfs(text):
    regs = {}
    for raw in text.splitlines():
        line = ANSI.sub("", raw).strip()
        m = SYSFS_LINE.match(line)
        if not m:
            continue
        name, off, value = m.group(1), int(m.group(2), 16), int(m.group(3), 16)
        if SYSFS.get(name) != off:
            raise SystemExit(f"unexpected QDMA dump line {line!r}")
        if name in regs:
            raise SystemExit(f"QDMA dump repeats {name}")
        regs[name] = value
    missing = sorted(set(SYSFS) - set(regs))
    if missing:
        raise SystemExit(f"QDMA dump lacks {missing}")
    return regs


def sysfs(path):
    regs = parse_sysfs(open(path).read())
    print("SOURCE sysfs")
    for name, off in SYSFS.items():
        print(f"REG {name} 0x{off:04x} 0x{regs[name]:08x}")
    return 0


STICKY = [
    "GLBL_ERR_STAT",
    "FAB_THR_LOG",
    "C2H_ERR_STAT",
    "C2H_FATAL_ERR_STAT",
    "H2C_ERR_STAT",
    "GLBL_DSC_ERR_STS",
    "GLBL_TRQ_ERR_STS",
    "H2C_FIRST_ERR_QID",
]
REQUIRED = {
    "bar0": [
        "GLBL_ERR_STAT",
        "FAB_THR_LOG",
        "C2H_ERR_STAT",
        "C2H_FATAL_ERR_STAT",
        "H2C_ERR_STAT",
    ],
    "sysfs": [
        "GLBL_ERR_STAT",
        "FAB_THR_LOG",
        "C2H_ERR_STAT",
        "C2H_FATAL_ERR_STAT",
        "GLBL_TRQ_ERR_STS",
        "GLBL_DSC_ERR_STS",
    ],
}
ERR_FAB = 1 << 17
REG_RE = re.compile(r"^REG (\S+) (0x[0-9a-fA-F]+) (0x[0-9a-fA-F]+)\s*$")


class Skipped(Exception):
    pass


def parse(path):
    regs, source = {}, None
    for line in open(path):
        if line.startswith("SKIPPED "):
            raise Skipped(line.strip())
        if line.startswith("SOURCE "):
            source = line.split()[1]
        m = REG_RE.match(line)
        if m:
            regs[m.group(1)] = int(m.group(3), 16)
    if source not in REQUIRED:
        print(f"snapshot {path} has no SOURCE line", file=sys.stderr)
        sys.exit(2)
    missing = [r for r in REQUIRED[source] if r not in regs]
    if missing:
        print(f"snapshot {path} ({source}) lacks {missing}", file=sys.stderr)
        sys.exit(2)
    return source, regs


def report(label, faults, extra, sources, regs, json_out):
    ok = not faults and not extra
    err_fab = int(bool(regs.get("GLBL_ERR_STAT", 0) & ERR_FAB))
    verdict = "PASS" if ok else "FAIL"
    print(
        f"QDMA_GATE {label} {verdict} source={'/'.join(sources)} err_fab={err_fab}"
        + (
            " sticky=" + ",".join(f"{k}=0x{v:x}" for k, v in faults.items())
            if faults
            else ""
        )
        + (" new=" + ",".join(extra) if extra else "")
        + ("" if "H2C_ERR_STAT" in regs else " h2c=not-in-sysfs-dump")
    )
    if json_out:
        with open(json_out, "w") as f:
            json.dump(
                {
                    "label": label,
                    "pass": ok,
                    "sources": sources,
                    "err_fab": err_fab,
                    "sticky_nonzero": {k: hex(v) for k, v in faults.items()},
                    "new_bits_registers": extra,
                },
                f,
                indent=1,
            )
            f.write("\n")
    return 0 if ok else 1


def skipped(label, reason, json_out):
    print(f"QDMA_GATE {label} SKIPPED skipped: bound ({reason})")
    if json_out:
        with open(json_out, "w") as f:
            json.dump(
                {"label": label, "skipped": "bound", "detail": reason}, f, indent=1
            )
            f.write("\n")
    return 0


def snapshot(write, *args):
    from contextlib import redirect_stdout

    out = args[-1]
    with open(out, "w") as f, redirect_stdout(f):
        return write(*args[:-1])


def option(args, name, default):
    return args[args.index(name) + 1] if name in args else default


def main(argv):
    if not argv:
        print(__doc__)
        return 2
    cmd, rest = argv[0], argv[1:]
    if cmd == "snapshot-bar0" and len(rest) == 2:
        return snapshot(bar0, *rest)
    if cmd == "snapshot-sysfs" and len(rest) == 2:
        return snapshot(sysfs, *rest)
    label = option(rest, "--label", cmd)
    json_out = option(rest, "--json", None)
    try:
        if cmd == "check":
            source, regs = parse(rest[0])
            return report(
                label,
                {k: regs[k] for k in STICKY if regs.get(k)},
                [],
                [source],
                regs,
                json_out,
            )
        if cmd == "delta":
            (sb, before), (sa, after) = parse(rest[0]), parse(rest[1])
            common = [k for k in STICKY if k in before and k in after]
            faults = {k: after[k] for k in STICKY if after.get(k)}
            extra = [k for k in common if after[k] & ~before[k]]
            return report(label, faults, extra, [sb, sa], after, json_out)
    except Skipped as s:
        return skipped(label, str(s), json_out)
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
