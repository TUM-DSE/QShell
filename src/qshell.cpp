#include "qshell/qshell.hpp"

#include <algorithm>
#include <cctype>
#include <iomanip>
#include <sstream>
#include <stdexcept>

namespace qshell {
namespace {

void append_u16_le(std::vector<std::uint8_t> &out, std::uint16_t value) {
  out.push_back(static_cast<std::uint8_t>(value & 0xffu));
  out.push_back(static_cast<std::uint8_t>((value >> 8u) & 0xffu));
}

void append_u32_le(std::vector<std::uint8_t> &out, std::uint32_t value) {
  out.push_back(static_cast<std::uint8_t>(value & 0xffu));
  out.push_back(static_cast<std::uint8_t>((value >> 8u) & 0xffu));
  out.push_back(static_cast<std::uint8_t>((value >> 16u) & 0xffu));
  out.push_back(static_cast<std::uint8_t>((value >> 24u) & 0xffu));
}

std::uint16_t read_u16_le(const std::vector<std::uint8_t> &bytes,
                          std::size_t off) {
  return static_cast<std::uint16_t>(bytes.at(off)) |
         static_cast<std::uint16_t>(
             static_cast<std::uint16_t>(bytes.at(off + 1)) << 8u);
}

std::uint32_t read_u32_le(const std::vector<std::uint8_t> &bytes,
                          std::size_t off) {
  return static_cast<std::uint32_t>(bytes.at(off)) |
         (static_cast<std::uint32_t>(bytes.at(off + 1)) << 8u) |
         (static_cast<std::uint32_t>(bytes.at(off + 2)) << 16u) |
         (static_cast<std::uint32_t>(bytes.at(off + 3)) << 24u);
}

} // namespace

bool compatible(const decoder_manifest &manifest,
                const decoder_request &request) {
  return manifest.code == request.code && manifest.decoder == request.decoder &&
         manifest.distance == request.distance &&
         manifest.syndrome_schema.id == request.syndrome_schema.id &&
         manifest.correction_schema.id == request.correction_schema.id &&
         manifest.timing.decoder_latency_ns <= request.deadline_ns;
}

std::string describe(const decoder_manifest &manifest) {
  std::ostringstream out;
  out << manifest.name << " d" << manifest.distance;
  if (!manifest.fpga_target.empty()) {
    out << " on " << manifest.fpga_target;
  }
  return out.str();
}

std::vector<std::uint8_t> encode_record(const record &rec) {
  std::vector<std::uint8_t> out;
  out.reserve(record_header_bytes + rec.payload.size());
  append_u16_le(out, rec.header.context_id);
  append_u32_le(out, rec.header.round_id);
  append_u16_le(out, rec.header.schema_id);
  out.push_back(rec.header.flags);
  append_u16_le(out, rec.header.route_id);
  out.push_back(rec.header.abi_version);
  out.insert(out.end(), rec.payload.begin(), rec.payload.end());
  return out;
}

record decode_record(const std::vector<std::uint8_t> &bytes,
                     bool trim_payload_zero_padding) {
  if (bytes.size() < record_header_bytes) {
    throw std::runtime_error("QShell record too short");
  }

  record rec;
  rec.header.context_id = read_u16_le(bytes, 0);
  rec.header.round_id = read_u32_le(bytes, 2);
  rec.header.schema_id = read_u16_le(bytes, 6);
  rec.header.flags = bytes.at(8);
  rec.header.route_id = read_u16_le(bytes, 9);
  rec.header.abi_version = bytes.at(11);
  rec.payload.assign(bytes.begin() +
                         static_cast<std::ptrdiff_t>(record_header_bytes),
                     bytes.end());

  if (trim_payload_zero_padding) {
    while (!rec.payload.empty() && rec.payload.back() == 0) {
      rec.payload.pop_back();
    }
  }

  return rec;
}

std::vector<std::uint8_t> parse_hex_bytes(const std::string &hex) {
  std::string s;
  s.reserve(hex.size());
  for (char c : hex) {
    if (!std::isspace(static_cast<unsigned char>(c))) {
      s.push_back(c);
    }
  }

  if (s.rfind("0x", 0) == 0 || s.rfind("0X", 0) == 0) {
    s = s.substr(2);
  }

  if (s.empty() || (s.size() % 2) != 0) {
    throw std::runtime_error("Hex input must contain an even number of digits");
  }

  std::vector<std::uint8_t> out;
  out.reserve(s.size() / 2);
  for (std::size_t i = 0; i < s.size(); i += 2) {
    out.push_back(
        static_cast<std::uint8_t>(std::stoul(s.substr(i, 2), nullptr, 16)));
  }
  return out;
}

std::string to_hex_string(const std::vector<std::uint8_t> &bytes,
                          std::size_t max_bytes) {
  const std::size_t n =
      (max_bytes == 0) ? bytes.size() : std::min(bytes.size(), max_bytes);
  std::ostringstream oss;
  for (std::size_t i = 0; i < n; ++i) {
    if (i) {
      oss << ' ';
    }
    oss << std::hex << std::setw(2) << std::setfill('0')
        << static_cast<int>(bytes[i]);
  }
  if (n < bytes.size()) {
    oss << " ...";
  }
  return oss.str();
}

} // namespace qshell
