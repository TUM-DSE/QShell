#!/usr/bin/env python3
"""Validate artifacts and write a plan for the multi-slot hardware session.

Runs on ian (or amy) without touching a board. Everything the session uses is
listed in <out>/plan.json with SHA-256 hashes; session.sh re-checks them.

  prepare.py --shell PKG --app PKG [--app PKG ...] --out DIR [options]

The per-slot partial catalogue is derived from the packages themselves: the
shell's own initial partials (bitstreams/config_0/vfpga_c0_<r>.pdi) plus each
app package's partials. The application in each region is identified from the
package's recorded hardware source tree (helios_config.svh distance, or the
QShell loopback service), not from names.
"""
import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
WORKSPACE = HERE.parents[2]
REGIONS = 3

# Stream identities per physical region (endpoint/capability/context follow the
# region) and per application (schemas, framed response bound in bytes).
APP_STREAM = {
    "d3": (65537, 65538, 57),
    "d9": (65537, 65538, 276),
    "d13": (65537, 65538, 779),
    "loopback": (1, 1, 112),
}
DURING_REPEAT = 2048  # one during-swap batch of about 17 s spans the reconfiguration


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def die(msg):
    print(f"PREPARE FAIL: {msg}", file=sys.stderr)
    sys.exit(1)


def store_path(p):
    p = Path(p).resolve()
    if not str(p).startswith("/nix/store/"):
        die(f"{p} is not a Nix store path")
    if not p.exists():
        die(f"{p} does not exist")
    return p


def classify_region(source, region):
    d = source / "src/app" / f"region_{region}"
    if not d.is_dir():
        die(f"{d} missing")
    configs = list(d.glob("source_*/hdl/helios_config.svh"))
    loop = list(d.glob("source_*/hdl/qshell_loopback_service.sv"))
    if configs and not loop:
        m = re.search(r"`define HELIOS_CODE_DISTANCE (\d+)", configs[0].read_text())
        if not m:
            die(f"no distance in {configs[0]}")
        return f"d{m.group(1)}"
    if loop and not configs:
        return "loopback"
    die(f"cannot classify {d}")


def package_partials(pkg, kind, shell_compat):
    meta = json.loads((pkg / "metadata" / ("shell.json" if kind == "shell" else "app.json")).read_text())
    if meta["topology"]["regions"] != REGIONS:
        die(f"{pkg}: {meta['topology']['regions']} regions, expected {REGIONS}")
    validation = json.loads((pkg / "metadata/validation.json").read_text())
    if validation.get("outcome") != "accepted":
        die(f"{pkg}: validation outcome {validation.get('outcome')}")
    if kind == "app":
        if (pkg / "metadata/shell-compatibility-id").read_text().strip() != shell_compat:
            die(f"{pkg} was not built against this shell (compatibility id differs)")
        source = Path(meta["provenance"]["hardwareSource"])
    else:
        source = Path(meta["provenance"]["hardwareSource"])
    if not source.exists():
        die(f"hardware source {source} of {pkg} not in the local store (needed to identify slots)")
    out = []
    for r in range(REGIONS):
        pdi = pkg / f"bitstreams/config_0/vfpga_c0_{r}.pdi"
        if not pdi.is_file():
            die(f"{pdi} missing")
        out.append({"region": r, "app": classify_region(source, r), "pdi": str(pdi), "sha256": sha(pdi),
                    "package": str(pkg), "source": str(source)})
    return out


def run_gate(pkg):
    p = subprocess.run([sys.executable, "-I", str(HERE / "timing_gate.py"), str(pkg)], capture_output=True, text=True)
    try:
        result = json.loads(p.stdout)
    except json.JSONDecodeError:
        result = {"gate": "malformed", "error": p.stdout + p.stderr}
    result["exit"] = p.returncode
    return result


def read_hex(path):
    lines = [l.strip() for l in path.read_text().splitlines() if l.strip()]
    for l in lines:
        bytes.fromhex(l)
    return lines


