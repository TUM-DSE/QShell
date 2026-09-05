#include "Vqshell_route_dispatcher_model_top.h"
#include "qshell/abi.hpp"
#include "qshell/reference_model.hpp"
#include "verilated.h"

#include <array>
#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <sstream>
#include <stdexcept>

namespace {

using qshell::abi::axis_beat;
using qshell::abi::record;
using qshell::model::queue_policy;
using qshell::model::reference_model;
using qshell::model::route_install;
using qshell::model::service_state;

constexpr std::uint8_t cfg_install = 0;
constexpr std::uint8_t cfg_stage = 1;
constexpr std::uint8_t cfg_configure_threshold = 5;
constexpr std::uint8_t cfg_install_fallback = 8;
constexpr std::uint8_t cfg_trigger_fallback = 10;
constexpr std::uint8_t cfg_read_binding = 12;

class simulation {
public:
  Vqshell_route_dispatcher_model_top top;

  void evaluate_low() {
    top.aclk = 0;
    top.eval();
  }

  void cycle() {
    top.aclk = 0;
    top.eval();
    top.aclk = 1;
    top.eval();
    top.aclk = 0;
    top.eval();
  }

  void reset() {
    top.aresetn = 0;
    top.cfg_valid = 0;
    top.cfg_response_ready = 0;
    top.s_tvalid = 0;
    top.s_tlast = 0;
    top.s_tkeep = 0;
    top.m_tready = 0;
    top.error_ready = 0;
    top.service_endpoint_id = 0x30;
    top.service_available = 1;
    top.service_quarantined = 0;
    top.service_generation = 1;
    top.fallback_service_endpoint_id = 0x31;
    top.fallback_service_available = 1;
    top.fallback_service_quarantined = 0;
    top.fallback_service_generation = 1;
    top.health_event_valid = 0;
    top.health_event_route_version = 0;
    top.health_event_service_generation = 0;
    top.health_event_latency = 0;
    top.quiesced = 0;
    clear_config();
    for (int index = 0; index < 4; ++index) {
      cycle();
    }
    top.aresetn = 1;
    cycle();
  }

  void clear_config() {
    top.cfg_op = 0;
    top.cfg_capability_id = 0;
    top.cfg_context_id = 0;
    top.cfg_source_endpoint_id = 0;
    top.cfg_decoder_endpoint_id = 0;
    top.cfg_correction_endpoint_id = 0;
    top.cfg_syndrome_schema_id = 0;
    top.cfg_correction_schema_id = 0;
    top.cfg_initial_round_id = 0;
    top.cfg_initial_route_version = 0;
    top.cfg_output_window_rounds = 0;
    top.cfg_queue_limit_records = 0;
    top.cfg_threshold_enabled = 0;
    top.cfg_maximum_round_trip_cycles = 0;
  }

  void configure_route(std::uint8_t operation, const route_install &route,
                       std::uint16_t expected_result = 0) {
    clear_config();
    top.cfg_op = operation;
    top.cfg_capability_id = route.capability_id;
    top.cfg_context_id = route.context_id;
    top.cfg_source_endpoint_id = route.source_endpoint_id;
    top.cfg_decoder_endpoint_id = route.decoder_endpoint_id;
    top.cfg_correction_endpoint_id = route.correction_endpoint_id;
    top.cfg_syndrome_schema_id = route.syndrome_schema_id;
    top.cfg_correction_schema_id = route.correction_schema_id;
    top.cfg_initial_round_id = route.initial_round_id;
    top.cfg_initial_route_version = route.initial_route_version;
    top.cfg_output_window_rounds = route.output_window_rounds;
    top.cfg_queue_limit_records = route.queue_limit_records;
    top.cfg_valid = 1;
    evaluate_low();
    for (int timeout = 0; !top.cfg_ready; ++timeout) {
      if (timeout > 100) {
        throw std::runtime_error("route configuration request timed out");
      }
      cycle();
    }
    cycle();
    top.cfg_valid = 0;
    evaluate_low();
    for (int timeout = 0; !top.cfg_response_valid; ++timeout) {
      if (timeout > 100) {
        throw std::runtime_error("route configuration response timed out");
      }
      cycle();
    }
    if (top.cfg_result != expected_result) {
      throw std::runtime_error("route configuration result mismatch");
    }
    top.cfg_response_ready = 1;
    cycle();
    top.cfg_response_ready = 0;
    evaluate_low();
  }

