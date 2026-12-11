#include "qshell/slot_trace_analysis.hpp"

#include <cassert>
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
  auto wrong = rec(1, 11, 99, 12, 20);
  rejects({rec(0, 10, 5, 0, 10), wrong}, ids); // generation mismatch
  wrong = rec(1, 11, 6, 12, 20);
  wrong.context_id++;
  rejects({rec(0, 10, 5, 0, 10), wrong}, ids); // identity mismatch
  const auto a = rec(0, 10, 5, 2, 5);
  const auto b = rec(1, 11, 6, 5, 9);
  const auto c = rec(1, 11, 6, 4, 8);
  assert(qshell::slot_trace_overlap(a, b) == 0); // touching
  assert(qshell::slot_trace_overlap(a, c) == 1);
  assert(qshell::slot_trace_fraction(0, 0) == 0.0);
  assert(qshell::slot_trace_quantile({0, 10}, .5) == 5);
  return 0;
}
