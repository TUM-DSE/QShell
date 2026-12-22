#include "qshell/pauli_frame.hpp"

#include <cassert>
#include <cstdint>
#include <vector>

namespace {

qshell::abi::record
correction(std::uint32_t context_id, std::uint32_t generation,
           std::vector<qshell::abi::pauli_frame_update_entry> entries) {
  qshell::abi::record value;
  value.header.type = qshell::abi::record_class::correction;
  value.header.flags = qshell::abi::flag_end_of_round;
  value.header.context_id = context_id;
  value.header.schema_id = qshell::abi::schema_pauli_frame_xor;
  value.payload = qshell::abi::encode_pauli_frame_update_payload(
      {generation, std::move(entries)});
  return value;
}

qshell::abi::record syndrome(std::uint32_t context_id, std::uint32_t round_id,
                             std::uint32_t sequence, std::size_t bytes) {
  qshell::abi::record value;
  value.header.type = qshell::abi::record_class::syndrome;
  value.header.flags = qshell::abi::flag_end_of_round;
  value.header.context_id = context_id;
  value.header.round_id = round_id;
  value.header.record_sequence = sequence;
  value.header.schema_id = 0x7f010001u;
  value.payload.assign(bytes, 0);
  return value;
}

qshell::abi::record
window_commit(std::uint32_t context_id, std::uint32_t generation,
              std::uint32_t round_id,
              std::vector<qshell::abi::pauli_frame_update_entry> entries,
              std::vector<qshell::abi::pauli_frame_residual_entry> residuals,
              bool end_of_round = true) {
  qshell::abi::record value;
  value.header.type = qshell::abi::record_class::correction;
  value.header.flags = end_of_round ? qshell::abi::flag_end_of_round : 0;
  value.header.context_id = context_id;
  value.header.round_id = round_id;
  value.header.schema_id = qshell::abi::schema_pauli_frame_xor;
  value.payload = qshell::abi::encode_pauli_frame_update_payload(
      {generation, std::move(entries), std::move(residuals)});
  return value;
}

void residual_forwarding() {
  using qshell::model::frame_error;
  using qshell::model::pauli_frame_model;
  using qshell::model::residual_action;

  // Residual entries follow the frame entries; an empty commit is legal.
  const qshell::abi::pauli_frame_update_payload payload{
      3, {{0, 1, 0}}, {{1, 0x8000000000000001ULL}, {4, 2}}};
  const auto encoded = qshell::abi::encode_pauli_frame_update_payload(payload);
  assert(encoded.size() == 8 + 20 + 24);
  assert(encoded[4] == 1 && encoded[6] == 2);
  assert(qshell::abi::decode_pauli_frame_update_payload(encoded) == payload);
  assert(qshell::abi::encode_pauli_frame_update_payload({3, {}, {}}).size() ==
         8);
  for (const auto &bad : std::vector<qshell::abi::pauli_frame_update_payload>{
           {3, {}, {{1, 0}}},
           {3, {}, {{2, 1}, {2, 1}}},
           {3, {}, {{512, 1}}},
           {3, {}, {{0, 1}, {1, 1}, {2, 1}, {3, 1}, {4, 1}}}}) {
    bool rejected = false;
    try {
      (void)qshell::abi::encode_pauli_frame_update_payload(bad);
    } catch (const qshell::abi::codec_error &) {
      rejected = true;
    }
    assert(rejected);
  }

  pauli_frame_model frame;
  assert(frame.initialize(0x70, 1, true));
  assert(frame.initialize(0x71, 1, false));

  // Without forwarding a context never holds and never accepts residuals.
  auto plain = syndrome(0x71, 0, 0, 16);
  assert(frame.forward_syndrome(plain) == residual_action::pass);
  assert(frame.forward_syndrome(plain) == residual_action::pass);
  assert(frame.commit(window_commit(0x71, 1, 0, {}, {{0, 1}})).error ==
         frame_error::residual_rejected);

  // Window 5 opens the stream; window 6 waits for its commit.
  auto first = syndrome(0x70, 5, 0, 24);
  assert(frame.forward_syndrome(first) == residual_action::pass);
  auto second = syndrome(0x70, 6, 0, 24);
  second.payload[9] = 0xff;
  assert(frame.forward_syndrome(second) == residual_action::hold);
  // Continuation records of a window are never held or modified.
  auto continuation = syndrome(0x70, 5, 1, 24);
  assert(frame.forward_syndrome(continuation) == residual_action::pass);
  // Residuals only on the end-of-round commit of the awaited window.
  assert(frame.commit(window_commit(0x70, 1, 5, {}, {{1, 1}}, false)).error ==
         frame_error::residual_rejected);
  assert(frame.commit(window_commit(0x70, 1, 4, {}, {{1, 1}})).error ==
         frame_error::residual_rejected);
  const auto committed = frame.commit(window_commit(
      0x70, 1, 5, {{0, 1, 0}}, {{1, 0x0000000000000f01ULL}, {5, 1}}));
  assert(committed.accepted);
  assert(frame.read_word(0x70, 1, 0)->x == 1);
  assert(frame.forward_syndrome(second) == residual_action::apply);
  assert(second.payload[8] == 0x01 && second.payload[9] == 0xf0);
  assert(second.payload[16] == 0);
  // Word 5 lies beyond this 24-byte request and is not applied.
  assert(second.payload.size() == 24);

  // An empty commit releases the next window without changing it.
  assert(frame.commit(window_commit(0x70, 1, 6, {}, {})).accepted);
  auto third = syndrome(0x70, 7, 0, 24);
  const auto before = third.payload;
  assert(frame.forward_syndrome(third) == residual_action::pass);
  assert(third.payload == before);

  // Clear releases a held window and discards pending residuals.
  auto fourth = syndrome(0x70, 8, 0, 24);
  assert(frame.forward_syndrome(fourth) == residual_action::hold);
  assert(frame.clear(0x70, 1));
  assert(frame.forward_syndrome(fourth) == residual_action::pass);
}

} // namespace

