#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace qshell {

enum class code_family {
  surface,
  qldpc,
};

enum class decoder_class {
  union_find,
  mwpm,
  belief_propagation,
};

struct stream_schema {
  std::string id;
  std::vector<std::string> identity_fields;
  bool has_round_marker = true;
};

struct timing_contract {
  std::uint64_t decoder_latency_ns = 0;
  std::uint64_t service_rate_per_second = 0;
  std::uint32_t max_streams = 1;
};

struct decoder_manifest {
  std::string name;
  code_family code = code_family::surface;
  decoder_class decoder = decoder_class::union_find;
  std::uint32_t distance = 0;
  std::string fpga_target;
  std::string slot_class;
  stream_schema syndrome_schema;
  stream_schema correction_schema;
  timing_contract timing;
};

struct decoder_request {
  code_family code = code_family::surface;
  decoder_class decoder = decoder_class::union_find;
  std::uint32_t distance = 0;
  std::uint64_t deadline_ns = 1000;
  stream_schema syndrome_schema;
  stream_schema correction_schema;
};

bool compatible(const decoder_manifest &manifest,
                const decoder_request &request);
std::string describe(const decoder_manifest &manifest);

std::vector<std::uint8_t> parse_hex_bytes(const std::string &hex);
std::string to_hex_string(const std::vector<std::uint8_t> &bytes,
                          std::size_t max_bytes = 0);

} // namespace qshell
