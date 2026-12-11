#pragma once

#include "qshell/control.hpp"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <stdexcept>
#include <vector>

namespace qshell {
struct slot_trace_identity {
  std::uint32_t slot, endpoint, context, round, schema, capability, version,
      generation, sequence;
};

inline std::vector<slot_trace_record>
order_slot_trace_records(const std::vector<slot_trace_record> &records,
                         const std::vector<slot_trace_identity> &expected) {
  if (records.size() != expected.size())
    throw std::runtime_error("slot-trace record count does not match batch");
  std::vector<bool> used(records.size(), false);
  std::vector<slot_trace_record> ordered;
  ordered.reserve(expected.size());
  for (const auto &identity : expected) {
    std::size_t match = records.size();
    for (std::size_t i = 0; i < records.size(); ++i) {
      const auto &r = records[i];
      if (r.slot == identity.slot && r.endpoint_id == identity.endpoint &&
          r.context_id == identity.context && r.round_id == identity.round &&
          r.schema_id == identity.schema &&
          r.capability_id == identity.capability &&
          r.route_version == identity.version &&
          r.owner_generation == identity.generation &&
          r.record_sequence == identity.sequence) {
        if (match != records.size())
          throw std::runtime_error("ambiguous duplicate slot-trace identity");
        match = i;
      }
    }
    if (match == records.size() || used[match])
      throw std::runtime_error("missing or duplicate slot-trace identity");
    used[match] = true;
    const auto &r = records[match];
    if (r.start_cycle > r.end_cycle)
      throw std::runtime_error("invalid slot-trace cycle interval");
    ordered.push_back(r);
  }
  if (std::find(used.begin(), used.end(), false) != used.end())
    throw std::runtime_error("extra slot-trace record");
  return ordered;
}

inline std::uint64_t slot_trace_overlap(const slot_trace_record &a,
                                        const slot_trace_record &b) {
  const auto start = std::max(a.start_cycle, b.start_cycle);
  const auto end = std::min(a.end_cycle, b.end_cycle);
  return end > start ? end - start : 0;
}

inline double slot_trace_fraction(std::uint64_t overlap,
                                  std::uint64_t duration) {
  return duration == 0 ? 0.0 : static_cast<double>(overlap) / duration;
}

struct slot_trace_pair_overlap {
  std::size_t index_a;
  std::size_t index_b;
  std::uint64_t overlap_cycles;
  double fraction_a;
  double fraction_b;
  double fraction_shorter;
};

inline std::vector<slot_trace_pair_overlap>
slot_trace_pair_overlaps(const std::vector<slot_trace_record> &records) {
  std::vector<slot_trace_pair_overlap> result;
  for (std::size_t i = 0; i < records.size(); ++i) {
    for (std::size_t j = i + 1; j < records.size(); ++j) {
      if (records[i].slot == records[j].slot)
        continue;
      const auto overlap = slot_trace_overlap(records[i], records[j]);
      const auto duration_a = records[i].end_cycle - records[i].start_cycle;
      const auto duration_b = records[j].end_cycle - records[j].start_cycle;
      result.push_back(
          {i, j, overlap, slot_trace_fraction(overlap, duration_a),
           slot_trace_fraction(overlap, duration_b),
           slot_trace_fraction(overlap, std::min(duration_a, duration_b))});
    }
  }
  return result;
}

inline double slot_trace_quantile(std::vector<std::uint64_t> values, double p) {
  if (values.empty() || !std::isfinite(p) || p < 0 || p > 1)
    throw std::invalid_argument("invalid slot-trace quantile input");
  std::sort(values.begin(), values.end());
  const double pos = p * static_cast<double>(values.size() - 1);
  const auto lo = static_cast<std::size_t>(pos);
  const auto hi = std::min(lo + 1, values.size() - 1);
  const double value = static_cast<double>(values[lo]) +
                       (static_cast<double>(values[hi]) - values[lo]) *
                           (pos - static_cast<double>(lo));
  return value;
}
} // namespace qshell
