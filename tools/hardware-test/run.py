#!/usr/bin/env python3
"""Run a QShell hardware test on the board of this host.

  qshell-hardware-test --board NAME [--dry-run] [--driver KO] [--out DIR]
                       [--host HOST] [--bdf BDF] [--root-port BDF]

The plan (plan.json, built from RTL simulation) fixes the images, partials,
steps and expected results. Board facts (BDF, root port, other FPGAs) come
from the board facts built into this test, looked up by host name and --board;
--bdf and --root-port override single facts. Board handling uses the
coyote-nix tools: claim, deploy-hw, insert-driver, unload-driver and
reconfigure-app.

Safety rules: every programmed image must pass its 333 MHz timing verdict, and
the QDMA error registers must be clean before the driver is inserted and stay
clean after every step (nothing tolerated). A kernel AER, DPC, lockup or
hung-task message, or a changed binding of another FPGA, stops the run. The
driver is always unloaded and a claim this run made is always released; the
last image stays programmed.

--dry-run prints every command that touches the board instead of running it
and passes --dry-run to the coyote-nix tools. --host HOST copies the test to
HOST, runs it there and copies the results back.

The result is OUT/report.json; `qshell check-results` compares the output
files with the plan's expected results byte for byte.
"""

import argparse
import datetime
import json
import os
import re
import shlex
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
KERNEL_ERRORS = re.compile(
    r"AER|PCIe Bus Error|\bDPC\b|soft lockup|hard LOCKUP|hung_task|blocked for more than"
)
QDMA_SYSFS = "/sys/kernel/coyote_sysfs_0/cyt_attr_qdma_debug_regs"


class Stop(Exception):
    """The run stops; cleanup still runs."""


