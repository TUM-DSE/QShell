#include "qshell/replay_validation.hpp"

#include <algorithm>
#include <cstdint>
#include <stdexcept>

namespace qshell {
namespace {

std::uint32_t read_u32(const std::vector<std::uint8_t> &bytes,
                       std::size_t offset) {
  if (offset > bytes.size() || bytes.size() - offset < 4) {
    throw std::runtime_error("response record header is truncated");
  }
  std::uint32_t value = 0;
  for (std::size_t i = 0; i < 4; ++i) {
    value |= static_cast<std::uint32_t>(bytes[offset + i]) << (8 * i);
  }
  return value;
}

std::vector<abi::axis_beat> frame(const std::vector<std::uint8_t> &window,
                                  std::size_t bound) {
  if (window.size() < abi::header_bytes) {
    throw std::runtime_error("response window has no complete record header");
  }
  const auto payload = read_u32(window, abi::offset::payload_bytes);
  if (payload > bound || abi::header_bytes > bound - payload) {
    throw std::runtime_error("response exceeds its stream response bound");
  }
  const auto length = abi::header_bytes + static_cast<std::size_t>(payload);
  if (length > window.size()) {
    throw std::runtime_error("response record is truncated");
  }
  std::vector<abi::axis_beat> beats;
  for (std::size_t pos = 0; pos < length; pos += abi::beat_bytes) {
    const auto count = std::min(abi::beat_bytes, length - pos);
    abi::axis_beat beat;
    std::copy_n(window.begin() + static_cast<std::ptrdiff_t>(pos), count,
                beat.data.begin());
    beat.keep =
        count == abi::beat_bytes ? UINT64_MAX : (std::uint64_t{1} << count) - 1;
    beat.last = pos + count == length;
    beats.push_back(beat);
  }
  return beats;
}

} // namespace

void validate_replay_return_mode(bool request_packed, bool image_packed) {
  if (request_packed && !image_packed) {
    throw std::runtime_error("--packed-return requires a QShell image "
                             "advertising packed host return");
  }
  if (!request_packed && image_packed) {
    throw std::runtime_error(
        "this QShell image requires the packed host-return replay mode");
  }
}

std::vector<abi::record> match_replay_responses(
    const std::vector<std::vector<std::uint8_t>> &windows,
    const std::vector<abi::record_header> &expected,
    const std::vector<std::size_t> &response_bounds,
    const std::vector<std::vector<std::uint8_t>> &known_answers) {
  if (windows.size() != expected.size() ||
      expected.size() != response_bounds.size() || expected.empty() ||
      (!known_answers.empty() && known_answers.size() != expected.size())) {
    throw std::runtime_error(
        "response batch geometry does not match expected streams");
  }
  std::vector<abi::record> matched(expected.size());
  std::vector<bool> seen(expected.size(), false);
  const auto max_bound =
      *std::max_element(response_bounds.begin(), response_bounds.end());
  for (const auto &window : windows) {
    auto record = abi::decode_record(frame(window, max_bound), max_bound);
    bool found = false;
    for (std::size_t i = 0; i < expected.size(); ++i) {
      const auto &actual = record.header;
      const auto &identity = expected[i];
      if (actual.type == identity.type &&
          actual.context_id == identity.context_id &&
          actual.round_id == identity.round_id &&
          actual.schema_id == identity.schema_id &&
          actual.source_endpoint_id == identity.source_endpoint_id &&
          actual.destination_endpoint_id == identity.destination_endpoint_id &&
          actual.route_capability_id == identity.route_capability_id &&
          actual.route_version == identity.route_version &&
          actual.record_sequence == identity.record_sequence) {
        if (seen[i]) {
          throw std::runtime_error("duplicate replay response identity");
        }
        if (abi::header_bytes + record.payload.size() > response_bounds[i]) {
          throw std::runtime_error(
              "response exceeds its stream response bound");
        }
        if (!known_answers.empty() && record.payload != known_answers[i]) {
          throw std::runtime_error(
              "response payload differs from known answer");
        }
        matched[i] = std::move(record);
        seen[i] = true;
        found = true;
        break;
      }
    }
    if (!found) {
      throw std::runtime_error("unexpected replay response identity");
    }
  }
  if (std::find(seen.begin(), seen.end(), false) != seen.end()) {
    throw std::runtime_error("missing replay response identity");
  }
  return matched;
}

std::vector<abi::record> match_packed_replay_responses(
    const std::vector<std::uint8_t> &beat_stream,
    const std::vector<abi::record_header> &expected,
    const std::vector<std::size_t> &response_bounds,
    const std::vector<std::vector<std::uint8_t>> &known_answers) {
  constexpr std::size_t beat_bytes = abi::beat_bytes;
  if (expected.empty() || expected.size() != response_bounds.size() ||
      (!known_answers.empty() && known_answers.size() != expected.size()) ||
      beat_stream.empty() || beat_stream.size() % beat_bytes != 0) {
    throw std::runtime_error("invalid packed host-return stream geometry");
  }
  const auto max_bound =
      *std::max_element(response_bounds.begin(), response_bounds.end());
  std::vector<std::vector<std::uint8_t>> records;
  std::size_t offset = 0;
  while (offset < beat_stream.size() && records.size() < expected.size()) {
    if (beat_stream.size() - offset < abi::header_bytes) {
      throw std::runtime_error("packed response has a truncated header");
    }
    const auto payload =
        read_u32(beat_stream, offset + abi::offset::payload_bytes);
    if (payload > max_bound || abi::header_bytes > max_bound - payload) {
      throw std::runtime_error("packed response exceeds manifest bound");
    }
    const auto length = abi::header_bytes + static_cast<std::size_t>(payload);
    const auto aligned_length =
        ((length + beat_bytes - 1) / beat_bytes) * beat_bytes;
    if (aligned_length > beat_stream.size() - offset) {
      throw std::runtime_error(
          "packed response is truncated before its beat boundary");
    }
    for (std::size_t pad = length; pad < aligned_length; ++pad) {
      if (beat_stream[offset + pad] != 0) {
        throw std::runtime_error("packed response tail padding is not zero");
      }
    }
    records.emplace_back(
        beat_stream.begin() + static_cast<std::ptrdiff_t>(offset),
        beat_stream.begin() + static_cast<std::ptrdiff_t>(offset + length));
    offset += aligned_length;
  }
  if (records.size() != expected.size() || offset != beat_stream.size()) {
    throw std::runtime_error(
        "packed host-return stream has missing or unexpected records");
  }
  return match_replay_responses(records, expected, response_bounds,
                                known_answers);
}

} // namespace qshell
