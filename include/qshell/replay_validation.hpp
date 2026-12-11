#pragma once

#include "qshell/abi.hpp"

#include <cstddef>
#include <vector>

namespace qshell {

// Reject a CLI replay transport that does not match the static image feature.
void validate_replay_return_mode(bool request_packed, bool image_packed);

// Decode a bounded response window, then associate each record with exactly
// one expected header. Arrival order is deliberately irrelevant.
std::vector<abi::record> match_replay_responses(
    const std::vector<std::vector<std::uint8_t>> &windows,
    const std::vector<abi::record_header> &expected,
    const std::vector<std::size_t> &response_bounds,
    const std::vector<std::vector<std::uint8_t>> &known_answers = {});

// Parse individually beat-aligned QShell records captured in one packed host
// return transfer, then apply the same order-independent identity/KAT checks.
std::vector<abi::record> match_packed_replay_responses(
    const std::vector<std::uint8_t> &beat_stream,
    const std::vector<abi::record_header> &expected,
    const std::vector<std::size_t> &response_bounds,
    const std::vector<std::vector<std::uint8_t>> &known_answers = {});

} // namespace qshell
