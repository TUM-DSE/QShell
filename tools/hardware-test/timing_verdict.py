#!/usr/bin/env python3
"""Timing verdict of a routed Coyote image package.

  timing_verdict.py PACKAGE [--json OUT]

Reads every routed report_timing_summary of PACKAGE (reports/shell_timing_summary.rpt
or reports/config_N/shell_timing_summary_cN.rpt). When metadata/artifacts.json lists a
report, its SHA-256 must match. A report passes when

  * the 333 MHz static clock (period 3.003 ns) meets setup (WNS >= 0, no failing
    endpoint) and hold (WHS >= 0, no failing endpoint),
  * the design meets hold, and
  * the crossings between the 333 MHz and the 250 MHz clock meet setup.

Everything else, the 250 MHz shell clock included, is reported, not gated.
Exit status: 0 pass, 1 rejected, 2 no or malformed report.
"""

import hashlib
import json
import re
import sys
from pathlib import Path

STATIC_PERIOD = 3.003
SHELL_PERIOD = 4.000
NUM = r"-?\d+(?:\.\d+)?"


class Malformed(Exception):
    pass


def section(text, title):
    m = re.search(
        r"\| " + re.escape(title) + r"\n\| -+\n-+\n(.*?)(?=\n-{20,}\n\| |\Z)",
        text,
        re.S,
    )
    if not m:
        raise Malformed(f"section '{title}' not found")
    return m.group(1)


def trailing_numbers(tokens):
    nums = []
    for t in reversed(tokens):
        if re.fullmatch(NUM, t):
            nums.append(float(t))
        else:
            break
    return nums[::-1]


def parse(text):
    if "Design State      : Routed" not in text:
        raise Malformed("report is not from a routed design")
    periods = {}
    for line in section(text, "Clock Summary").splitlines():
        m = re.match(r"\s*(\S+)\s+\{[^}]*\}\s+(" + NUM + r")\s+(" + NUM + r")", line)
        if m:
            periods[m.group(1)] = float(m.group(2))
    rows = [
        l
        for l in section(text, "Design Timing Summary").splitlines()
        if re.match(r"\s*" + NUM + r"\s", l)
    ]
    if len(rows) != 1:
        raise Malformed("design timing summary row not found")
    d = [float(x) for x in rows[0].split()]
    design = {
        "wns": d[0],
        "tns": d[1],
        "setup_failing": int(d[2]),
        "whs": d[4],
        "ths": d[5],
        "hold_failing": int(d[6]),
    }
    clocks = {}
    for line in section(text, "Intra Clock Table").splitlines():
        if not line.strip() or line.strip().startswith(("Clock", "-----")):
            continue
        tokens = line.split()
        nums = trailing_numbers(tokens)
        if len(nums) == 12:  # setup, hold and pulse-width columns all present
            clocks[tokens[0]] = {
                "period": periods.get(tokens[0]),
                "wns": nums[0],
                "tns": nums[1],
                "setup_failing": int(nums[2]),
                "whs": nums[4],
                "ths": nums[5],
                "hold_failing": int(nums[6]),
            }
    inter = []
    try:
        inter_text = section(text, "Inter Clock Table")
    except Malformed:
        inter_text = ""
    for line in inter_text.splitlines():
        tokens = line.split()
        if len(tokens) >= 6 and not line.strip().startswith(("From", "-----")):
            nums = [float(t) for t in tokens[2:] if re.fullmatch(NUM, t)]
            if len(nums) >= 4:
                inter.append(
                    {
                        "from": tokens[0],
                        "to": tokens[1],
                        "wns": nums[0],
                        "setup_failing": int(nums[2]),
                    }
                )
    return design, clocks, inter


def violated(c):
    return (
        c["wns"] < 0 or c["setup_failing"] > 0 or c["whs"] < 0 or c["hold_failing"] > 0
    )


def by_period(clocks, period):
    return [
        n
        for n, c in clocks.items()
        if c["period"] is not None and abs(c["period"] - period) < 1e-3
    ]


def verdict_for(report, text):
    design, clocks, inter = parse(text)
    static, shell = by_period(clocks, STATIC_PERIOD), by_period(clocks, SHELL_PERIOD)
    if len(static) != 1:
        raise Malformed(f"expected one timed 333 MHz clock, found {static}")
    s = clocks[static[0]]
    reasons, notes = [], []
    if s["wns"] < 0 or s["setup_failing"]:
        reasons.append(
            f"333 MHz {static[0]} setup WNS {s['wns']} ns, {s['setup_failing']} failing endpoints"
        )
    if s["whs"] < 0 or s["hold_failing"]:
        reasons.append(
            f"333 MHz {static[0]} hold WHS {s['whs']} ns, {s['hold_failing']} failing endpoints"
        )
    if design["whs"] < 0 or design["hold_failing"]:
        reasons.append(
            f"design hold WHS {design['whs']} ns, {design['hold_failing']} failing endpoints"
        )
    for e in inter:
        if (
            shell
            and {e["from"], e["to"]} == {static[0], shell[0]}
            and (e["wns"] < 0 or e["setup_failing"])
        ):
            reasons.append(
                f"crossing {e['from']} -> {e['to']} WNS {e['wns']} ns, {e['setup_failing']} failing"
            )
    w = clocks[shell[0]] if len(shell) == 1 else None
    if w and violated(w):
        notes.append(
            f"250 MHz {shell[0]} setup WNS {w['wns']} ns, {w['setup_failing']} failing endpoints"
        )
    others = {
        n: c for n, c in clocks.items() if n not in static + shell and violated(c)
    }
    for n, c in sorted(others.items()):
        notes.append(
            f"{n} (period {c['period']} ns) WNS {c['wns']} ns / WHS {c['whs']} ns"
        )
    return {
        "report": report,
        "pass": not reasons,
        "clock_333": dict(s, name=static[0]),
        "clock_250": dict(w, name=shell[0]) if w else None,
        "design": design,
        "other_violated_clocks": others,
        "reasons": reasons,
        "reported": notes,
    }


def main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return 0 if argv else 2
    package = Path(argv[0])
    out = Path(argv[argv.index("--json") + 1]) if "--json" in argv else None
    reports = sorted(package.glob("reports/config_*/shell_timing_summary_c*.rpt"))
    if not reports and (package / "reports/shell_timing_summary.rpt").is_file():
        reports = [package / "reports/shell_timing_summary.rpt"]
    artifacts = {}
    if (package / "metadata/artifacts.json").is_file():
        artifacts = {
            a["path"]: a["sha256"]
            for a in json.loads((package / "metadata/artifacts.json").read_text())
        }
    result = {"package": str(package), "reports": []}
    status = 0
    try:
        if not reports:
            raise Malformed("no routed timing summary in the package")
        for path in reports:
            rel = str(path.relative_to(package))
            data = path.read_bytes()
            digest = hashlib.sha256(data).hexdigest()
            if rel in artifacts and artifacts[rel] != digest:
                raise Malformed(
                    f"{rel} sha256 {digest} differs from metadata/artifacts.json"
                )
            entry = verdict_for(rel, data.decode("utf-8", "replace"))
            entry["sha256"] = digest
            result["reports"].append(entry)
        result["pass"] = all(r["pass"] for r in result["reports"])
        status = 0 if result["pass"] else 1
    except Malformed as e:
        result["pass"] = False
        result["error"] = str(e)
        status = 2
    text = json.dumps(result, indent=1)
    print(text)
    if out:
        out.write_text(text + "\n")
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
