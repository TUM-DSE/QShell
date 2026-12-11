#include "qshell/slot_trace_analysis.hpp"

#include <cassert>
#include <cmath>
#include <limits>
#include <stdexcept>
#include <vector>

namespace {
qshell::slot_trace_record rec(unsigned slot, unsigned endpoint,
                              unsigned generation, unsigned start,
                              unsigned end) {
  return {slot, endpoint,   20 + slot, 7,     4,  30 + slot,
          2,    generation, 0,         start, end};
}
void rejects(const std::vector<qshell::slot_trace_record> &records,
             const std::vector<qshell::slot_trace_identity> &ids) {
  bool threw = false;
  try {
    (void)qshell::order_slot_trace_records(records, ids);
  } catch (const std::runtime_error &) {
    threw = true;
  }
  assert(threw);
}
} // namespace
int main() {
  const std::vector<qshell::slot_trace_identity> ids{
      {0, 10, 20, 7, 4, 30, 2, 5, 0}, {1, 11, 21, 7, 4, 31, 2, 6, 0}};
  const auto reordered = qshell::order_slot_trace_records(
      {rec(1, 11, 6, 12, 20), rec(0, 10, 5, 0, 10)}, ids);
  assert(reordered[0].endpoint_id == 10 && reordered[1].endpoint_id == 11);
  rejects({rec(0, 10, 5, 0, 10)}, ids); // missing/partial snapshot
  rejects({rec(0, 10, 5, 0, 10), rec(1, 11, 6, 12, 20), rec(2, 12, 7, 0, 2)},
          ids);                                               // extra
  rejects({rec(0, 10, 5, 0, 10), rec(0, 10, 5, 0, 10)}, ids); // duplicate
  const auto baseline = std::vector<qshell::slot_trace_record>{
      rec(0, 10, 5, 0, 10), rec(1, 11, 6, 12, 20)};
  for (std::size_t field = 0; field < 9; ++field) {
    auto changed = baseline;
    auto &r = changed[1];
    switch (field) {
    case 0:
      r.slot++;
      break;
    case 1:
      r.endpoint_id++;
      break;
    case 2:
      r.context_id++;
      break;
    case 3:
      r.round_id++;
      break;
    case 4:
      r.schema_id++;
      break;
    case 5:
      r.capability_id++;
      break;
    case 6:
      r.route_version++;
      break;
    case 7:
      r.owner_generation++;
      break;
    case 8:
      r.record_sequence++;
      break;
    }
    rejects(changed, ids);
  }
  auto invalid_interval = baseline;
  invalid_interval[1].start_cycle = 21;
  rejects(invalid_interval, ids);
  const auto a = rec(0, 10, 5, 2, 5);
  const auto b = rec(1, 11, 6, 5, 9);
  auto c = rec(1, 11, 6, 4, 8);
  c.context_id++; // another context resident on the same physical slot
  assert(qshell::slot_trace_overlap(a, b) == 0); // touching
  assert(qshell::slot_trace_overlap(a, c) == 1);
  const auto pairs = qshell::slot_trace_pair_overlaps({a, b, c});
  assert(pairs.size() == 2); // same-slot pairs are not physical concurrency
  assert(pairs[0].overlap_cycles == 0);
  assert(pairs[1].overlap_cycles == 1);
  assert(pairs[1].fraction_a == 1.0 / 3.0);
  assert(pairs[1].fraction_b == 0.25);
  const auto zero_duration = rec(2, 12, 7, 4, 4);
  assert(qshell::slot_trace_pair_overlaps({zero_duration, c})[0].fraction_a ==
         0.0);
  assert(qshell::slot_trace_fraction(0, 0) == 0.0);
  assert(qshell::slot_trace_quantile({7}, 0.0) == 7.0);
  assert(qshell::slot_trace_quantile({0, 10}, 0.0) == 0.0);
  assert(qshell::slot_trace_quantile({0, 10}, 0.5) == 5.0);
  assert(qshell::slot_trace_quantile({0, 10}, 1.0) == 10.0);
  bool nan_rejected = false;
  try {
    (void)qshell::slot_trace_quantile({0, 10},
                                      std::numeric_limits<double>::quiet_NaN());
  } catch (const std::invalid_argument &) {
    nan_rejected = true;
  }
  assert(nan_rejected);
  return 0;
}
