#pragma once

#include "qshell/abi.hpp"

#include <cstddef>
#include <vector>

namespace qshell {

// Decode a bounded response window, then associate each record with exactly
// one expected header. Arrival order is deliberately irrelevant.
std::vector<abi::record> match_replay_responses(
    const std::vector<std::vector<std::uint8_t>> &windows,
    const std::vector<abi::record_header> &expected,
    const std::vector<std::size_t> &response_bounds,
    const std::vector<std::vector<std::uint8_t>> &known_answers = {});

} // namespace qshell
