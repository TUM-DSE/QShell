#include "qshell/qshell.hpp"

#include <cassert>
#include <vector>

int main() {
  qshell::decoder_manifest manifest;
  manifest.name = "synthetic";
  manifest.distance = 21;
  manifest.syndrome_schema.id = "surface/dense-detectors";
  manifest.correction_schema.id = "surface/sparse-updates";
  manifest.timing.decoder_latency_ns = 150;
  manifest.timing.service_rate_per_second = 1000000;
  manifest.timing.max_streams = 1;

  qshell::decoder_request request;
  request.distance = 21;
  request.deadline_ns = 1000;
  request.syndrome_schema.id = "surface/dense-detectors";
  request.correction_schema.id = "surface/sparse-updates";

  assert(qshell::compatible(manifest, request));
  request.deadline_ns = 100;
  assert(!qshell::compatible(manifest, request));

  assert(qshell::parse_hex_bytes("0x0102 aa") ==
         std::vector<std::uint8_t>({0x01, 0x02, 0xaa}));
}
