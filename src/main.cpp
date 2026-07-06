#include "qshell/qshell.hpp"

#include <iostream>

int main() {
  qshell::decoder_manifest manifest;
  manifest.name = "helios";
  manifest.distance = 21;
  manifest.fpga_target = "v80";
  manifest.slot_class = "large";
  manifest.syndrome_schema.id = "surface/dense-detectors";
  manifest.correction_schema.id = "surface/sparse-updates";
  manifest.timing.decoder_latency_ns = 150;
  manifest.timing.service_rate_per_second = 1000000;
  manifest.timing.max_streams = 1;

  std::cout << "QShell host control plane: " << qshell::describe(manifest) << '\n';
  return 0;
}
