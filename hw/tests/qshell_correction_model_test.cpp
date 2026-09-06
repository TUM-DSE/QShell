#include "Vqshell_correction_model_top.h"
#include "qshell/abi.hpp"
#include "qshell/reference_model.hpp"
#include "verilated.h"

#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <map>
#include <stdexcept>
#include <vector>

namespace {

using qshell::abi::axis_beat;
using qshell::abi::record;
using qshell::model::dispatch_result;
using qshell::model::reference_model;
using qshell::model::route_install;
using qshell::model::service_state;

constexpr std::uint8_t cfg_install = 0;
constexpr std::uint8_t cfg_stage = 1;

struct correction_state {
  std::uint32_t version = 0;
  std::uint32_t sequence = 0;
  bool closed = false;
};

class simulation {
public:
  Vqshell_correction_model_top top;
  unsigned release_maximum_cycles = 0;
  unsigned release_traffic_maximum_cycles = 0;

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
    top.release_valid = 0;
    top.release_context = 0;
    top.syndrome_s_valid = 0;
    top.syndrome_s_last = 0;
    top.syndrome_s_keep = 0;
    top.syndrome_m_ready = 0;
    top.syndrome_error_ready = 1;
    top.correction_s_valid = 0;
    top.correction_s_last = 0;
    top.correction_s_keep = 0;
    top.correction_m_ready = 0;
    top.correction_error_ready = 0;
    top.service_endpoint_id = 0x30;
    top.service_available = 1;
    top.service_quarantined = 0;
    top.service_generation = 1;
    clear_config();
    for (int cycle_index = 0; cycle_index < 4; ++cycle_index) {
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
  }

  void configure(std::uint8_t operation, const route_install &route) {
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
      if (timeout > 200) {
        throw std::runtime_error("configuration request timed out");
      }
      cycle();
    }
    cycle();
    top.cfg_valid = 0;
    evaluate_low();
    for (int timeout = 0; !top.cfg_response_valid; ++timeout) {
      if (timeout > 200) {
        throw std::runtime_error("configuration response timed out");
      }
      cycle();
    }
    if (top.cfg_result != 0) {
      throw std::runtime_error("configuration request was rejected");
    }
    top.cfg_response_ready = 1;
    cycle();
    top.cfg_response_ready = 0;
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

