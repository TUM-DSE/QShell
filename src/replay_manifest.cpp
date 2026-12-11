#include "qshell/replay_manifest.hpp"

#include "qshell/abi.hpp"
#include "qshell/qshell.hpp"

#include <algorithm>
#include <charconv>
#include <fstream>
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
  std::set<std::uint32_t> endpoints, regions, contexts, capabilities;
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
        spec.expected_file.empty() || spec.region >= 4 ||
        spec.response_bound < abi::header_bytes) {
      throw std::runtime_error("manifest line " + std::to_string(line_number) +
                               " has an out-of-range or empty field");
    }
    if (!endpoints.insert(spec.endpoint).second ||
        !regions.insert(spec.region).second ||
        !contexts.insert(spec.context).second ||
        !capabilities.insert(spec.capability).second) {
      throw std::runtime_error("manifest endpoint, region, context, and "
                               "capability identities must be unique");
    }
    streams.push_back(std::move(spec));
  }
  if (streams.empty() || streams.size() > 4) {
    throw std::runtime_error("manifest must contain between 1 and 4 streams");
  }
  std::sort(streams.begin(), streams.end(),
            [](const auto &a, const auto &b) { return a.region < b.region; });
  return streams;
}

void validate_replay_regions(const std::vector<replay_stream_spec> &streams,
                             bool setup) {
  if (streams.empty()) {
    throw std::runtime_error("no replay streams");
  }
  if (setup) {
    for (std::size_t i = 0; i < streams.size(); ++i) {
      if (streams[i].region != i) {
        throw std::runtime_error(
            "--setup requires manifest regions contiguous from zero; include "
            "real streams for every physical slot");
      }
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