def schedule(catalogue):
    """Ordered slot configurations covering every catalogued (app, region).

    Starts with d3 + loopback only, changes one region per step, and ends in a
    configuration usable for the live RP1 loopback -> d9 swap.
    """
    have = {(c["app"], c["region"]) for c in catalogue}
    need = set(have)
    first = ["d3", "loopback", "loopback"]
    for r, a in enumerate(first):
        if (a, r) not in have:
            die(f"catalogue lacks {a} in region {r} (needed for the first d3 + loopback step)")
    configs = [list(first)]
    need -= {(a, r) for r, a in enumerate(first)}
    current = list(first)
    # Prefer small decoders and loopback before d9; d13 is optional and last.
    order = {"d3": 0, "loopback": 1, "d9": 2, "d13": 3}
    for app, region in sorted(need, key=lambda x: (order.get(x[0], 9), x[1])):
        if app == "d13":
            continue
        current = list(current)
        current[region] = app
        configs.append(current)
    return configs


def manifest_rows(config, fixtures, during=False):
    rows = []
    for region in reversed(range(REGIONS)):
        app = config[region]
        if app is None:
            continue
        syn, cor, bound = APP_STREAM[app]
        prefix = "during-" if during else ""
        # The applications return each correction to the syndrome's source
        # endpoint, so the route's correction endpoint must be that source.
        rows.append([region + 1, region, 100, 100, 301 + region, 401 + region, syn, cor,
                     f"{prefix}{app}-requests.hex", f"{prefix}{app}-expected.hex", bound])
    return "".join("\t".join(map(str, r)) + "\n" for r in rows)


