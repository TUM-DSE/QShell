#include "qshell/qshell.hpp"

#include <sstream>

namespace qshell {

bool compatible(const decoder_manifest& manifest, const decoder_request& request) {
  return manifest.code == request.code &&
         manifest.decoder == request.decoder &&
         manifest.distance == request.distance &&
         manifest.syndrome_schema.id == request.syndrome_schema.id &&
         manifest.correction_schema.id == request.correction_schema.id &&
         manifest.timing.decoder_latency_ns <= request.deadline_ns;
}

std::string describe(const decoder_manifest& manifest) {
  std::ostringstream out;
  out << manifest.name << " d" << manifest.distance;
  if (!manifest.fpga_target.empty()) {
    out << " on " << manifest.fpga_target;
  }
  return out.str();
}

} // namespace qshell
