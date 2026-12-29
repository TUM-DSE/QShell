"""Stim circuit for a Z⊗Z lattice-surgery measurement between two rotated surface-code patches.

Layout (distance d, rows top to bottom):

    rows 0 .. d-1        patch A
    row  d               bridge (only used while merged)
    rows d+1 .. 2d       patch B

Every patch has X-type top/bottom boundaries and Z-type left/right boundaries, so its Z logical
is a row of Z operators. Merging A and B through the bridge row along their X-type boundaries
forms one (2d+1) x d patch in which Z_A Z_B is the product of the new seam Z plaquettes. The
bridge data qubits start in |+> and are measured in the X basis at the split.

Program: ``pre`` memory rounds, ``merge`` merged rounds, split, ``post`` memory rounds and a
transversal Z readout of both patches. Both patches start in |0>, so the Z⊗Z outcome and both
patch Z logicals are deterministic in the noiseless circuit. Observables:

    0  Z_A Z_B lattice-surgery outcome (product of the seam Z plaquettes in the first merged round)
    1  Z_A at the final readout
    2  Z_B at the final readout
"""

from __future__ import annotations

from dataclasses import dataclass

import stim

TL, TR, BL, BR = (0, 0), (0, 1), (1, 0), (1, 1)
# Hook-avoiding orders. The last two CNOTs of an X plaquette touch a horizontal pair, so its X
# hook lies along the Z logical (a row); those of a Z plaquette touch a vertical pair, so its Z
# hook lies along the X logical (a column).
ORDER = {"X": (TL, TR, BL, BR), "Z": (TL, BL, TR, BR)}


@dataclass(frozen=True)
class Plaquette:
    r: int  # top-left data row of the 2x2 cell (may be -1)
    c: int
    kind: str  # "X" or "Z"
    data: tuple[
        tuple[int, int] | None, ...
    ]  # per CNOT layer, None when the corner is missing

    @property
    def key(self) -> tuple[int, int]:
        return (self.r, self.c)

    @property
    def support(self) -> frozenset[tuple[int, int]]:
        return frozenset(q for q in self.data if q is not None)


def plaquette_kind(r: int, c: int) -> str:
    return "X" if (r + c) % 2 == 0 else "Z"


def patch_plaquettes(
    row0: int, rows: int, cols: int
) -> dict[tuple[int, int], Plaquette]:
    """Rotated surface code on data rows row0..row0+rows-1, columns 0..cols-1."""
    out = {}
    for r in range(row0 - 1, row0 + rows):
        for c in range(-1, cols):
            kind = plaquette_kind(r, c)
            corners = [
                (r + dr, c + dc)
                if row0 <= r + dr < row0 + rows and 0 <= c + dc < cols
                else None
                for dr, dc in ORDER[kind]
            ]
            weight = sum(q is not None for q in corners)
            if weight < 2:
                continue
            if weight == 2:
                top_bottom = r in (row0 - 1, row0 + rows - 1)
                # X-type boundaries on top/bottom, Z-type on left/right.
                if top_bottom and kind != "X" or not top_bottom and kind != "Z":
                    continue
            out[(r, c)] = Plaquette(r, c, kind, tuple(corners))
    return out


@dataclass(frozen=True)
class Program:
    distance: int = 3
    pre: int = 3
    merge: int = 3
    post: int = 3

    @property
    def bridge_row(self) -> int:
        return self.distance

    def data_qubits(self) -> list[tuple[int, int]]:
        d = self.distance
        return [(r, c) for r in range(2 * d + 1) for c in range(d)]

    def separate(self) -> dict[tuple[int, int], Plaquette]:
        d = self.distance
        a = patch_plaquettes(0, d, d)
        b = patch_plaquettes(d + 1, d, d)
        if set(a) & set(b):
            raise AssertionError("patch plaquettes overlap")
        return {**a, **b}

    def merged(self) -> dict[tuple[int, int], Plaquette]:
        return patch_plaquettes(0, 2 * self.distance + 1, self.distance)


