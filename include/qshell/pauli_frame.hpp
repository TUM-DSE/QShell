#pragma once

#include "qshell/abi.hpp"

#include <array>
#include <cstdint>
#include <optional>

namespace qshell::model {

inline constexpr std::size_t frame_context_slots = 4;
inline constexpr std::size_t frame_words_per_context = 4;
inline constexpr std::size_t frame_qubits_per_word = 64;
inline constexpr std::size_t maximum_frame_qubits =
    frame_words_per_context * frame_qubits_per_word;

enum class frame_error {
  none,
  invalid_context,
  unavailable_context,
  stale_generation,
  unsupported_schema,
  malformed_update,
  out_of_range,
};

struct frame_context {
  std::uint32_t context_id = 0;
  std::uint16_t qubit_count = 0;
  std::uint16_t physical_slot = 0;
  std::uint32_t generation = 0;
};

struct frame_word {
  std::uint64_t x = 0;
  std::uint64_t z = 0;
};

struct frame_commit_result {
  bool accepted = false;
  abi::record applied_update;
  frame_error error = frame_error::none;
};

class pauli_frame_model {
public:
  std::optional<frame_context> initialize(std::uint32_t context_id,
                                          std::uint16_t qubit_count);
  std::optional<frame_context> context(std::uint32_t context_id) const;
  std::optional<frame_word> read_word(std::uint32_t context_id,
                                      std::uint32_t generation,
                                      std::uint16_t word_index) const;
  bool clear(std::uint32_t context_id, std::uint32_t generation);
  bool release(std::uint32_t context_id, std::uint32_t generation);
  frame_commit_result commit(const abi::record &correction);
  void reset_epoch();

private:
  struct slot_state {
    bool bound = false;
    std::uint32_t context_id = 0;
    std::uint16_t qubit_count = 0;
    std::uint32_t generation = 0;
    std::array<frame_word, frame_words_per_context> words{};
  };

  std::optional<std::size_t> find_context(std::uint32_t context_id) const;
  std::array<slot_state, frame_context_slots> slots_{};
};

} // namespace qshell::model
