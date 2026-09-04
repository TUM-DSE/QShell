#include "Vqshell_record_scheduler_model_top.h"
#include "qshell/reference_model.hpp"
#include "verilated.h"

#include <algorithm>
#include <array>
#include <cstdint>
#include <deque>
#include <iostream>
#include <limits>
#include <random>
#include <stdexcept>
#include <unordered_map>
#include <vector>

namespace {

using qshell::abi::flag_end_of_round;
using qshell::abi::record;
using qshell::abi::record_class;
using qshell::model::queue_policy;
using qshell::model::reference_model;
using qshell::model::route_install;
using qshell::model::service_state;
using qshell::model::shared_scheduler_latency_cycles;

struct expected_record {
  std::uint32_t tag;
  std::uint32_t beats;
};

struct latency_summary {
  std::uint64_t samples = 0;
  std::uint64_t minimum = std::numeric_limits<std::uint64_t>::max();
  std::uint64_t maximum = 0;
  std::uint64_t total = 0;

  void record(std::uint64_t latency) {
    ++samples;
    minimum = std::min(minimum, latency);
    maximum = std::max(maximum, latency);
    total += latency;
  }
};

void half_cycle(Vqshell_record_scheduler_model_top &top, bool high) {
  top.aclk = high;
  top.eval();
}

void cycle(Vqshell_record_scheduler_model_top &top) {
  top.eval();
  const auto expected_high_water_0 =
      top.aresetn
          ? std::max(top.route_high_water_occupancy_0, top.route_occupancy_0)
          : 0U;
  const auto expected_high_water_1 =
      top.aresetn
          ? std::max(top.route_high_water_occupancy_1, top.route_occupancy_1)
          : 0U;
  half_cycle(top, true);
  if (top.route_high_water_occupancy_0 != expected_high_water_0 ||
      top.route_high_water_occupancy_1 != expected_high_water_1) {
    throw std::runtime_error(
        "RTL high-water telemetry did not consume registered occupancy");
  }
  half_cycle(top, false);
}

route_install route(std::uint32_t capability, std::uint32_t context,
                    std::uint32_t source) {
  route_install result;
  result.capability_id = capability;
  result.context_id = context;
  result.source_endpoint_id = source;
  result.decoder_endpoint_id = 0x30;
  result.correction_endpoint_id = 0x40 + context;
  result.syndrome_schema_id = 0x10001;
  result.correction_schema_id = 0x10002;
  result.initial_round_id = 0;
  result.initial_route_version = 1;
  result.queue_limit_records = 4;
  return result;
}

record syndrome(const route_install &route, std::uint32_t round) {
  record result;
  result.header.type = record_class::syndrome;
  result.header.flags = flag_end_of_round;
  result.header.context_id = route.context_id;
  result.header.round_id = round;
  result.header.schema_id = route.syndrome_schema_id;
  result.header.source_endpoint_id = route.source_endpoint_id;
  result.header.route_capability_id = route.capability_id;
  return result;
}

std::uint32_t beat_count(std::uint32_t route_slot, std::uint32_t round) {
  return 1 + ((route_slot + round) % 4);
}

std::uint32_t tag(std::uint32_t route_slot, std::uint32_t round) {
  return 0xa0000000U | (route_slot << 16) | round;
}

std::uint64_t enqueue(Vqshell_record_scheduler_model_top &top,
                      std::uint32_t route_slot, std::uint32_t round,
                      std::mt19937 &random) {
  const auto beats = beat_count(route_slot, round);
  std::uint64_t enqueue_cycle = 0;
  for (std::uint32_t beat = 0; beat < beats; ++beat) {
    for (std::uint32_t gap = 0; gap < (random() % 3); ++gap) {
      top.s_tvalid = 0;
      cycle(top);
    }
    top.s_route_slot = route_slot;
    top.s_service_slot = 0;
    top.s_tdata = static_cast<std::uint64_t>(tag(route_slot, round)) |
                  (static_cast<std::uint64_t>(beat) << 32);
    top.s_tkeep = 0xff;
    top.s_tlast = beat + 1 == beats;
    top.s_tvalid = 1;
    bool accepted = false;
    for (std::uint32_t wait = 0; !accepted && wait < 100; ++wait) {
      top.eval();
      accepted = top.s_tready;
      if (accepted && top.s_tlast) {
        enqueue_cycle = top.telemetry_cycle_value;
      }
      cycle(top);
    }
    if (!accepted) {
      throw std::runtime_error("scheduler input did not make progress");
    }
    top.s_tvalid = 0;
    top.s_tlast = 0;
  }
  return enqueue_cycle;
}

} // namespace

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  Vqshell_record_scheduler_model_top top;
  top.aclk = 0;
  top.aresetn = 0;
  top.route_enabled = 0x3;
  top.route_queue_limit_0 = std::numeric_limits<std::uint32_t>::max();
  top.route_queue_limit_1 = 4;
  top.service_shared = 0x3;
  top.service_available = 0x3;
  top.s_tvalid = 0;
  top.s_tlast = 0;
  top.m_0_tready = 0;
  top.m_1_tready = 0;
  for (int index = 0; index < 3; ++index) {
    cycle(top);
  }
  top.aresetn = 1;

  reference_model model;
  const service_state shared{0x30, 4, true, false, queue_policy::bounded,
                             2,    4, 8};
  if (!model.add_service(shared)) {
    throw std::runtime_error("model service configuration failed");
  }
  const auto route0 = route(0x100, 1, 0x10);
  const auto route1 = route(0x200, 2, 0x20);
  if (!model.install_route(route0) || !model.install_route(route1)) {
    throw std::runtime_error("model route configuration failed");
  }

  std::mt19937 random(0x51534835U);
  std::unordered_map<std::uint32_t, std::uint64_t> enqueue_cycles;
  std::array<std::uint32_t, 2> next_round{};
  for (std::uint32_t record_index = 0; record_index < 8; ++record_index) {
    std::uint32_t route_slot = random() & 1U;
    if (next_round[route_slot] == 4) {
      route_slot ^= 1U;
    }
    const auto round = next_round[route_slot]++;
    const auto &installed_route = route_slot == 0 ? route0 : route1;
    const auto accepted =
        model.accept_syndrome(syndrome(installed_route, round));
    if (!accepted.accepted) {
      throw std::runtime_error("randomized model enqueue failed");
    }
    enqueue_cycles[tag(route_slot, round)] =
        enqueue(top, route_slot, round, random);
  }
  // Queue/service telemetry is observable exactly one cycle after scheduler
  // acceptance; drain that event register before comparing coherent counters.
  cycle(top);
  top.eval();
  if (top.route_occupancy_0 != 4 || top.route_occupancy_1 != 4 ||
      top.route_high_water_occupancy_0 != 4 ||
      top.route_high_water_occupancy_1 != 4 ||
      top.route_enqueued_records_0 != 4 || top.route_enqueued_records_1 != 4 ||
      top.route_dequeued_records_0 != 0 || top.route_dequeued_records_1 != 0 ||
      top.route_backpressure_cycles_0 != 0 ||
      top.route_backpressure_cycles_1 != 0 ||
      top.service_request_records_0 != 8 ||
      top.service_request_records_1 != 0 || top.service_output_beats_0 != 0 ||
      top.service_output_beats_1 != 0 ||
      top.service_invalidated_records_0 != 0 ||
      top.service_invalidated_records_1 != 0) {
    throw std::runtime_error("RTL queue telemetry does not match the model");
  }

  std::deque<expected_record> expected;
  while (const auto next = model.schedule_next(0x30)) {
    const auto route_slot = next->header.route_capability_id == 0x100 ? 0U : 1U;
    expected.push_back({tag(route_slot, next->header.round_id),
                        beat_count(route_slot, next->header.round_id)});
  }

  std::uint32_t beat = 0;
  std::uint64_t held_data = 0;
  std::uint8_t held_keep = 0;
  bool held_last = false;
  bool held = false;
  bool continuation_due = false;
  std::size_t unavailable_cycles = 0;
  std::array<latency_summary, 2> expected_latency;
  for (std::uint32_t cycles = 0; !expected.empty() && cycles < 10000;
       ++cycles) {
    top.m_0_tready = (random() & 3U) != 0;
    top.m_1_tready = (random() & 1U) != 0;
    top.eval();
    if (top.m_1_tvalid) {
      throw std::runtime_error("record leaked to the wrong service");
    }
    if (continuation_due && !top.m_0_tvalid) {
      throw std::runtime_error("scheduler inserted a continuation bubble");
    }
    continuation_due = false;
    if (top.m_0_tvalid) {
      unavailable_cycles = 0;
      const auto &record = expected.front();
      const auto expected_data = static_cast<std::uint64_t>(record.tag) |
                                 (static_cast<std::uint64_t>(beat) << 32);
      if (top.m_0_tdata != expected_data || top.m_0_tkeep != 0xff ||
          static_cast<bool>(top.m_0_tlast) != (beat + 1 == record.beats)) {
        throw std::runtime_error("RTL scheduling trace diverged from model");
      }
      if (held && (top.m_0_tdata != held_data || top.m_0_tkeep != held_keep ||
                   static_cast<bool>(top.m_0_tlast) != held_last)) {
        throw std::runtime_error("output changed under backpressure");
      }
      if (top.m_0_tready) {
        held = false;
        if (beat == 0) {
          const auto route_slot = (record.tag >> 16) & 1U;
          expected_latency[route_slot].record(top.telemetry_cycle_value -
                                              enqueue_cycles.at(record.tag));
        }
        if (top.m_0_tlast) {
          expected.pop_front();
          beat = 0;
        } else {
          ++beat;
          continuation_due = true;
        }
      } else {
        held = true;
        held_data = top.m_0_tdata;
        held_keep = top.m_0_tkeep;
        held_last = top.m_0_tlast;
      }
    } else if (++unavailable_cycles > shared_scheduler_latency_cycles) {
      throw std::runtime_error(
          "scheduler exceeded the declared shared fixed latency");
    }
    cycle(top);
  }
  if (!expected.empty()) {
    throw std::runtime_error("scheduler output did not make bounded progress");
  }
  cycle(top);
  top.eval();
  if (top.route_occupancy_0 != 0 || top.route_occupancy_1 != 0 ||
      top.route_dequeued_records_0 != 4 || top.route_dequeued_records_1 != 4 ||
      top.route_enqueued_records_0 - top.route_dequeued_records_0 !=
          top.route_occupancy_0 ||
      top.route_enqueued_records_1 - top.route_dequeued_records_1 !=
          top.route_occupancy_1 ||
      top.service_request_records_0 != 8 ||
      top.service_request_records_1 != 0 || top.service_output_beats_0 != 20 ||
      top.service_output_beats_1 != 0 ||
      top.service_backpressure_cycles_0 == 0 ||
      top.service_invalidated_records_0 != 0 ||
      top.service_invalidated_records_1 != 0) {
    throw std::runtime_error("RTL queue telemetry did not drain coherently");
  }
  const std::array<std::uint64_t, 2> observed_samples{
      top.route_queue_latency_samples_0, top.route_queue_latency_samples_1};
  const std::array<std::uint64_t, 2> observed_minimum{
      top.route_queue_latency_minimum_0, top.route_queue_latency_minimum_1};
  const std::array<std::uint64_t, 2> observed_maximum{
      top.route_queue_latency_maximum_0, top.route_queue_latency_maximum_1};
  const std::array<std::uint64_t, 2> observed_total{
      top.route_queue_latency_total_0, top.route_queue_latency_total_1};
  for (std::size_t route_slot = 0; route_slot < expected_latency.size();
       ++route_slot) {
    const auto &expected_summary = expected_latency[route_slot];
    if (observed_samples[route_slot] != expected_summary.samples ||
        observed_minimum[route_slot] != expected_summary.minimum ||
        observed_maximum[route_slot] != expected_summary.maximum ||
        observed_total[route_slot] != expected_summary.total) {
      throw std::runtime_error(
          "RTL queue latency summary diverged from timestamp model");
    }
  }

  std::cout << "qshell_record_scheduler_model_test: PASS\n";
  return 0;
}
