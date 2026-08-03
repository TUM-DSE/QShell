#include "qshell/qshell.hpp"

#include <algorithm>
#include <cctype>
#include <iomanip>
#include <sstream>
#include <stdexcept>

namespace qshell {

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
