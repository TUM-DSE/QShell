"""Finite-memory native byte codec, graph coverage audit, and external scoring."""
import argparse
import hashlib
import json
from pathlib import Path


def layout(distance):
    if distance not in (3, 9):
        raise ValueError("supported spatial distances are 3 and 9")
    x, z, u = distance+1, (distance-1)//2, distance+1
    ns = (x-1)*z
    ew, ud, dns, dew = ns+1, x*z, ns-z, ns-z-1
    hooks = max((x-2)*z, u-1)
    bits = ns+ew+ud+dns+dew+hooks
    return x, z, u, ns, ew, ud, dns, dew, bits


def graph(distance):
    x, z, u, ns, ew, ud, dns, dew, _ = layout(distance)
    edges = {}

    def add(k, slot, nodes, obs=0):
        if (k, slot) in edges:
            raise ValueError("duplicate serialized edge slot")
        edges[k, slot] = (sum(1 << (x*z*t+z*i+j) for t, i, j in nodes), obs)

    for k in range(u):
        for i in range(1, x):
            for j in range(1, z+1):
                nodes = [(k, i-1, j-1)]
                if i % 2:
                    nodes.append((k, i, j-1))
                elif j < z:
                    nodes.append((k, i, j))
                add(k, (i-1)*z+j-1, nodes)
        for i in range(1, x):
            for j in range(z):
                nodes = [(k, i-1, j)]
                obs = 0
                if i % 2 == 0:
                    nodes.append((k, i, j))
                elif j == 0:
                    obs = 1
                else:
                    nodes.append((k, i, j-1))
                add(k, ns+(i-1)*z+j, nodes, obs)
        add(k, ns+ew-1, [(k, x-1, z-1)])
        if k > 0:
            for i in range(x):
                for j in range(z):
                    add(k, ns+ew+i*z+j, [(k-1, i, j), (k, i, j)])
        if k < u-1:
            for i in range(1, x):
                for j in range(1, z+1):
                    if i % 2:
                        target, mapped_j = (k+1, i, j-1), j-i//2
                    elif j < z:
                        target, mapped_j = (k+1, i, j), j-(i-1)//2
                    else:
                        continue
                    add(k, ns+ew+ud+(i-1)*z+mapped_j-1, [(k, i-1, j-1), target])
            for i in range(1, x):
                for j in range(z):
                    if i % 2 == 0:
                        target, mapped_j = (k+1, i, j), j-(i-1)//2
                    elif j > 0:
                        target, mapped_j = (k+1, i, j-1), j-i//2
                    else:
                        continue
                    add(k, ns+ew+ud+dns+(i-1)*z+mapped_j-1, [(k, i-1, j), target])
            for i in range(x-2):
                for j in range(z):
                    add(k, ns+ew+ud+dns+dew+i*z+j, [(k, i, j), (k+1, i+2, j)])
    return edges


