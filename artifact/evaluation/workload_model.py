"""Workload models behind Figs. 8 and 9 of the paper.

Both models replay the same RTL results: each nine-round d=9 memory shot has the
Helios kernel cycle counter and the correction produced by the Verilator model.
Service time is counter x 4 ns (250 MHz). Transfer, initialization and readout
are assumed negligible or overlapped for every policy (App. D).

Fig. 8 (logical error rate under load): one shot per logical qubit arrives every
9 us. Each qubit has an unlimited input queue and a fixed service (qubit modulo
services). A service selects queued shots in round robin, one at a time, without
preemption. Waiting shots expire 9 us after arrival; a shot may start exactly at
the limit. Dropped shots receive no correction and stay in the LER denominator.

Fig. 9 (latency and backlog): same arrivals for 100 periods (900 us), unlimited
queues, no expiry. p99 is nearest-rank over all jobs including the drain tail;
backlog counts jobs that complete after 900 us.
"""

from __future__ import annotations

from collections import deque
import hashlib
import heapq
import json
import math

PERIOD_NS = 9000
CLOCK_NS = 4

# Logical-qubit counts of Fig. 8b and Fig. 9.
FIG8_QUBITS = (1, 2, 4, 8, 16, 24, 32, 48, 64, 96, 128, 160, 192, 224, 256)
FIG8_TOP_QUBITS = 64
FIG9_QUBITS = (1, 2, 4, 5, 6, 8, 16, 32, 48, 64, 96, 128, 160, 192, 224, 256)
FIG9_PERIODS = 100
LOAD_P = "0.005"