# Per-host differences. ttys: the V80's own UART ports (checked by USB serial, never
# opened by the session; only verified idle).
BOARDS = {
    "amy": {"host": "amy", "jtag_target": "XFL1A3A2MN3U", "ttys": []},
    "rose": {"host": "rose", "jtag_target": "XFL1EZVSAG4S",
             "ttys": ["/dev/ttyUSB1", "/dev/ttyUSB2", "/dev/ttyUSB3"]},
}

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--shell", required=True)
    ap.add_argument("--app", action="append", default=[])
    ap.add_argument("--only-config", default=None,
                    help="A,B,C — reduced session: run only this concurrent configuration "
                         "(no swap, no latency, no baseline)")
    ap.add_argument("--partial", action="append", default=[],
                    help="PKG:REGION — catalogue only that region's partial of an app package")
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--fixtures", type=Path, default=HERE / "fixtures-sim/fixtures")
    ap.add_argument("--qshell-host", default=str(HERE / "roots/qshell-host-v39"))
    ap.add_argument("--driver", default=str(HERE / "roots/driver"))
    ap.add_argument("--restore-shell", default=str(HERE / "roots/restore-652"))
    ap.add_argument("--baseline-shell", default=str(HERE / "roots/baseline-dd7"))
    ap.add_argument("--baseline-app", default=str(HERE / "roots/baseline-pm01"))
    ap.add_argument("--baseline-qshell-host", default=str(HERE / "roots/baseline-qshell-host"))
    ap.add_argument("--program-cli", default=str(HERE / "roots/program-cli"))
    ap.add_argument("--fpgahog", default=str(HERE / "roots/fpgahog"))
    ap.add_argument("--reconfigure-app", default=str(HERE / "roots/reconfigure-app"))
    ap.add_argument("--set-hugepages", default=str(HERE / "roots/set-hugepages"))
    ap.add_argument("--python", default=str(HERE / "roots/python"))
    ap.add_argument("--utils", default=str(HERE / "roots/utils"))
    ap.add_argument("--latency-payloads", type=Path,
                    default=WORKSPACE / ".build/rebuttal-v80/d9-r8-payloads/p0.001/payloads.txt")
    ap.add_argument("--latency-rtl", type=Path, default=WORKSPACE / ".build/rebuttal-v80/circuit-sim/shards",
                    help="directory with p0.001-NN.resp RTL responses (wire order)")
    ap.add_argument("--fpgahog-on-host", default=None,
                    help="fpgahog store path that exists only on the target host (rose: v5 state needs 0.5.0)")
    ap.add_argument("--board", choices=sorted(BOARDS), default="amy")
    ap.add_argument("--latency-shots", type=int, default=50000)
    ap.add_argument("--no-shell-partials", action="store_true",
                    help="catalogue only the app partials (the shell's own partials keep "
                         "Coyote's credited host streams, which stall multi-region traffic)")
    args = ap.parse_args()

    out = args.out.resolve()
    if out.exists():
        die(f"{out} exists; use a new session directory")
    shell = store_path(args.shell)
    compat = (shell / "metadata/compatibility-id").read_text().strip()
    shell_pdi = shell / "bitstreams/cyt_top.pdi"
    if not shell_pdi.is_file():
        die(f"{shell_pdi} missing: the shell package has no full device image")
    gate = run_gate(shell)
    if gate["gate"] == "malformed":
        die(f"timing gate could not read the shell reports: {gate.get('error')}")

    catalogue = [] if args.no_shell_partials else package_partials(shell, "shell", compat)
    for a in args.app:
        catalogue += package_partials(store_path(a), "app", compat)
    # A partial's timing is closed against the locked static independently of
    # the other regions' modules, so one region of a package can be used when
    # its other regions missed timing.
    for spec in args.partial:
        pkg, _, region = spec.rpartition(":")
        if not pkg or not region.isdigit() or int(region) >= REGIONS:
            die(f"--partial {spec}: expected PKG:REGION")
        part = package_partials(store_path(pkg), "app", compat)[int(region)]
        part["selected_region_only"] = True
        if any((c["app"], c["region"]) == (part["app"], part["region"]) for c in catalogue):
            die(f"--partial {spec}: {part['app']} in region {region} is already catalogued")
        catalogue.append(part)
    covered = {}
    for c in catalogue:
        covered.setdefault(c["region"], set()).add(c["app"])

    restore = store_path(args.restore_shell)
    restore_gate = run_gate(restore)
    base_shell = store_path(args.baseline_shell)
    base_app = store_path(args.baseline_app)
    base_gate = run_gate(base_shell)
    if (base_app / "metadata/shell-compatibility-id").read_text().strip() != \
            (base_shell / "metadata/compatibility-id").read_text().strip():
        die("baseline app was not built against the baseline shell")
    if restore_gate["gate"] != "pass" or base_gate["gate"] != "pass":
        die(f"restore/baseline shell fails the static-clock gate: {restore_gate.get('reasons')} {base_gate.get('reasons')}")

    driver = store_path(args.driver)
    kos = list(driver.glob("*.ko")) or list(driver.glob("lib/modules/*/extra/*.ko"))
    if len(kos) != 1:
        die(f"expected one .ko in {driver}, found {kos}")
    ko = kos[0].resolve()
    modinfo = {}
    for line in subprocess.run(["modinfo", str(ko)], capture_output=True, text=True, check=True).stdout.splitlines():
        k, _, v = line.partition(":")
        modinfo.setdefault(k.strip(), []).append(v.strip())
    aliases = modinfo.get("alias", [])
    if modinfo["name"] != ["coyote_driver"]:
        die(f"driver module name {modinfo['name']} is not the plain coyote_driver")
    if any(not re.fullmatch(r"pci:v000010EEd0000B[0-3]3Fsv\*sd\*bc\*sc\*i\*", a) for a in aliases):
        die(f"driver aliases {aliases} match devices other than Coyote V80 endpoints")

    tools = {}
    for name, root, binary in [("program_cli", args.program_cli, "program-cli"), ("fpgahog", args.fpgahog, "fpgahog"),
                               ("reconfigure_app", args.reconfigure_app, "reconfigure-app"),
                               ("set_hugepages", args.set_hugepages, "set-hugepages"),
                               ("qshell", args.qshell_host, "qshell"),
                               ("baseline_qshell", args.baseline_qshell_host, "qshell"),
                               ("python", args.python, "python3")]:
        p = store_path(root) / "bin" / binary
        if not p.is_file():
            die(f"{p} missing")
        tools[name] = str(p)
    tools["utils"] = str(store_path(args.utils) / "bin")
    host_only = []
    if args.fpgahog_on_host:
        tools["fpgahog"] = args.fpgahog_on_host.rstrip("/") + ("" if args.fpgahog_on_host.endswith("/bin/fpgahog") else "/bin/fpgahog")
        host_only.append("fpgahog")
    for opt in ("mixed-replay", "replay"):
        help_text = subprocess.run([tools["qshell"], opt, "--help"], capture_output=True, text=True).stdout
        for flag in (["--manifest", "--setup", "--setup-only", "--packed-return", "--output", "--timeout-ms"]
                     if opt == "mixed-replay" else
                     ["--payloads", "--endpoint", "--capability-base", "--mode", "--spin", "--packed-return", "--limit"]):
            if flag not in help_text:
                die(f"qshell {opt} lacks {flag}")
    if "--spin" not in subprocess.run([tools["baseline_qshell"], "replay", "--help"], capture_output=True, text=True).stdout:
        die("baseline qshell replay lacks --spin")

    fixtures = args.fixtures.resolve()
    fx = {}
    for app in APP_STREAM:
        req, exp = fixtures / f"{app}-requests.hex", fixtures / f"{app}-expected.hex"
        if not (req.is_file() and exp.is_file()):
            die(f"fixture {app} missing in {fixtures}")
        rq, ex = read_hex(req), read_hex(exp)
        if len(rq) != len(ex) or not rq:
            die(f"fixture {app}: {len(rq)} requests vs {len(ex)} expected")
        if 48 + len(bytes.fromhex(ex[0])) > APP_STREAM[app][2]:
            die(f"fixture {app}: response exceeds the {APP_STREAM[app][2]}-byte bound")
        fx[app] = {"requests": rq, "expected": ex}
    if len({len(v["requests"]) for v in fx.values()}) != 1:
        die("all fixtures must have the same round count (mixed-replay requirement)")

    lat_payloads = [l for l in args.latency_payloads.read_text().splitlines() if l and not l.startswith("#")]
    shards = sorted(args.latency_rtl.glob("p0.001-*.resp"))
    rtl = [l.split()[1] for s in shards for l in s.read_text().splitlines() if l.strip()]
    if len(lat_payloads) < args.latency_shots or len(rtl) < args.latency_shots:
        die(f"latency corpus too short: {len(lat_payloads)} payloads / {len(rtl)} RTL responses")
    if any(len(bytes.fromhex(x)) != 228 for x in rtl[:args.latency_shots]):
        die("latency RTL responses are not 228-byte d9 corrections")
    if fx["d9"]["requests"] != lat_payloads[:len(fx["d9"]["requests"])] or \
            fx["d9"]["expected"] != rtl[:len(fx["d9"]["expected"])]:
        die("d9 fixtures are not the first records of the latency corpus (byte order or source mismatch)")

    if args.only_config:
        # Reduced session: one concurrent configuration, no swap, no latency.
        only = args.only_config.split(",")
        if len(only) != REGIONS:
            die(f"--only-config needs {REGIONS} comma-separated apps")
        for r, a in enumerate(only):
            if a not in covered.get(r, ()):
                die(f"--only-config: no {a} partial for region {r}")
        configs = [only]
    else:
        configs = schedule(catalogue)
        # Keep a decoder busy in region 2 during the swap when one is available there.
        region2 = next((a for a in ("d9", "d3", "loopback") if a in covered.get(2, ())), None)
        if region2 is None or "d3" not in covered.get(0, ()) or "loopback" not in covered.get(1, ()):
            die("catalogue cannot form the swap base (d3, loopback, X)")
        swap_base = ["d3", "loopback", region2]
        swap_target = "d9"
        if swap_target not in covered.get(1, ()):
            die("no d9 partial for region 1: the live RP1 swap cannot run")

    out.mkdir(parents=True)
    (out / "fixtures").mkdir()
    files = {}
    for app, v in fx.items():
        for kind in ("requests", "expected"):
            name = f"{app}-{kind}.hex"
            (out / "fixtures" / name).write_text("\n".join(v[kind]) + "\n")
            (out / "fixtures" / f"during-{name}").write_text(("\n".join(v[kind]) + "\n") * DURING_REPEAT)
    steps = []
    for i, cfg in enumerate(configs):
        name = f"config-{i:02d}-" + "-".join(cfg)
        (out / "fixtures" / f"{name}.tsv").write_text(manifest_rows(cfg, fx))
        steps.append({"name": name, "config": cfg, "manifest": f"fixtures/{name}.tsv"})
    swap = None
    if not args.only_config:
        swap = {"base": swap_base, "target_region": 1, "target_app": swap_target,
                "setup_manifest": "fixtures/swap-before.tsv", "during_manifest": "fixtures/swap-during.tsv",
                "after_manifest": "fixtures/swap-after.tsv", "back_manifest": "fixtures/swap-before.tsv"}
        (out / "fixtures/swap-before.tsv").write_text(manifest_rows(swap_base, fx))
        during = list(swap_base)
        during[1] = None
        (out / "fixtures/swap-during.tsv").write_text(manifest_rows(during, fx, during=True))
        after = list(swap_base)
        after[1] = swap_target
        (out / "fixtures/swap-after.tsv").write_text(manifest_rows(after, fx))
    d13 = None
    if "d13" in covered.get(2, ()) and not args.only_config:
        cfg = ["d3", "loopback", "d13"]
        (out / "fixtures/d13-config.tsv").write_text(manifest_rows(cfg, fx))
        d13 = {"config": cfg, "manifest": "fixtures/d13-config.tsv"}
    for p in sorted((out / "fixtures").iterdir()):
        files[f"fixtures/{p.name}"] = sha(p)

    plan = {
        "schema": 1,
        "board": {"bdf": "0000:81:00.0", "root_port": "0000:80:01.1", "foreign_bdfs": ["0000:e1:00.0"],
                  "fdev_name": "v80", "part_hint": "xcv80", **BOARDS[args.board]},
        "shell": {"package": str(shell), "pdi": str(shell_pdi), "pdi_sha256": sha(shell_pdi),
                  "compatibility_id": compat, "gate": gate},
        "catalogue": catalogue,
        "coverage": {str(k): sorted(v) for k, v in sorted(covered.items())},
        "placement_steps": steps,
        "swap": swap,
        "d13": d13,
        "latency": {"payloads": str(args.latency_payloads), "payloads_sha256": sha(args.latency_payloads),
                    "rtl_shards": [str(s) for s in shards], "rtl_sha256": {str(s): sha(s) for s in shards},
                    "shots": args.latency_shots,
                    "multislot_replay": ["--routes", "1", "--endpoint", "2", "--source", "100",
                                         "--correction-endpoint", "100", "--capability-base", "302",
                                         "--context-base", "402", "--mode", "bounded",
                                         "--syndrome-schema", "65537", "--correction-schema", "65538",
                                         "--response-bytes", "276", "--packed-return", "--spin", "--timeout-ms", "1000"],
                    "baseline_replay": ["--setup", "--spin", "--syndrome-schema", "65537",
                                        "--correction-schema", "65538", "--response-bytes", "276",
                                        "--timeout-ms", "1000"],
                    "archived_baseline_summary": str(WORKSPACE / ".build/rebuttal-v80/hw-runs/d-a-d9-p0.001-k1.summary.json"),
                    "compare_rtl": str(WORKSPACE / ".build/rebuttal-v80/tools/compare_rtl.py"),
                    "summarize": str(WORKSPACE / ".build/rebuttal-v80/tools/summarize_replay.py")},
        "baseline": {"shell": str(base_shell), "pdi": str(base_shell / "bitstreams/cyt_top.pdi"),
                     "pdi_sha256": sha(base_shell / "bitstreams/cyt_top.pdi"),
                     "app_pdi": str(base_app / "bitstreams/config_0/vfpga_c0_0.pdi"),
                     "app_pdi_sha256": sha(base_app / "bitstreams/config_0/vfpga_c0_0.pdi"), "gate": base_gate},
        "restore": {"shell": str(restore), "pdi": str(restore / "bitstreams/cyt_top.pdi"),
                    "pdi_sha256": sha(restore / "bitstreams/cyt_top.pdi"), "gate": restore_gate},
        "driver": {"ko": str(ko), "sha256": sha(ko), "name": "coyote_driver",
                   "vermagic": modinfo["vermagic"][0].split()[0], "aliases": aliases},
        "tools": tools,
        "files": files,
        "scripts": {n: sha(HERE / n) for n in ("session.sh", "timing_gate.py", "check_results.py")},
    }
    store = sorted({str(shell), str(restore), str(base_shell), str(base_app), str(driver)} |
                   {c["package"] for c in catalogue} |
                   {str(Path(t).parents[1]) for k, t in tools.items() if k != "utils"} | {str(Path(tools["utils"]).parent)})
    plan["copy_to_host"] = store
    plan["host_only_tools"] = host_only
    (out / "plan.json").write_text(json.dumps(plan, indent=1) + "\n")
    print(json.dumps({"out": str(out), "gate": gate["gate"], "gate_reasons": gate.get("reasons"),
                      "gate_warnings": gate.get("warnings"), "coverage": plan["coverage"],
                      "steps": [s["name"] for s in steps], "swap": swap, "d13": d13,
                      "store_paths": len(store)}, indent=1))


if __name__ == "__main__":
    main()
