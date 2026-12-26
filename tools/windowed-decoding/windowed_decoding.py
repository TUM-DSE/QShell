"""Sliding-window decoding through QShell with and without residual syndromes.

A rotated surface-code memory-Z circuit with SI1000 noise (the generator used
for the paper's corpora) is decoded three ways:

  whole      one window covering the whole shot;
  forward    sliding windows; each commit returns the residual syndromes on
             its commit boundary and QShell XORs them into the next window;
  noforward  the same sliding windows without residual syndromes.

The decoder sits behind the QShell decoder contract: it receives the window
request exactly as QShell presents it to the decoder slot and returns a
`pauli_frame_xor` correction. It is either PyMatching (--decoder pymatching)
or the Helios RTL with selectable window ends (--decoder helios), run in
Verilator as an external process (helios-coyote `helios-window-peer-*`). With
--simulator the records pass through the resident QShell RTL (Verilator); the
predicted observable is read back from the shell's Pauli frame. Without it the
same decoder runs against a software model of the shell.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import struct
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import pymatching
import stim
from qldpc.circuits.noise_model import SI1000NoiseModel

HEADER_BYTES = 48
MAGIC = 0x32485351
SYNDROME = 1
CORRECTION = 2
END_OF_ROUND = 1
PAULI_FRAME_XOR = 0x00030001
# Must match hw/tests/qshell_windowed_decoding_tb.sv.
CAPABILITY = 0xCAFE
CONTEXT = 0x10
SOURCE = 0x20
CORRECTION_ENDPOINT = 0x50
DECODER_ENDPOINT = 0x40
ROUTE_VERSION = 7  # the testbench's installed route version
SYNDROME_SCHEMA = 0x7F010001
# Request payload: u32 window index, u32 reserved, then the window's detector
# bitmap from payload word 1.
BITMAP_WORD = 1
MAX_RESIDUAL_WORDS = 4


# ---------------------------------------------------------------------------
# Experiment and window plan
# ---------------------------------------------------------------------------


@dataclass
class Experiment:
    distance: int
    rounds: int
    p: float
    seed: int
    circuit: stim.Circuit
    dem: stim.DetectorErrorModel
    layer: np.ndarray  # time layer of each detector
    detectors: np.ndarray  # shots x detectors (bool)
    observables: np.ndarray  # shots x 1 (bool)


def make_experiment(
    distance: int, rounds: int, p: float, shots: int, seed: int
) -> Experiment:
    noiseless = stim.Circuit.generated(
        "surface_code:rotated_memory_z", distance=distance, rounds=rounds
    )
    circuit = SI1000NoiseModel(p=p).noisy_circuit(noiseless)
    dem = circuit.detector_error_model(decompose_errors=True)
    coords = circuit.get_detector_coordinates()
    layer = np.array([int(round(coords[i][2])) for i in range(circuit.num_detectors)])
    if np.any(np.diff(layer) < 0):
        raise ValueError("detectors are not ordered by time")
    detectors, observables = circuit.compile_detector_sampler(seed=seed).sample(
        shots, separate_observables=True
    )
    return Experiment(
        distance, rounds, p, seed, circuit, dem, layer, detectors, observables
    )


@dataclass
class Window:
    index: int
    first: int  # first detector
    last: int  # one past the last detector
    commit_layer: int  # layers below this are committed
    final: bool
    matching: pymatching.Matching


def plan_windows(
    experiment: Experiment, commit_layers: int | None, buffer_layers: int
) -> list[Window]:
    """Windows over detector layers. Edges into already committed layers are
    dropped; edges past the window end become boundary edges."""
    layers = int(experiment.layer.max()) + 1
    full = pymatching.Matching.from_detector_error_model(experiment.dem)
    edges = list(full.edges())
    if commit_layers is None:
        starts = [0]
    else:
        starts = list(range(0, layers, commit_layers))
    windows = []
    for index, start in enumerate(starts):
        end = (
            layers
            if commit_layers is None
            else min(start + commit_layers + buffer_layers, layers)
        )
        final = end == layers
        first = int(np.searchsorted(experiment.layer, start))
        last = int(np.searchsorted(experiment.layer, end))
        matching = pymatching.Matching()
        for u, v, attributes in edges:
            u_in = first <= u < last
            v_in = v is not None and first <= v < last
            if not u_in and not v_in:
                continue
            kwargs = dict(
                fault_ids=attributes["fault_ids"],
                weight=attributes["weight"],
                error_probability=attributes["error_probability"],
                merge_strategy="smallest-weight",
            )
            if u_in and v_in:
                matching.add_edge(u - first, v - first, **kwargs)
                continue
            inside, outside = (u, v) if u_in else (v, u)
            if outside is not None and outside < first:
                continue  # committed by an earlier window
            matching.add_boundary_edge(inside - first, **kwargs)
        if matching.num_detectors < last - first:
            # Keep detector numbering dense for windows with isolated tails.
            matching.add_boundary_edge(
                last - first - 1, weight=1e9, merge_strategy="smallest-weight"
            )
        windows.append(
            Window(
                index,
                first,
                last,
                end if final else start + commit_layers,
                final,
                matching,
            )
        )
        if final:
            break
    return windows


# ---------------------------------------------------------------------------
# Decoder service behind the QShell decoder contract
# ---------------------------------------------------------------------------


def request_payload(window: Window, syndrome: np.ndarray) -> bytes:
    bits = np.zeros(((window.last - window.first + 63) // 64) * 64, dtype=np.uint8)
    bits[: window.last - window.first] = syndrome[window.first : window.last]
    return (
        struct.pack("<II", window.index, 0)
        + np.packbits(bits, bitorder="little").tobytes()
    )


class PyMatchingService:
    """PyMatching behind the decoder contract, on the request layout of
    request_payload()."""

    syndrome_schema = SYNDROME_SCHEMA

    def __init__(self, experiment: Experiment, windows: list, residuals: bool):
        self.windows = windows
        self.decoder = WindowDecoder(experiment, windows, residuals)

    def payload(self, window, syndrome: np.ndarray) -> bytes:
        return request_payload(window, syndrome)

    @staticmethod
    def window_index(payload: bytes) -> int:
        return struct.unpack_from("<I", payload, 0)[0]

    def respond(self, request: bytes, generation: int) -> bytes:
        flip, residuals = self.decoder.decode(request[HEADER_BYTES:])
        return correction_record(request, generation, flip, residuals)

    def close(self) -> None:
        pass


class WindowDecoder:
    def __init__(self, experiment: Experiment, windows: list[Window], residuals: bool):
        self.experiment = experiment
        self.windows = windows
        self.residuals = residuals

    def decode(self, payload: bytes) -> tuple[int, list[tuple[int, int]]]:
        """Returns the committed observable flip and the residual words
        (payload word index, mask) for the next window's request."""
        window_index, _ = struct.unpack_from("<II", payload, 0)
        window = self.windows[window_index]
        count = window.last - window.first
        bits = np.unpackbits(
            np.frombuffer(payload[8 * BITMAP_WORD :], dtype=np.uint8), bitorder="little"
        )[:count]
        syndrome = np.zeros(window.matching.num_detectors, dtype=np.uint8)
        syndrome[:count] = bits
        flip = 0
        residual = set()
        layer = self.experiment.layer
        for a, b in window.matching.decode_to_edges_array(syndrome):
            a_global = window.first + int(a)
            b_global = None if b < 0 else window.first + int(b)
            a_committed = layer[a_global] < window.commit_layer
            b_committed = b_global is not None and layer[b_global] < window.commit_layer
            if not (a_committed or b_committed):
                continue
            edge = (
                window.matching.get_boundary_edge_data(int(a))
                if b < 0
                else window.matching.get_edge_data(int(a), int(b))
            )
            if edge["fault_ids"]:
                flip ^= 1
            if b_global is not None and a_committed != b_committed:
                residual ^= {b_global if a_committed else a_global}
        words: dict[int, int] = {}
        if self.residuals and not window.final:
            next_first = self.windows[window_index + 1].first
            for detector in residual:
                local = detector - next_first
                word = BITMAP_WORD + local // 64
                words[word] = words.get(word, 0) ^ (1 << (local % 64))
        entries = sorted((word, mask) for word, mask in words.items() if mask)
        if len(entries) > MAX_RESIDUAL_WORDS:
            raise ValueError("residual syndromes exceed the shell's four words")
        return flip, entries