  void configure_threshold(std::uint32_t capability) {
    clear_config();
    top.cfg_op = cfg_configure_threshold;
    top.cfg_capability_id = capability;
    top.cfg_threshold_enabled = 1;
    top.cfg_maximum_round_trip_cycles = 1;
    top.cfg_valid = 1;
    evaluate_low();
    while (!top.cfg_ready) {
      cycle();
    }
    cycle();
    top.cfg_valid = 0;
    while (!top.cfg_response_valid) {
      cycle();
    }
    if (top.cfg_result != 0) {
      throw std::runtime_error("threshold configuration failed");
    }
    top.cfg_response_ready = 1;
    cycle();
    top.cfg_response_ready = 0;
  }

  void stage_route(std::uint32_t capability, std::uint32_t decoder) {
    route_install route;
    route.capability_id = capability;
    route.decoder_endpoint_id = decoder;
    configure_route(cfg_stage, route);
  }

  static void drive_beat(VlWide<16> &target, const axis_beat &beat) {
    for (std::size_t word = 0; word < 16; ++word) {
      std::uint32_t value = 0;
      for (std::size_t byte = 0; byte < 4; ++byte) {
        value |= static_cast<std::uint32_t>(beat.data[word * 4 + byte])
                 << (byte * 8);
      }
      target[word] = value;
    }
  }

  static bool beat_data_equal(const VlWide<16> &observed,
                              const axis_beat &expected) {
    for (std::size_t word = 0; word < 16; ++word) {
      std::uint32_t value = 0;
      for (std::size_t byte = 0; byte < 4; ++byte) {
        value |= static_cast<std::uint32_t>(expected.data[word * 4 + byte])
                 << (byte * 8);
      }
      if (observed[word] != value) {
        return false;
      }
    }
    return true;
  }

