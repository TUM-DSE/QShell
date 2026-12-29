"""Behavioral checks of the lattice-surgery circuit and its decoder graph."""

import numpy as np
import pytest
import stim
from qldpc.circuits.noise_model import SI1000NoiseModel

from experiment import decoder_graph
from lattice_surgery import Program, build


@pytest.fixture(scope="module")
def noisy():
    circuit, _ = build(Program())
    return SI1000NoiseModel(p=1e-3).noisy_circuit(circuit)


def test_noiseless_circuit_is_deterministic():
    circuit, _ = build(Program())
    # Stim rejects non-deterministic detectors and observables when building the model.
    circuit.detector_error_model()
    detectors, observables = circuit.compile_detector_sampler().sample(
        64, separate_observables=True
    )
    assert not detectors.any() and not observables.any()
    assert circuit.num_observables == 3


@pytest.mark.parametrize("observable", range(3))
def test_every_observable_has_distance_three(noisy, observable):
    dem = noisy.detector_error_model(decompose_errors=True)
    kept = stim.DetectorErrorModel()
    for instruction in dem.flattened():
        if instruction.type == "error":
            targets = [
                t
                for t in instruction.targets_copy()
                if not (t.is_logical_observable_id() and t.val != observable)
            ]
            instruction = stim.DemInstruction("error", instruction.args_copy(), targets)
        kept.append(instruction)
    assert len(kept.shortest_graphlike_error()) == 3


def test_decoder_graph_uses_even_weights_and_one_virtual_vertex_per_boundary_edge(
    noisy,
):
    graph = decoder_graph(noisy, noisy.detector_error_model(decompose_errors=True))
    init = graph["initializer"]
    virtual = set(init["virtual_vertices"])
    assert len(graph["positions"]) == init["vertex_num"]
    assert all(w > 0 and w % 2 == 0 and w <= 14 for _, _, w in init["weighted_edges"])
    degree = {v: 0 for v in virtual}
    for u, v, _ in init["weighted_edges"]:
        assert u not in virtual
        if v in virtual:
            degree[v] += 1
    assert set(degree.values()) == {1}


def test_seam_outcome_is_the_product_of_the_patch_logicals():
    """A logical X on patch A before the merge flips the ZZ outcome and Z_A, but not Z_B."""
    circuit, _ = build(Program(pre=1, merge=3, post=1))
    d = 3
    # A logical X on patch A (a column of X) after the reset, as a certain error so the
    # sampler reports it against the noiseless reference. Data qubit (r, c) has id r*d + c.
    flip = stim.Circuit()
    flip.append("X_ERROR", [r * d for r in range(d)], 1.0)
    text = str(circuit).split("TICK", 1)
    flipped = stim.Circuit(text[0] + "TICK\n" + str(flip) + "\nTICK" + text[1])
    detectors, observables = flipped.compile_detector_sampler().sample(
        8, separate_observables=True
    )
    assert not detectors.any()
    assert np.all(observables == [True, True, False])
