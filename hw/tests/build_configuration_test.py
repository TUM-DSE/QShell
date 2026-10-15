"""Exercise CMake's public topology/source configuration, not physical legality."""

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
    # Coyote discovers tool paths during configure. This regression must never
    # execute a vendor tool; native project/DFX validation is a separate gate.
    tool_root = root / "configure-tool-stub"
    (tool_root / "bin").mkdir(parents=True)
    tool = tool_root / "bin/vivado"
    tool.write_text(
        "#!/usr/bin/env bash\necho 'Unexpected vendor execution in configuration-only test' >&2\nexit 99\n"
    )
    tool.chmod(0o755)
    # Configuration-only input. No candidate geometry or native DFX claim.
    floorplan = root / "configuration-only.xdc"
    floorplan.write_text("# Geometry is qualified separately by native DFX checks.\n")
    cases = [
        ("default", [], True, 1, 0),
        (
            "three",
            ["-DN_REGIONS=3", f"-DQSHELL_APPLICATION_FLOORPLAN={floorplan}"],
            True,
            3,
            0,
        ),
        (
            "registered-output",
            [
                "-DN_REGIONS=3",
                f"-DQSHELL_APPLICATION_FLOORPLAN={floorplan}",
                "-DEN_USER_HOST_OUTPUT_REG=ON",
            ],
            True,
            3,
            1,
        ),
        (
            "debug-reset-copies",
            [
                "-DN_REGIONS=3",
                f"-DQSHELL_APPLICATION_FLOORPLAN={floorplan}",
                "-DEN_DEBUG_RESET_COPIES=ON",
            ],
            True,
            3,
            0,
        ),
        (
            "static-debug-reset-copies",
            [
                "-DN_REGIONS=3",
                f"-DQSHELL_APPLICATION_FLOORPLAN={floorplan}",
                "-DEN_DEBUG_RESET_COPIES=ON",
                "-DBUILD_STATIC=1",
                "-DBUILD_SHELL=0",
                "-DQSHELL_STATIC_ONLY_BUILD=ON",
            ],
            True,
            3,
            0,
        ),
        (
            "single-region-reset-copies",
            ["-DEN_DEBUG_RESET_COPIES=ON"],
            False,
            None,
            None,
        ),
        ("missing-layout", ["-DN_REGIONS=3"], False, None, None),
        (
            "empty-last-region",
            [
                "-DN_REGIONS=3",
                f"-DQSHELL_APPLICATION_FLOORPLAN={floorplan}",
                "-DQSHELL_APPLICATION_SOURCE_DIRS_2=",
            ],
            False,
            None,
            None,
        ),
    ]
    for name, flags, success, count, registered_output in cases:
        build = root / name
        command = [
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
        ]
        result = subprocess.run(
            command,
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
            # Downstream applications consume this exported topology contract.
            script = root / f"{name}-consume.cmake"
            reset_copies = int("-DEN_DEBUG_RESET_COPIES=ON" in flags)
            script.write_text(
                f'include("{build / "export.cmake"}")\n'
                f"if(NOT N_REGIONS EQUAL {count})\n"
                'message(FATAL_ERROR "Exported region count mismatch")\nendif()\n'
                f"if(NOT DEFINED EN_USER_HOST_OUTPUT_REG OR NOT EN_USER_HOST_OUTPUT_REG EQUAL {registered_output})\n"
                'message(FATAL_ERROR "Exported host-output register setting mismatch")\nendif()\n'
                f"if(NOT DEFINED EN_DEBUG_RESET_COPIES OR NOT EN_DEBUG_RESET_COPIES EQUAL {reset_copies})\n"
                'message(FATAL_ERROR "Exported debug reset copies setting mismatch")\nendif()\n'
            )
            subprocess.run(
                ["cmake", "-P", str(script)], env=env, check=True, timeout=30
            )
        print(f"PASS {name}")