def build(program: Program) -> tuple[stim.Circuit, dict]:
    """Return the noiseless circuit and a description of its detectors and observables."""
    d = program.distance
    separate, merged = program.separate(), program.merged()
    data = program.data_qubits()
    bridge = [(program.bridge_row, c) for c in range(d)]
    patch_data = [q for q in data if q[0] != program.bridge_row]
    cells = sorted(set(separate) | set(merged))

    qid: dict[tuple, int] = {}
    circuit = stim.Circuit()
    for q in data:
        qid[("d", q)] = len(qid)
        circuit.append("QUBIT_COORDS", [qid[("d", q)]], [2 * q[1], 2 * q[0]])
    for cell in cells:
        qid[("a", cell)] = len(qid)
        circuit.append(
            "QUBIT_COORDS", [qid[("a", cell)]], [2 * cell[1] + 1, 2 * cell[0] + 1]
        )

    measurements: list[tuple] = []  # record of measured keys, in order

    def measure(gate: str, keys: list[tuple]) -> None:
        circuit.append(gate, [qid[k] for k in keys])
        measurements.extend(keys)

    def rec(key: tuple) -> stim.GateTarget:
        index = len(measurements) - 1 - measurements[::-1].index(key)
        return stim.target_rec(index - len(measurements))

    detectors: list[dict] = []

    def detector(
        keys: list[tuple], cell: tuple[int, int], t: int, kind: str, phase: str
    ) -> None:
        circuit.append(
            "DETECTOR", [rec(k) for k in keys], [2 * cell[1] + 1, 2 * cell[0] + 1, t]
        )
        detectors.append({"cell": list(cell), "t": t, "kind": kind, "phase": phase})

    phases = ["pre"] * program.pre + ["merge"] * program.merge + ["post"] * program.post
    first_merge = phases.index("merge") if "merge" in phases else None
    last_merge = (
        len(phases) - 1 - phases[::-1].index("merge") if "merge" in phases else None
    )
    initial = [qid[("d", q)] for q in patch_data] + [qid[("a", cell)] for cell in cells]
    if first_merge == 0:
        initial += [qid[("d", q)] for q in bridge]
    circuit.append("R", initial)
    circuit.append("TICK")

    previous: dict[tuple[int, int], Plaquette] = {}
    bridge_x: dict[tuple[int, int], tuple] = {}
    observable_zz: list[tuple] = []
    for t, phase in enumerate(phases):
        current = merged if phase == "merge" else separate
        stabilizers = [current[k] for k in sorted(current)]
        ancillas = [qid[("a", p.key)] for p in stabilizers]
        x_ancillas = [qid[("a", p.key)] for p in stabilizers if p.kind == "X"]
        # The bridge enters |+> with the first merged round's basis change and leaves through
        # an X-basis measurement alongside the last merged round's ancilla measurements.
        circuit.append(
            "H",
            x_ancillas + ([qid[("d", q)] for q in bridge] if t == first_merge else []),
        )
        circuit.append("TICK")
        for layer in range(4):
            targets = []
            for p in stabilizers:
                q = p.data[layer]
                if q is None:
                    continue
                a, dq = qid[("a", p.key)], qid[("d", q)]
                targets += [a, dq] if p.kind == "X" else [dq, a]
            circuit.append("CX", targets)
            circuit.append("TICK")
        circuit.append(
            "H",
            x_ancillas + ([qid[("d", q)] for q in bridge] if t == last_merge else []),
        )
        circuit.append("TICK")
        keys = [("m", p.key, t) for p in stabilizers]
        circuit.append("MR", ancillas)
        measurements.extend(keys)
        if t == last_merge:
            measure("M", [("d", q) for q in bridge])
            bridge_x = {q: ("d", q) for q in bridge}
        if first_merge is not None and t + 1 == first_merge:
            circuit.append("R", [qid[("d", q)] for q in bridge])
        for p in stabilizers:
            key = ("m", p.key, t)
            old = previous.get(p.key)
            if old is not None and old.support == p.support and old.kind == p.kind:
                detector([key, ("m", p.key, t - 1)], p.key, t, p.kind, phase)
                continue
            if old is None and t == 0:
                if p.kind == "Z":
                    detector([key], p.key, t, p.kind, phase)
                continue
            if old is None:
                # A seam plaquette of the merged patch: random individually.
                if phase == "merge" and p.kind == "Z":
                    observable_zz.append(key)
                continue
            if p.kind == "X" and old.kind == "X":
                # Extended boundary (|+> bridge) or restored boundary (X-measured bridge).
                extra = p.support ^ old.support
                if not extra <= set(bridge):
                    raise AssertionError(f"unexpected support change at {p.key}")
                keys_ = [key, ("m", p.key, t - 1)]
                if phase != "merge":
                    keys_ += [bridge_x[q] for q in sorted(extra)]
                detector(keys_, p.key, t, p.kind, phase)
                continue
            raise AssertionError(f"unhandled stabilizer change at {p.key}")
        previous = current
        circuit.append("TICK")

    rounds = len(phases)
    measure("M", [("d", q) for q in patch_data])
    for p in (previous[k] for k in sorted(previous)):
        if p.kind == "Z":
            detector(
                [("d", q) for q in sorted(p.support)] + [("m", p.key, rounds - 1)],
                p.key,
                rounds,
                "Z",
                "readout",
            )
    circuit.append("OBSERVABLE_INCLUDE", [rec(k) for k in observable_zz], 0)
    circuit.append("OBSERVABLE_INCLUDE", [rec(("d", (0, c))) for c in range(d)], 1)
    circuit.append("OBSERVABLE_INCLUDE", [rec(("d", (2 * d, c))) for c in range(d)], 2)
    layout = {
        "distance": d,
        "rounds": {"pre": program.pre, "merge": program.merge, "post": program.post},
        "detectors": detectors,
        "observables": ["ZZ", "Z_A", "Z_B"],
        "seam_plaquettes": sorted({k[1] for k in observable_zz}),
    }
    return circuit, layout


if __name__ == "__main__":
    circuit, layout = build(Program())
    print(circuit.num_qubits, circuit.num_detectors, circuit.num_observables)
    circuit.detector_error_model(decompose_errors=True)