def stream_of(sample: int, qubits: int) -> int:
    """Rotating qubit order within each synchronous burst."""
    return (sample % qubits + sample // qubits) % qubits


def replay_with_expiry(counters: list[int], qubits: int, services: int, *,
                       ideal: bool = False) -> list[dict]:
    """Fig. 8 model: bursts of one shot per qubit, 9 us waiting expiry."""
    if not counters or qubits < 1 or services < 1:
        raise ValueError("positive workload and service counts required")
    free = [0] * services
    cursor = [0] * services
    rows = []
    for offset in range(0, len(counters), qubits):
        burst = offset // qubits
        arrival = burst * PERIOD_NS
        pending = [{} for _ in range(services)]
        for i in range(offset, min(offset + qubits, len(counters))):
            stream = (i % qubits + burst) % qubits
            row = dict(sample=i, stream=stream, arrival_ns=arrival, instance=None,
                       start_ns=None, completion_ns=None, dropped=True)
            rows.append(row)
            pending[stream % services][stream] = row
        for core, waiting in enumerate(pending):
            for stream in sorted(waiting, key=lambda s: (s - cursor[core]) % qubits):
                start = arrival if ideal else max(arrival, free[core])
                if start > arrival + PERIOD_NS:
                    break
                counter = counters[waiting[stream]["sample"]]
                if type(counter) is not int or counter <= 0:
                    raise ValueError("positive kernel counter required")
                end = start + (0 if ideal else CLOCK_NS * counter)
                waiting[stream].update(instance=core, start_ns=start,
                                       completion_ns=end, dropped=False)
                free[core] = end
                cursor[core] = (stream + 1) % qubits
    return rows


def score(rows: list[dict], measured: list[int], corrections: list[int]) -> dict:
    """Final-outcome scoring: raw logical parity XOR applied correction."""
    n = len(rows)
    if sorted(r["sample"] for r in rows) != list(range(n)) or len(measured) != n \
            or len(corrections) != n:
        raise ValueError("require one outcome per shot")
    failures = drops = 0
    for r in rows:
        applied = 0 if r["dropped"] else corrections[r["sample"]]
        failures += (measured[r["sample"]] ^ applied) != 0
        drops += r["dropped"]
    return {"shots": n, "logical_failures": failures, "ler_per_shot": failures / n,
            "drops": drops}


def workload_hash(rows: list[dict]) -> str:
    return hashlib.sha256(json.dumps(
        [[r["sample"], r["stream"], r["arrival_ns"]] for r in rows]).encode()).hexdigest()


def figure8(points: dict[str, dict], services: int) -> dict:
    """points[p] = {"counters", "measured", "corrections"}; returns top/bottom rows."""
    policies = {"Static": 1, "QShell": services, "Ideal capacity": 1}
    top, bottom = [], []
    for p, data in points.items():
        qubit_counts = FIG8_QUBITS if p == LOAD_P else (FIG8_TOP_QUBITS,)
        for qubits in qubit_counts:
            rows = []
            for policy, count in policies.items():
                replay = replay_with_expiry(data["counters"], qubits, count,
                                            ideal=policy == "Ideal capacity")
                result = score(replay, data["measured"], data["corrections"])
                result.update(policy=policy, patches=qubits, servers=count, p=float(p),
                              workload_sha256=workload_hash(replay))
                rows.append(result)
            if len({r["workload_sha256"] for r in rows}) != 1:
                raise ValueError("policies must replay the same workload")
            if qubits == FIG8_TOP_QUBITS:
                top.extend(rows)
            if p == LOAD_P:
                bottom.extend(rows)
    return {"schema": "qshell.artifact.figure8/1", "top": top, "bottom": bottom,
            "services": policies}


def replay_retain_all(counters: list[int], qubits: int, services: int,
                      periods: int = FIG9_PERIODS) -> list[dict]:
    """Fig. 9 model: unlimited queues, no expiry, drain all work."""
    n = qubits * periods
    if len(counters) < n:
        raise ValueError(f"Fig. 9 needs {n} shots for {qubits} qubits, have {len(counters)}")
    rows = [dict(sample=i, stream=stream_of(i, qubits), arrival_ns=i // qubits * PERIOD_NS)
            for i in range(n)]
    queues = [deque() for _ in range(qubits)]
    cursor = [0] * services
    busy = [False] * services
    events: list[tuple[int, int]] = []
    next_i = 0
    t = 0
    while next_i < n or events or any(queues):
        while events and events[0][0] <= t:
            _, s = heapq.heappop(events)
            busy[s] = False
        while next_i < n and rows[next_i]["arrival_ns"] == t:
            queues[rows[next_i]["stream"]].append(next_i)
            next_i += 1
        for s in range(services):
            if busy[s]:
                continue
            bound = [q for q in range(qubits) if q % services == s and queues[q]]
            if not bound:
                continue
            q = min(bound, key=lambda q: (q - cursor[s]) % qubits)
            i = queues[q].popleft()
            service = counters[i] * CLOCK_NS
            rows[i].update(instance=s, start_ns=t, completion_ns=t + service)
            cursor[s] = (q + 1) % qubits
            busy[s] = True
            heapq.heappush(events, (t + service, s))
        future = ([rows[next_i]["arrival_ns"]] if next_i < n else []) + \
                 ([events[0][0]] if events else [])
        if not future:
            break
        t = min(future)
    return rows


def figure9(counters: list[int], services: int, qubit_counts=FIG9_QUBITS) -> dict:
    horizon = FIG9_PERIODS * PERIOD_NS
    result = []
    for qubits in qubit_counts:
        for policy, count in (("Static", 1), ("QShell", services)):
            rows = replay_retain_all(counters, qubits, count)
            latency = sorted(r["completion_ns"] - r["arrival_ns"] for r in rows)
            result.append(dict(
                policy=policy, patches=qubits, servers=count, offered_jobs=len(rows),
                p99_latency_ns=latency[math.ceil(.99 * len(latency)) - 1],
                unfinished_jobs=sum(r["completion_ns"] > horizon for r in rows),
                last_completion_ns=max(r["completion_ns"] for r in rows),
                workload_sha256=workload_hash(rows)))
    return {"schema": "qshell.artifact.figure9/1", "p": float(LOAD_P),
            "arrival_horizon_ns": horizon, "rows": result}
