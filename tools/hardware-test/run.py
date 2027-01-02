#!/usr/bin/env python3
"""Run a QShell hardware test.

  qshell-hardware-test [--board NAME] [--host HOST] [--driver KO] [--console TTY]
                       [--partner-host HOST] [--partner-board NAME] [--partner-driver KO]
                       [--dry-run] [--out DIR] [--bdf BDF] [--root-port BDF]
                       [--partner-bdf BDF] [--partner-root-port BDF]

The plan (plan.json, built from RTL simulation) fixes the images, partials,
steps and expected results. A test uses one board, or two for a peer link
(roles "board" and "partner"). Each role's board is on HOST (default: this
host; others are reached over ssh after the test is copied there with nix
copy). Board facts (BDF, root port, other FPGAs) come from the board facts
built into this test, looked up by host name and board name; --bdf and
--root-port (--partner-bdf, --partner-root-port) override single facts. Board handling uses the
coyote-nix tools: claim, deploy-hw, insert-driver, unload-driver and
reconfigure-app.

Co-processor steps drive the R5 provider of an image: `firmware` loads R5
firmware over JTAG (an hw_server of the run's own on --hw-server-port, the
board facts' JTAG cable) and waits for the provider to report it healthy,
`bind` binds the provider's endpoint with the core halted and configures the
test's route, `unbind` tears the route down, quiesces, waits until the binding
is quiesced and idle and unbinds. Host steps run a program of the test on the
board's host. These steps run on the board's own host (no --host).

Images may boot the board's A72 (an APU image): after programming, the host
checks the image's identity words in a BAR, waits for U-Boot on the A72's
console UART (from the board facts, or --console), pushes Linux with the
image's boot tool and runs `console` steps there. Such an image runs without a
host driver; its QDMA registers are read through the BAR instead.

Safety rules: every programmed image must pass its 333 MHz timing verdict, and
the QDMA error registers must be clean before the driver is inserted and stay
clean after every step. Only bits an image declares as known (qdmaKnown, exact
register values) are reported instead of stopping the run. A kernel AER, DPC, lockup or
hung-task message, or a changed binding of another FPGA, stops the run. The
driver is always unloaded and a claim this run made is always released; the
last image stays programmed.

--dry-run prints every command that would touch a board instead of running it
and passes --dry-run to the coyote-nix tools.

The result is OUT/report.json; `qshell check-results` compares the output
files with the plan's expected results byte for byte.
"""

import argparse
import datetime
import hashlib
import json
import os
import queue
import re
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
KERNEL_ERRORS = re.compile(
    r"AER|PCIe Bus Error|\bDPC\b|soft lockup|hard LOCKUP|hung_task|blocked for more than"
)
# Each Coyote driver variant names its sysfs directory after itself, so the
# QDMA registers are read from the directory of the driver bound to the board.
COYOTE_SYSFS = {
    "coyote_driver": "coyote_sysfs",
    "coyote_driver_versal": "coyote_versal_sysfs",
    "coyote_driver_ultrascale_plus": "coyote_ultrascale_plus_sysfs",
}
LOCAL = socket.gethostname().split(".")[0]


class Stop(Exception):
    """The run stops; cleanup still runs."""


CONSOLE_FILE = "/tmp/qshell-console.out"
QUIESCED = "3"
UNBOUND = "0"
NOT_IDLE = "4"


def fields(text):
    """key=value fields of the last line of `qshell coprocessor-control` output."""
    lines = [l for l in (text or "").splitlines() if "result=" in l]
    if not lines:
        return {}
    return dict(f.split("=", 1) for f in lines[-1].split() if "=" in f)


def quiesce_and_unbind(control, timeout, sleep=time.sleep, clock=time.monotonic):
    """Quiesce a binding, wait until it is quiesced and idle, then unbind it.

    `control(operation)` runs one co-processor operation and returns its fields.
    The provider may withdraw its idle state again right after the quiesce, so
    an unbind refused as not idle is retried until `timeout` seconds pass.
    Returns the number of unbind attempts."""
    q = control("quiesce")
    if q.get("result") != "0":
        raise Stop(f"quiesce refused: {q}")
    deadline = clock() + timeout
    attempts = 0
    last = q
    while True:
        last = control("binding")
        idle = all(
            last.get(k) == "1" for k in ("streams_idle", "mmio_idle", "provider_idle")
        )
        if last.get("binding_state") == QUIESCED and idle:
            attempts += 1
            u = control("unbind")
            if u.get("result") == "0":
                break
            if u.get("result") != NOT_IDLE:
                raise Stop(f"unbind refused: {u}")
            last = u
        if clock() > deadline:
            raise Stop(
                f"the binding is not quiesced and idle within {timeout} s: {last}"
            )
        sleep(0.1)
    b = control("binding")
    if b.get("binding_state") != UNBOUND:
        raise Stop(f"still bound after the unbind: {b}")
    return attempts


def console_command(command):
    """COMMAND on the A72's shell, its output framed with its exit status, sha256 and line count."""
    f = CONSOLE_FILE
    return (
        f"( {command} ) > {f} 2>&1; echo QSHELL_CONSOLE_EXIT=$?; "
        f"echo QSHELL_CONSOLE_SHA256=$(sha256sum < {f} | cut -d' ' -f1) LINES=$(wc -l < {f}); "
        f"echo QSHELL_CONSOLE_BEGIN; cat {f}; echo QSHELL_CONSOLE_END"
    )


def console_transfer(text):
    """(exit status, output) of a console_command transcript; the copy must match the A72's file."""
    lines = [l.rstrip("\r") for l in text.replace("\r\n", "\n").split("\n")]
    exit_status = digest = count = None
    for l in lines:
        m = re.fullmatch(r"QSHELL_CONSOLE_EXIT=(\d+)", l)
        if m and exit_status is None:
            exit_status = int(m.group(1))
        m = re.fullmatch(r"QSHELL_CONSOLE_SHA256=([0-9a-f]{64}) LINES=(\d+)", l)
        if m and digest is None:
            digest, count = m.group(1), int(m.group(2))
    try:
        begin = lines.index("QSHELL_CONSOLE_BEGIN")
        end = lines.index("QSHELL_CONSOLE_END", begin + 1)
    except ValueError:
        raise Stop("console output has no complete QSHELL_CONSOLE_BEGIN/END frame")
    if exit_status is None or digest is None:
        raise Stop("console output has no exit status or sha256 line")
    body = lines[begin + 1 : end]
    content = "".join(l + "\n" for l in body)
    got = hashlib.sha256(content.encode()).hexdigest()
    if got != digest or len(body) != count:
        raise Stop(
            f"console copy differs from the A72's file: {len(body)} lines sha256 {got}, "
            f"A72 {count} lines sha256 {digest}"
        )
    return exit_status, content


def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")


