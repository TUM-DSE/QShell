#pragma once

#include <string>
#include <vector>

namespace qshell {

// Compares the output files of a hardware-test run with the expected results
// of its plan. Only files are read; no device is touched.
//
// The plan is a JSON object with a "checks" array. Each check names an output
// file relative to the results directory and a kind:
//   mixed-replay  output of `qshell mixed-replay`; "manifest" (relative to the
//                 plan) supplies each stream's endpoint and expected payloads.
//   replay        output of `qshell replay`; "expected" (relative to the plan)
//                 holds one expected payload per record in send order and
//                 "records" the record count. Latency percentiles are reported.
//   overlap       a JSON object with traffic_start/traffic_end and
//                 event_start/event_end (ns); traffic must span the event.
//   link          per side, `qshell peer-status` at the start and end of a
//                 soak: link up, epoch unchanged, no hard or CRC errors.
//   peer-responses  `qshell peer-partner --responses` lines ("<shot> <hex>")
//                 against "expected"; "summary" adds the partner's latencies.
// A check with "optional": true is reported but does not fail the run.
struct hardware_test_result_report {
  bool pass = false;
  std::string json;
};

hardware_test_result_report
check_hardware_test_results(const std::string &plan_path,
                            const std::string &results_dir);

// Quantile with linear interpolation between closest ranks (q in [0, 1]).
double linear_quantile(std::vector<double> values, double q);

} // namespace qshell
