"""Resource numbers of Table 2, the 1.8 pp space overhead and the capacity inputs,
recomputed from the shipped Vivado implementation reports (inspection/implementation-reports).

The reports come from routed images; regenerating them requires Vivado and is
not part of the artifact. This module only parses them.
"""

from __future__ import annotations

from pathlib import Path

V80 = {"lut": 2574208, "ff": 5148416, "bram_tiles": 3741}
U280 = {"lut": 1302800, "ff": 2607360, "bram_tiles": 2016}  # report denominators


def hierarchy(path: Path, instance: str) -> dict[str, float]:
    header = None
    for line in path.read_text().splitlines():
        parts = [s.strip() for s in line.split("|")][1:-1]
        if parts and parts[0] == "Instance":
            header = parts
        if parts and header and parts[0] == instance:
            row = dict(zip(header, parts))
            return {"lut": float(row["Total LUTs"]), "ff": float(row["FFs"]),
                    "bram_tiles": float(row["RAMB36"]) + .5 * float(row["RAMB18"])}
    raise ValueError(f"{instance} not in {path}")


def utilization(path: Path) -> dict[str, float]:
    names = {"CLB LUTs": "lut", "CLB Registers": "ff", "Block RAM Tile": "bram_tiles"}
    values = {}
    for line in path.read_text().splitlines():
        parts = [s.strip() for s in line.split("|")][1:-1]
        if len(parts) >= 6 and parts[0].rstrip("*") in names:
            key = names[parts[0].rstrip("*")]
            values.setdefault(key, float(parts[1]))
    return values


def percent(values: dict[str, float], capacity: dict[str, float]) -> list[float]:
    return [round(100 * values[k] / capacity[k], 2) for k in ("lut", "ff", "bram_tiles")]


def bram18(values: dict[str, float]) -> int:
    return int(round(2 * values["bram_tiles"]))


def vector(values: dict[str, float]) -> list[int]:
    return [int(values["lut"]), int(values["ff"]), bram18(values)]


def compute(reports: Path) -> dict:
    helios = reports / "v80-helios-d9"
    micro = reports / "v80-microblossom-d9"
    u280 = reports / "u280-shell"

    h_total = hierarchy(helios / "hierarchy.rpt", "cyt_top")
    h_app = hierarchy(helios / "hierarchy.rpt", "inst_user_wrapper_0")
    h_resident = hierarchy(helios / "hierarchy.rpt", "inst_external_dynamic_service")
    h_adapter = hierarchy(helios / "hierarchy.rpt", "(inst_helios_qshell_link)")
    m_total = hierarchy(micro / "hierarchy.rpt", "cyt_top")
    m_app = hierarchy(micro / "hierarchy.rpt", "inst_user_wrapper_0")
    m_resident = hierarchy(micro / "hierarchy.rpt", "inst_external_dynamic_service")
    m_wrapped = hierarchy(micro / "hierarchy.rpt", "inst_microblossom_qshell_application")
    m_core = hierarchy(micro / "hierarchy.rpt", "inst_core")
    m_adapter = {k: m_wrapped[k] - m_core[k] for k in m_wrapped}

    if utilization(helios / "utilization.rpt") != h_total or \
            utilization(micro / "utilization.rpt") != m_total:
        raise ValueError("utilization and hierarchy reports disagree")

    shared = {k: h_total[k] - h_app[k] for k in h_total}
    common_static = {k: shared[k] - h_resident[k] for k in shared}
    native_helios = {k: h_app[k] - h_adapter[k] for k in h_app}
    overhead = {
        "Helios d9": {k: h_resident[k] + h_adapter[k] for k in h_total},
        "MicroBlossom d9": {k: m_resident[k] + m_adapter[k] for k in m_total},
    }
    u280_resident = hierarchy(u280 / "hierarchy.rpt", "inst_external_dynamic_service")
    v80_resident = hierarchy(reports / "v80-shell" / "hierarchy.rpt", "inst_external_dynamic_service")
    # The d3 rows are complete routed designs, like the d9 rows: shell, resident QShell and
    # one decoder service.
    full = {name: utilization(reports / name / "utilization.rpt")
            for name in ("v80-helios-d3", "v80-microblossom-d3",
                         "u280-helios-d3", "u280-microblossom-d3")}
    return {
        "table2_percent": {
            "U280 resident shell": percent(u280_resident, U280),
            "U280 Helios d3": percent(full["u280-helios-d3"], U280),
            "U280 MicroBlossom d3": percent(full["u280-microblossom-d3"], U280),
            "V80 resident shell": percent(v80_resident, V80),
            "V80 Helios d3": percent(full["v80-helios-d3"], V80),
            "V80 MicroBlossom d3": percent(full["v80-microblossom-d3"], V80),
            "V80 Helios d9": percent(h_total, V80),
            "V80 MicroBlossom d9": percent(m_total, V80),
        },
        "space_overhead": {
            name: {"lut": v["lut"], "ff": v["ff"], "bram_tiles": v["bram_tiles"],
                   "lut_pp": round(100 * v["lut"] / V80["lut"], 3)}
            for name, v in overhead.items()
        },
        "capacity_inputs_from_reports": {
            "shared_qshell": vector(shared),
            "common_static": vector(common_static),
            "native_helios_d9": vector(native_helios),
            "applications": {"Helios d9": vector(h_app), "MicroBlossom d9": vector(m_app)},
        },
    }


def matches_paper(values: list[float], paper: list[float], decimals: int) -> bool:
    """A Table 2 row matches when it rounds to the paper's printed values."""
    return [round(v, decimals) for v in values] == [round(v, decimals) for v in paper]


def check_capacity_inputs(derived: dict, inputs: dict) -> list[str]:
    """Report every capacity input that differs from the shipped reports."""
    problems = []
    for key in ("shared_qshell", "common_static", "native_helios_d9"):
        if derived[key] != inputs[key]:
            problems.append(f"{key}: reports {derived[key]} != inputs {inputs[key]}")
    for name, value in derived["applications"].items():
        if value != inputs["applications"][name]:
            problems.append(f"{name}: reports {value} != inputs {inputs['applications'][name]}")
    return problems