class Role:
    """One board of the test and the host it is attached to."""

    def __init__(
        self, name, host, board, driver, bdf=None, root_port=None, console=None
    ):
        self.name = name
        self.host = None if host in (None, "", LOCAL, "localhost") else host
        self.host_name = host or LOCAL
        self.board = board
        self.driver_arg = driver
        self.bdf_override = bdf
        self.root_port_override = root_port
        self.image = None
        self.current = {}
        self.driver_loaded = False
        self.qdma_last = None
        self.claim_token = None
        self.claimed_here = False
        self.foreign = None
        self.since = None
        self.remote_dir = None
        self.port_policy = None
        self.port_holds = 0
        self.apu_hold = False
        self.console_override = console
        self.console_tty = None
        self.prompt = None
        self.uarts = []
        self.jtag = None
        # R5 co-processor state: hw_server, JTAG target IDs, binding, route.
        self.hw_server = None
        self.r5_targets = None
        self.binding = None
        self.route = None
        self.firmware_identity = None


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
        roles = {i.get("role", "board") for i in self.plan["images"].values()}
        self.roles = {
            "board": Role(
                "board",
                args.host,
                args.board,
                args.driver,
                args.bdf,
                args.root_port,
                args.console,
            )
        }
        if "partner" in roles:
            self.roles["partner"] = Role(
                "partner",
                args.partner_host,
                args.partner_board or args.board,
                args.partner_driver,
                args.partner_bdf,
                args.partner_root_port,
            )
        self.local = Role("local", None, None, None)
        self.next_round = 0
        self.report = {
            "test": self.plan["name"],
            "dry_run": self.dry,
            "started": now(),
            "roles": {},
            "steps": self.steps,
        }

    # ---------------------------------------------------------------- commands
    def record(self, line):
        self.log.write(line + "\n")
        self.log.flush()
        print(line, flush=True)

    def argv(self, role, cmd, privileged=False):
        cmd = [str(c) for c in cmd]
        # Programs of this test's closure have the same store path on every host.
        resolved = shutil.which(cmd[0])
        if resolved and resolved.startswith("/nix/store/"):
            cmd[0] = resolved
        if privileged and (role.host or os.geteuid() != 0):
            cmd = self.sudo + cmd
        if role.host:
            # The test's own programs first, then the host's.
            path = ":".join(
                p
                for p in os.environ.get("PATH", "").split(":")
                if p.startswith("/nix/store/")
            )
            cmd = [
                "ssh",
                "-o",
                "BatchMode=yes",
                role.host,
                shlex.join(
                    [
                        "env",
                        f"PATH={path}:/run/wrappers/bin:/run/current-system/sw/bin",
                        *(
                            f"{name}={os.environ[name]}"
                            for name in os.environ.get(
                                "QSHELL_HARDWARE_TEST_TOOL_ENV", ""
                            ).split()
                            if name in os.environ
                        ),
                        *cmd,
                    ]
                ),
            ]
        return cmd

    def run(
        self,
        role,
        cmd,
        *,
        privileged=False,
        hardware=True,
        tool_dry_run=False,
        capture=False,
        timeout=600,
        check=True,
    ):
        """Run CMD for ROLE. Board commands only print in a dry run unless the tool has --dry-run."""
        cmd = [str(c) for c in cmd]
        if self.dry and tool_dry_run:
            cmd = cmd + ["--dry-run"]
        full = self.argv(role, cmd, privileged)
        where = f"[{role.name}@{role.host_name}] "
        if self.dry and hardware and not tool_dry_run:
            self.record("DRY " + where + shlex.join(full))
            return subprocess.CompletedProcess(full, 0, "", "")
        self.record("RUN " + where + shlex.join(full))
        p = subprocess.run(full, text=True, capture_output=capture, timeout=timeout)
        if check and p.returncode != 0:
            raise Stop(
                f"command failed ({p.returncode}): {shlex.join(full)}"
                + (f"\n{p.stdout}{p.stderr}" if capture else "")
            )
        return p

    def read(self, role, path):
        p = self.run(role, ["cat", path], hardware=False, capture=True, check=False)
        return p.stdout.strip() if p.returncode == 0 else None

    def binding(self, role, bdf):
        link = f"/sys/bus/pci/devices/{bdf}/driver"
        p = self.run(
            role,
            [
                "sh",
                "-c",
                f'if [ -L {link} ]; then basename "$(readlink -f {link})"; else echo none; fi',
            ],
            hardware=False,
            capture=True,
        )
        return p.stdout.strip()

    def path(self, role, name):
        """Where an output file of ROLE is written."""
        if role.host:
            return f"{role.remote_dir}/{name}"
        return str(self.out / name)

    def step(self, name, status, **detail):
        entry = {"name": name, "status": status, "time": now(), **detail}
        self.steps.append(entry)
        self.record(
            f"STEP {name} {status}" + (f" {json.dumps(detail)}" if detail else "")
        )

    # ---------------------------------------------------------------- board facts
    def resolve(self, role):
        facts = {}
        if self.args.facts:
            hosts = json.loads(Path(self.args.facts).read_text())
            facts = hosts.get(role.host_name, {}).get("fpgas", {}).get(role.board, {})
        role.bdf = role.bdf_override or facts.get("bdf")
        role.root_port = role.root_port_override or facts.get("rootPort")
        role.others = [
            o["bdf"] if isinstance(o, dict) else o for o in facts.get("otherFpgas", [])
        ]
        role.uarts = facts.get("uarts", [])
        role.jtag = self.args.jtag_serial or facts.get("jtagTarget")
        if not role.bdf:
            raise Stop(
                f"{role.name}: no board facts for {role.board} on {role.host_name} (pass --bdf)"
            )
        if not role.root_port and not self.dry:
            raise Stop(
                f"{role.name}: no root port for {role.board} on {role.host_name}"
            )
        self.report["roles"][role.name] = {
            "host": role.host_name,
            "board": role.board,
            "bdf": role.bdf,
            "root_port": role.root_port,
            "other_fpgas": role.others,
        }

    def board_args(self, role):
        """Board selection for the coyote-nix tools, with this run's overrides."""
        args = ["--board", role.board]
        if role.bdf_override:
            args += ["--bdf", role.bdf_override]
        if role.root_port_override:
            args += ["--root-port", role.root_port_override]
        return args

    def health(self, role, where):
        """Stop on new kernel errors or a changed binding of another FPGA."""
        if self.dry:
            return
        bindings = {b: self.binding(role, b) for b in role.others}
        if bindings != role.foreign:
            raise Stop(
                f"{role.name} {where}: another FPGA's binding changed: {role.foreign} -> {bindings}"
            )
        p = self.run(
            role,
            [
                "journalctl",
                "-k",
                "--no-pager",
                "-o",
                "short-iso",
                "--since",
                f"@{role.since}",
            ],
            privileged=True,
            hardware=False,
            capture=True,
            check=False,
        )
        errors = [l for l in p.stdout.splitlines() if KERNEL_ERRORS.search(l)]
        if errors:
            (self.out / f"kernel-errors-{role.name}.txt").write_text(
                "\n".join(errors) + "\n"
            )
            raise Stop(
                f"{role.name} {where}: kernel reported {len(errors)} error line(s), first: {errors[0]}"
            )

    # ---------------------------------------------------------------- QDMA gate
    def qdma(self, role, label, *, bar0):
        """Snapshot the QDMA error registers and compare with the role's previous snapshot."""
        name = f"{role.name}-{label}"
        snap = self.out / "qdma" / f"{name}.txt"
        snap.parent.mkdir(exist_ok=True)
        gate = [sys.executable, "-I", str(HERE / "qdma_gate.py")]
        if self.dry:
            self.record(
                f"DRY [{role.name}@{role.host_name}] qdma {'bar0' if bar0 else 'sysfs'} snapshot {label}"
            )
            return
        if bar0:
            p = self.bar_read(role, gate + ["snapshot-bar0", role.bdf, "/dev/stdout"])
        else:
            bound = self.binding(role, role.bdf)
            if bound not in COYOTE_SYSFS:
                raise Stop(
                    f"{role.name}: {role.bdf} is bound to {bound}, not a Coyote driver"
                )
            regs = f"/sys/kernel/{COYOTE_SYSFS[bound]}_0/cyt_attr_qdma_debug_regs"
            p = self.run(
                role,
                gate + ["snapshot-sysfs", regs, "/dev/stdout"],
                privileged=True,
                hardware=False,
                capture=True,
            )
        snap.write_text(p.stdout)
        result = snap.with_suffix(".gate.json")
        if role.qdma_last is None:
            cmd = gate + ["check", snap, "--label", name, "--json", result]
        else:
            cmd = gate + [
                "delta",
                role.qdma_last,
                snap,
                "--label",
                name,
                "--json",
                result,
            ]
        g = self.run(self.local, cmd, hardware=False, capture=True, check=False)
        self.record(g.stdout.strip())
        verdict = json.loads(result.read_text())
        if verdict.get("skipped"):
            raise Stop(f"QDMA gate {name}: {g.stdout.strip()}")
        if g.returncode != 0:
            known = (
                self.plan["images"].get(role.image, {}).get("qdma_known", {})
                if role.image
                else {}
            )
            sticky = verdict.get("sticky_nonzero", {})
            # Only an image's declared known error bits, exactly, with nothing
            # else set; they are reported and the run goes on.
            if (
                not known
                or verdict.get("err_fab")
                or any(
                    k not in known or int(v, 16) != int(known[k], 16)
                    for k, v in sticky.items()
                )
                or any(k not in known for k in verdict.get("new_bits_registers", []))
            ):
                raise Stop(f"QDMA gate {name}: {g.stdout.strip()}")
            self.report.setdefault("qdma_known", []).append(
                {
                    "role": role.name,
                    "label": label,
                    "image": role.image,
                    "registers": sticky,
                }
            )
            self.record(
                f"QDMA known error bits of image {role.image} at {label}: {sticky} (reported)"
            )
        role.qdma_last = snap

    def bar_read(self, role, cmd):
        """Run CMD, which reads the endpoint's BARs without a driver, and return its result."""
        self.hold_root_port(role, True)
        # Without a driver the endpoint may not decode memory: enable it
        # for the read and restore the command register afterwards.
        address = role.bdf.removeprefix("0000:")
        command = self.run(
            role,
            ["setpci", "-s", address, "COMMAND"],
            privileged=True,
            hardware=False,
            capture=True,
        ).stdout.strip()
        enabled = int(command or "0", 16) & 0x2
        try:
            if not enabled:
                self.run(
                    role,
                    ["setpci", "-s", address, "COMMAND=0002:0002"],
                    privileged=True,
                    hardware=False,
                )
            return self.run(role, cmd, privileged=True, hardware=False, capture=True)
        finally:
            if not enabled:
                self.run(
                    role,
                    ["setpci", "-s", address, "COMMAND=0000:0002"],
                    privileged=True,
                    hardware=False,
                )
            self.hold_root_port(role, False)

    def hold_root_port(self, role, hold):
        """MMIO behind a runtime-suspended root port reads all ones: keep it active while held.

        Holds nest; the first saves the port's policy, the last restores it."""
        if self.dry:
            return
        control = f"/sys/bus/pci/devices/{role.root_port}/power/control"
        role.port_holds += 1 if hold else -1
        if hold and role.port_holds > 1:
            return
        if not hold and role.port_holds > 0:
            return
        if hold:
            role.port_policy = self.read(role, control)
            if role.port_policy != "on":
                self.run(
                    role,
                    ["sh", "-c", f"echo on > {control}"],
                    privileged=True,
                    hardware=False,
                )
            for _ in range(25):
                if (
                    self.read(
                        role,
                        f"/sys/bus/pci/devices/{role.root_port}/power/runtime_status",
                    )
                    == "active"
                ):
                    break
                time.sleep(0.2)
        elif role.port_policy and role.port_policy != "on":
            self.run(
                role,
                ["sh", "-c", f"echo {role.port_policy} > {control}"],
                privileged=True,
                hardware=False,
            )

    # ---------------------------------------------------------------- lifecycle
    def copy_closure(self, role):
        if not role.host:
            return
        self_bin = Path(
            os.environ.get("QSHELL_HARDWARE_TEST_SELF", sys.argv[0])
        ).resolve()
        paths = [str(self_bin.parents[1])]
        if role.driver and role.driver.startswith("/nix/store/"):
            paths.append("/nix/store/" + role.driver.split("/")[3])
        self.record(f"RUN nix copy --to ssh-ng://{role.host} {' '.join(paths)}")
        subprocess.run(
            ["nix", "copy", "--no-check-sigs", "--to", f"ssh-ng://{role.host}", *paths],
            check=True,
        )
        # A fresh directory per run: its whole content is copied back as this
        # run's output, so files of an earlier run must not be in it.
        self.run(role, ["mkdir", "-p", "hardware-tests"], hardware=False)
        role.remote_dir = self.run(
            role,
            ["mktemp", "-d", f"hardware-tests/{self.out.name}-{role.name}-XXXXXX"],
            hardware=False,
            capture=True,
        ).stdout.strip()

    def preflight(self, role):
        """Everything checkable without side effects, before any claim."""
        for name, image in self.plan["images"].items():
            if image.get("role", "board") != role.name:
                continue
            verdict = json.loads(Path(image["verdict"]).read_text())
            if not verdict.get("pass"):
                raise Stop(
                    f"image {name} fails its 333 MHz timing verdict; it is never programmed"
                )
            if not Path(image["pdi"]).is_file():
                raise Stop(f"image {name}: {image['pdi']} missing")
        for image in self.plan["partials"].values():
            for region in image.values():
                for pdi in region.values():
                    if not Path(pdi).is_file():
                        raise Stop(f"partial {pdi} missing")
        mine = [
            i
            for i in self.plan["images"].values()
            if i.get("role", "board") == role.name
        ]
        # Images that boot the A72 run without a host driver.
        needs_driver = any(i.get("driver", True) for i in mine)
        driver = role.driver_arg or self.plan["drivers"].get(role.host_name)
        if not driver and needs_driver:
            raise Stop(
                f"{role.name}: no driver for host {role.host_name}; pass the role's driver .ko"
            )
        if not needs_driver:
            driver = None
        elif not driver.startswith("/nix/store/") and not role.host:
            driver = str(Path(driver).resolve())
        role.driver = driver
        self.copy_closure(role)
        if needs_driver:
            self.check_driver(role)
        else:
            running = self.run(
                role, ["uname", "-r"], hardware=False, capture=True
            ).stdout.strip()
            self.report["roles"][role.name].update(driver=None, kernel=running)
        if any(i.get("apu") for i in mine):
            role.console_tty = self.console_tty(role, mine)
            if (
                not self.dry
                and self.run(
                    role, ["test", "-c", role.console_tty], hardware=False, check=False
                ).returncode
            ):
                raise Stop(
                    f"{role.name}: console {role.console_tty} is not a character device"
                )
            self.report["roles"][role.name]["console"] = role.console_tty
        role.since = self.run(
            role, ["date", "+%s"], hardware=False, capture=True
        ).stdout.strip()
        if not self.dry:
            if self.read(role, f"/sys/bus/pci/devices/{role.bdf}/vendor") != "0x10ee":
                raise Stop(f"{role.name}: {role.bdf} is not a visible Xilinx endpoint")
            bound = self.binding(role, role.bdf)
            if bound != "none":
                raise Stop(
                    f"{role.name}: {role.bdf} is bound to {bound}; unload it first"
                )
            role.foreign = {b: self.binding(role, b) for b in role.others}
        self.report["roles"][role.name]["other_fpga_bindings"] = role.foreign
        self.health(role, "preflight")
        self.step(f"preflight-{role.name}", "pass")

    def console_tty(self, role, images):
        """The A72's console UART: --console, else the board facts' UART with the image's console role."""
        if role.console_override:
            return role.console_override
        roles = {i["apu"]["console"] for i in images if i.get("apu")}
        found = [u["device"] for u in role.uarts if u.get("role") in roles]
        if len(found) != 1:
            raise Stop(
                f"{role.name}: no single UART with role {sorted(roles)} in the board facts (pass --console)"
            )
        return found[0]

    def check_driver(self, role):
        """Find the role's .ko; it must be built for the kernel its host runs."""
        driver = role.driver
        if driver.endswith("/") or not driver.endswith(".ko"):
            found = self.run(
                role,
                ["find", driver, "-name", "*.ko"],
                hardware=False,
                capture=True,
                check=False,
            )
            kos = found.stdout.split()
            if len(kos) != 1:
                raise Stop(
                    f"{role.name}: expected one .ko in {driver}, found {len(kos)}"
                )
            role.driver = kos[0]
        info = self.run(
            role,
            ["modinfo", "-F", "vermagic", role.driver],
            hardware=False,
            capture=True,
            check=False,
        )
        vermagic = (info.stdout.split() or ["?"])[0]
        running = self.run(
            role, ["uname", "-r"], hardware=False, capture=True
        ).stdout.strip()
        if vermagic != running:
            message = f"{role.name}: driver {role.driver} is built for {vermagic}, {role.host_name} runs {running}"
            if not self.dry:
                raise Stop(message)
            self.record(f"WARN {message}")
        self.report["roles"][role.name].update(
            driver=role.driver, driver_vermagic=vermagic, kernel=running
        )

    def claim(self, role):
        # claim prints a new claim's token; nothing when this user holds it.
        p = self.run(
            role, ["claim", *self.board_args(role)], tool_dry_run=True, capture=True
        )
        if self.dry:
            self.record(p.stdout.strip())
            return
        lines = p.stdout.strip().splitlines()
        role.claim_token = lines[-1].strip() if lines else None
        role.claimed_here = bool(role.claim_token)
        self.step(f"claim-{role.name}", "pass", created=role.claimed_here)

    def program(self, role, name):
        image = self.plan["images"][name]
        if role.binding or role.route:
            self.unbind_core(role, 10)
        role.r5_targets = role.firmware_identity = None
        if role.driver_loaded:
            self.unload(role)
        self.run(
            role,
            ["deploy-hw", *self.board_args(role), "--no-driver", image["pdi"]],
            tool_dry_run=True,
            timeout=3600,
        )
        role.image, role.current = name, {}
        self.health(role, f"program-{name}")
        self.qdma(role, f"{name}-pre-driver", bar0=True)
        if not image.get("driver", True) and not role.apu_hold:
            # No driver keeps the endpoint's root port active: hold it until cleanup,
            # for the boot tool's BAR writes and the QDMA reads.
            self.hold_root_port(role, True)
            role.apu_hold = True
        if image.get("identity"):
            self.identity(role, name, image["identity"])
        if image.get("apu"):
            self.boot_apu(role, name, image["apu"])
        if not image.get("driver", True):
            self.step(f"program-{name}", "pass", role=role.name, pdi=image["pdi"])
            return
        self.run(
            role,
            ["insert-driver", *self.board_args(role), "--driver", role.driver],
            tool_dry_run=True,
        )
        role.driver_loaded = True
        self.health(role, f"insert-{name}")
        self.qdma(role, f"{name}-after-insert", bar0=False)
        if image.get("control", True):
            self.run(role, ["qshell", "control-status"], privileged=True, timeout=30)
        self.step(f"program-{name}", "pass", role=role.name, pdi=image["pdi"])

    def ensure(self, name):
        role = self.roles[self.plan["images"][name].get("role", "board")]
        if role.image != name:
            self.program(role, name)
        return role

    def identity(self, role, name, ident):
        """The programmed image must answer its identity words in a BAR before anything uses it."""
        want = ident["words"]
        cmd = [
            sys.executable,
            "-I",
            HERE / "bar_words.py",
            role.bdf,
            ident["bar"],
            ident["offset"],
            len(want.split(",")),
        ]
        if self.dry:
            self.record(
                f"DRY [{role.name}@{role.host_name}] identity BAR{ident['bar']}+{ident['offset']} == {want}"
            )
            return
        got = self.bar_read(role, cmd).stdout.strip()
        if got != want:
            raise Stop(
                f"image {name}: identity BAR{ident['bar']}+{ident['offset']} reads {got}, expected {want}"
            )
        self.step(f"identity-{name}", "pass", words=got)

    def console(self, role, command, timeout, log):
        """Run COMMAND on the A72's shell; return the console text."""
        p = self.run(
            role,
            [
                sys.executable,
                "-I",
                HERE / "apu_console.py",
                "run",
                role.console_tty,
                self.path(role, log),
                role.prompt,
                timeout,
                command,
            ],
            privileged=True,
            capture=True,
            timeout=timeout + 60,
        )
        return p.stdout

    def boot_apu(self, role, name, apu):
        """U-Boot on the A72's console, then Linux pushed over PCIe by the image's boot tool."""
        log = f"console-{name}.log"
        role.prompt = apu["prompt"]
        self.run(
            role,
            [
                sys.executable,
                "-I",
                HERE / "apu_console.py",
                "prompt",
                role.console_tty,
                self.path(role, log),
                apu["uboot_prompt"],
                60,
            ],
            privileged=True,
            timeout=120,
        )
        self.run(
            role,
            [
                apu["boot_tool"],
                "--bdf",
                role.bdf,
                "--tty",
                role.console_tty,
                "--build",
                apu["linux"],
                "--log",
                self.path(role, log),
                "--mailbox",
                apu["mailbox"],
            ],
            privileged=True,
            timeout=900,
        )
        self.health(role, f"boot-{name}")
        # Kernel messages would land inside console transfers.
        self.console(role, "dmesg -n 1", 60, log)
        self.qdma(role, f"{name}-after-boot", bar0=True)
        self.step(f"boot-{name}", "pass", console=role.console_tty)

    # ---------------------------------------------------------------- co-processor
    def control_args(self, role, operation, **extra):
        c = self.plan["images"][role.image]["coprocessor"]
        cmd = [
            "qshell",
            "coprocessor-control",
            "--window-offset",
            c["window_offset"],
            "--name",
            c["name"],
            "--processor-class",
            c["processor_class"],
            "--runtime-abi",
            c["runtime_abi"],
            "--firmware-abi",
            c["firmware_abi"],
            "--operation",
            operation,
        ]
        for key, value in extra.items():
            cmd += [f"--{key.replace('_', '-')}", value]
        return cmd

    def control(self, role, operation, **extra):
        """One co-processor operation; its fields (empty in a dry run)."""
        p = self.run(
            role,
            self.control_args(role, operation, **extra),
            privileged=True,
            capture=True,
            check=False,
            timeout=60,
        )
        self.record(f"{operation}: {(p.stdout or '').strip()}")
        return fields(p.stdout)

    def jtag_url(self):
        return f"tcp:127.0.0.1:{self.args.hw_server_port}"

    def start_hw_server(self, role):
        """An hw_server of this run's own, for the JTAG steps."""
        if role.hw_server is not None:
            return
        if role.host:
            raise Stop(f"{role.name}: co-processor steps run on the board's own host")
        if not role.jtag:
            raise Stop(
                f"{role.name}: no JTAG cable (jtagTarget) for {role.board} on "
                f"{role.host_name} (pass --jtag-serial)"
            )
        port = self.args.hw_server_port
        cmd = self.argv(role, ["hw_server", "-s", f"TCP:127.0.0.1:{port}", "-p0"])
        if self.dry:
            self.record(
                f"DRY (background) [{role.name}@{role.host_name}] {shlex.join(cmd)}"
            )
            role.hw_server = "dry"
            return
        with socket.socket() as probe:
            if probe.connect_ex(("127.0.0.1", port)) == 0:
                raise Stop(f"port {port} is in use; pass another --hw-server-port")
        self.record(
            f"RUN (background) [{role.name}@{role.host_name}] {shlex.join(cmd)}"
        )
        log = open(self.out / "hw_server.log", "w")
        role.hw_server = subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=log,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        for _ in range(50):
            time.sleep(0.2)
            if role.hw_server.poll() is not None:
                raise Stop("hw_server exited at start (hw_server.log)")
            with socket.socket() as probe:
                if probe.connect_ex(("127.0.0.1", port)) == 0:
                    return
        raise Stop(f"hw_server does not listen on {port} (hw_server.log)")

    def stop_hw_server(self, role):
        server, role.hw_server = role.hw_server, None
        if server in (None, "dry"):
            return
        # The Xilinx loader forks the real server: stop its whole session.
        for sig, wait in ((signal.SIGTERM, 10), (signal.SIGKILL, 5)):
            try:
                os.killpg(server.pid, sig)
            except ProcessLookupError:
                break
            try:
                server.wait(timeout=wait)
                break
            except subprocess.TimeoutExpired:
                continue
        self.record(f"hw_server {server.pid} stopped")

    def xsdb(self, role, script, *args, timeout=120):
        p = self.run(
            role,
            ["xsdb", HERE / script, self.jtag_url(), role.jtag, *args],
            capture=True,
            timeout=timeout,
            check=False,
        )
        if not self.dry:
            with (self.out / f"{Path(script).stem}.log").open("a") as log:
                log.write(p.stdout + p.stderr)
            if p.returncode != 0:
                raise Stop(
                    f"xsdb {script} failed: {(p.stdout + p.stderr).strip()[-400:]}"
                )
        return p.stdout

    def targets(self, role):
        out = self.xsdb(role, "r5_targets.tcl", timeout=60)
        if self.dry:
            return ("VERSAL", "R5", "PEER")
        m = re.search(r"^R5_TARGETS versal=(\d+) r5=(\d+) peer=(\d+)$", out, re.M)
        if not m:
            raise Stop("the JTAG inventory names no Versal, Cortex-R5 #0 and #1")
        return m.groups()

    def healthy_provider(self, role, identity, timeout=10):
        """The provider's fields once it reports available and healthy with `identity`."""
        deadline = time.monotonic() + timeout
        while True:
            f = self.control(role, "provider")
            if self.dry:
                return {"endpoint_generation": "DRY"}
            ok = all(
                f.get(k) == v
                for k, v in (
                    ("result", "0"),
                    ("available", "1"),
                    ("healthy", "1"),
                    ("fault", "0"),
                    ("image_identity", identity),
                )
            )
            if ok:
                return f
            if time.monotonic() > deadline:
                raise Stop(
                    f"the provider is not healthy with runtime identity {identity}: {f}"
                )
            time.sleep(0.5)

    def firmware_step(self, step):
        """Partials, then the R5 firmware over JTAG, started; the provider must report it."""
        role = self.ensure(step["image"])
        name = step["name"]
        if role.binding:
            raise Stop(f"{name}: the endpoint is still bound")
        for region, app in enumerate(step["slots"]):
            self.reconfigure(role, region, app)
        self.start_hw_server(role)
        self.xsdb(role, "r5_plm_query.tcl", timeout=60)
        versal, r5, peer = self.targets(role)
        role.r5_targets = (versal, r5, peer)
        role.firmware_identity = step["runtime_identity"]
        out = self.xsdb(role, "r5_load.tcl", r5, versal, peer, step["elf"], timeout=180)
        if not self.dry and "R5_STARTED" not in out:
            raise Stop(f"{name}: the loader did not start the core")
        provider = self.healthy_provider(role, step["runtime_identity"])
        self.health(role, name)
        self.qdma(role, name, bar0=not role.driver_loaded)
        self.step(
            name,
            "ran",
            elf_sha256=step["elf_sha256"],
            runtime_identity=step["runtime_identity"],
            endpoint_generation=provider.get("endpoint_generation"),
        )

    def bind_step(self, step):
        role = self.ensure(step["image"])
        name = step["name"]
        if role.r5_targets is None:
            raise Stop(f"{name}: no firmware loaded")
        generation = self.healthy_provider(role, role.firmware_identity)[
            "endpoint_generation"
        ]
        bind = self.control_args(
            role,
            "bind",
            port=step["port"],
            endpoint=step["endpoint"],
            endpoint_generation=generation,
        )
        go = (self.out / f"{name}-bind-go").resolve()
        halt = self.argv(
            role,
            [
                "xsdb",
                HERE / "r5_bind_halted.tcl",
                self.jtag_url(),
                role.jtag,
                role.r5_targets[1],
                go,
                60,
            ],
        )
        if self.dry:
            self.record(
                f"DRY (background) [{role.name}@{role.host_name}] {shlex.join(halt)}"
            )
            self.run(role, bind, privileged=True)
            role.binding = {"port": step["port"], "generation": "DRY"}
        else:
            log_path = self.out / f"{name}-bind-halt.log"
            self.record(
                f"RUN (background) [{role.name}@{role.host_name}] {shlex.join(halt)}"
            )
            with open(log_path, "w") as log:
                xsdb = subprocess.Popen(
                    halt,
                    stdin=subprocess.DEVNULL,
                    stdout=log,
                    stderr=subprocess.STDOUT,
                    start_new_session=True,
                )
            for _ in range(300):
                if "R5_BIND_HALTED" in log_path.read_text() or xsdb.poll() is not None:
                    break
                time.sleep(0.1)
            rc, out = 1, ""
            if "R5_BIND_HALTED" in log_path.read_text():
                p = self.run(role, bind, privileged=True, capture=True, check=False)
                rc, out = p.returncode, p.stdout
                self.record(f"bind: {out.strip()}")
            go.with_suffix(".tmp").write_text(f"{rc}\n")
            go.with_suffix(".tmp").rename(go)
            xsdb.wait(timeout=90)
            text = log_path.read_text()
            if "R5_BIND_HALTED" not in text or "R5_BIND_RESUMED 0" not in text:
                raise Stop(
                    f"{name}: Cortex-R5 #0 was not halted and resumed ({log_path.name})"
                )
            f = fields(out)
            if rc != 0 or f.get("result") != "0" or "binding_generation" not in f:
                raise Stop(f"{name}: bind failed: {out.strip()}")
            role.binding = {"port": step["port"], "generation": f["binding_generation"]}
        route = step.get("route")
        if route:
            role.route = route["teardown"]
            self.run(role, route["configure"], privileged=True, timeout=120)
        self.health(role, name)
        self.qdma(role, name, bar0=not role.driver_loaded)
        self.step(name, "ran", binding_generation=role.binding["generation"])

    def unbind_core(self, role, timeout):
        if role.route:
            teardown, role.route = role.route, None
            self.run(role, teardown, privileged=True, timeout=120)
        binding = role.binding
        if not binding:
            return None

        def control(operation):
            extra = {"port": binding["port"]}
            if operation != "binding":
                extra["binding_generation"] = binding["generation"]
            return self.control(role, operation, **extra)

        if self.dry:
            for operation in ("quiesce", "binding", "unbind", "binding"):
                control(operation)
            attempts = None
        else:
            attempts = quiesce_and_unbind(control, timeout)
        role.binding = None
        return attempts

    def unbind_step(self, step):
        role = self.ensure(step["image"])
        name = step["name"]
        attempts = self.unbind_core(role, step["timeout"])
        self.health(role, name)
        self.qdma(role, name, bar0=not role.driver_loaded)
        self.step(name, "ran", unbind_attempts=attempts)

    def host_step(self, step):
        """A program of the test on the board's host; it writes the step's output files."""
        role = self.ensure(step["image"])
        name = step["name"]
        if role.host:
            raise Stop(f"{name}: host steps run on the board's own host")
        self.run(
            role,
            [*step["command"], self.path(role, name)],
            privileged=True,
            timeout=step["timeout"],
        )
        self.health(role, name)
        self.qdma(role, name, bar0=not role.driver_loaded)
        self.step(name, "ran")

    def unload(self, role):
        self.run(role, ["unload-driver", *self.board_args(role)], tool_dry_run=True)
        role.driver_loaded = False
        self.health(role, "unload")
        self.qdma(role, f"{role.image}-after-unload", bar0=True)

    def reconfigure(self, role, region, app):
        if role.current.get(region) == app:
            return None
        pdi = self.plan["partials"][role.image][str(region)][app]
        t0 = time.time_ns()
        self.run(
            role,
            ["reconfigure-app", "--device", "0", "--vfpga", region, pdi],
            privileged=True,
            timeout=120,
        )
        t1 = time.time_ns()
        role.current[region] = app
        self.health(role, f"reconfigure-{region}-{app}")
        return t0, t1

    def mixed(
        self, role, manifest, output=None, setup=True, setup_only=False, mode=None
    ):
        cmd = [
            "qshell",
            "mixed-replay",
            "--manifest",
            self.plan_dir / manifest,
            "--packed-return",
        ]
        if setup:
            cmd.append("--setup")
        if mode:
            cmd += ["--mode", mode]
        if setup_only:
            cmd.append("--setup-only")
        else:
            cmd += ["--output", self.path(role, output)]
        return cmd

    # ---------------------------------------------------------------- steps
    def slot_step(self, step):
        role = self.ensure(step["image"])
        name = step["name"]
        for region, app in enumerate(step["slots"]):
            self.reconfigure(role, region, app)
        if step["kind"] == "place":
            self.run(
                role,
                self.mixed(role, step["manifest"], step["output"]),
                privileged=True,
                timeout=300,
            )
        elif step["kind"] == "swap":
            self.run(
                role,
                self.mixed(role, step["manifest"], step["output"]),
                privileged=True,
                timeout=300,
            )
            # Fresh round IDs: the during batch runs on the routes set up here.
            self.run(
                role,
                self.mixed(role, step["manifest"], setup_only=True),
                privileged=True,
                timeout=120,
            )
            during = self.argv(
                role,
                self.mixed(
                    role, step["during_manifest"], step["during_output"], setup=False
                ),
                privileged=True,
            )
            if self.dry:
                self.record(
                    f"DRY (background) [{role.name}@{role.host_name}] "
                    + shlex.join(during)
                )
                self.reconfigure(role, step["region"], step["application"])
            else:
                self.record(
                    f"RUN (background) [{role.name}@{role.host_name}] "
                    + shlex.join(during)
                )
                start = time.time_ns()
                traffic = subprocess.Popen(during)
                time.sleep(2)
                if traffic.poll() is not None:
                    raise Stop(
                        f"{name}: traffic ended before the reconfiguration started"
                    )
                event_start, event_end = self.reconfigure(
                    role, step["region"], step["application"]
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
                role,
                self.mixed(role, step["after_manifest"], step["after_output"]),
                privileged=True,
                timeout=300,
            )
        elif step["kind"] == "latency":
            if step["setup"] == "mixed":
                self.run(
                    role,
                    self.mixed(
                        role, step["manifest"], setup_only=True, mode=step["mode"]
                    ),
                    privileged=True,
                    timeout=120,
                )
            self.run(
                role,
                [
                    "qshell",
                    "replay",
                    "--payloads",
                    self.plan_dir / step["payloads"],
                    "--output",
                    self.path(role, step["output"]),
                    "--limit",
                    step["records"],
                    "--timeout-ms",
                    "1000",
                    *step["replay"],
                ],
                privileged=True,
                timeout=1800,
            )
        self.health(role, name)
        self.qdma(role, name, bar0=not role.driver_loaded)
        if step["kind"] == "latency":
            self.step(name, "ran", mode=step["mode"], scheduler=step["scheduler"])
        else:
            self.step(name, "ran")

    # ---------------------------------------------------------------- service
    def service_step(self, step):
        """Run a qshelld scenario on the board; record every action's outcome."""
        role = self.ensure(step["image"])
        name = step["name"]
        if self.dry:
            for action in step["actions"]:
                self.record(f"DRY service {name} {json.dumps(action)}")
            self.step(name, "ran")
            return
        state_dir = self.path(role, f"{name}-qshelld")
        self.run(role, ["mkdir", "-p", state_dir], hardware=False)
        state = f"{state_dir}/state.json"
        socket_path = f"/tmp/qshelld-{os.getpid()}-{name}.sock"
        catalog = f"{step['catalog']}/index.json"
        events_path = self.out / step["events"]
        claim = shutil.which("claim") or "claim"
        daemon = {"process": None, "pid": None, "log": None}
        clients = {}
        last_list = None

        def event(entry):
            with open(events_path, "a") as stream:
                stream.write(json.dumps(entry) + "\n")
            self.record(f"SERVICE {json.dumps(entry)}")

        readers = {}

        def readline(process, timeout):
            """The next stdout line of PROCESS, or None at its end or timeout."""
            if process not in readers:
                lines = queue.Queue()

                def pump(stream=process.stdout, lines=lines):
                    for line in stream:
                        lines.put(line.strip())
                    lines.put(None)

                threading.Thread(target=pump, daemon=True).start()
                readers[process] = lines
            try:
                return readers[process].get(timeout=timeout)
            except queue.Empty:
                return None

        def service_list():
            p = self.run(
                role,
                ["qshell", "list", "--socket", socket_path],
                privileged=True,
                capture=True,
                check=False,
                timeout=60,
            )
            try:
                return json.loads(p.stdout.strip().splitlines()[-1])
            except (ValueError, IndexError):
                return None

        def signal_pid(pid, sig):
            self.run(role, ["kill", f"-{sig}", str(pid)], privileged=True, check=False)

        def start(mode):
            state_file = state
            if mode == "foreign-state":
                # The recorded state with another shell's identity.
                recorded = json.loads(
                    self.run(
                        role,
                        ["cat", state],
                        privileged=True,
                        hardware=False,
                        capture=True,
                    ).stdout
                )
                recorded["shell_identity"] = "f" * 64
                state_file = f"{state_dir}/foreign-state.json"
                local = self.out / f"{name}-foreign-state.json"
                local.write_text(json.dumps(recorded))
                if role.host:
                    subprocess.run(
                        ["scp", "-q", str(local), f"{role.host}:{state_file}"],
                        check=True,
                    )
                else:
                    shutil.copy(local, state_file)
            log_path = self.out / f"{name}-qshelld.log"
            log = open(log_path, "a")
            log.write(f"=== start {mode} {now()}\n")
            log.flush()
            cmd = self.argv(
                role,
                [
                    "qshelld",
                    "--catalog",
                    catalog,
                    "--state",
                    state_file,
                    "--socket",
                    socket_path,
                    "--board",
                    role.board,
                    "--claim-command",
                    claim,
                ],
                privileged=True,
            )
            self.record("RUN (background) " + shlex.join(cmd))
            process = subprocess.Popen(
                cmd, stdout=subprocess.PIPE, stderr=log, text=True, bufsize=1
            )
            line = readline(process, 300)
            ready = None
            if line:
                try:
                    ready = json.loads(line)
                except ValueError:
                    ready = None
            if mode == "foreign-state":
                try:
                    code = process.wait(timeout=120)
                except subprocess.TimeoutExpired:
                    signal_pid(ready["pid"] if ready else process.pid, "TERM")
                    code = process.wait(timeout=120)
                log.close()
                lines = log_path.read_text().strip().splitlines()
                return {
                    "exit": code,
                    "ready": ready is not None,
                    "message": lines[-1] if lines else "",
                }
            if not ready or not ready.get("ready"):
                process.kill()
                log.close()
                raise Stop(
                    f"{name}: qshelld did not start: {log_path.read_text()[-2000:]}"
                )
            daemon.update(process=process, pid=ready["pid"], log=log)
            return {"ready": ready}

        def stop(sig):
            signal_pid(daemon["pid"], "KILL" if sig == "kill" else "TERM")
            code = daemon["process"].wait(timeout=120)
            daemon["log"].close()
            daemon.update(process=None, pid=None, log=None)
            # Holding clients see their session close.
            ended = {}
            for client, c in clients.items():
                if c["process"].poll() is None:
                    try:
                        ended[client] = c["process"].wait(timeout=30)
                    except subprocess.TimeoutExpired:
                        signal_pid(c["pid"], "KILL")
                        ended[client] = c["process"].wait(timeout=30)
            clients.clear()
            return {"exit": code, "clients_ended": ended}

        events_path.write_text("")
        try:
            for action in step["actions"]:
                kind = action["kind"]
                entry = {"index": action["index"], "kind": kind}
                if kind == "start":
                    entry.update(mode=action["mode"], before=last_list)
                    entry.update(start(action["mode"]))
                    if action["mode"] != "foreign-state":
                        last_list = service_list()
                        entry["list"] = last_list
                elif kind == "stop":
                    last_list = service_list()
                    entry.update(before=last_list, **stop(action["signal"]))
                elif kind == "request":
                    cmd = [
                        "qshell",
                        "request",
                        "--socket",
                        socket_path,
                        "--family",
                        action["family"],
                        "--distance",
                        action["distance"],
                        "--hold",
                    ]
                    if "payloads" in action:
                        cmd += [
                            "--payloads",
                            self.plan_dir / action["payloads"],
                            "--output",
                            self.path(role, action["output"]),
                        ]
                    full = self.argv(role, cmd, privileged=True)
                    self.record("RUN (background) " + shlex.join(full))
                    process = subprocess.Popen(
                        full, stdout=subprocess.PIPE, stderr=None, text=True, bufsize=1
                    )
                    line = readline(process, 600)
                    handle = json.loads(line) if line else {"ok": False}
                    entry.update(client=action["client"], response=handle)
                    if handle.get("ok"):
                        clients[action["client"]] = {
                            "process": process,
                            "pid": handle["pid"],
                            "capability": handle["route"]["capability"],
                        }
                        if "payloads" in action:
                            done = readline(process, 600)
                            entry["decoded"] = json.loads(done) if done else None
                            if not done:
                                raise Stop(
                                    f"{name}: client {action['client']} did not finish decoding"
                                )
                    else:
                        entry["exit"] = process.wait(timeout=60)
                    entry["list"] = last_list = service_list()
                elif kind in ("crash", "release"):
                    c = clients.pop(action["client"])
                    signal_pid(c["pid"], "KILL" if kind == "crash" else "TERM")
                    entry.update(
                        client=action["client"], exit=c["process"].wait(timeout=60)
                    )
                    # The service notices the closed session on its own.
                    for _ in range(50):
                        last_list = service_list()
                        if last_list and not any(
                            r["capability"] == c["capability"]
                            for r in last_list.get("routes", [])
                        ):
                            break
                        time.sleep(0.1)
                    entry["list"] = last_list
                event(entry)
                self.health(role, f"{name}-{kind}-{action['index']}")
        finally:
            for c in clients.values():
                if c["process"].poll() is None:
                    signal_pid(c["pid"], "KILL")
            if daemon["process"] is not None:
                signal_pid(daemon["pid"], "TERM")
                try:
                    daemon["process"].wait(timeout=120)
                except subprocess.TimeoutExpired:
                    signal_pid(daemon["pid"], "KILL")
        self.qdma(role, name, bar0=False)
        self.step(name, "ran")

    def peer_status(self, role):
        cmd = ["qshell", "peer-status"] + (
            ["--partner"] if role.name == "partner" else []
        )
        p = self.run(role, cmd, privileged=True, capture=True, timeout=30)
        if self.dry:
            return {"link": {"link_up": True}}
        return json.loads(p.stdout.strip().splitlines()[-1])

    def link_step(self, step):
        board, partner = self.ensure_pair(step)
        name = step["name"]
        for _ in range(60):
            if all(self.peer_status(r)["link"]["link_up"] for r in (board, partner)):
                break
            time.sleep(1)
        else:
            raise Stop(f"{name}: the peer link is not up within 60 s")
        start = {r.name: self.peer_status(r) for r in (board, partner)}
        if self.dry:
            self.record(f"DRY sleep {step['soak_seconds']}")
        else:
            time.sleep(step["soak_seconds"])
        end = {r.name: self.peer_status(r) for r in (board, partner)}
        if not self.dry:
            (self.out / step["output"]).write_text(
                json.dumps({r: {"start": start[r], "end": end[r]} for r in start})
                + "\n"
            )
        for r in (board, partner):
            self.health(r, name)
            self.qdma(r, name, bar0=not r.driver_loaded)
        self.step(name, "ran")

    def ensure_pair(self, step):
        # The partner first: if it cannot start, the board is never touched.
        partner = self.ensure(step["images"]["partner"])
        board = self.ensure(step["images"]["board"])
        return board, partner

    def peer_records(self, step, partner_args, rounds, schemas=()):
        """Admit the partner's contexts on the board, run `qshell peer-partner`
        with `partner_args`, retire the contexts; `rounds` per context."""
        board, partner = self.ensure_pair(step)
        name = step["name"]
        admit = [
            "qshell",
            "peer-admit",
            "--contexts",
            step["contexts"],
            "--queue-limit",
            step["window"],
            *schemas,
            "--initial-round",
            self.next_round,
        ]
        if self.next_round == 0:
            admit.append("--reset-epoch")
        self.run(board, admit, privileged=True, timeout=60)
        self.run(
            partner,
            [
                "qshell",
                "peer-partner",
                "--contexts",
                step["contexts"],
                "--window",
                step["window"],
                *partner_args(partner),
                *schemas,
                "--output",
                self.path(partner, step["output"]),
                "--initial-round",
                self.next_round,
                "--timeout-ms",
                "5000",
            ],
            privileged=True,
            timeout=3600,
        )
        self.next_round += rounds
        self.run(
            board,
            ["qshell", "peer-admit", "--contexts", step["contexts"], "--retire"],
            privileged=True,
            timeout=60,
        )
        for r in (board, partner):
            self.health(r, name)
            self.qdma(r, name, bar0=not r.driver_loaded)
        self.step(name, "ran")

    def console_step(self, step):
        """A command on the A72's Linux; its output is copied over the console and checked."""
        role = self.ensure(step["image"])
        name = step["name"]
        text = self.console(
            role,
            console_command(step["command"]),
            step["timeout"],
            f"console-{name}.log",
        )
        if not self.dry:
            (self.out / f"{name}.console-raw.txt").write_text(text)
            status, content = console_transfer(text)
            (self.out / step["transfer"]).write_text(content)
            if status != 0:
                raise Stop(f"{name}: the command exited with {status} on the A72")
            self.run(
                self.local,
                [*step["process"], self.out / step["transfer"], self.out / name],
                hardware=False,
                timeout=1800,
            )
        self.health(role, name)
        self.qdma(role, name, bar0=not role.driver_loaded)
        self.step(name, "ran")

    def decode_step(self, step):
        self.peer_records(
            step,
            lambda partner: [
                "--payloads",
                self.plan_dir / step["payloads"],
                "--limit",
                step["records"],
                "--expected",
                self.plan_dir / step["expected"],
                "--responses",
                self.path(partner, step["responses"]),
                "--response-bytes",
                step["response_bytes"],
            ],
            step["records"],
            schemas=[
                "--syndrome-schema",
                step["syndrome_schema"],
                "--correction-schema",
                step["correction_schema"],
            ],
        )

    def loopback_step(self, step):
        # QShell's loopback decoder (the admit default); the partner sends
        # seeded records of one size and checks every returned record.
        size = step["payload_bytes"]
        self.peer_records(
            step,
            lambda _partner: [
                "--records",
                step["records"],
                "--payload-min",
                size,
                "--payload-max",
                size,
                "--seed",
                step["seed"],
            ],
            step["records"],
        )

    # ---------------------------------------------------------------- run
    def cleanup(self, role):
        errors = []
        # A binding first: route teardown, quiesce, unbind, with the driver still loaded.
        if role.binding or role.route:
            try:
                self.unbind_core(role, 10)
                self.step(f"unbind-{role.name}", "pass")
            except Exception as e:  # noqa: BLE001 - every cleanup step runs
                errors.append(f"{role.name} unbind: {e}")
        try:
            self.stop_hw_server(role)
        except Exception as e:  # noqa: BLE001
            errors.append(f"{role.name} hw_server: {e}")
        if role.driver_loaded:
            try:
                self.unload(role)
            except Exception as e:  # noqa: BLE001 - every cleanup step runs
                errors.append(f"{role.name} unload: {e}")
        elif role.image and not self.plan["images"][role.image].get("driver", True):
            # A driver-less image: the QDMA registers once more at the end.
            try:
                self.qdma(role, f"{role.image}-end", bar0=True)
            except Exception as e:  # noqa: BLE001
                errors.append(f"{role.name} final QDMA gate: {e}")
        if role.apu_hold:
            try:
                self.hold_root_port(role, False)
                role.apu_hold = False
            except Exception as e:  # noqa: BLE001
                errors.append(f"{role.name} root port policy: {e}")
        if role.claimed_here and role.claim_token:
            try:
                self.run(role, ["claim", "release", "--token", role.claim_token])
                self.step(f"release-{role.name}", "pass")
            except Exception as e:  # noqa: BLE001
                errors.append(f"{role.name} release: {e}")
        if role.host and role.remote_dir and not self.dry:
            subprocess.run(
                ["scp", "-q", "-r", f"{role.host}:{role.remote_dir}/.", str(self.out)],
                check=False,
            )
        self.report["roles"].setdefault(role.name, {})["image_left"] = role.image
        return errors

    def execute(self):
        failure = None
        started = []
        try:
            # The partner first, as for every step.
            order = [r for r in ("partner", "board") if r in self.roles]
            for name in order:
                self.resolve(self.roles[name])
            for name in order:
                self.preflight(self.roles[name])
            for name in order:
                started.append(self.roles[name])
                self.claim(self.roles[name])
            for step in self.plan["steps"]:
                if step["kind"] in ("place", "swap", "latency"):
                    self.slot_step(step)
                elif step["kind"] == "service":
                    self.service_step(step)
                elif step["kind"] == "link":
                    self.link_step(step)
                elif step["kind"] == "peer-decode":
                    self.decode_step(step)
                elif step["kind"] == "peer-loopback":
                    self.loopback_step(step)
                elif step["kind"] == "console":
                    self.console_step(step)
                elif step["kind"] == "host":
                    self.host_step(step)
                elif step["kind"] == "firmware":
                    self.firmware_step(step)
                elif step["kind"] == "bind":
                    self.bind_step(step)
                elif step["kind"] == "unbind":
                    self.unbind_step(step)
                else:
                    raise Stop(f"unknown step kind {step['kind']}")
        except Stop as e:
            failure = str(e)
            self.step("stopped", "fail", reason=failure)
        cleanup_errors = []
        for role in reversed(started):
            cleanup_errors += self.cleanup(role)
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
        passed = (
            None
            if self.dry
            else (
                failure is None and not cleanup_errors and bool(check and check["pass"])
            )
        )
        self.report.update(
            finished=now(), stopped=failure, check=check, **{"pass": passed}
        )
        (self.out / "report.json").write_text(json.dumps(self.report, indent=1) + "\n")
        # Latency is reported with the scheduler mode it was measured in.
        for c in (check or {}).get("checks", []):
            if c.get("kind") == "replay":
                service = c.get("latency_ns", {}).get(
                    "service_round_trip_per_record", {}
                )
                host = c.get("latency_ns", {}).get("host_round_trip", {})
                print(
                    f"latency {c['name']}: mode {c.get('mode')} "
                    f"(scheduler {c.get('scheduler')}), service p50 "
                    f"{service.get('p50')} ns p99 {service.get('p99')} ns, host p50 "
                    f"{host.get('p50')} ns"
                    + (
                        f"; vs {c['baseline']} ({c.get('baseline_scheduler')}): "
                        f"{c.get('against_baseline_ns', {}).get('service_round_trip_per_record', {}).get('p50_delta')} ns"
                        if "baseline" in c
                        else ""
                    )
                )
        print(json.dumps({k: self.report[k] for k in ("test", "pass", "stopped")}))
        if failure or cleanup_errors:
            return 1
        return 0 if self.dry or passed else 1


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
    ap.add_argument(
        "--board",
        default=None,
        help="board name of the board role (default: the plan's)",
    )
    ap.add_argument(
        "--host", default=None, help="host of the board role (default: this host)"
    )
    ap.add_argument(
        "--driver",
        default=None,
        help="kernel-matched Coyote driver .ko of the board role (any variant)",
    )
    ap.add_argument("--partner-host", default=None)
    ap.add_argument("--partner-board", default=None)
    ap.add_argument("--partner-driver", default=None)
    ap.add_argument(
        "--partner-bdf", default=None, help="override the partner role's BDF"
    )
    ap.add_argument(
        "--partner-root-port",
        default=None,
        help="override the partner role's root port",
    )
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--out", type=Path, default=None)
    ap.add_argument("--facts", default=os.environ.get("QSHELL_HARDWARE_TEST_FACTS"))
    ap.add_argument("--bdf", default=None, help="override the board role's BDF")
    ap.add_argument(
        "--root-port", default=None, help="override the board role's root port"
    )
    ap.add_argument(
        "--console",
        default=None,
        help="the A72 console UART of the board role (default: from the board facts)",
    )
    ap.add_argument(
        "--jtag-serial",
        default=None,
        help="JTAG cable serial of the board role (default: the board facts' jtagTarget)",
    )
    ap.add_argument(
        "--hw-server-port",
        type=int,
        default=3123,
        help="port of the run's own hw_server for co-processor steps",
    )
    ap.add_argument("--sudo", default="sudo -n")
    args = ap.parse_args(argv)
    plan = json.loads(args.plan.read_text())
    args.board = args.board or plan["board"]
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    args.out = args.out or Path(
        f"{plan['name']}-{stamp}{'-dry' if args.dry_run else ''}"
    )
    args.out.mkdir(parents=True, exist_ok=True)
    return Runner(args, args.plan.resolve()).execute()


if __name__ == "__main__":
    sys.exit(main())
