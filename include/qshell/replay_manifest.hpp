#pragma once

#include <cstddef>
#include <cstdint>
#include <istream>
#include <string>
#include <vector>

namespace qshell {

struct replay_stream_spec {
  std::uint32_t endpoint = 0;
  std::uint32_t region = 0;
  std::uint32_t source = 0;
  std::uint32_t correction_endpoint = 0;
  std::uint32_t capability = 0;
  std::uint32_t context = 0;
  std::uint32_t syndrome_schema = 0;
  std::uint32_t correction_schema = 0;
  std::string payload_file;
  std::string expected_file;
  std::size_t response_bound = 0;
};

std::vector<replay_stream_spec> parse_replay_manifest(std::istream &input);
void validate_replay_regions(const std::vector<replay_stream_spec> &streams,
                             bool setup);
std::vector<std::vector<std::uint8_t>>
read_replay_hex_records(const std::string &path, std::size_t limit = 0);

} // namespace qshell