  void send_and_compare(const record &input,
                        const qshell::model::dispatch_result &expected,
                        std::uint32_t &random_state) {
    const auto encoded = qshell::abi::encode_record(input);
    if (encoded.size() != 1) {
      throw std::runtime_error("model test generated a multi-beat record");
    }

    for (std::uint32_t idle = random_state & 3u; idle != 0; --idle) {
      cycle();
    }
    random_state = random_state * 1664525u + 1013904223u;

    drive_beat(top.s_tdata, encoded.front());
    top.s_tkeep = encoded.front().keep;
    top.s_tlast = encoded.front().last;
    top.s_tvalid = 1;
    evaluate_low();
    for (int timeout = 0; !top.s_tready; ++timeout) {
      if (timeout > 100) {
        throw std::runtime_error("record input timed out");
      }
      cycle();
    }
    cycle();
    top.s_tvalid = 0;

    axis_beat expected_beat;
    if (expected.accepted) {
      expected_beat = qshell::abi::encode_record(expected.forwarded).front();
    }

    for (int timeout = 0; timeout < 200; ++timeout) {
      random_state = random_state * 1664525u + 1013904223u;
      top.m_tready = (random_state >> 31) != 0;
      evaluate_low();

      if (top.error_valid) {
        if (expected.accepted ||
            top.error_code != static_cast<std::uint16_t>(expected.error.code) ||
            top.error_capability_id != input.header.route_capability_id ||
            top.error_observed != expected.error.observed ||
            top.error_expected != expected.error.expected) {
          std::ostringstream message;
          message << "dispatcher error disagrees with reference model: actual="
                  << top.error_code << "/" << top.error_observed << "/"
                  << top.error_expected << " expected="
                  << static_cast<std::uint16_t>(expected.error.code) << "/"
                  << expected.error.observed << "/" << expected.error.expected
                  << " accepted=" << expected.accepted;
          throw std::runtime_error(message.str());
        }
        top.error_ready = 1;
        cycle();
        top.error_ready = 0;
        top.m_tready = 0;
        return;
      }

      if (top.m_tvalid) {
        if (!expected.accepted || top.m_tkeep != expected_beat.keep ||
            top.m_tlast != expected_beat.last ||
            !beat_data_equal(top.m_tdata, expected_beat)) {
          throw std::runtime_error(
              "forwarded record disagrees with reference model");
        }
        if (top.m_tready) {
          cycle();
          top.m_tready = 0;
          return;
        }
      }
      cycle();
    }
    throw std::runtime_error("dispatcher produced no record outcome");
  }
};

route_install make_route(std::uint32_t capability, std::uint32_t context,
                         std::uint32_t source, std::uint32_t round,
                         std::uint32_t version) {
  return {
      capability,
      context,
      source,
      0x30,
      0x50,
      qshell::abi::schema_helios_phenom_syndrome,
      qshell::abi::schema_helios_sparse_correction,
      round,
      version,
      2,
      8,
  };
}

record make_record(const route_install &route, std::uint32_t round,
                   std::uint32_t sequence, bool end_of_round) {
  record value;
  value.header.type = qshell::abi::record_class::syndrome;
  value.header.flags = end_of_round ? qshell::abi::flag_end_of_round : 0;
  value.header.context_id = route.context_id;
  value.header.round_id = round;
  value.header.schema_id = route.syndrome_schema_id;
  value.header.source_endpoint_id = route.source_endpoint_id;
  value.header.destination_endpoint_id = 0;
  value.header.route_capability_id = route.capability_id;
  value.header.route_version = 0;
  value.header.record_sequence = sequence;
  value.payload = {0x11, 0x22, 0x33, 0x44};
  return value;
}

void run_registered_fallback_permit_interlocks(simulation &sim) {
  sim.reset();
  auto route = make_route(0x700, 0x70, 0x90, 0, 7);
  sim.configure_route(cfg_install, route);
  auto fallback_request = route;
  fallback_request.decoder_endpoint_id = 0x31;
  sim.configure_route(cfg_install_fallback, fallback_request);

  for (int idle = 0; idle < 2; ++idle) {
    sim.cycle();
  }
  const auto encoded =
      qshell::abi::encode_record(make_record(route, 0, 0, true));
  simulation::drive_beat(sim.top.s_tdata, encoded.front());
  sim.top.s_tkeep = encoded.front().keep;
  sim.top.s_tlast = encoded.front().last;
  sim.top.s_tvalid = 1;
  sim.top.service_available = 0;
  sim.evaluate_low();
  if (sim.top.s_tready) {
    throw std::runtime_error(
        "automatic fallback permit allowed a concurrent stream handshake");
  }
  sim.cycle();
  sim.top.s_tvalid = 0;
  sim.evaluate_low();
  if (sim.top.ingress_accepted != 0 || sim.top.ingress_rejected != 0 ||
      sim.top.route_commits != 1) {
    throw std::runtime_error(
        "automatic fallback did not isolate the concurrent stream beat");
  }

  sim.reset();
  route = make_route(0x701, 0x71, 0x91, 0, 7);
  sim.configure_route(cfg_install, route);
  fallback_request = route;
  fallback_request.decoder_endpoint_id = 0x31;
  sim.configure_route(cfg_install_fallback, fallback_request);
  for (int idle = 0; idle < 2; ++idle) {
    sim.cycle();
  }
  sim.top.quiesced = 1;
  sim.top.service_available = 0;
  for (int wait = 0; wait < 4; ++wait) {
    sim.cycle();
  }
  if (sim.top.route_commits != 0) {
    throw std::runtime_error(
        "stale automatic fallback permit committed while quiesced");
  }
  sim.configure_route(cfg_read_binding, route);
  if (sim.top.cfg_read_active_endpoint != 0x30 ||
      sim.top.cfg_read_active_version != 7 ||
      !sim.top.cfg_read_fallback_valid) {
    throw std::runtime_error("quiesced fallback window changed route binding");
  }

  sim.top.quiesced = 0;
  for (int wait = 0; wait < 8 && sim.top.route_commits == 0; ++wait) {
    sim.cycle();
  }
  sim.configure_route(cfg_read_binding, route);
  if (sim.top.cfg_read_active_endpoint != 0x31 ||
      sim.top.cfg_read_active_version != 8 || sim.top.cfg_read_fallback_valid ||
      sim.top.cfg_read_last_commit_reason !=
          static_cast<std::uint8_t>(
              qshell::abi::route_change_reason::service_unavailable) ||
      sim.top.route_commits != 1) {
    throw std::runtime_error(
        "automatic fallback did not commit after quiesce was released");
  }
}

void run_fallback_trials(simulation &sim, std::uint32_t &random_state) {
  for (std::uint32_t trial = 0; trial < 64; ++trial) {
    sim.reset();
    reference_model model;
    const service_state primary{0x30, 8, true, false, queue_policy::bounded,
                                2,    4, 4};
    const service_state fallback{0x31, 8, true, false, queue_policy::bounded,
                                 2,    4, 4};
    if (!model.add_service(primary) || !model.add_service(fallback)) {
      throw std::runtime_error("failed to configure fallback services");
    }
    auto route =
        make_route(0x300 + trial, 0x40 + trial, 0x80 + trial, trial * 4, 7);
    if (!model.install_route(route)) {
      throw std::runtime_error("failed to install fallback trial route");
    }
    sim.configure_route(cfg_install, route);
    if (!model.install_fallback(route.capability_id, 0x31)) {
      throw std::runtime_error("failed to install model fallback");
    }
    auto fallback_request = route;
    fallback_request.decoder_endpoint_id = 0x31;
    sim.configure_route(cfg_install_fallback, fallback_request);

    const bool use_health_event = (random_state & 1u) != 0;
    random_state = random_state * 1664525u + 1013904223u;
    if (use_health_event) {
      sim.configure_threshold(route.capability_id);
    }
    const std::uint32_t records = 1 + (random_state % 4u);
    random_state = random_state * 1664525u + 1013904223u;
    const std::uint32_t trigger_position = random_state % (records + 1);
    random_state = random_state * 1664525u + 1013904223u;

    auto trigger = [&] {
      if (use_health_event) {
        if (!model.report_latency_violation(route.capability_id)) {
          throw std::runtime_error("model latency trigger failed");
        }
        sim.top.health_event_route_version = 7;
        sim.top.health_event_service_generation = 1;
        sim.top.health_event_latency = 2;
        sim.top.health_event_valid = 1;
        sim.cycle();
        sim.cycle();
        sim.top.health_event_valid = 0;
      } else {
        if (!model.trigger_fallback(route.capability_id)) {
          throw std::runtime_error("model explicit trigger failed");
        }
        sim.configure_route(cfg_trigger_fallback, route);
      }
    };

    for (std::uint32_t sequence = 0; sequence < records; ++sequence) {
      if (trigger_position == sequence) {
        trigger();
      }
      const auto input = make_record(route, route.initial_round_id, sequence,
                                     sequence + 1 == records);
      const auto expected = model.accept_syndrome(input);
      sim.send_and_compare(input, expected, random_state);
      if (!expected.accepted) {
        throw std::runtime_error("fallback trial record was rejected");
      }
      if (!model
               .schedule_next(expected.forwarded.header.destination_endpoint_id)
               .has_value()) {
        throw std::runtime_error("fallback trial record was not queued");
      }
    }
    if (trigger_position == records) {
      trigger();
    }

    sim.configure_route(cfg_read_binding, route);
    const auto expected_reason =
        use_health_event ? qshell::abi::route_change_reason::latency_threshold
                         : qshell::abi::route_change_reason::explicit_fallback;
    if (sim.top.cfg_read_active_endpoint !=
            model.active_endpoint(route.capability_id).value_or(0) ||
        sim.top.cfg_read_active_version !=
            model.active_version(route.capability_id).value_or(0) ||
        sim.top.cfg_read_pending_valid || sim.top.cfg_read_fallback_valid ||
        sim.top.cfg_read_last_commit_reason !=
            static_cast<std::uint8_t>(expected_reason) ||
        sim.top.route_commits != model.statistics().route_commits) {
      throw std::runtime_error(
          "randomized fallback binding disagrees with reference model");
    }
  }
}

} // namespace

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);

  try {
    simulation sim;
    std::uint32_t random_state = 0x51e7c0deu;
    run_registered_fallback_permit_interlocks(sim);
    run_fallback_trials(sim, random_state);
    sim.reset();

    reference_model model;
    service_state service{0x30, 8,  true, false, queue_policy::bounded,
                          2,    65, 65};
    if (!model.add_service(service)) {
      throw std::runtime_error("failed to configure reference service");
    }

    const std::array<route_install, 2> routes{
        make_route(0x100, 0x10, 0x20, 5, 7),
        make_route(0x200, 0x11, 0x21, 9, 2),
    };
    for (const auto &route : routes) {
      if (!model.install_route(route)) {
        throw std::runtime_error("failed to configure reference route");
      }
      sim.configure_route(cfg_install, route);
    }

    if (!model.stage_route(routes[0].capability_id, 0x30)) {
      throw std::runtime_error("failed to stage reference route");
    }
    sim.stage_route(routes[0].capability_id, 0x30);

    std::array<std::uint32_t, 2> rounds{5, 9};
    std::array<std::uint32_t, 2> sequences{0, 0};
    std::uint64_t accepted = 0;
    std::uint64_t rejected = 0;

    for (std::size_t iteration = 0; iteration < 256; ++iteration) {
      const std::size_t route_index = iteration & 1u;
      const bool end_of_round = (iteration % 13u) == 0;
      record input = make_record(routes[route_index], rounds[route_index],
                                 sequences[route_index], end_of_round);

      const std::uint32_t mutation = iteration % 12u;
      bool service_changed = false;
      switch (mutation) {
      case 0:
        break;
      case 1:
        input.header.source_endpoint_id ^= 0x80;
        break;
      case 2:
        input.header.context_id ^= 0x80;
        break;
      case 3:
        input.header.schema_id ^= 0x80;
        break;
      case 4:
        input.header.route_version = 1;
        break;
      case 5:
        input.header.destination_endpoint_id = 0x99;
        break;
      case 6:
        ++input.header.round_id;
        break;
      case 7:
        ++input.header.record_sequence;
        break;
      case 8:
        input.header.route_capability_id = 0xdead;
        break;
      case 9:
        input.header.type = qshell::abi::record_class::correction;
        break;
      case 10:
        sim.top.service_available = 0;
        model.set_service_state(0x30, false, false);
        service_changed = true;
        break;
      case 11:
        sim.top.service_quarantined = 1;
        model.set_service_state(0x30, true, true);
        service_changed = true;
        break;
      }

      const auto expected = model.accept_syndrome(input);
      sim.send_and_compare(input, expected, random_state);
      if (expected.accepted) {
        ++accepted;
        if (end_of_round) {
          ++rounds[route_index];
          sequences[route_index] = 0;
        } else {
          ++sequences[route_index];
        }
        if (!model.schedule_next(0x30).has_value()) {
          throw std::runtime_error("accepted model record was not queued");
        }
      } else {
        ++rejected;
      }

      if (service_changed) {
        sim.top.service_available = 1;
        sim.top.service_quarantined = 0;
        model.set_service_state(0x30, true, false);
      }
    }

    sim.evaluate_low();
    if (sim.top.ingress_accepted != accepted ||
        sim.top.ingress_rejected != rejected ||
        sim.top.route_commits != model.statistics().route_commits) {
      throw std::runtime_error(
          "dispatcher counters disagree with reference model");
    }

    std::cout << "qshell_route_dispatcher_model_test: PASS (accepted="
              << accepted << ", rejected=" << rejected << ")\n";
    sim.top.final();
    return EXIT_SUCCESS;
  } catch (const std::exception &error) {
    std::cerr << "qshell_route_dispatcher_model_test: " << error.what() << '\n';
    return EXIT_FAILURE;
  }
}
