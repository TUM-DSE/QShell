"""Exercise the exported CMake region contract without executing vendor tools."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

hw_source, coyote_source, output = map(Path, sys.argv[1:])
output.mkdir(parents=True, exist_ok=True)
env = dict(os.environ, COYOTE_ROOT=str(coyote_source))
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    source = root / "source"
    shutil.copytree(hw_source, source)
    tool_root = root / "configure-tool-stub"
    (tool_root / "bin").mkdir(parents=True)
    tool = tool_root / "bin/vivado"
    tool.write_text(
        "#!/usr/bin/env bash\necho 'Unexpected vendor execution' >&2\nexit 99\n"
    )
    tool.chmod(0o755)
    floorplan = root / "configuration-only.xdc"
    floorplan.write_text("# Device geometry is qualified by native DFX checks.\n")
    cases = [
        ("default", [], True, 1),
        (
            "packed-host-return",
            ["-DQSHELL_PACKED_HOST_RETURN=ON"],
            True,
            1,
        ),
        (
            "slot-trace-fifo",
            ["-DQSHELL_SLOT_TRACE_FIFO=ON"],
            True,
            1,
        ),
        (
            "packed-slot-trace-fifo",
            ["-DQSHELL_PACKED_HOST_RETURN=ON", "-DQSHELL_SLOT_TRACE_FIFO=ON"],
            True,
            1,
        ),
    ]
    identity = "0123456789abcdef" * 4
    cases.extend(
        [
            ("shell-identity", [f"-DQSHELL_SHELL_IDENTITY={identity}"], True, 1),
            ("short-shell-identity", ["-DQSHELL_SHELL_IDENTITY=0123"], False, None),
            (
                "upper-shell-identity",
                [f"-DQSHELL_SHELL_IDENTITY={identity.upper()}"],
                False,
                None,
            ),
        ]
    )
    cases.extend(
        (
            f"regions-{count}",
            [f"-DN_REGIONS={count}", f"-DFPLAN_PATH={floorplan}"],
            True,
            count,
        )
        for count in (2, 3, 5)
    )
    cases.extend(
        [
            ("missing-layout", ["-DN_REGIONS=3"], False, None),
            (
                "empty-region",
                [
                    "-DN_REGIONS=3",
                    f"-DFPLAN_PATH={floorplan}",
                    "-DQSHELL_APPLICATION_SOURCE_DIRS_2=",
                ],
                False,
                None,
            ),
            (
                "coprocessor-regions",
                [
                    "-DN_REGIONS=3",
                    f"-DFPLAN_PATH={floorplan}",
                    "-DN_COPROCESSOR_PORTS=1",
                ],
                False,
                None,
            ),
        ]
    )
    for name, flags, success, count in cases:
        build = root / name
        result = subprocess.run(
            [
                "cmake",
                "-S",
                str(source),
                "-B",
                str(build),
                "-G",
                "Ninja",
                "-DFDEV_NAME=v80",
                "-DBUILD_SHELL=1",
                "-DBUILD_STATIC=0",
                "-DBUILD_APP=0",
                f"-DVIVADO_ROOT_DIR={tool_root}",
                *flags,
            ],
            env=env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=120,
        )
        (output / f"{name}.log").write_text(result.stdout)
        if (result.returncode == 0) != success:
            raise SystemExit(
                f"Unexpected configuration result for {name}:\n{result.stdout}"
            )
        if success:
            if name in {
                "default",
                "packed-host-return",
                "slot-trace-fifo",
                "packed-slot-trace-fifo",
            }:
                base_tcl = (build / "base.tcl").read_text()
                expected_top = {
                    "default": "qshell_dynamic_service",
                    "packed-host-return": "qshell_dynamic_service_packed",
                    "slot-trace-fifo": "qshell_dynamic_service_fifo",
                    "packed-slot-trace-fifo": "qshell_dynamic_service_packed_fifo",
                }[name]
                if (
                    f"set cfg(external_dynamic_service_top) {expected_top}"
                    not in base_tcl
                ):
                    raise SystemExit(
                        f"{name} image selected an unexpected resident service top"
                    )
                generated_tcl = "\n".join(
                    path.read_text(errors="replace")
                    for path in build.rglob("*.tcl")
                    if path.is_file()
                )
                trace_expected = name in {
                    "slot-trace-fifo",
                    "packed-slot-trace-fifo",
                }
                for trace_source in (
                    "qshell_slot_boundary_trace.sv",
                    "qshell_slot_boundary_trace_fifo.sv",
                ):
                    if (trace_source in generated_tcl) != trace_expected:
                        raise SystemExit(
                            f"{name} image has unexpected {trace_source} inventory"
                        )
            # The shell project defines the identity for the control target
            # through the service's initialization script.
            generated = "\n".join(
                path.read_text(errors="replace")
                for path in build.rglob("*.tcl")
                if path.is_file()
            )
            define = f"QSHELL_SHELL_IDENTITY={identity}"
            if (define in generated) != (name == "shell-identity"):
                raise SystemExit(
                    f"{name} image has an unexpected shell identity define"
                )
            script = root / f"{name}-consume.cmake"
            script.write_text(
                f'include("{build / "export.cmake"}")\n'
                f"if(NOT N_REGIONS EQUAL {count})\n"
                'message(FATAL_ERROR "Exported region count mismatch")\nendif()\n'
                f'if(NOT FPLAN_PATH STREQUAL "{floorplan}" AND {count} GREATER 1)\n'
                'message(FATAL_ERROR "Consumer floorplan was replaced")\nendif()\n'
            )
            subprocess.run(
                ["cmake", "-P", str(script)], env=env, check=True, timeout=30
            )
        print(f"PASS {name}")