# ---------------------------------------------------------------------------
# Helios behind the decoder contract (helios-coyote helios_qshell_window_adapter)
# ---------------------------------------------------------------------------

HELIOS_SYNDROME_SCHEMA = 0x00010003
HELIOS_FINAL = 1
HELIOS_RESIDUALS = 2
GENERATION = 1  # the testbench binds the first frame generation


@dataclass
class LayerWindow:
    index: int
    start: int  # first detector layer
    layers: int
    final: bool


def plan_layer_windows(
    layers: int, window_layers: int, commit_layers: int
) -> list[LayerWindow]:
    """Windows of exactly window_layers layers that advance by commit_layers;
    the last one ends at the last layer."""
    if (layers - window_layers) % commit_layers:
        raise SystemExit(
            f"{layers} detector layers do not tile into {window_layers}-layer "
            f"windows advancing by {commit_layers}"
        )
    starts = range(0, layers - window_layers + 1, commit_layers)
    return [
        LayerWindow(index, start, window_layers, start + window_layers == layers)
        for index, start in enumerate(starts)
    ]


class HeliosGraph:
    """Detector layout and native correction slots of the circuit-noise
    Helios graph (single_FPGA_decoding_graph_dynamic_rsc.sv; the same slot
    table as helios-coyote scripts/window_ends_vectors.py)."""

    def __init__(self, experiment: Experiment):
        d = experiment.distance
        self.x, self.z = d + 1, (d - 1) // 2
        self.pu = self.x * self.z
        x, z = self.x, self.z
        self.node_of = {}  # Stim detector -> (layer, node)
        for (
            detector,
            coordinates,
        ) in experiment.circuit.get_detector_coordinates().items():
            cx, cy, t = (int(round(v)) for v in coordinates)
            a = cx // 2
            if (a + cy // 2) % 2:
                continue  # X checks are not used by the memory-Z decoder
            i = d - a
            j = cy // 4 - 1 if a % 2 == 0 else (cy - 2) // 4
            self.node_of[detector] = (t, z * i + j)
        self.layers = int(experiment.layer.max()) + 1
        if len(self.node_of) != self.layers * self.pu:
            raise SystemExit("Z detectors do not map onto the Helios grid")
        ns, ew, ud = (x - 1) * z, (x - 1) * z + 1, x * z
        dns, dew, hook = (x - 1) * z - z, (x - 1) * z - (z + 1), (x - 2) * (z - 1)
        self.bits = ns + ew + ud + dns + dew + hook
        self.frame_bytes = (self.bits + 7) // 8
        # slot -> (kind, observable, nodes in [(layer offset, node)])
        slots = {}

        def n(i, j):
            return z * i + j

        for i in range(1, x):
            for j in range(1, z + 1):
                if i % 2:
                    nodes = [(0, n(i - 1, j - 1)), (0, n(i, j - 1))]
                elif j < z:
                    nodes = [(0, n(i - 1, j - 1)), (0, n(i, j))]
                else:
                    nodes = [(0, n(i - 1, j - 1))]
                slots[(i - 1) * z + j - 1] = ("spatial", False, nodes)
        for i in range(1, x):
            for j in range(z):
                if i % 2 == 0:
                    entry = ("spatial", False, [(0, n(i - 1, j)), (0, n(i, j))])
                elif j == 0:
                    entry = ("spatial", True, [(0, n(i - 1, 0))])
                else:
                    entry = ("spatial", False, [(0, n(i - 1, j)), (0, n(i, j - 1))])
                slots[ns + (i - 1) * z + j] = entry
        slots[ns + ew - 1] = ("spatial", False, [(0, n(x - 1, z - 1))])
        for i in range(x):
            for j in range(z):
                slots[ns + ew + n(i, j)] = (
                    "vertical",
                    False,
                    [(-1, n(i, j)), (0, n(i, j))],
                )
        base = ns + ew + ud
        for i in range(1, x):
            for j in range(1, z + 1):
                if i % 2:
                    slots[base + (i - 1) * z + (j - i // 2) - 1] = (
                        "forward",
                        False,
                        [(0, n(i - 1, j - 1)), (1, n(i, j - 1))],
                    )
                elif j < z:
                    slots[base + (i - 1) * z + (j - (i - 1) // 2) - 1] = (
                        "forward",
                        False,
                        [(0, n(i - 1, j - 1)), (1, n(i, j))],
                    )
        base += dns
        for i in range(1, x):
            for j in range(z):
                if i % 2 == 0:
                    slots[base + (i - 1) * z + (j - (i - 1) // 2) - 1] = (
                        "forward",
                        False,
                        [(0, n(i - 1, j)), (1, n(i, j))],
                    )
                elif j > 0:
                    slots[base + (i - 1) * z + (j - i // 2) - 1] = (
                        "forward",
                        False,
                        [(0, n(i - 1, j)), (1, n(i, j - 1))],
                    )
        base += dew
        for i in range(1, x - 1):
            for j in range(1, z):
                slots[base + (i - 1) * (z - 1) + (j - 1)] = (
                    "forward",
                    False,
                    [(0, n(i, j - 1)), (1, n(i, j))],
                )
        if sorted(slots) != list(range(self.bits)):
            raise SystemExit("Helios correction slot table is incomplete")
        self.slots = slots

    def bitmap(self, syndrome: np.ndarray, start: int, layers: int) -> bytes:
        bits = np.zeros(((layers * self.pu + 7) // 8) * 8, dtype=np.uint8)
        for detector, (t, node) in self.node_of.items():
            if start <= t < start + layers and syndrome[detector]:
                bits[(t - start) * self.pu + node] = 1
        return np.packbits(bits, bitorder="little").tobytes()


class HeliosService:
    """The Helios window adapter RTL in Verilator behind the decoder contract.

    Every response is checked twice: the native corrections must explain the
    syndrome the decoder was given (all layers if the window's future face is
    closed, all but the last otherwise), and the committed observable flip and
    residual words recomputed from them must equal the RTL's correction."""

    syndrome_schema = HELIOS_SYNDROME_SCHEMA

    def __init__(
        self,
        experiment: Experiment,
        windows: list[LayerWindow],
        residuals: bool,
        peer: Path,
        commit_layers: int,
    ):
        self.graph = HeliosGraph(experiment)
        self.windows = windows
        self.residuals = residuals
        self.commit = commit_layers
        self.cycles: list[int] = []
        self.process = subprocess.Popen(
            [str(peer)], stdin=subprocess.PIPE, stdout=subprocess.PIPE
        )

    def payload(self, window: LayerWindow, syndrome: np.ndarray) -> bytes:
        flags = (HELIOS_FINAL if window.final else 0) | (
            HELIOS_RESIDUALS if self.residuals else 0
        )
        return struct.pack("<IHH", GENERATION, window.index, flags) + self.graph.bitmap(
            syndrome, window.start, window.layers
        )

    @staticmethod
    def window_index(payload: bytes) -> int:
        return struct.unpack_from("<H", payload, 4)[0]

    def drain_payload(self) -> bytes:
        """A final window without detection events: its correction is an
        empty commit of one beat."""
        layers = self.windows[0].layers
        return struct.pack("<IHH", GENERATION, 0, HELIOS_FINAL) + bytes(
            (layers * self.graph.pu + 7) // 8
        )

    def _read(self, count: int) -> bytes:
        data = self.process.stdout.read(count)
        if len(data) != count:
            raise RuntimeError(f"Helios peer exited ({self.process.wait()})")
        return data

    def respond(self, request: bytes, generation: int) -> bytes:
        if generation != GENERATION:
            raise ValueError("unexpected frame generation")
        self.process.stdin.write(struct.pack("<I", len(request)) + request)
        self.process.stdin.flush()
        (length,) = struct.unpack("<I", self._read(4))
        record = self._read(length)
        (length,) = struct.unpack("<I", self._read(4))
        native = self._read(length)
        (cycles,) = struct.unpack("<Q", self._read(8))
        if not record:
            raise RuntimeError("the Helios adapter dropped a window request")
        self.cycles.append(cycles)
        self._check(request[HEADER_BYTES:], native, record)
        return record

    def _check(self, payload: bytes, native: bytes, record: bytes) -> None:
        g = self.graph
        window = self.windows[self.window_index(payload)]
        u = window.layers
        bits = np.unpackbits(
            np.frombuffer(payload[8:], dtype=np.uint8), bitorder="little"
        )
        syndrome = int("".join(str(b) for b in bits[: u * g.pu][::-1]) or "0", 2)
        explained = flip = 0
        residual = 0
        padding = g.frame_bytes * 8 - g.bits
        for r in range(u):
            frame = (
                int.from_bytes(
                    native[3 + r * g.frame_bytes : 3 + (r + 1) * g.frame_bytes], "big"
                )
                >> padding
            )
            for slot in range(g.bits):
                if not frame >> slot & 1:
                    continue
                kind, observable, nodes = g.slots[slot]
                if (kind == "vertical" and r == 0) or (
                    kind == "forward" and r == u - 1
                ):
                    raise RuntimeError(f"Helios corrected a missing edge (round {r})")
                for offset, node in nodes:
                    explained ^= 1 << ((r + offset) * g.pu + node)
                if kind == "vertical":
                    committed = window.final or r - 1 < self.commit
                    crosses = r == self.commit
                else:
                    committed = window.final or r < self.commit
                    crosses = kind == "forward" and r == self.commit - 1
                if committed and observable:
                    flip ^= 1
                if committed and crosses and not window.final:
                    residual ^= 1 << nodes[-1][1]
        compared = (1 << ((u if window.final else u - 1) * g.pu)) - 1
        if (explained ^ syndrome) & compared:
            raise RuntimeError("Helios corrections do not explain the window syndrome")
        expected = []
        if self.residuals and not window.final:
            for word in range((g.pu + 63) // 64):
                mask = (residual >> (64 * word)) & ((1 << 64) - 1)
                if mask:
                    expected.append((BITMAP_WORD + word, mask))
        if parse_correction(record) != (flip, expected):
            raise RuntimeError(
                f"Helios adapter translation differs: {parse_correction(record)} != {(flip, expected)}"
            )

    def close(self) -> None:
        self.process.stdin.close()
        self.process.wait()


# ---------------------------------------------------------------------------
# MicroBlossom behind the decoder contract (micro-blossom R5 window service)
# ---------------------------------------------------------------------------

MICROBLOSSOM_SYNDROME_SCHEMA = 0x00020005
MICROBLOSSOM_RESIDUALS = 2


class MicroBlossomGraph:
    """The window graph of the micro-blossom window service (graph.json and
    window-table.json of its graph fixture) and PyMatching on the same
    integer-weight graph, window by window."""

    def __init__(self, fixture: Path, windows: list[Window]):
        graph = json.loads((fixture / "graph.json").read_text())
        table = json.loads((fixture / "window-table.json").read_text())
        self.edges = [(e["l"], e["r"], e["w"]) for e in graph["weighted_edges"]]
        self.virtual = set(graph["virtual_vertices"])
        self.table = table
        self.bitmap_words = table["bitmap_words"]
        if len(table["windows"]) != len(windows):
            raise SystemExit("MicroBlossom graph has a different window plan")
        for window, entry in zip(windows, table["windows"]):
            if (
                entry["first"] != window.first
                or entry["detectors"] != window.last - window.first
                or entry["commit_layer"] != window.commit_layer
                or entry["final"] != window.final
            ):
                raise SystemExit("MicroBlossom graph has a different window plan")
        self.vertex_window = {}
        for index, entry in enumerate(table["windows"]):
            for local, vertex in enumerate(entry["vertex_of_detector"]):
                if vertex != 0xFFFF:
                    self.vertex_window[vertex] = (index, local)
        # PyMatching per window component, detector numbering = window local.
        self.matchings = []
        self.edge_of = []
        for index, entry in enumerate(table["windows"]):
            matching = pymatching.Matching()
            edge_of = {}
            for e, (left, right, weight) in enumerate(self.edges):
                if self.table["edges"][e]["window"] != index:
                    continue
                a = self.vertex_window[left if left not in self.virtual else right][1]
                fault = {0} if self.table["edges"][e]["observable"] else set()
                if left in self.virtual or right in self.virtual:
                    matching.add_boundary_edge(a, weight=weight, fault_ids=fault)
                    edge_of[(a, -1)] = e
                else:
                    b = self.vertex_window[right][1]
                    matching.add_edge(a, b, weight=weight, fault_ids=fault)
                    edge_of[(min(a, b), max(a, b))] = e
            if matching.num_detectors < entry["detectors"]:
                matching.add_boundary_edge(entry["detectors"] - 1, weight=1e6)
            self.matchings.append(matching)
            self.edge_of.append(edge_of)

    def window_bits(self, payload: bytes, index: int) -> np.ndarray:
        count = self.table["windows"][index]["detectors"]
        return np.unpackbits(
            np.frombuffer(payload[8 : 8 + 8 * self.bitmap_words], dtype=np.uint8),
            bitorder="little",
        )[:count]

    def commit(self, edges, residuals: bool, final: bool):
        flip = 0
        residual = 0
        for e in edges:
            info = self.table["edges"][e]
            if not info["committed"]:
                continue
            flip ^= int(info["observable"])
            if info["residual"]:
                residual ^= 1 << info["residual"][1]
        words = (
            [(BITMAP_WORD, residual)] if residuals and residual and not final else []
        )
        return flip, words

    def pymatching(self, index: int, bits: np.ndarray):
        """PyMatching's correction (graph edge indices) and its weight."""
        matching = self.matchings[index]
        syndrome = np.zeros(matching.num_detectors, dtype=np.uint8)
        # Detectors outside the decoded component carry no edges here.
        component = {
            local
            for local, vertex in enumerate(
                self.table["windows"][index]["vertex_of_detector"]
            )
            if vertex != 0xFFFF
        }
        for local in np.flatnonzero(bits):
            if int(local) in component:
                syndrome[local] = 1
        edges = set()
        weight = 0
        for a, b in matching.decode_to_edges_array(syndrome):
            key = (int(a), -1) if b < 0 else (min(int(a), int(b)), max(int(a), int(b)))
            e = self.edge_of[index][key]
            edges ^= {e}
        weight = sum(self.edges[e][2] for e in edges)
        return sorted(edges), weight


class MicroBlossomService:
    """The micro-blossom R5 window service, hosted with the software
    accelerator (`microblossom-*-window-peer`), behind the decoder contract.

    Each window is checked against the decoder's own correction (the peer
    reports it): it must explain the window's syndrome on the decoded
    component, its weight must equal PyMatching's on the same integer graph,
    and the observable flip and residual words recomputed from it must equal
    the service's correction record."""

    syndrome_schema = MICROBLOSSOM_SYNDROME_SCHEMA

    def __init__(
        self, windows, residuals: bool, peer: Path, graph: MicroBlossomGraph, rtl: bool = False
    ):
        self.windows = windows
        self.residuals = residuals
        self.graph = graph
        self.stats = {"windows": 0, "weight_mismatches": 0, "pymatching_commit_differs": 0}
        # With the accelerator RTL, the checked correction is the RTL's own.
        environment = dict(os.environ, MICROBLOSSOM_WINDOW_PEER_EDGES="rtl" if rtl else "1")
        self.process = subprocess.Popen(
            [str(peer)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=environment
        )

    def payload(self, window: Window, syndrome: np.ndarray) -> bytes:
        bits = np.zeros(64 * self.graph.bitmap_words, dtype=np.uint8)
        bits[: window.last - window.first] = syndrome[window.first : window.last]
        flags = MICROBLOSSOM_RESIDUALS if self.residuals else 0
        return struct.pack("<IHH", GENERATION, window.index, flags) + np.packbits(
            bits, bitorder="little"
        ).tobytes()

    @staticmethod
    def window_index(payload: bytes) -> int:
        return struct.unpack_from("<H", payload, 4)[0]

    def drain_payload(self) -> bytes:
        """The final window without detection events: an empty commit."""
        return struct.pack("<IHH", GENERATION, len(self.windows) - 1, 0) + bytes(
            8 * self.graph.bitmap_words
        )

    def _read(self, count: int) -> bytes:
        data = self.process.stdout.read(count)
        if len(data) != count:
            raise RuntimeError(f"MicroBlossom peer exited ({self.process.wait()})")
        return data

    def respond(self, request: bytes, generation: int) -> bytes:
        if generation != GENERATION:
            raise ValueError("unexpected frame generation")
        self.process.stdin.write(struct.pack("<I", len(request)) + request)
        self.process.stdin.flush()
        (length,) = struct.unpack("<I", self._read(4))
        record = self._read(length)
        (count,) = struct.unpack("<H", self._read(2))
        edges = list(struct.unpack(f"<{count}H", self._read(2 * count)))
        (weight,) = struct.unpack("<I", self._read(4))
        if not record:
            raise RuntimeError("the MicroBlossom service failed a window request")
        self._check(request[HEADER_BYTES:], edges, weight, record)
        return record

    def _check(self, payload: bytes, edges, weight: int, record: bytes) -> None:
        g = self.graph
        index = self.window_index(payload)
        window = self.windows[index]
        bits = g.window_bits(payload, index)
        entry = g.table["windows"][index]
        parity = {}
        for e in edges:
            left, right, _ = g.edges[e]
            for vertex in (left, right):
                if vertex not in g.virtual:
                    parity[vertex] = parity.get(vertex, 0) ^ 1
        defects = {
            entry["vertex_of_detector"][int(local)]
            for local in np.flatnonzero(bits)
            if entry["vertex_of_detector"][int(local)] != 0xFFFF
        }
        if {v for v, odd in parity.items() if odd} != defects:
            raise RuntimeError("MicroBlossom correction does not explain the window syndrome")
        if any(g.table["edges"][e]["window"] != index for e in edges):
            raise RuntimeError("MicroBlossom corrected another window's component")
        expected = g.commit(edges, self.residuals, window.final)
        if parse_correction(record) != expected:
            raise RuntimeError(
                f"MicroBlossom service correction differs: {parse_correction(record)} != {expected}"
            )
        reference, reference_weight = g.pymatching(index, bits)
        self.stats["windows"] += 1
        if reference_weight != weight:
            self.stats["weight_mismatches"] += 1
            raise RuntimeError(
                f"MicroBlossom weight {weight} is not PyMatching's minimum {reference_weight}"
            )
        if g.commit(reference, self.residuals, window.final) != expected:
            self.stats["pymatching_commit_differs"] += 1

    def close(self) -> None:
        self.process.stdin.close()
        self.process.wait()


def parse_correction(record: bytes) -> tuple[int, list[tuple[int, int]]]:
    """Frame flip of qubit 0 and residual words of a pauli_frame_xor record."""
    (schema,) = struct.unpack_from("<I", record, 24)
    if schema != PAULI_FRAME_XOR:
        raise ValueError("not a pauli_frame_xor correction")
    payload = record[HEADER_BYTES:]
    _, entries, residual_count = struct.unpack_from("<IHH", payload, 0)
    flip = 0
    offset = 8
    for _ in range(entries):
        word, x_mask, _ = struct.unpack_from("<IQQ", payload, offset)
        if word == 0:
            flip ^= x_mask & 1
        offset += 20
    residuals = []
    for _ in range(residual_count):
        residuals.append(struct.unpack_from("<IQ", payload, offset))
        offset += 12
    return flip, residuals


def header(
    record_class: int,
    flags: int,
    payload: bytes,
    round_id: int,
    schema: int,
    source: int,
    destination: int,
    version: int,
    sequence: int = 0,
) -> bytes:
    return (
        struct.pack(
            "<IBBHHHIIIIIIIII",
            MAGIC,
            2,
            record_class,
            flags,
            HEADER_BYTES,
            0,
            len(payload),
            CONTEXT,
            round_id,
            schema,
            source,
            destination,
            CAPABILITY,
            version,
            sequence,
        )
        + payload
    )


def correction_record(
    request: bytes, generation: int, flip: int, residuals: list[tuple[int, int]]
) -> bytes:
    (round_id,) = struct.unpack_from("<I", request, 20)
    (decoder,) = struct.unpack_from("<I", request, 32)
    (version,) = struct.unpack_from("<I", request, 40)
    payload = struct.pack("<IHH", generation, 1 if flip else 0, len(residuals))
    if flip:
        payload += struct.pack("<IQQ", 0, 1, 0)
    for word, mask in residuals:
        payload += struct.pack("<IQ", word, mask)
    return header(
        CORRECTION,
        END_OF_ROUND,
        payload,
        round_id,
        PAULI_FRAME_XOR,
        decoder,
        CORRECTION_ENDPOINT,
        version,
    )


# ---------------------------------------------------------------------------
# Software model of the shell's frame and residual forwarding
# ---------------------------------------------------------------------------


def decode_software(
    experiment: Experiment, service, records: list | None = None
) -> np.ndarray:
    """Predictions of the software shell model. With `records`, appends each
    shot's correction records, which the shell would apply and pass on to the
    host unchanged."""
    predictions = np.zeros(len(experiment.detectors), dtype=np.uint8)
    # Requests carry the header fields the shell stamps: one round per
    # window, numbered across shots, and the route version.
    round_id = 0
    for shot, detectors in enumerate(experiment.detectors):
        shot_records = []
        syndrome = detectors.astype(np.uint8)
        frame = 0
        pending: list[tuple[int, int]] = []
        for window in service.windows:
            payload = bytearray(service.payload(window, syndrome))
            for word, mask in pending:
                for byte in range(8):
                    if 8 * word + byte < len(payload):
                        payload[8 * word + byte] ^= (mask >> (8 * byte)) & 0xFF
            request = header(
                SYNDROME,
                END_OF_ROUND,
                bytes(payload),
                round_id,
                service.syndrome_schema,
                SOURCE,
                DECODER_ENDPOINT,
                ROUTE_VERSION,
            )
            round_id += 1
            record = service.respond(request, GENERATION)
            shot_records.append(record)
            flip, pending = parse_correction(record)
            frame ^= flip
        predictions[shot] = frame
        if records is not None:
            records.append((frame, shot_records))
    return predictions


# ---------------------------------------------------------------------------
# RTL-in-the-loop run
# ---------------------------------------------------------------------------


class PeerLink:
    def __init__(self, simulator: Path, plusargs: list[str]):
        to_sim_read, to_sim_write = os.pipe()
        from_sim_read, from_sim_write = os.pipe()
        environment = dict(os.environ)
        environment["QSHELL_PEER_READ_FD"] = str(to_sim_read)
        environment["QSHELL_PEER_WRITE_FD"] = str(from_sim_write)
        self.log = (
            open(os.devnull, "w")
            if not os.environ.get("QSHELL_SIM_LOG")
            else open(os.environ["QSHELL_SIM_LOG"], "w")
        )
        self.process = subprocess.Popen(
            [str(simulator), "+PEER", *plusargs],
            pass_fds=(to_sim_read, from_sim_write),
            env=environment,
            stdout=self.log,
            stderr=subprocess.STDOUT,
        )
        os.close(to_sim_read)
        os.close(from_sim_write)
        self.writer = os.fdopen(to_sim_write, "wb", buffering=0)
        self.reader = os.fdopen(from_sim_read, "rb", buffering=0)

    def _read_exact(self, count: int) -> bytes:
        data = bytearray()
        while len(data) < count:
            chunk = self.reader.read(count - len(data))
            if not chunk:
                raise RuntimeError(f"simulator exited ({self.process.wait()})")
            data += chunk
        return bytes(data)

    def receive(self) -> tuple[str, bytes]:
        kind, length = struct.unpack("<BI", self._read_exact(5))
        return chr(kind), self._read_exact(length)

    def send(self, kind: str, payload: bytes = b"") -> None:
        self.writer.write(struct.pack("<BI", ord(kind), len(payload)) + payload)

    def close(self) -> int:
        self.writer.close()
        self.reader.close()
        code = self.process.wait()
        self.log.close()
        return code


def decode_through_shell(
    experiment: Experiment,
    service,
    forwarding: bool,
    simulator: Path,
    in_flight: int,
    plusargs: list[str],
    records: list | None = None,
) -> tuple[np.ndarray, dict]:
    windows = service.windows
    shots = len(experiment.detectors)
    predictions = np.zeros(shots, dtype=np.uint8)
    link = PeerLink(simulator, plusargs)
    generation = GENERATION
    round_id = 0
    shot = 0
    next_window = 0
    sent = 0
    handoff = []
    try:
        while True:
            kind, message = link.receive()
            if kind == "H":
                link.send("H", bytes([1 if forwarding else 0]))
            elif kind == "N":
                _, applied = struct.unpack("<QQ", message)
                if shot == shots:
                    link.send("D")
                elif next_window < len(windows):
                    if sent - applied >= in_flight:
                        link.send("W")
                        continue
                    window = windows[next_window]
                    syndrome = experiment.detectors[shot].astype(np.uint8)
                    record = header(
                        SYNDROME,
                        END_OF_ROUND,
                        service.payload(window, syndrome),
                        round_id,
                        service.syndrome_schema,
                        SOURCE,
                        0,
                        0,
                    )
                    link.send("S", record)
                    round_id += 1
                    next_window += 1
                    sent += 1
                else:
                    link.send("F")
            elif kind == "Q":
                request_cycle, return_cycle = struct.unpack_from("<QQ", message, 0)
                request = message[16:]
                payload = request[HEADER_BYTES:]
                if forwarding and service.window_index(payload) != 0:
                    handoff.append(request_cycle - return_cycle)
                link.send("C", service.respond(request, generation))
            elif kind == "R":
                frame_x, _ = struct.unpack_from("<QQ", message, 0)
                predictions[shot] = frame_x & 1
                if records is not None:
                    applied = []
                    offset = 16
                    while offset < len(message):
                        (length,) = struct.unpack_from("<I", message, offset)
                        applied.append(message[offset + 4 : offset + 4 + length])
                        offset += 4 + length
                    records.append((frame_x, applied))
                link.send("A")
                shot += 1
                next_window = 0
            else:
                raise RuntimeError(f"unexpected simulator message {kind!r}")
            if kind == "N" and shot == shots:
                break
    finally:
        code = link.close()
    if code != 0:
        raise RuntimeError(f"simulator failed with exit code {code}")
    timing = {}
    if handoff:
        timing = {
            "return_to_next_window_cycles_min": int(min(handoff)),
            "return_to_next_window_cycles_max": int(max(handoff)),
            "return_to_next_window_cycles_mean": float(np.mean(handoff)),
            "samples": len(handoff),
        }
    return predictions, timing


# ---------------------------------------------------------------------------
# Statistics and driver
# ---------------------------------------------------------------------------


def wilson(
    failures: int, shots: int, z: float = 1.959963984540054
) -> tuple[float, float]:
    if shots == 0:
        return (0.0, 1.0)
    phat = failures / shots
    denominator = 1 + z * z / shots
    centre = (phat + z * z / (2 * shots)) / denominator
    half = (
        z
        * math.sqrt(phat * (1 - phat) / shots + z * z / (4 * shots * shots))
        / denominator
    )
    return (max(0.0, centre - half), min(1.0, centre + half))


def summarize(name: str, predictions: np.ndarray, truth: np.ndarray) -> dict:
    failures = int(np.sum(predictions != truth))
    low, high = wilson(failures, len(truth))
    return {
        "mode": name,
        "shots": len(truth),
        "failures": failures,
        "ler": failures / len(truth),
        "wilson95": [low, high],
    }


def mcnemar(a: np.ndarray, b: np.ndarray, truth: np.ndarray) -> dict:
    """Paired comparison: shots one mode gets right and the other wrong."""
    a_only = int(np.sum((a == truth) & (b != truth)))
    b_only = int(np.sum((b == truth) & (a != truth)))
    n = a_only + b_only
    # Two-sided exact binomial test with p = 1/2.
    tail = (
        sum(math.comb(n, k) for k in range(0, min(a_only, b_only) + 1)) / 2**n
        if n
        else 1.0
    )
    return {
        "first_only_correct": a_only,
        "second_only_correct": b_only,
        "p_value": min(1.0, 2 * tail),
    }


def export_records(path: Path, records: list) -> None:
    """One JSON line per shot: the frame's X word and the applied correction
    records in the order the host receives them."""
    with path.open("w") as out:
        for shot, (frame_x, shot_records) in enumerate(records):
            out.write(
                json.dumps(
                    {
                        "shot": shot,
                        "frame_x": int(frame_x),
                        "corrections": [record.hex() for record in shot_records],
                    }
                )
                + "\n"
            )


def export_payloads(path: Path, experiment: Experiment, service) -> None:
    """One line per shot: the window request payloads, in hex."""
    with path.open("w") as out:
        for detectors in experiment.detectors:
            syndrome = detectors.astype(np.uint8)
            out.write(
                " ".join(
                    service.payload(window, syndrome).hex()
                    for window in service.windows
                )
                + "\n"
            )


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--distance", type=int, default=5)
    parser.add_argument("--rounds", type=int, default=20)
    parser.add_argument("--p", type=float, default=0.003)
    parser.add_argument("--shots", type=int, default=1000)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--commit-layers", type=int, help="default: distance")
    parser.add_argument("--buffer-layers", type=int, help="default: distance")
    parser.add_argument(
        "--simulator", type=Path, help="QShell windowed-decoding Verilator binary"
    )
    parser.add_argument(
        "--simulated-shots",
        type=int,
        help="shots run through the RTL (default: all); the rest use the software shell model",
    )
    parser.add_argument(
        "--rtl-modes",
        default="whole,forward,noforward",
        help="comma-separated modes run through the simulator",
    )
    parser.add_argument(
        "--sim-plusarg",
        action="append",
        default=[],
        help="extra simulator plusarg, e.g. +HOST_CREDITS=2 (repeatable)",
    )
    parser.add_argument(
        "--in-flight",
        type=int,
        default=2,
        help="windows the producer sends ahead of their commits",
    )
    parser.add_argument(
        "--decoder", choices=["pymatching", "helios", "microblossom"], default="pymatching"
    )
    parser.add_argument(
        "--microblossom-window-peer",
        type=Path,
        help="micro-blossom microblossom-stim-window-d5-window-peer binary",
    )
    parser.add_argument(
        "--microblossom-whole-peer",
        type=Path,
        help="micro-blossom microblossom-stim-whole-d5-window-peer binary",
    )
    parser.add_argument(
        "--microblossom-window-rtl-peer",
        type=Path,
        help="micro-blossom microblossom-stim-window-d5-window-rtl-peer (accelerator RTL)",
    )
    parser.add_argument(
        "--microblossom-whole-rtl-peer",
        type=Path,
        help="micro-blossom microblossom-stim-whole-d5-window-rtl-peer (accelerator RTL)",
    )
    parser.add_argument(
        "--microblossom-rtl-shots",
        default="0",
        help="shots also decoded with the window service on the accelerator RTL: a count "
        "from the first shot, or FIRST:END; their records are compared with the software "
        "accelerator's (both are checked minimum-weight corrections, so differences are ties)",
    )
    parser.add_argument(
        "--rtl-only",
        action="store_true",
        help="only the --microblossom-rtl-shots comparison (for sharded RTL references)",
    )
    parser.add_argument(
        "--modes",
        default="whole,forward,noforward",
        help="modes to decode (the paired statistics need all three)",
    )
    parser.add_argument(
        "--microblossom-window-graph",
        type=Path,
        help="graph fixture directory of the window graph (graph.json, window-table.json)",
    )
    parser.add_argument(
        "--microblossom-whole-graph",
        type=Path,
        help="graph fixture directory of the whole-shot graph",
    )
    parser.add_argument(
        "--helios-window-peer",
        type=Path,
        help="helios-coyote helios-window-peer-window (commit+buffer layers)",
    )
    parser.add_argument(
        "--helios-whole-peer",
        type=Path,
        help="helios-coyote helios-window-peer-whole (all detector layers)",
    )
    parser.add_argument("--output", type=Path)
    parser.add_argument(
        "--export",
        type=Path,
        help="directory for a hardware run: per mode the window payloads, the "
        "software model's and the RTL's records per shot; and the truth",
    )
    args = parser.parse_args()
    commit = args.commit_layers or args.distance
    buffer = args.buffer_layers or args.distance
    if args.decoder == "helios" and not (
        args.helios_window_peer and args.helios_whole_peer
    ):
        parser.error(
            "--decoder helios needs --helios-window-peer and --helios-whole-peer"
        )

    experiment = make_experiment(
        args.distance, args.rounds, args.p, args.shots, args.seed
    )
    truth = experiment.observables[:, 0].astype(np.uint8)
    layers = int(experiment.layer.max()) + 1
    plusargs: list[str] = []
    if args.decoder == "pymatching":
        whole = plan_windows(experiment, None, 0)
        sliding = plan_windows(experiment, commit, buffer)

        def make_service(mode: str, exp: Experiment):
            windows = whole if mode == "whole" else sliding
            return PyMatchingService(exp, windows, mode == "forward")
    elif args.decoder == "microblossom":
        if not (
            args.microblossom_window_peer
            and args.microblossom_whole_peer
            and args.microblossom_window_graph
            and args.microblossom_whole_graph
        ):
            parser.error("--decoder microblossom needs its two peers and two graphs")
        whole = plan_windows(experiment, None, 0)
        sliding = plan_windows(experiment, commit, buffer)
        whole_graph = MicroBlossomGraph(args.microblossom_whole_graph, whole)
        window_graph = MicroBlossomGraph(args.microblossom_window_graph, sliding)
        # The service answers to the request's source endpoint; the testbench
        # route takes the MicroBlossom window schema.
        plusargs = [
            f"+CORRECTION_ENDPOINT={SOURCE:x}",
            f"+SYNDROME_SCHEMA={MICROBLOSSOM_SYNDROME_SCHEMA:x}",
        ]
        microblossom_stats = {}

        def make_service(mode: str, exp: Experiment, rtl: bool = False):
            if mode == "whole":
                peer = args.microblossom_whole_rtl_peer if rtl else args.microblossom_whole_peer
                service = MicroBlossomService(whole, False, peer, whole_graph, rtl)
            else:
                peer = args.microblossom_window_rtl_peer if rtl else args.microblossom_window_peer
                service = MicroBlossomService(
                    sliding, mode == "forward", peer, window_graph, rtl
                )
            microblossom_stats.setdefault(mode + ("-rtl" if rtl else ""), []).append(
                service.stats
            )
            return service
    else:
        whole = plan_layer_windows(layers, layers, 1)
        sliding = plan_layer_windows(layers, commit + buffer, commit)
        # The adapter answers to the request's source endpoint; the
        # testbench route takes the Helios window schema.
        plusargs = [
            f"+CORRECTION_ENDPOINT={SOURCE:x}",
            f"+SYNDROME_SCHEMA={HELIOS_SYNDROME_SCHEMA:x}",
        ]

        def make_service(mode: str, exp: Experiment):
            if mode == "whole":
                return HeliosService(exp, whole, False, args.helios_whole_peer, layers)
            return HeliosService(
                exp, sliding, mode == "forward", args.helios_window_peer, commit
            )

    plusargs += args.sim_plusarg

    report = {
        "circuit": "surface_code:rotated_memory_z",
        "noise_model": "qldpc.circuits.noise_model.SI1000NoiseModel",
        "distance": args.distance,
        "rounds": args.rounds,
        "p": args.p,
        "seed": args.seed,
        "decoder": args.decoder,
        "commit_layers": commit,
        "buffer_layers": buffer,
        "windows": len(sliding),
        "num_detectors": experiment.circuit.num_detectors,
        "results": [],
        "paired": {},
        "rtl": {},
    }
    software = {}
    if args.export:
        args.export.mkdir(parents=True, exist_ok=True)
        (args.export / "truth.txt").write_text(
            "".join(f"{int(bit)}\n" for bit in truth)
        )
    modes = args.modes.split(",")
    for mode in [] if args.rtl_only else modes:
        service = make_service(mode, experiment)
        records = [] if args.export else None
        software[mode] = decode_software(experiment, service, records)
        service.close()
        if args.export:
            directory = args.export / mode
            directory.mkdir(exist_ok=True)
            export_payloads(directory / "payloads.txt", experiment, service)
            if hasattr(service, "drain_payload"):
                (directory / "drain.txt").write_text(
                    service.drain_payload().hex() + "\n"
                )
            export_records(directory / "software.jsonl", records)
        if isinstance(service, HeliosService):
            cycles = np.array(service.cycles)
            report.setdefault("decoder_cycles", {})[mode] = {
                "request_first_beat_to_correction_last_beat_mean": float(cycles.mean()),
                "p50": float(np.percentile(cycles, 50)),
                "p99": float(np.percentile(cycles, 99)),
                "max": int(cycles.max()),
                "windows": len(cycles),
            }
    rtl_range = [int(x) for x in args.microblossom_rtl_shots.split(":")]
    rtl_first, rtl_end = (0, rtl_range[0]) if len(rtl_range) == 1 else rtl_range
    if args.decoder == "microblossom" and rtl_end > rtl_first:
        count = rtl_end - rtl_first
        subset = Experiment(
            **{
                **experiment.__dict__,
                "detectors": experiment.detectors[rtl_first:rtl_end],
                "observables": experiment.observables[rtl_first:rtl_end],
            }
        )
        reference = {"first_shot": rtl_first}
        for mode in modes:
            model = make_service(mode, subset)
            model_records: list = []
            decode_software(subset, model, model_records)
            model.close()
            rtl_service = make_service(mode, subset, rtl=True)
            rtl_records: list = []
            decode_software(subset, rtl_service, rtl_records)
            rtl_service.close()
            # Both corrections are checked minimum-weight: shots whose records differ are
            # ties the RTL and the software accelerator break differently.
            differing = [
                shot
                for shot, (a, b) in enumerate(zip(model_records, rtl_records))
                if a != b
            ]
            rtl_predictions = np.array([frame for frame, _ in rtl_records], dtype=np.uint8)
            model_predictions = np.array([frame for frame, _ in model_records], dtype=np.uint8)
            reference[mode] = {
                "shots": count,
                "tie_shots": len(differing),
                "tie_shots_first": [rtl_first + shot for shot in differing[:20]],
                "observable_differs": int(np.sum(rtl_predictions != model_predictions)),
                **summarize(mode, rtl_predictions, truth[rtl_first:rtl_end]),
            }
            print(json.dumps({"microblossom_rtl": mode, **reference[mode]}), flush=True)
            if args.export:
                (args.export / mode).mkdir(parents=True, exist_ok=True)
                export_records(
                    args.export / mode / f"microblossom-rtl-{rtl_first}-{rtl_end}.jsonl",
                    rtl_records,
                )
        report["microblossom_rtl"] = reference
    if args.rtl_only:
        if args.output:
            args.output.write_text(json.dumps(report, indent=2) + "\n")
        return
    predictions = dict(software)
    if args.simulator:
        count = args.simulated_shots or args.shots
        subset = Experiment(
            **{
                **experiment.__dict__,
                "detectors": experiment.detectors[:count],
                "observables": experiment.observables[:count],
            }
        )
        for mode, forwarding in (
            ("whole", False),
            ("forward", True),
            ("noforward", False),
        ):
            if mode not in args.rtl_modes.split(",") or mode not in modes:
                continue
            service = make_service(mode, subset)
            records = [] if args.export else None
            rtl, timing = decode_through_shell(
                subset,
                service,
                forwarding,
                args.simulator,
                args.in_flight,
                plusargs,
                records,
            )
            service.close()
            if args.export:
                export_records(args.export / mode / "rtl.jsonl", records)
            mismatches = int(np.sum(rtl != software[mode][:count]))
            report["rtl"][mode] = {
                "shots": count,
                "software_mismatches": mismatches,
                **summarize(mode, rtl, truth[:count]),
                "timing": timing,
            }
            print(json.dumps({"rtl": mode, **report["rtl"][mode]}), flush=True)
            if mismatches:
                raise SystemExit(
                    f"{mode}: RTL and software shell disagree on {mismatches} shots"
                )
            predictions[mode] = np.concatenate([rtl, software[mode][count:]])
    if args.decoder == "microblossom":
        report["microblossom_checks"] = {
            mode: {
                key: sum(stats[key] for stats in runs) for key in runs[0]
            }
            for mode, runs in microblossom_stats.items()
        }
        print(json.dumps({"microblossom_checks": report["microblossom_checks"]}), flush=True)
    for mode in modes:
        report["results"].append(summarize(mode, predictions[mode], truth))
        print(json.dumps(report["results"][-1]), flush=True)
    if set(modes) == {"whole", "forward", "noforward"}:
        report["paired"]["whole_vs_forward"] = mcnemar(
            predictions["whole"], predictions["forward"], truth
        )
        report["paired"]["whole_vs_noforward"] = mcnemar(
            predictions["whole"], predictions["noforward"], truth
        )
        print(json.dumps(report["paired"]), flush=True)
    if args.output:
        args.output.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
