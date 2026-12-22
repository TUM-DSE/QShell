"""Sliding-window decoding through QShell with and without residual syndromes.

A rotated surface-code memory-Z circuit with SI1000 noise (the generator used
for the paper's corpora) is decoded three ways:

  whole      one window covering the whole shot;
  forward    sliding windows; each commit returns the residual syndromes on
             its commit boundary and QShell XORs them into the next window;
  noforward  the same sliding windows without residual syndromes.

The software decoder is PyMatching behind the QShell decoder contract: it
receives the window request exactly as QShell presents it to the decoder
slot and returns a `pauli_frame_xor` correction. With --simulator the
records pass through the resident QShell RTL (Verilator); the predicted
observable is read back from the shell's Pauli frame. Without it the same
decoder runs against a software model of the shell.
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
    experiment: Experiment, windows: list[Window], forwarding: bool
) -> np.ndarray:
    decoder = WindowDecoder(experiment, windows, forwarding)
    predictions = np.zeros(len(experiment.detectors), dtype=np.uint8)
    for shot, detectors in enumerate(experiment.detectors):
        syndrome = detectors.astype(np.uint8)
        frame = 0
        pending: list[tuple[int, int]] = []
        for window in windows:
            payload = bytearray(request_payload(window, syndrome))
            for word, mask in pending:
                for byte in range(8):
                    if 8 * word + byte < len(payload):
                        payload[8 * word + byte] ^= (mask >> (8 * byte)) & 0xFF
            flip, pending = decoder.decode(bytes(payload))
            frame ^= flip
        predictions[shot] = frame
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
    windows: list[Window],
    forwarding: bool,
    simulator: Path,
    in_flight: int,
) -> tuple[np.ndarray, dict]:
    decoder = WindowDecoder(experiment, windows, forwarding)
    shots = len(experiment.detectors)
    predictions = np.zeros(shots, dtype=np.uint8)
    link = PeerLink(simulator, [])
    generation = 1  # the testbench binds the first frame generation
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
                        request_payload(window, syndrome),
                        round_id,
                        SYNDROME_SCHEMA,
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
                (window_index,) = struct.unpack_from("<I", payload, 0)
                if forwarding and window_index != 0:
                    handoff.append(request_cycle - return_cycle)
                flip, residuals = decoder.decode(payload)
                link.send("C", correction_record(request, generation, flip, residuals))
            elif kind == "R":
                frame_x, _ = struct.unpack("<QQ", message)
                predictions[shot] = frame_x & 1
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
        "--in-flight",
        type=int,
        default=2,
        help="windows the producer sends ahead of their commits",
    )
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    commit = args.commit_layers or args.distance
    buffer = args.buffer_layers or args.distance

    experiment = make_experiment(
        args.distance, args.rounds, args.p, args.shots, args.seed
    )
    truth = experiment.observables[:, 0].astype(np.uint8)
    whole = plan_windows(experiment, None, 0)
    sliding = plan_windows(experiment, commit, buffer)
    report = {
        "circuit": "surface_code:rotated_memory_z",
        "noise_model": "qldpc.circuits.noise_model.SI1000NoiseModel",
        "distance": args.distance,
        "rounds": args.rounds,
        "p": args.p,
        "seed": args.seed,
        "commit_layers": commit,
        "buffer_layers": buffer,
        "windows": len(sliding),
        "num_detectors": experiment.circuit.num_detectors,
        "results": [],
        "paired": {},
        "rtl": {},
    }
    software = {
        "whole": decode_software(experiment, whole, False),
        "forward": decode_software(experiment, sliding, True),
        "noforward": decode_software(experiment, sliding, False),
    }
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
        for mode, windows, forwarding in (
            ("whole", whole, False),
            ("forward", sliding, True),
            ("noforward", sliding, False),
        ):
            rtl, timing = decode_through_shell(
                subset, windows, forwarding, args.simulator, args.in_flight
            )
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
    for mode in ("whole", "forward", "noforward"):
        report["results"].append(summarize(mode, predictions[mode], truth))
        print(json.dumps(report["results"][-1]), flush=True)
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
