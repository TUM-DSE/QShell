"""Timing verdicts of an example's images and the example's summary.

Usage: example_summary.py <out> <name>

Runs timing_verdict.py on every image linked under <out>/images, writes each
verdict to <out>/timing/<image>.json and the summary to <out>/timing.json, and
exits non-zero when an image misses 333 MHz.
"""

import json
import subprocess
import sys
from pathlib import Path

out, name = Path(sys.argv[1]), sys.argv[2]
verdict = Path(__file__).with_name("timing_verdict.py")
(out / "timing").mkdir(exist_ok=True)
for image in sorted((out / "images").iterdir()):
    report = out / "timing" / f"{image.name}.json"
    subprocess.run(
        [sys.executable, "-I", verdict, image.resolve(), "--json", report],
        stdout=subprocess.DEVNULL,
        check=False,
    )


def clock(values, keys):
    return None if values is None else {key: values[key] for key in keys}


images = {}
for path in sorted((out / "timing").glob("*.json")):
    v = json.loads(path.read_text())
    images[path.stem] = {
        "package": v["package"],
        "pass": v["pass"],
        "error": v.get("error"),
        "reports": [
            {
                "report": r["report"],
                "pass": r["pass"],
                "clock_333": clock(
                    r["clock_333"], ("wns", "setup_failing", "whs", "hold_failing")
                ),
                "clock_250": clock(r["clock_250"], ("wns", "tns", "setup_failing")),
                "reasons": r["reasons"],
                "reported": r["reported"],
            }
            for r in v["reports"]
        ],
    }
summary = {
    "example": name,
    "pass": all(i["pass"] for i in images.values()),
    "images": images,
}
(out / "timing.json").write_text(json.dumps(summary, indent=1) + "\n")
print(json.dumps(summary, indent=1))
sys.exit(0 if summary["pass"] else 1)
