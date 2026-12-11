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
    ]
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
            if name in {"default", "packed-host-return"}:
                base_tcl = (build / "base.tcl").read_text()
                expected_top = (
                    "qshell_dynamic_service_packed"
                    if name == "packed-host-return"
                    else "qshell_dynamic_service"
                )
                if (
                    f"set cfg(external_dynamic_service_top) {expected_top}"
                    not in base_tcl
                ):
                    raise SystemExit(
                        f"{name} image selected an unexpected resident service top"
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