class Runner:
    def __init__(self, args, plan_path):
        self.args = args
        self.plan_path = plan_path
        self.plan = json.loads(plan_path.read_text())
        self.plan_dir = plan_path.parent
        self.out = args.out
        self.dry = args.dry_run
        self.sudo = shlex.split(args.sudo)
        self.log = open(self.out / "commands.log", "a")
        self.steps = []
        self.claim_token = None
        self.claimed_here = False
        self.driver_loaded = False
        self.image = None
        self.current = {}
        self.qdma_last = None
        self.started = time.time()
        self.report = {
            "test": self.plan["name"],
            "host": socket.gethostname(),
            "board": args.board,
            "dry_run": self.dry,
            "started": now(),
            "steps": self.steps,
        }

    # ---------------------------------------------------------------- commands
    def record(self, line):
        self.log.write(line + "\n")
        self.log.flush()
        print(line, flush=True)

    def run(
        self,
        cmd,
        *,
        privileged=False,
        hardware=True,
        tool_dry_run=False,
        capture=False,
        timeout=600,
        check=True,
    ):
        """Run CMD. Hardware commands only print in a dry run unless the tool has --dry-run."""
        cmd = [str(c) for c in cmd]
        if privileged and os.geteuid() != 0:
            # sudo resets PATH: hand it the resolved program.
            cmd = self.sudo + [shutil.which(cmd[0]) or cmd[0]] + cmd[1:]
        if self.dry and hardware and not tool_dry_run:
            self.record("DRY " + shlex.join(cmd))
            return subprocess.CompletedProcess(cmd, 0, "", "")
        if self.dry and tool_dry_run:
            cmd = cmd + ["--dry-run"]
        self.record("RUN " + shlex.join(cmd))
        p = subprocess.run(cmd, text=True, capture_output=capture, timeout=timeout)
        if check and p.returncode != 0:
            raise Stop(
                f"command failed ({p.returncode}): {shlex.join(cmd)}"
                + (f"\n{p.stdout}{p.stderr}" if capture else "")
            )
        return p

    def step(self, name, status, **detail):
        entry = {"name": name, "status": status, "time": now(), **detail}
        self.steps.append(entry)
        self.record(
            f"STEP {name} {status}" + (f" {json.dumps(detail)}" if detail else "")
        )

    # ---------------------------------------------------------------- board facts
    def resolve_board(self):
        a = self.args
        facts = {}
        if a.facts:
            hosts = json.loads(Path(a.facts).read_text())
            host = hosts.get(a.facts_host or socket.gethostname().split(".")[0], {})
            facts = host.get("fpgas", {}).get(a.board, {})
        self.bdf = a.bdf or facts.get("bdf")
        self.root_port = a.root_port or facts.get("rootPort")
        self.others = [
            o["bdf"] if isinstance(o, dict) else o for o in facts.get("otherFpgas", [])
        ]
        if not self.bdf:
            raise Stop(
                f"no BDF for board {a.board} on this host (no board facts; pass --bdf)"
            )
        if not self.root_port and not self.dry:
            raise Stop(
                f"no root port for board {a.board} on this host (pass --root-port)"
            )
        self.report.update(
            bdf=self.bdf, root_port=self.root_port, other_fpgas=self.others
        )

    def board_args(self):
        """Board selection for the coyote-nix tools, with this run's overrides."""
        args = ["--board", self.args.board]
        if self.args.bdf:
            args += ["--bdf", self.args.bdf]
        if self.args.root_port:
            args += ["--root-port", self.args.root_port]
        return args

    def sysfs(self, bdf, leaf):
        try:
            return Path(f"/sys/bus/pci/devices/{bdf}/{leaf}").read_text().strip()
        except OSError:
            return None

    def binding(self, bdf):
        link = Path(f"/sys/bus/pci/devices/{bdf}/driver")
        return os.path.basename(os.path.realpath(link)) if link.is_symlink() else "none"

    def health(self, where):
        """Stop on new kernel errors or a changed binding of another FPGA."""
        if self.dry:
            return
        bindings = {b: self.binding(b) for b in self.others}
        if bindings != self.foreign:
            raise Stop(
                f"{where}: another FPGA's binding changed: {self.foreign} -> {bindings}"
            )
        p = self.run(
            [
                "journalctl",
                "-k",
                "--no-pager",
                "-o",
                "short-iso",
                "--since",
                f"@{int(self.started)}",
            ],
            privileged=True,
            hardware=False,
            capture=True,
            check=False,
        )
        errors = [l for l in p.stdout.splitlines() if KERNEL_ERRORS.search(l)]
        if errors:
            (self.out / "kernel-errors.txt").write_text("\n".join(errors) + "\n")
            raise Stop(
                f"{where}: kernel reported {len(errors)} error line(s), first: {errors[0]}"
            )

    # ---------------------------------------------------------------- QDMA gate
    def qdma(self, label, *, bar0):
        """Snapshot the QDMA error registers and compare with the previous snapshot."""
        snap = self.out / "qdma" / f"{label}.txt"
        snap.parent.mkdir(exist_ok=True)
        gate = [sys.executable, "-I", str(HERE / "qdma_gate.py")]
        if self.dry:
            self.record(f"DRY qdma {'bar0' if bar0 else 'sysfs'} snapshot {label}")
            return
        if bar0:
            self.hold_root_port(True)
            try:
                self.run(
                    gate + ["snapshot-bar0", self.bdf, snap],
                    privileged=True,
                    hardware=False,
                )
            finally:
                self.hold_root_port(False)
        else:
            self.run(
                gate + ["snapshot-sysfs", QDMA_SYSFS, snap],
                privileged=True,
                hardware=False,
            )
        result = snap.with_suffix(".gate.json")
        if self.qdma_last is None:
            cmd = gate + ["check", snap, "--label", label, "--json", result]
        else:
            cmd = gate + [
                "delta",
                self.qdma_last,
                snap,
                "--label",
                label,
                "--json",
                result,
            ]
        p = self.run(cmd, hardware=False, capture=True, check=False)
        self.record(p.stdout.strip())
        gate_result = json.loads(result.read_text())
        if p.returncode != 0 or gate_result.get("skipped"):
            raise Stop(f"QDMA gate {label}: {p.stdout.strip()}")
        self.qdma_last = snap

    def hold_root_port(self, hold):
        """MMIO behind a runtime-suspended root port reads all ones: keep it active for the read."""
        control = f"/sys/bus/pci/devices/{self.root_port}/power/control"
        if hold:
            self.port_policy = Path(control).read_text().strip()
            if self.port_policy != "on":
                self.run(
                    ["sh", "-c", f"echo on > {control}"],
                    privileged=True,
                    hardware=False,
                )
            for _ in range(25):
                if self.sysfs(self.root_port, "power/runtime_status") == "active":
                    break
                time.sleep(0.2)
        elif self.port_policy != "on":
            self.run(
                ["sh", "-c", f"echo {self.port_policy} > {control}"],
                privileged=True,
                hardware=False,
            )

    # ---------------------------------------------------------------- lifecycle
    def preflight(self):
        """Everything checkable without side effects, before any claim."""
        plan = self.plan
        for name, image in plan["images"].items():
            verdict = json.loads(Path(image["verdict"]).read_text())
            if not verdict.get("pass"):
                raise Stop(
                    f"image {name} fails its 333 MHz timing verdict; it is never programmed"
                )
            if not Path(image["pdi"]).is_file():
                raise Stop(f"image {name}: {image['pdi']} missing")
        for image in plan["partials"].values():
            for region in image.values():
                for pdi in region.values():
                    if not Path(pdi).is_file():
                        raise Stop(f"partial {pdi} missing")
        host = socket.gethostname().split(".")[0]
        self.driver = self.args.driver or plan["drivers"].get(host)
        if not self.driver:
            raise Stop(f"no driver for host {host}; pass --driver <coyote_driver.ko>")
        self.driver = str(Path(self.driver).resolve())
        if Path(self.driver).is_dir():
            kos = sorted(Path(self.driver).rglob("*.ko"))
            if len(kos) != 1:
                raise Stop(f"expected one .ko in {self.driver}, found {len(kos)}")
            self.driver = str(kos[0])
        p = subprocess.run(
            ["modinfo", "-F", "vermagic", self.driver], text=True, capture_output=True
        )
        vermagic = (p.stdout.split() or ["?"])[0]
        running = os.uname().release
        if vermagic != running:
            message = f"driver {self.driver} is built for {vermagic}, this host runs {running}"
            if not self.dry:
                raise Stop(message)
            self.record(f"WARN {message}")
        self.report.update(driver=self.driver, driver_vermagic=vermagic, kernel=running)
        if not self.dry:
            if self.sysfs(self.bdf, "vendor") != "0x10ee":
                raise Stop(f"{self.bdf} is not a visible Xilinx endpoint")
            if self.binding(self.bdf) != "none":
                raise Stop(
                    f"{self.bdf} is bound to {self.binding(self.bdf)}; unload it first"
                )
        self.foreign = {b: self.binding(b) for b in self.others}
        self.report["other_fpga_bindings"] = self.foreign
        self.health("preflight")
        self.step("preflight", "pass")

    def claim(self):
        # claim prints a new claim's token; nothing when this user holds it.
        p = self.run(
            ["claim", *self.board_args()],
            tool_dry_run=True,
            capture=True,
        )
        if self.dry:
            self.record(p.stdout.strip())
            return
        lines = p.stdout.strip().splitlines()
        self.claim_token = lines[-1].strip() if lines else None
        self.claimed_here = bool(self.claim_token)
        self.step("claim", "pass", created=self.claimed_here)

    def program(self, name):
        image = self.plan["images"][name]
        if self.driver_loaded:
            self.unload()
        self.run(
            [
                "deploy-hw",
                *self.board_args(),
                "--no-driver",
                image["pdi"],
            ],
            tool_dry_run=True,
            timeout=3600,
        )
        self.image, self.current = name, {}
        self.health(f"program-{name}")
        self.qdma(f"{name}-pre-driver", bar0=True)
        self.run(
            ["insert-driver", *self.board_args(), "--driver", self.driver],
            tool_dry_run=True,
        )
        self.driver_loaded = True
        self.health(f"insert-{name}")
        self.qdma(f"{name}-after-insert", bar0=False)
        self.run(["qshell", "control-status"], privileged=True, timeout=30)
        self.step(f"program-{name}", "pass", pdi=image["pdi"])

    def unload(self):
        self.run(["unload-driver", *self.board_args()], tool_dry_run=True)
        self.driver_loaded = False
        self.health("unload")
        self.qdma(f"{self.image}-after-unload", bar0=True)

    def reconfigure(self, region, app):
        if self.current.get(region) == app:
            return
        pdi = self.plan["partials"][self.image][str(region)][app]
        t0 = time.time_ns()
        self.run(
            ["reconfigure-app", "--device", "0", "--vfpga", region, pdi],
            privileged=True,
            timeout=120,
        )
        t1 = time.time_ns()
        self.current[region] = app
        self.health(f"reconfigure-{region}-{app}")
        return t0, t1

    def place(self, slots):
        for region, app in enumerate(slots):
            self.reconfigure(region, app)

    def mixed(self, manifest, output=None, setup=True, setup_only=False):
        cmd = [
            "qshell",
            "mixed-replay",
            "--manifest",
            self.plan_dir / manifest,
            "--packed-return",
        ]
        if setup:
            cmd.append("--setup")
        if setup_only:
            cmd.append("--setup-only")
        else:
            cmd += ["--output", self.out / output]
        return cmd

    def traffic_step(self, step):
        name = step["name"]
        self.place(step["slots"])
        if step["kind"] == "place":
            self.run(
                self.mixed(step["manifest"], step["output"]),
                privileged=True,
                timeout=300,
            )
        elif step["kind"] == "swap":
            self.run(
                self.mixed(step["manifest"], step["output"]),
                privileged=True,
                timeout=300,
            )
            # Fresh round IDs: the during batch runs on the routes set up here.
            self.run(
                self.mixed(step["manifest"], setup_only=True),
                privileged=True,
                timeout=120,
            )
            during = [
                str(c)
                for c in self.mixed(
                    step["during_manifest"], step["during_output"], setup=False
                )
            ]
            if os.geteuid() != 0:
                during = self.sudo + [shutil.which(during[0]) or during[0]] + during[1:]
            if self.dry:
                self.record("DRY (background) " + shlex.join(str(c) for c in during))
                self.reconfigure(step["region"], step["application"])
            else:
                self.record("RUN (background) " + shlex.join(str(c) for c in during))
                start = time.time_ns()
                traffic = subprocess.Popen([str(c) for c in during])
                time.sleep(2)
                if traffic.poll() is not None:
                    raise Stop(
                        f"{name}: traffic ended before the reconfiguration started"
                    )
                event_start, event_end = self.reconfigure(
                    step["region"], step["application"]
                )
                traffic.wait(timeout=600)
                end = time.time_ns()
                (self.out / step["window"]).write_text(
                    json.dumps(
                        {
                            "traffic_start": start,
                            "traffic_end": end,
                            "event_start": event_start,
                            "event_end": event_end,
                            "traffic_exit": traffic.returncode,
                        }
                    )
                    + "\n"
                )
                if traffic.returncode != 0:
                    raise Stop(
                        f"{name}: traffic during the reconfiguration failed ({traffic.returncode})"
                    )
            self.run(
                self.mixed(step["after_manifest"], step["after_output"]),
                privileged=True,
                timeout=300,
            )
        elif step["kind"] == "latency":
            if step["setup"] == "mixed":
                self.run(
                    self.mixed(step["manifest"], setup_only=True),
                    privileged=True,
                    timeout=120,
                )
            self.run(
                [
                    "qshell",
                    "replay",
                    "--payloads",
                    self.plan_dir / step["payloads"],
                    "--output",
                    self.out / step["output"],
                    "--limit",
                    step["records"],
                    "--timeout-ms",
                    "1000",
                    *step["replay"],
                ],
                privileged=True,
                timeout=1800,
            )
        self.health(name)
        self.qdma(f"{name}", bar0=False)
        self.step(name, "ran")

    def cleanup(self):
        errors = []
        if self.driver_loaded:
            try:
                self.unload()
            except Exception as e:  # noqa: BLE001 - every cleanup step runs
                errors.append(f"unload: {e}")
        if self.claimed_here and self.claim_token:
            try:
                self.run(
                    [
                        "claim",
                        "release",
                        "--token",
                        self.claim_token,
                    ]
                )
                self.step("release", "pass")
            except Exception as e:  # noqa: BLE001
                errors.append(f"release: {e}")
        self.report["image_left"] = self.image
        return errors

    def execute(self):
        failure = None
        try:
            self.resolve_board()
            self.preflight()
            self.claim()
            for step in self.plan["steps"]:
                if step["image"] != self.image:
                    self.program(step["image"])
                self.traffic_step(step)
        except Stop as e:
            failure = str(e)
            self.step("stopped", "fail", reason=failure)
        finally:
            cleanup_errors = self.cleanup() if hasattr(self, "foreign") else []
        if cleanup_errors:
            self.report["cleanup_errors"] = cleanup_errors
        check = None
        # Partial outputs of a stopped run are checked too, for diagnosis.
        if not self.dry:
            p = subprocess.run(
                [
                    "qshell",
                    "check-results",
                    "--plan",
                    str(self.plan_path),
                    "--results",
                    str(self.out),
                    "--report",
                    str(self.out / "check.json"),
                ],
                text=True,
                capture_output=True,
            )
            check = (
                json.loads((self.out / "check.json").read_text())
                if (self.out / "check.json").exists()
                else {"pass": False, "error": p.stderr}
            )
        self.report.update(
            finished=now(),
            stopped=failure,
            check=check,
            pass_=None
            if self.dry
            else (
                failure is None and not cleanup_errors and bool(check and check["pass"])
            ),
        )
        self.report["pass"] = self.report.pop("pass_")
        (self.out / "report.json").write_text(json.dumps(self.report, indent=1) + "\n")
        print(
            json.dumps(
                {k: self.report[k] for k in ("test", "board", "pass", "stopped")}
            )
        )
        if failure or cleanup_errors:
            return 1
        return 0 if self.dry or self.report["pass"] else 1


