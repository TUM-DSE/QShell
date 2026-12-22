"""Encode an SI1000 memory-Z corpus as native Helios circuit requests.

Uses the detector-to-bit mapping of the validated finite-memory codec
(.build/evaluation/si1000-20260907/helios-d9-rtl-50k/codec.py), with one input
plane per Z-detector layer. The circuit Helios app decodes `distance` planes, so
the corpus must have rounds = distance - 1 (rounds + 1 detector layers).

Writes:
  payloads.txt  one QShell service payload per line (START, header, planes), hex
  sim-requests.txt  the same requests in the Helios simulator input format
  meta.json     mapping and provenance
"""

import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
import stim


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--corpus", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()

    inputs = args.corpus / "inputs"
    manifest = json.loads((inputs / "manifest.json").read_text())
    d, rounds = manifest["distance"], manifest["rounds"]
    x, z = d + 1, (d - 1) // 2
    u = rounds + 1
    if u != d:
        raise SystemExit(f"circuit Helios decodes {d} layers; corpus has {u}")
    plane_bits = x * z
    plane_bytes = (plane_bits + 7) // 8

    circuit = stim.Circuit.from_file(inputs / "noisy.stim")
    mapping = {}
    for det, c in circuit.get_detector_coordinates().items():
        cx, cy, t = map(int, c)
        a = cx // 2
        if (a + cy // 2) % 2:
            continue  # X checks are not decoded by the memory-Z decoder
        i = d - a
        j = cy // 4 - 1 if a % 2 == 0 else (cy - 2) // 4
        if not (0 <= j < z and 0 <= i < x and 0 <= t < u):
            raise SystemExit(f"unmapped Z detector {det} at {c}")
        mapping[det] = plane_bits * t + z * i + j
    if len(mapping) != plane_bits * u or len(set(mapping.values())) != plane_bits * u:
        raise SystemExit("Z-detector mapping is not bijective")

    detectors = np.load(inputs / "detectors.npy").astype(bool)
    dets = np.array(sorted(mapping))
    bits = np.array([mapping[k] for k in dets])
    args.out.mkdir(parents=True)
    with (args.out / "payloads.txt").open("w") as pf, (args.out / "sim-requests.txt").open("w") as sf:
        sf.write(f"{len(detectors)}\n")
        for row in detectors:
            mask = 0
            for b in bits[row[dets]]:
                mask |= 1 << int(b)
            native = bytes([1, 2]) + b"".join(
                ((mask >> (plane_bits * k)) & ((1 << plane_bits) - 1)).to_bytes(plane_bytes, "little")
                for k in range(u)
            )
            pf.write(native.hex() + "\n")
            sf.write(f"{int.from_bytes(native, 'little'):0{2 * len(native)}x}\n")
    meta = {
        "corpus": str(args.corpus.resolve()),
        "input_manifest_sha256": hashlib.sha256((inputs / "manifest.json").read_bytes()).hexdigest(),
        "distance": d, "rounds": rounds, "layers": u, "plane_bytes": plane_bytes,
        "shots": int(len(detectors)), "p": manifest["p"],
        "z_detector_events_per_shot": float(detectors[:, dets].sum(axis=1).mean()),
    }
    (args.out / "meta.json").write_text(json.dumps(meta, indent=2) + "\n")
    print(json.dumps(meta))


if __name__ == "__main__":
    main()