def prepare(out, corpus=None, distance=3):
    x, z, u, *_, bits = layout(distance)
    plane_bits = x*z
    plane_bytes = (plane_bits+7)//8
    edges = graph(distance)
    goldens = [(0, 0)] + list(edges.values())
    masks = [m for m, _ in goldens]
    metadata = {"configuration": f"spatial-d{distance}-{u}-closed-detector-layers", "distance": distance,
                "goldens": goldens, "masks": masks, "corpus": None, "weights": "uniform two",
                "correction_bits_per_frame": bits}
    if corpus is not None:
        import numpy as np
        import stim
        inputs = corpus / "inputs"
        manifest = json.loads((inputs / "manifest.json").read_text())
        if manifest["distance"] != distance or manifest["rounds"] != distance or manifest["num_observables"] != 1:
            raise ValueError("adapter requires rotated memory-Z with rounds equal to distance")
        for name, sha in manifest["files"].items():
            if Path(name).name != name or hashlib.sha256((inputs/name).read_bytes()).hexdigest() != sha:
                raise ValueError("corpus integrity failure")
        circuit = stim.Circuit.from_file(inputs / "noisy.stim")
        mapping = {}
        for detector, coordinates in circuit.get_detector_coordinates().items():
            if len(coordinates) != 3 or any(v != int(v) for v in coordinates):
                raise ValueError("unexpected detector coordinate")
            cx, cy, t = map(int, coordinates)
            if cx % 2 or cy % 2:
                raise ValueError("unexpected check lattice coordinates")
            a = cx // 2
            if (a+cy//2) % 2:
                continue  # Opposite CSS checks are not used by the memory-Z decoder.
            i = distance-a
            j = cy//4-1 if a%2 == 0 else (cy-2)//4
            if not 0 <= j < z or not 0 <= i < x or not 0 <= t < u:
                raise ValueError("unmapped Z detector")
            mapping[detector] = plane_bits*t+z*i+j
        if len(mapping) != plane_bits*u or len(set(mapping.values())) != plane_bits*u:
            raise ValueError("Z-detector mapping is not bijective")
        signatures = set()
        for instruction in circuit.detector_error_model(decompose_errors=False).flattened():
            if instruction.type != "error": continue
            mask = obs = 0
            for target in instruction.targets_copy():
                if target.is_relative_detector_id() and target.val in mapping:
                    mask ^= 1 << mapping[target.val]
                if target.is_logical_observable_id():
                    if target.val != 0: raise ValueError("unexpected observable")
                    obs ^= 1
            if mask or obs: signatures.add((mask, obs))
        missing = signatures - set(edges.values())
        if missing:
            raise ValueError(f"SI1000 signatures missing from native graph: {sorted(missing)}")
        detectors = np.load(inputs / "detectors.npy", allow_pickle=False)
        if detectors.dtype != np.bool_ or detectors.shape != (manifest["shots"], manifest["num_detectors"]):
            raise ValueError("detector matrix mismatch")
        for row in detectors:
            mask = 0
            for detector, bit in mapping.items():
                if row[detector]: mask ^= 1 << bit
            masks.append(mask)
        metadata.update(corpus=str(corpus.resolve()),
                        input_manifest_sha256=hashlib.sha256((inputs/"manifest.json").read_bytes()).hexdigest(),
                        projected_signature_count=len(signatures), detector_to_bit=mapping,
                        shots=manifest["shots"])
    out.mkdir(parents=True, exist_ok=False)
    with (out / "requests.txt").open("w") as f:
        f.write(str(len(masks)) + "\n")
        for mask in masks:
            native = bytes([1, 2]) + b"".join(((mask >> (plane_bits*k)) & ((1 << plane_bits)-1)).to_bytes(plane_bytes, "little") for k in range(u))
            f.write(f"{int.from_bytes(native, 'little'):0{2*len(native)}x}\n")
    (out / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n")


def validate(directory, output=None):
    metadata = json.loads((directory / "metadata.json").read_text())
    distance = metadata.get("distance", 3)
    _, _, u, *_, frame_bits = layout(distance)
    frame_bytes = (frame_bits+7)//8
    padding = frame_bytes*8-frame_bits
    edges = graph(distance)
    lines = (directory / "responses.txt").read_text().splitlines()
    if len(lines) != len(metadata["masks"]):
        raise ValueError("missing/extra decoded cases")
    observables = []
    for index, line in enumerate(lines):
        number, encoded = line.split()
        if int(number) != index: raise ValueError("case ordering mismatch")
        raw = bytes.fromhex(encoded)
        if len(raw) != 3+u*frame_bytes or raw[0] == 0 or int.from_bytes(raw[1:3], "big") == 0:
            raise ValueError("invalid native response")
        mask = obs = 0
        for k in range(u):
            packed = int.from_bytes(raw[3+frame_bytes*k:3+frame_bytes*(k+1)], "big")
            if packed & ((1 << padding)-1):
                raise ValueError("nonzero native serializer padding")
            bits = packed >> padding
            for slot in range(frame_bits):
                if bits & (1 << slot):
                    if (k, slot) not in edges:
                        raise ValueError(f"nonzero nonexistent correction bit case={index} frame={k} slot={slot}")
                    edge_mask, edge_obs = edges[k, slot]
                    mask ^= edge_mask
                    obs ^= edge_obs
        if mask != metadata["masks"][index]:
            raise ValueError(f"correction syndrome mismatch case={index}: {mask:x} != {metadata['masks'][index]:x}")
        if index < len(metadata["goldens"]):
            if obs != metadata["goldens"][index][1]:
                raise ValueError(f"elementary logical mismatch case={index}")
        else:
            observables.append([obs])
    if output is not None:
        output.write_text(json.dumps({
            "schema": "qshell.si1000.predictions/1",
            "input_manifest_sha256": metadata["input_manifest_sha256"],
            "decoder": f"helios-finite-memory-d{distance}-verilog",
            "predicted_observables": observables,
            "configuration": metadata["configuration"],
            "weights": "uniform two; SI1000 likelihoods not used",
            "verification": "zero and all elementary graph errors; every shot correction syndrome",
        }, indent=2) + "\n")
    print(f"PASS {len(metadata['goldens'])} elementary cases and {len(observables)} unfiltered shots")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    gen = sub.add_parser("prepare")
    gen.add_argument("--out", type=Path, required=True)
    gen.add_argument("--corpus", type=Path)
    gen.add_argument("--distance", type=int, default=3, choices=[3, 9])
    check = sub.add_parser("validate")
    check.add_argument("--directory", type=Path, required=True)
    check.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.command == "prepare": prepare(args.out, args.corpus, args.distance)
    else: validate(args.directory, args.out)


if __name__ == "__main__": main()