def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")


def remote(args, argv):
    """Copy this test to HOST, run it there and copy the results back."""
    self_bin = Path(os.environ.get("QSHELL_HARDWARE_TEST_SELF", sys.argv[0])).resolve()
    host = args.host
    subprocess.run(
        ["nix", "copy", "--to", f"ssh-ng://{host}", str(self_bin.parents[1])],
        check=True,
    )
    remote_out = f"hardware-tests/{args.out.name}"
    forwarded = []
    skip = False
    for i, a in enumerate(argv):
        if skip:
            skip = False
            continue
        if a in ("--host", "--out"):
            skip = True
            continue
        if a.startswith(("--host=", "--out=")):
            continue
        forwarded.append(a)
    cmd = [str(self_bin), "--out", remote_out, *forwarded]
    rc = subprocess.run(["ssh", "-t", host, shlex.join(cmd)]).returncode
    subprocess.run(["scp", "-r", f"{host}:{remote_out}/.", str(args.out)], check=False)
    return rc


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    ap.add_argument(
        "--plan",
        type=Path,
        default=Path(os.environ.get("QSHELL_HARDWARE_TEST_PLAN", "plan.json")),
    )
    ap.add_argument("--board", default=None)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument(
        "--driver",
        default=None,
        help="kernel-matched coyote_driver.ko (or a directory with one)",
    )
    ap.add_argument("--out", type=Path, default=None)
    ap.add_argument(
        "--host", default=None, help="run on HOST and copy the results back"
    )
    ap.add_argument("--facts", default=os.environ.get("QSHELL_HARDWARE_TEST_FACTS"))
    ap.add_argument(
        "--facts-host", default=None, help="look facts up for this host name"
    )
    ap.add_argument("--bdf", default=None)
    ap.add_argument("--root-port", default=None)
    ap.add_argument("--sudo", default="sudo -n")
    args = ap.parse_args(argv)
    plan = json.loads(args.plan.read_text())
    args.board = args.board or plan["board"]
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    args.out = args.out or Path(
        f"{plan['name']}-{stamp}{'-dry' if args.dry_run else ''}"
    )
    args.out.mkdir(parents=True, exist_ok=True)
    if args.host:
        return remote(args, argv)
    return Runner(args, args.plan.resolve()).execute()


if __name__ == "__main__":
    sys.exit(main())
