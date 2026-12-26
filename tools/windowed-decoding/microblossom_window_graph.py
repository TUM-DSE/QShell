"""MicroBlossom decoding graphs for sliding-window decoding.

The window graph is the disjoint union of the Z-detector graphs of the
windows of windowed_decoding.plan_windows(): edges into committed layers are
dropped, edges past the window end become boundary edges (an edge to a
virtual vertex). Weights are the DEM weights quantised to even integers. The
per-edge window table says whether an edge is committed, whether it flips the
observable and which bit of the next window's request it toggles.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path

import numpy as np

import windowed_decoding as wd

NONE = 0xFFFF


def build(experiment, commit_layers, buffer_layers, max_half_weight):
    windows = wd.plan_windows(experiment, commit_layers, buffer_layers)
    coords = experiment.circuit.get_detector_coordinates()
    # Weight scale shared by all windows.
    w_max = max(
        attributes["weight"]
        for window in windows
        for _, _, attributes in window.matching.edges()
        if attributes["weight"] < 1e8
    )

    def quantise(weight):
        return 2 * max(1, int(round(weight / w_max * max_half_weight)))

    vertices = []  # (window, local detector)
    vertex_of = {}
    window_edges = []
    for window in windows:
        edges = [
            (u, v, a)
            for u, v, a in window.matching.edges()
            if a["weight"] < 1e8
        ]
        # Z component: detectors connected to an edge that flips the observable.
        adjacency = {}
        for u, v, _ in edges:
            adjacency.setdefault(u, set())
            if v is not None:
                adjacency[u].add(v)
                adjacency.setdefault(v, set()).add(u)
        seeds = {u for u, _, a in edges if a["fault_ids"]} | {
            v for _, v, a in edges if a["fault_ids"] and v is not None
        }
        component = set()
        stack = list(seeds)
        while stack:
            node = stack.pop()
            if node in component:
                continue
            component.add(node)
            stack.extend(adjacency.get(node, ()))
        for local in sorted(component):
            vertex_of[(window.index, local)] = len(vertices)
            vertices.append((window.index, local))
        window_edges.append([(u, v, a) for u, v, a in edges if u in component])
    regular = len(vertices)
    virtual_of = {}
    weighted = []
    info = []
    positions = [None] * regular
    for index, (w, local) in enumerate(vertices):
        x, y, t = coords[windows[w].first + local][:3]
        positions[index] = [float(x) + 20.0 * w, float(y), float(t)]
    for window, edges in zip(windows, window_edges):
        layer = experiment.layer
        for u, v, a in edges:
            left = vertex_of[(window.index, u)]
            if v is None:
                # One boundary vertex per window and layer keeps the graph within
                # the decoder's 10-bit node index (and the R5's tightly coupled
                # memory); a boundary vertex absorbs any number of matches.
                key = (window.index, int(layer[window.first + u]))
                if key not in virtual_of:
                    virtual_of[key] = regular + len(virtual_of)
                    x, y, t = positions[left]
                    positions.append([20.0 * window.index - 2.0, -2.0, t])
                right = virtual_of[key]
            else:
                right = vertex_of[(window.index, v)]
            weighted.append([left, right, quantise(a["weight"])])
            u_global = window.first + u
            v_global = None if v is None else window.first + v
            u_committed = layer[u_global] < window.commit_layer
            v_committed = v_global is not None and layer[v_global] < window.commit_layer
            committed = window.final or u_committed or v_committed
            residual = None
            if (
                committed
                and not window.final
                and v_global is not None
                and u_committed != v_committed
            ):
                detector = v_global if u_committed else u_global
                local = detector - windows[window.index + 1].first
                residual = (wd.BITMAP_WORD + local // 64, local % 64)
            info.append(
                {
                    "window": window.index,
                    "committed": bool(committed),
                    "observable": bool(a["fault_ids"]),
                    "residual": residual,
                }
            )
    vertex_num = regular + len(virtual_of)
    assert len(positions) == vertex_num
    bitmap_words = max((w.last - w.first + 63) // 64 for w in windows)
    window_table = []
    for window in windows:
        count = window.last - window.first
        window_table.append(
            {
                "first": window.first,
                "detectors": count,
                "commit_layer": int(window.commit_layer),
                "final": bool(window.final),
                "vertex_of_detector": [
                    vertex_of.get((window.index, local), NONE) for local in range(count)
                ],
            }
        )
    return {
        "initializer": {
            "vertex_num": vertex_num,
            "weighted_edges": weighted,
            "virtual_vertices": sorted(virtual_of.values()),
        },
        "positions": positions,
    }, {
        "windows": window_table,
        "bitmap_words": bitmap_words,
        "edges": info,
        "regular_vertices": regular,
        "w_max": w_max,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--distance", type=int, default=5)
    parser.add_argument("--rounds", type=int, default=19)
    parser.add_argument("--p", type=float, default=0.001)
    parser.add_argument("--commit-layers", type=int)
    parser.add_argument("--buffer-layers", type=int)
    parser.add_argument("--max-half-weight", type=int, default=7)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    experiment = wd.make_experiment(args.distance, args.rounds, args.p, 1, 1)
    buffer_layers = args.buffer_layers or args.distance
    initializer, table = build(
        experiment, args.commit_layers, buffer_layers, args.max_half_weight
    )
    table["parameters"] = {
        "code": "surface_code:rotated_memory_z",
        "noise": "qldpc SI1000NoiseModel",
        "distance": args.distance,
        "rounds": args.rounds,
        "p": args.p,
        "commit_layers": args.commit_layers,
        "buffer_layers": buffer_layers if args.commit_layers else None,
        "max_half_weight": args.max_half_weight,
    }
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / "initializer.json").write_text(json.dumps(initializer))
    (args.output / "window-table.json").write_text(json.dumps(table))
    ini = initializer["initializer"]
    print(
        f"vertices={ini['vertex_num']} regular={table['regular_vertices']} "
        f"virtual={len(ini['virtual_vertices'])} edges={len(ini['weighted_edges'])} "
        f"bitmap_words={table['bitmap_words']} "
        f"sha={hashlib.sha256((args.output / 'initializer.json').read_bytes()).hexdigest()[:16]}"
    )


if __name__ == "__main__":
    main()