  static bool data_equal(const VlWide<16> &observed,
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

  void send_syndrome(const record &input, const dispatch_result &expected,
                     std::uint32_t &random_state) {
    if (!expected.accepted) {
      throw std::runtime_error("model rejected generated syndrome");
    }
    const auto input_beat = qshell::abi::encode_record(input).front();
    const auto expected_beat =
        qshell::abi::encode_record(expected.forwarded).front();
    drive_beat(top.syndrome_s_data, input_beat);
    top.syndrome_s_keep = input_beat.keep;
    top.syndrome_s_last = input_beat.last;
    top.syndrome_s_valid = 1;
    evaluate_low();
    for (int timeout = 0; !top.syndrome_s_ready; ++timeout) {
      if (timeout > 200) {
        throw std::runtime_error("syndrome input timed out");
      }
      cycle();
    }
    cycle();
    top.syndrome_s_valid = 0;

    for (int timeout = 0; timeout < 200; ++timeout) {
      random_state = random_state * 1664525u + 1013904223u;
      top.syndrome_m_ready = (random_state >> 31) != 0;
      evaluate_low();
      if (top.syndrome_error_valid) {
        throw std::runtime_error("RTL rejected model-accepted syndrome");
      }
      if (top.syndrome_m_valid) {
        if (top.syndrome_m_keep != expected_beat.keep ||
            top.syndrome_m_last != expected_beat.last ||
            !data_equal(top.syndrome_m_data, expected_beat)) {
          throw std::runtime_error("syndrome forwarding mismatch");
        }
        if (top.syndrome_m_ready) {
          cycle();
          top.syndrome_m_ready = 0;
          return;
        }
      }
      cycle();
    }
    throw std::runtime_error("syndrome output timed out");
  }

  unsigned concurrent_records(const std::vector<record> &syndromes,
                              reference_model &model, const record &correction,
                              unsigned phase, bool manage, bool release,
                              std::uint32_t &random_state) {
    clear_config();
    top.cfg_op = cfg_stage;
    top.cfg_capability_id = 0x100;
    top.cfg_decoder_endpoint_id = 0x30;
    top.cfg_valid = manage;
    top.cfg_response_ready = 1;
    top.release_valid = release;
    top.release_context = 0x80000010;
    const auto correction_beat = qshell::abi::encode_record(correction).front();
    drive_beat(top.correction_s_data, correction_beat);
    top.correction_s_keep = correction_beat.keep;
    top.correction_s_last = correction_beat.last;
    std::size_t sent = 0, received = 0;
    std::vector<record> forwarded;
    bool correction_sent = false, correction_received = false,
         configured = !manage;
    int query_start = -1, query_end = -1;
    bool release_measured = false;
    for (unsigned tick = 0; tick < 1000; ++tick) {
      top.syndrome_s_valid = sent < syndromes.size();
      if (top.syndrome_s_valid) {
        const auto beat = qshell::abi::encode_record(syndromes[sent]).front();
        drive_beat(top.syndrome_s_data, beat);
        top.syndrome_s_keep = beat.keep;
        top.syndrome_s_last = beat.last;
      }
      top.correction_s_valid = !correction_sent && tick >= phase;
      random_state = random_state * 1664525u + 1013904223u;
      // Random stalls, with an explicit finite readiness guarantee.
      top.syndrome_m_ready = (random_state >> 31) || tick % 8 == 0;
      top.correction_m_ready = ((random_state >> 30) & 1u) || tick % 8 == 0;
      evaluate_low();
      if (top.ownership_query_valid && query_start < 0)
        query_start = static_cast<int>(tick);
      if (top.ownership_response_valid && query_end < 0) {
        if (sent >= syndromes.size())
          throw std::runtime_error("ownership query waited for traffic drain");
        query_end = static_cast<int>(tick);
      }
      if (top.release_ready && !top.release_permitted)
        throw std::runtime_error(
            "full-context alias blocked unrelated release");
      if (release && top.release_ready && !release_measured) {
        release_measured = true;
        if (tick > release_maximum_cycles)
          release_maximum_cycles = tick;
        if (!manage && tick > release_traffic_maximum_cycles)
          release_traffic_maximum_cycles = tick;
      }
      if (top.syndrome_error_valid || top.correction_error_valid)
        throw std::runtime_error("concurrent model-accepted record rejected");
      if (top.cfg_response_valid) {
        if (top.cfg_result != 0)
          throw std::runtime_error("concurrent stage rejected");
        configured = true;
      }
      const bool cfg_taken = top.cfg_valid && top.cfg_ready;
      const bool syndrome_taken = top.syndrome_s_valid && top.syndrome_s_ready;
      const bool correction_taken =
          top.correction_s_valid && top.correction_s_ready;
      if (top.syndrome_m_valid) {
        if (received >= forwarded.size())
          throw std::runtime_error("duplicate concurrent syndrome");
        const auto beat =
            qshell::abi::encode_record(forwarded[received]).front();
        if (!data_equal(top.syndrome_m_data, beat) ||
            top.syndrome_m_keep != beat.keep ||
            top.syndrome_m_last != beat.last)
          throw std::runtime_error("concurrent syndrome/model mismatch");
        if (top.syndrome_m_ready)
          ++received;
      }
      if (top.correction_m_valid) {
        if (correction_received ||
            !data_equal(top.correction_m_data, correction_beat) ||
            top.correction_m_keep != correction_beat.keep ||
            top.correction_m_last != correction_beat.last)
          throw std::runtime_error("concurrent correction/model mismatch");
        if (top.correction_m_ready)
          correction_received = true;
      }
      cycle();
      if (cfg_taken) {
        top.cfg_valid = 0;
        if (!model.stage_route(0x100, 0x30))
          throw std::runtime_error("concurrent model stage failed");
      }
      if (syndrome_taken) {
        const auto expected = model.accept_syndrome(syndromes[sent++]);
        if (!expected.accepted)
          throw std::runtime_error("concurrent model ingress rejected");
        forwarded.push_back(expected.forwarded);
        model.schedule_next(0x30);
      }
      if (correction_taken)
        correction_sent = true;
      if (correction_received)
        top.release_valid = 0;
      if (configured && received == syndromes.size() && correction_received) {
        top.syndrome_s_valid = 0;
        top.correction_s_valid = 0;
        top.cfg_response_ready = 0;
        top.syndrome_m_ready = 0;
        top.correction_m_ready = 0;
        if (query_start < 0 || query_end < query_start)
          throw std::runtime_error("missing concurrent ownership response");
        return static_cast<unsigned>(query_end - query_start);
      }
    }
    throw std::runtime_error(
        "continuous ingress starved concurrent transaction");
  }

  void send_correction(const record &input, const dispatch_result &expected,
                       std::uint32_t &random_state) {
    const auto input_beat = qshell::abi::encode_record(input).front();
    drive_beat(top.correction_s_data, input_beat);
    top.correction_s_keep = input_beat.keep;
    top.correction_s_last = input_beat.last;
    top.correction_s_valid = 1;
    evaluate_low();
    for (int timeout = 0; !top.correction_s_ready; ++timeout) {
      if (timeout > 200) {
        throw std::runtime_error("correction input timed out");
      }
      cycle();
    }
    cycle();
    top.correction_s_valid = 0;

    for (int timeout = 0; timeout < 200; ++timeout) {
      random_state = random_state * 1664525u + 1013904223u;
      top.correction_m_ready = (random_state >> 31) != 0;
      evaluate_low();
      if (top.correction_error_valid) {
        if (expected.accepted ||
            top.correction_error_code !=
                static_cast<std::uint16_t>(expected.error.code) ||
            top.correction_error_capability_id !=
                input.header.route_capability_id ||
            top.correction_error_observed != expected.error.observed ||
            top.correction_error_expected != expected.error.expected) {
          throw std::runtime_error(
              "correction rejection disagrees with reference model");
        }
        top.correction_error_ready = 1;
        cycle();
        top.correction_error_ready = 0;
        top.correction_m_ready = 0;
        return;
      }
      if (top.correction_m_valid) {
        if (!expected.accepted || top.correction_m_keep != input_beat.keep ||
            top.correction_m_last != input_beat.last ||
            !data_equal(top.correction_m_data, input_beat)) {
          throw std::runtime_error(
              "correction forwarding disagrees with reference model");
        }
        if (top.correction_m_ready) {
          cycle();
          top.correction_m_ready = 0;
          return;
        }
      }
      cycle();
    }
    throw std::runtime_error("correction result timed out");
  }
};

route_install make_route() {
  return {
      0x100,
      0x10,
      0x20,
      0x30,
      0x50,
      qshell::abi::schema_helios_phenom_syndrome,
      qshell::abi::schema_helios_sparse_correction,
      5,
      7,
      2,
      8,
  };
}

record make_syndrome(std::uint32_t round) {
  record value;
  value.header.type = qshell::abi::record_class::syndrome;
  value.header.flags = qshell::abi::flag_end_of_round;
  value.header.context_id = 0x10;
  value.header.round_id = round;
  value.header.schema_id = qshell::abi::schema_helios_phenom_syndrome;
  value.header.source_endpoint_id = 0x20;
  value.header.route_capability_id = 0x100;
  value.header.record_sequence = 0;
  value.payload = {0x11, 0x22, 0x33, 0x44};
  return value;
}

record make_correction(std::uint32_t round, const correction_state &state,
                       bool end_of_round) {
  record value;
  value.header.type = qshell::abi::record_class::correction;
  value.header.flags = end_of_round ? qshell::abi::flag_end_of_round : 0;
  value.header.context_id = 0x10;
  value.header.round_id = round;
  value.header.schema_id = qshell::abi::schema_helios_sparse_correction;
  value.header.source_endpoint_id = 0x30;
  value.header.destination_endpoint_id = 0x50;
  value.header.route_capability_id = 0x100;
  value.header.route_version = state.version;
  value.header.record_sequence = state.sequence;
  value.payload = {0xaa, 0xbb, 0xcc, 0xdd};
  return value;
}

} // namespace

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);

  try {
    simulation sim;
    sim.reset();

    reference_model model;
    if (!model.add_service(service_state{0x30, 1024, true, false})) {
      throw std::runtime_error("failed to install model service");
    }
    const auto route = make_route();
    if (!model.install_route(route)) {
      throw std::runtime_error("failed to install model route");
    }
    sim.configure(cfg_install, route);
    if (!model.stage_route(route.capability_id, route.decoder_endpoint_id)) {
      throw std::runtime_error("failed to stage model route");
    }
    sim.configure(cfg_stage, route);

    std::uint32_t random_state = 0xc011ec7u;
    std::uint32_t next_round = route.initial_round_id;
    std::map<std::uint32_t, correction_state> owners;

    for (std::size_t iteration = 0; iteration < 256; ++iteration) {
      if (iteration == 128) {
        if (!model.stage_route(route.capability_id,
                               route.decoder_endpoint_id)) {
          throw std::runtime_error("failed to restage model route");
        }
        sim.configure(cfg_stage, route);
      }

      if ((iteration % 4) == 0) {
        auto syndrome = make_syndrome(next_round);
        const auto expected = model.accept_syndrome(syndrome);
        sim.send_syndrome(syndrome, expected, random_state);
        owners[next_round] = {expected.forwarded.header.route_version, 0,
                              false};
        if (!model.schedule_next(route.decoder_endpoint_id)) {
          throw std::runtime_error("accepted syndrome was not queued");
        }
        ++next_round;
      }

      random_state = random_state * 1664525u + 1013904223u;
      const std::uint32_t closed_rounds = next_round - route.initial_round_id;
      const std::uint32_t age = random_state % 6u;
      const std::uint32_t target_round =
          next_round - 1 - (age < closed_rounds ? age : closed_rounds - 1);
      auto input = make_correction(target_round, owners.at(target_round),
                                   (random_state & 8u) != 0);

      const std::uint32_t mutation = iteration % 10u;
      switch (mutation) {
      case 0:
      case 9:
        break;
      case 1:
        ++input.header.route_version;
        break;
      case 2:
        ++input.header.source_endpoint_id;
        break;
      case 3:
        ++input.header.context_id;
        break;
      case 4:
        ++input.header.destination_endpoint_id;
        break;
      case 5:
        ++input.header.schema_id;
        break;
      case 6:
        ++input.header.record_sequence;
        break;
      case 7:
        input.header.type = qshell::abi::record_class::syndrome;
        break;
      case 8:
        input.header.route_capability_id = 0xdead;
        break;
      }

      const auto expected = model.accept_correction(input);
      sim.send_correction(input, expected, random_state);
      if (expected.accepted) {
        auto &owner = owners.at(target_round);
        ++owner.sequence;
        if ((input.header.flags & qshell::abi::flag_end_of_round) != 0) {
          owner.closed = true;
        }
      }
    }

    sim.evaluate_low();
    if (sim.top.corrections_accepted !=
            model.statistics().corrections_accepted ||
        sim.top.corrections_rejected !=
            model.statistics().corrections_rejected ||
        sim.top.ingress_accepted != model.statistics().ingress_accepted ||
        sim.top.route_commits != model.statistics().route_commits) {
      throw std::runtime_error("RTL counters disagree with reference model");
    }

    std::cout << "qshell_correction_model_test: PASS (accepted="
              << model.statistics().corrections_accepted
              << ", rejected=" << model.statistics().corrections_rejected
              << ")\n";
    unsigned maximum_query_cycles = 0;
    unsigned maximum_traffic_query_cycles = 0;
    unsigned baseline_query_cycles[64] = {};
    for (unsigned trial = 0; trial < 128; ++trial) {
      random_state = 0x5eed1234u ^ ((trial % 64) * 0x9e3779b9u);
      sim.reset();
      reference_model concurrent_model;
      if (!concurrent_model.add_service(
              service_state{0x30, 1024, true, false}) ||
          !concurrent_model.install_route(route))
        throw std::runtime_error("concurrent model setup failed");
      sim.configure(cfg_install, route);
      const auto first = make_syndrome(5);
      const auto first_expected = concurrent_model.accept_syndrome(first);
      sim.send_syndrome(first, first_expected, random_state);
      concurrent_model.schedule_next(0x30);
      const auto delayed =
          make_correction(5, correction_state{7, 0, false}, true);
      const bool manage = trial % 64 < 32;
      if (!concurrent_model.accept_correction(delayed).accepted)
        throw std::runtime_error("concurrent model transition failed");
      std::vector<record> inputs;
      for (unsigned round = 6; round < 14; ++round)
        inputs.push_back(make_syndrome(round));
      const auto elapsed =
          sim.concurrent_records(inputs, concurrent_model, delayed, trial % 16,
                                 manage, trial >= 64, random_state);
      if (trial < 64)
        baseline_query_cycles[trial] = elapsed;
      else if (elapsed != baseline_query_cycles[trial % 64])
        throw std::runtime_error("unrelated release delayed ownership query");
      if (elapsed > maximum_query_cycles)
        maximum_query_cycles = elapsed;
      if (!manage && elapsed > maximum_traffic_query_cycles)
        maximum_traffic_query_cycles = elapsed;
      if (sim.top.corrections_accepted !=
              concurrent_model.statistics().corrections_accepted ||
          sim.top.ingress_accepted !=
              concurrent_model.statistics().ingress_accepted ||
          sim.top.route_commits != concurrent_model.statistics().route_commits)
        throw std::runtime_error("concurrent counters/model mismatch");
      // Revisit an expired owner after continuous publication/retirement.
      const auto stale = concurrent_model.accept_correction(delayed);
      sim.send_correction(delayed, stale, random_state);
    }
    std::cout << "concurrent ownership request-valid-to-response maximum="
              << maximum_query_cycles
              << " cycles (64 paired phases/seeds with/without release), "
                 "traffic-only="
              << maximum_traffic_query_cycles << " cycles\n";
    std::cout << "concurrent release valid-to-response maximum="
              << sim.release_maximum_cycles
              << " cycles, traffic-only=" << sim.release_traffic_maximum_cycles
              << " cycles\n";
    sim.top.final();
    return EXIT_SUCCESS;
  } catch (const std::exception &error) {
    std::cerr << "qshell_correction_model_test: " << error.what() << '\n';
    return EXIT_FAILURE;
  }
}
