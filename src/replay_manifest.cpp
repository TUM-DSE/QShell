#include "qshell/replay_manifest.hpp"

#include "qshell/abi.hpp"
#include "qshell/qshell.hpp"

#include <algorithm>
#include <charconv>
#include <fstream>
#include <limits>
#include <map>
#include <set>
#include <stdexcept>

namespace qshell {
namespace {

std::vector<std::string> split_tabs(const std::string &line) {
  std::vector<std::string> fields;
  std::size_t begin = 0;
  while (true) {
    const auto end = line.find('\t', begin);
    fields.push_back(
        line.substr(begin, end == std::string::npos ? end : end - begin));
    if (end == std::string::npos) {
      return fields;
    }
    begin = end + 1;
  }
}

std::uint32_t parse_u32(const std::string &text, const char *name) {
  std::uint32_t value = 0;
  const auto result =
      std::from_chars(text.data(), text.data() + text.size(), value);
  if (text.empty() || result.ec != std::errc{} ||
      result.ptr != text.data() + text.size()) {
    throw std::runtime_error(std::string("invalid manifest ") + name);
  }
  return value;
}

} // namespace

std::vector<replay_stream_spec> parse_replay_manifest(std::istream &input) {
  std::vector<replay_stream_spec> streams;
  std::map<std::uint32_t, std::uint32_t> endpoint_regions;
  std::map<std::uint32_t, std::uint32_t> region_endpoints;
  std::set<std::uint32_t> contexts, capabilities;
  std::string line;
  std::size_t line_number = 0;
  while (std::getline(input, line)) {
    ++line_number;
    if (!line.empty() && line.back() == '\r') {
      line.pop_back();
    }
    const auto first = line.find_first_not_of(" \t");
    if (first == std::string::npos || line[first] == '#') {
      continue;
    }
    const auto fields = split_tabs(line);
    if (fields.size() != 11) {
      throw std::runtime_error("manifest line " + std::to_string(line_number) +
                               " must have 11 tab-separated fields");
    }
    replay_stream_spec spec;
    spec.endpoint = parse_u32(fields[0], "endpoint");
    spec.region = parse_u32(fields[1], "region");
    spec.source = parse_u32(fields[2], "source endpoint");
    spec.correction_endpoint = parse_u32(fields[3], "correction endpoint");
    spec.capability = parse_u32(fields[4], "capability");
    spec.context = parse_u32(fields[5], "context");
    spec.syndrome_schema = parse_u32(fields[6], "syndrome schema");
    spec.correction_schema = parse_u32(fields[7], "correction schema");
    spec.payload_file = fields[8];
    spec.expected_file = fields[9];
    spec.response_bound = parse_u32(fields[10], "response bound");
    if (spec.endpoint == 0 || spec.source == 0 ||
        spec.correction_endpoint == 0 || spec.capability == 0 ||
        spec.context == 0 || spec.syndrome_schema == 0 ||
        spec.correction_schema == 0 || spec.payload_file.empty() ||
        spec.expected_file.empty() ||
        spec.region > std::numeric_limits<std::uint16_t>::max() ||
        spec.response_bound < abi::header_bytes) {
      throw std::runtime_error("manifest line " + std::to_string(line_number) +
                               " has an out-of-range or empty field");
    }
    const auto endpoint_binding =
        endpoint_regions.emplace(spec.endpoint, spec.region);
    const auto region_binding =
        region_endpoints.emplace(spec.region, spec.endpoint);
    if ((!endpoint_binding.second &&
         endpoint_binding.first->second != spec.region) ||
        (!region_binding.second &&
         region_binding.first->second != spec.endpoint) ||
        !contexts.insert(spec.context).second ||
        !capabilities.insert(spec.capability).second) {
      throw std::runtime_error(
          "each endpoint must map to one region, each region to one endpoint, "
          "and context/capability identities must be unique");
    }
    streams.push_back(std::move(spec));
  }
  if (streams.empty()) {
    throw std::runtime_error("manifest must contain at least one stream");
  }
  return streams;
}

void validate_replay_regions(const std::vector<replay_stream_spec> &streams,
                             bool setup) {
  if (streams.empty()) {
    throw std::runtime_error("no replay streams");
  }
  if (setup) {
    std::set<std::uint32_t> regions;
    std::uint32_t highest = 0;
    for (const auto &stream : streams) {
      regions.insert(stream.region);
      highest = std::max(highest, stream.region);
    }
    if (highest == std::numeric_limits<std::uint32_t>::max() ||
        regions.size() != static_cast<std::size_t>(highest) + 1) {
      throw std::runtime_error(
          "--setup requires real streams for every physical region from zero "
          "through the highest manifest region");
    }
  }
}

std::vector<std::vector<std::uint8_t>>
read_replay_hex_records(const std::string &path, std::size_t limit) {
  std::ifstream input(path);
  if (!input) {
    throw std::runtime_error("failed to open replay data file: " + path);
  }
  std::vector<std::vector<std::uint8_t>> records;
  std::string line;
  while (std::getline(input, line) && (limit == 0 || records.size() < limit)) {
    const auto first = line.find_first_not_of(" \t\r");
    if (first == std::string::npos || line[first] == '#') {
      continue;
    }
    records.push_back(parse_hex_bytes(line));
  }
  return records;
}

} // namespace qshell
