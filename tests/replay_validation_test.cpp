#include "qshell/replay_validation.hpp"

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
  const auto small = make(1, 31, 3);
  const auto large = make(2, 42, 91);
  const std::vector<qshell::abi::record_header> expected{header(small),
                                                         header(large)};
  const std::vector<std::size_t> bounds{128, 256};
  const auto matched = qshell::match_replay_responses(
      {bytes(large, 256), bytes(small, 256)}, expected, bounds);
  assert(matched[0] == small && matched[1] == large);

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
  auto truncated = bytes(small, 256);
  truncated.resize(qshell::abi::header_bytes - 1);
  must_fail([&] {
    qshell::match_replay_responses({truncated, bytes(large, 256)}, expected,
                                   bounds);
  });
}
