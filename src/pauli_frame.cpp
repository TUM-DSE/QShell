#include "qshell/pauli_frame.hpp"

#include <limits>

namespace qshell::model {

std::optional<std::size_t>
pauli_frame_model::find_context(std::uint32_t context_id) const {
  for (std::size_t slot = 0; slot < slots_.size(); ++slot) {
    if (slots_[slot].bound && slots_[slot].context_id == context_id) {
      return slot;
    }
  }
  return std::nullopt;
}

std::optional<frame_context>
pauli_frame_model::initialize(std::uint32_t context_id,
                              std::uint16_t qubit_count,
                              bool residual_forwarding) {
  if (context_id == 0 || qubit_count == 0 ||
      qubit_count > maximum_frame_qubits || find_context(context_id)) {
    return std::nullopt;
  }
  for (std::size_t slot = 0; slot < slots_.size(); ++slot) {
    auto &state = slots_[slot];
    if (state.bound ||
        state.generation == std::numeric_limits<std::uint32_t>::max()) {
      continue;
    }
    state.bound = true;
    state.context_id = context_id;
    state.qubit_count = qubit_count;
    state.generation = state.generation == 0 ? 1 : state.generation + 1;
    state.words = {};
    state.residual_forwarding = residual_forwarding;
    state.residual = residual_state::open;
    state.residuals.clear();
    return frame_context{context_id, qubit_count,
                         static_cast<std::uint16_t>(slot), state.generation};
  }
  return std::nullopt;
}

std::optional<frame_context>
pauli_frame_model::context(std::uint32_t context_id) const {
  const auto slot = find_context(context_id);
  if (!slot) {
    return std::nullopt;
  }
  const auto &state = slots_[*slot];
  return frame_context{context_id, state.qubit_count,
                       static_cast<std::uint16_t>(*slot), state.generation};
}

std::optional<frame_word>
pauli_frame_model::read_word(std::uint32_t context_id, std::uint32_t generation,
                             std::uint16_t word_index) const {
  const auto slot = find_context(context_id);
  if (!slot || slots_[*slot].generation != generation) {
    return std::nullopt;
  }
  const auto words =
      (static_cast<std::size_t>(slots_[*slot].qubit_count) + 63) / 64;
  if (word_index >= words) {
    return std::nullopt;
  }
  return slots_[*slot].words[word_index];
}

bool pauli_frame_model::clear(std::uint32_t context_id,
                              std::uint32_t generation) {
  const auto slot = find_context(context_id);
  if (!slot || slots_[*slot].generation != generation) {
    return false;
  }
  slots_[*slot].words = {};
  slots_[*slot].residual = residual_state::open;
  slots_[*slot].residuals.clear();
  return true;
}

bool pauli_frame_model::release(std::uint32_t context_id,
                                std::uint32_t generation) {
  const auto slot = find_context(context_id);
  if (!slot || slots_[*slot].generation != generation) {
    return false;
  }
  auto &state = slots_[*slot];
  state.words = {};
  state.residual_forwarding = false;
  state.residual = residual_state::open;
  state.residuals.clear();
  state.bound = false;
  state.context_id = 0;
  state.qubit_count = 0;
  return true;
}

frame_commit_result pauli_frame_model::commit(const abi::record &correction) {
  if (correction.header.type != abi::record_class::correction) {
    return {false, {}, frame_error::malformed_update};
  }
  if (correction.header.schema_id != abi::schema_pauli_frame_xor) {
    return {false, {}, frame_error::unsupported_schema};
  }
  const auto slot = find_context(correction.header.context_id);
  if (!slot) {
    return {false, {}, frame_error::unavailable_context};
  }

  abi::pauli_frame_update_payload update;
  try {
    update = abi::decode_pauli_frame_update_payload(correction.payload);
  } catch (const abi::codec_error &) {
    return {false, {}, frame_error::malformed_update};
  }
  auto &state = slots_[*slot];
  if (update.frame_generation != state.generation) {
    return {false, {}, frame_error::stale_generation};
  }
  const auto words = (static_cast<std::size_t>(state.qubit_count) + 63) / 64;
  const auto valid_final_bits = state.qubit_count % 64;
  for (const auto &entry : update.entries) {
    if (entry.word_index >= words) {
      return {false, {}, frame_error::out_of_range};
    }
    if (entry.word_index + 1 == words && valid_final_bits != 0) {
      const auto valid_mask =
          (std::uint64_t{1} << valid_final_bits) - std::uint64_t{1};
      if ((entry.x_mask & ~valid_mask) != 0 ||
          (entry.z_mask & ~valid_mask) != 0) {
        return {false, {}, frame_error::out_of_range};
      }
    }
  }

  const bool window_commit =
      state.residual_forwarding &&
      (correction.header.flags & abi::flag_end_of_round) != 0 &&
      state.residual == residual_state::awaiting &&
      state.residual_round == correction.header.round_id;
  if (!update.residuals.empty() && !window_commit) {
    return {false, {}, frame_error::residual_rejected};
  }

  for (const auto &entry : update.entries) {
    state.words[entry.word_index].x ^= entry.x_mask;
    state.words[entry.word_index].z ^= entry.z_mask;
  }
  if (window_commit) {
    state.residual = residual_state::ready;
    state.residual_round = correction.header.round_id + 1;
    state.residuals = update.residuals;
  }
  return {true, correction, frame_error::none};
}

residual_action pauli_frame_model::forward_syndrome(abi::record &syndrome) {
  if (syndrome.header.type != abi::record_class::syndrome ||
      syndrome.header.record_sequence != 0) {
    return residual_action::pass;
  }
  const auto slot = find_context(syndrome.header.context_id);
  if (!slot || !slots_[*slot].residual_forwarding) {
    return residual_action::pass;
  }
  auto &state = slots_[*slot];
  if (state.residual == residual_state::awaiting) {
    return residual_action::hold;
  }
  const bool apply = state.residual == residual_state::ready &&
                     state.residual_round == syndrome.header.round_id &&
                     !state.residuals.empty();
  if (apply) {
    for (const auto &residual : state.residuals) {
      for (std::size_t byte = 0; byte < 8; ++byte) {
        const auto offset =
            static_cast<std::size_t>(residual.word_index) * 8 + byte;
        if (offset < syndrome.payload.size()) {
          syndrome.payload[offset] ^=
              static_cast<std::uint8_t>(residual.mask >> (8 * byte));
        }
      }
    }
  }
  state.residual = residual_state::awaiting;
  state.residual_round = syndrome.header.round_id;
  state.residuals.clear();
  return apply ? residual_action::apply : residual_action::pass;
}

void pauli_frame_model::reset_epoch() { slots_ = {}; }

} // namespace qshell::model
