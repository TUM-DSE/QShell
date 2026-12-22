import json
from pathlib import Path

import capacity_model
import tables
import workload_model as wm

ARTIFACT = Path(__file__).resolve().parents[2]


def test_retain_all_queue_serializes_one_service():
    rows = wm.replay_retain_all([750] * 2, qubits=2, services=1, periods=1)
    assert [r["completion_ns"] for r in rows] == [3000, 6000]


def test_retain_all_queue_uses_all_services():
    rows = wm.replay_retain_all([750] * 2, qubits=2, services=2, periods=1)
    assert [r["completion_ns"] for r in rows] == [3000, 3000]


def test_waiting_shot_expires_after_nine_microseconds():
    # One service, three qubits, 4.5 us per shot: the third shot would start at
    # 9 us (allowed, exactly at the limit); a fourth would start later and drop.
    rows = wm.replay_with_expiry([1125] * 4, qubits=4, services=1)
    assert [r["dropped"] for r in sorted(rows, key=lambda r: r["start_ns"] or 1e9)].count(True) == 1
    started = sorted(r["start_ns"] for r in rows if not r["dropped"])
    assert started == [0, 4500, 9000]


def test_dropped_shot_keeps_raw_parity():
    rows = [dict(sample=0, dropped=True), dict(sample=1, dropped=False)]
    result = wm.score(rows, measured=[1, 1], corrections=[1, 1])
    assert result["logical_failures"] == 1 and result["drops"] == 1


def test_ideal_policy_never_drops():
    rows = wm.replay_with_expiry([10_000] * 64, qubits=64, services=1, ideal=True)
    assert not any(r["dropped"] for r in rows)


def test_reports_reproduce_capacity_inputs_and_table2():
    derived = tables.compute(ARTIFACT / "inspection" / "implementation-reports")
    inputs = json.loads((ARTIFACT / "reference" / "capacity_inputs.json").read_text())
    assert tables.check_capacity_inputs(derived["capacity_inputs_from_reports"], inputs) == []
    paper = json.loads((ARTIFACT / "reference" / "paper_tables.json").read_text())
    assert set(derived["table2_percent"]) == set(paper["table2_percent"])
    # Rows the paper took from these reports. The other rows had no report behind them.
    for name in ("U280 resident shell", "V80 Helios d9", "V80 MicroBlossom d9"):
        assert derived["table2_percent"][name] == paper["table2_percent"][name]


def test_capacity_model_on_paper_queueing_result():
    inputs = json.loads((ARTIFACT / "reference" / "capacity_inputs.json").read_text())
    queueing = json.loads((ARTIFACT / "reference" / "figure9.json").read_text())
    queueing["p"] = 0.005
    result = capacity_model.model(inputs, queueing)
    assert round(result["single"]["QShell (Helios)"]["x"][-1], 1) == 50.9
    assert round(result["single"]["QShell (MicroBlossom)"]["x"][-1], 1) == 66.4
    assert result["streams"] == {"static": 16, "slots": 160, "timesharing_near_overload": 192}
    assert result["mixed"]["Fixed slots"][-1] == 8
    assert result["mixed"]["Ideal packing"][-1] == 10