int main() {
  residual_forwarding();
  using qshell::abi::codec_error;
  using qshell::abi::pauli_frame_update_entry;
  using qshell::abi::pauli_frame_update_payload;
  using qshell::model::frame_error;
  using qshell::model::pauli_frame_model;

  const pauli_frame_update_payload payload{
      7, {{0, 0x0123456789abcdefULL, 0xfedcba9876543210ULL}, {2, 0x2, 0x1}}};
  const auto encoded = qshell::abi::encode_pauli_frame_update_payload(payload);
  assert(encoded.size() == 48);
  assert(encoded[0] == 7 && encoded[4] == 2 && encoded[6] == 0);
  assert(qshell::abi::decode_pauli_frame_update_payload(encoded) == payload);

  for (auto malformed : std::vector<std::vector<std::uint8_t>>{
           {}, std::vector<std::uint8_t>(8, 0), encoded}) {
    if (malformed == encoded) {
      malformed[6] = 1;
    }
    bool rejected = false;
    try {
      (void)qshell::abi::decode_pauli_frame_update_payload(malformed);
    } catch (const codec_error &) {
      rejected = true;
    }
    assert(rejected);
  }
  bool noncanonical_rejected = false;
  try {
    (void)qshell::abi::encode_pauli_frame_update_payload(
        {1, {{1, 1, 0}, {1, 0, 1}}});
  } catch (const codec_error &) {
    noncanonical_rejected = true;
  }
  assert(noncanonical_rejected);

  pauli_frame_model frame;
  const auto context = frame.initialize(0x10, 130);
  assert(context && context->physical_slot == 0 && context->generation == 1);
  assert(!frame.initialize(0x10, 64));
  assert(!frame.initialize(0x11, 0));

  auto applied = correction(0x10, 1, {{0, 1, 2}, {2, 2, 1}});
  const auto committed = frame.commit(applied);
  assert(committed.accepted && committed.applied_update == applied);
  assert(frame.read_word(0x10, 1, 0)->x == 1);
  assert(frame.read_word(0x10, 1, 0)->z == 2);
  assert(frame.read_word(0x10, 1, 2)->x == 2);
  assert(frame.read_word(0x10, 1, 2)->z == 1);

  // Any invalid entry rejects the complete record before an earlier valid
  // entry can mutate memory.
  const auto before = *frame.read_word(0x10, 1, 0);
  const auto bad_index =
      frame.commit(correction(0x10, 1, {{0, 4, 8}, {3, 1, 0}}));
  assert(!bad_index.accepted && bad_index.error == frame_error::out_of_range);
  assert(frame.read_word(0x10, 1, 0)->x == before.x);
  assert(frame.read_word(0x10, 1, 0)->z == before.z);
  const auto bad_final_mask = frame.commit(correction(0x10, 1, {{2, 4, 0}}));
  assert(!bad_final_mask.accepted &&
         bad_final_mask.error == frame_error::out_of_range);
  assert(!frame.commit(correction(0x10, 2, {{0, 1, 0}})).accepted);

  auto unsupported = applied;
  unsupported.header.schema_id = 0x7f010002u;
  assert(frame.commit(unsupported).error == frame_error::unsupported_schema);
  auto wrong_class = applied;
  wrong_class.header.type = qshell::abi::record_class::syndrome;
  assert(frame.commit(wrong_class).error == frame_error::malformed_update);

  const auto other = frame.initialize(0x20, 64);
  assert(other && other->physical_slot == 1 && other->generation == 1);
  assert(frame.commit(correction(0x20, 1, {{0, 0x80, 0}})).accepted);
  assert(frame.read_word(0x20, 1, 0)->x == 0x80);
  assert(frame.read_word(0x10, 1, 0)->x == before.x);

  assert(frame.clear(0x10, 1));
  assert(frame.read_word(0x10, 1, 0)->x == 0);
  assert(frame.read_word(0x10, 1, 2)->z == 0);
  assert(!frame.clear(0x10, 2));
  assert(frame.release(0x10, 1));
  assert(!frame.context(0x10));
  const auto reused = frame.initialize(0x30, 256);
  assert(reused && reused->physical_slot == 0 && reused->generation == 2);
  for (std::uint16_t word = 0; word < 4; ++word) {
    const auto state = frame.read_word(0x30, 2, word);
    assert(state && state->x == 0 && state->z == 0);
  }

  const auto four_words =
      correction(0x30, 2, {{0, 1, 2}, {1, 4, 8}, {2, 16, 32}, {3, 64, 128}});
  assert(frame.commit(four_words).accepted);
  assert(frame.read_word(0x30, 2, 3)->z == 128);

  assert(frame.initialize(0x40, 1));
  assert(frame.initialize(0x50, 1));
  assert(!frame.initialize(0x60, 1));
  frame.reset_epoch();
  assert(!frame.context(0x20));
  const auto reset_context = frame.initialize(0x60, 64);
  assert(reset_context && reset_context->physical_slot == 0 &&
         reset_context->generation == 1);
}
