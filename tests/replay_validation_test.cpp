#include "qshell/replay_validation.hpp"

#include <algorithm>
#include <cassert>
#include <cstdint>
#include <functional>
#include <stdexcept>
#include <vector>

namespace {
std::vector<std::uint8_t> bytes(const qshell::abi::record &record,
                                std::size_t bound) {
  std::vector<std::uint8_t> result;
  for (const auto &beat : qshell::abi::encode_record(record)) {
    for (std::size_t i = 0; i < qshell::abi::beat_bytes; ++i) {
      if ((beat.keep & (std::uint64_t{1} << i)) != 0) {
        result.push_back(beat.data[i]);
      }
    }
  }
  result.resize(bound, 0);
  return result;
}

qshell::abi::record make(std::uint32_t context, std::uint32_t schema,
                         std::size_t payload_size) {
  qshell::abi::record record;
  record.header.type = qshell::abi::record_class::correction;
  record.header.context_id = context;
  record.header.round_id = 9;
  record.header.schema_id = schema;
  record.header.source_endpoint_id = context + 100;
  record.header.destination_endpoint_id = context + 200;
  record.header.route_capability_id = context + 300;
  record.header.route_version = 7;
  record.payload.resize(payload_size, static_cast<std::uint8_t>(context));
  return record;
}

qshell::abi::record_header header(const qshell::abi::record &record) {
  return record.header;
}

std::vector<std::uint8_t>
pack_frames(const std::vector<qshell::abi::record> &records) {
  std::vector<std::uint8_t> packed;
  for (const auto &record : records) {
    for (const auto &beat : qshell::abi::encode_record(record)) {
      packed.insert(packed.end(), beat.data.begin(), beat.data.end());
    }
  }
  return packed;
}

void must_fail(const std::function<void()> &fn) {
  bool failed = false;
  try {
    fn();
  } catch (const std::runtime_error &) {
    failed = true;
  }
  assert(failed);
}
} // namespace

int main() {
  qshell::validate_replay_return_mode(false, false);
  qshell::validate_replay_return_mode(true, true);
  must_fail([] { qshell::validate_replay_return_mode(true, false); });
  must_fail([] { qshell::validate_replay_return_mode(false, true); });

  const auto small = make(1, 31, 3);
  const auto large = make(2, 42, 91);
  const std::vector<qshell::abi::record_header> expected{header(small),
                                                         header(large)};
  const std::vector<std::size_t> bounds{128, 256};
  const auto matched = qshell::match_replay_responses(
      {bytes(large, 256), bytes(small, 256)}, expected, bounds);
  assert(matched[0] == small && matched[1] == large);

  const auto packed = pack_frames({large, small});
  const auto packed_matched = qshell::match_packed_replay_responses(
      packed, expected, bounds, {small.payload, large.payload});
  assert(packed_matched[0] == small && packed_matched[1] == large);

  must_fail([&] {
    qshell::match_replay_responses({bytes(small, 256), bytes(small, 256)},
                                   expected, bounds);
  });
  must_fail([&] {
    qshell::match_replay_responses({bytes(large, 256), bytes(small, 256)},
                                   expected, bounds, {{0xff}, small.payload});
  });
  const std::vector<std::function<void(qshell::abi::record_header &)>>
      mutations = {[](auto &h) { ++h.context_id; },
                   [](auto &h) { ++h.schema_id; },
                   [](auto &h) { ++h.source_endpoint_id; },
                   [](auto &h) { ++h.destination_endpoint_id; },
                   [](auto &h) { ++h.route_capability_id; },
                   [](auto &h) { ++h.route_version; }};
  for (const auto &mutate : mutations) {
    must_fail([&] {
      auto unexpected = large;
      mutate(unexpected.header);
      qshell::match_replay_responses(
          {bytes(unexpected, 256), bytes(small, 256)}, expected, bounds);
    });
  }
  must_fail([&] {
    qshell::match_replay_responses({bytes(small, 256)}, expected, bounds);
  });
  must_fail([&] {
    qshell::match_replay_responses({bytes(large, 256), bytes(small, 256)},
                                   expected, {128, 64});
  });
  auto bad_tail = packed;
  bad_tail.back() = 0x7f;
  must_fail([&] {
    qshell::match_packed_replay_responses(bad_tail, expected, bounds,
                                          {small.payload, large.payload});
  });
  auto short_packed = packed;
  short_packed.resize(short_packed.size() - qshell::abi::beat_bytes);
  must_fail([&] {
    qshell::match_packed_replay_responses(short_packed, expected, bounds,
                                          {small.payload, large.payload});
  });
  const auto d3 = make(3, 73, 9);
  const auto d13 = make(13, 731, 731);
  const std::vector<qshell::abi::record_header> mixed_expected{header(d3),
                                                               header(d13)};
  const std::vector<std::size_t> mixed_bounds{64, 800};
  const auto mixed_stream = pack_frames({d13, d3});
  assert(mixed_stream.size() == 14 * qshell::abi::beat_bytes);
  const auto mixed_matched = qshell::match_packed_replay_responses(
      mixed_stream, mixed_expected, mixed_bounds, {d3.payload, d13.payload});
  assert(mixed_matched[0] == d3 && mixed_matched[1] == d13);

  for (const std::size_t routes : {1, 2, 4}) {
    std::vector<qshell::abi::record> group, returned;
    std::vector<qshell::abi::record_header> identities;
    std::vector<std::size_t> limits(routes, 800);
    std::vector<std::vector<std::uint8_t>> answers;
    for (std::size_t route = 0; route < routes; ++route) {
      group.push_back(make(static_cast<std::uint32_t>(route + 1), 731, 731));
      identities.push_back(header(group.back()));
      answers.push_back(group.back().payload);
    }
    returned.assign(group.rbegin(), group.rend());
    const auto grouped_stream = pack_frames(returned);
    assert(grouped_stream.size() == routes * 13 * qshell::abi::beat_bytes);
    const auto grouped = qshell::match_packed_replay_responses(
        grouped_stream, identities, limits, answers);
    assert(grouped == group);
  }
  auto missing_tail = mixed_stream;
  missing_tail.resize(missing_tail.size() - qshell::abi::beat_bytes);
  must_fail([&] {
    qshell::match_packed_replay_responses(
        missing_tail, mixed_expected, mixed_bounds, {d3.payload, d13.payload});
  });

  std::vector<qshell::abi::record> chunked_records;
  std::vector<qshell::abi::record_header> chunked_expected;
  std::vector<std::size_t> chunked_bounds;
  std::vector<std::vector<std::uint8_t>> chunked_answers;
  for (std::uint32_t context = 100; context < 140; ++context) {
    auto record = make(context, 731, 731);
    chunked_expected.push_back(header(record));
    chunked_bounds.push_back(800);
    chunked_answers.push_back(record.payload);
    chunked_records.push_back(std::move(record));
  }
  std::reverse(chunked_records.begin(), chunked_records.end());
  const auto chunked_stream = pack_frames(chunked_records);
  constexpr std::size_t pmtu_bytes = 4096;
  assert(chunked_stream.size() == 40 * 13 * qshell::abi::beat_bytes);
  assert(pmtu_bytes % (13 * qshell::abi::beat_bytes) != 0);
  assert(qshell::match_packed_replay_responses(chunked_stream, chunked_expected,
                                               chunked_bounds, chunked_answers)
             .size() == chunked_expected.size());

  auto truncated = bytes(small, 256);
  truncated.resize(qshell::abi::header_bytes - 1);
  must_fail([&] {
    qshell::match_replay_responses({truncated, bytes(large, 256)}, expected,
                                   bounds);
  });
}
