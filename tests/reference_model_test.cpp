#include "qshell/reference_model.hpp"

#include <cassert>
#include <cstdint>
#include <limits>
#include <stdexcept>
#include <vector>

namespace {

using qshell::abi::error_code;
using qshell::abi::flag_end_of_round;
using qshell::abi::record;
using qshell::abi::record_class;
using qshell::abi::route_change_reason;
using qshell::model::failure;
using qshell::model::queue_delay_cycles;
using qshell::model::queue_policy;
using qshell::model::reference_model;
using qshell::model::route_install;
using qshell::model::service_state;
using qshell::model::shared_scheduler_latency_cycles;

record syndrome(std::uint32_t round, std::uint32_t sequence, bool end = false) {
  record value;
  value.header.type = record_class::syndrome;
  value.header.flags = end ? flag_end_of_round : 0;
  value.header.context_id = 7;
  value.header.round_id = round;
  value.header.schema_id = 0x10001;
  value.header.source_endpoint_id = 0x11;
  value.header.route_capability_id = 0x1234;
  value.header.record_sequence = sequence;
  value.payload = {static_cast<std::uint8_t>(round),
                   static_cast<std::uint8_t>(sequence)};
  return value;
}

record syndrome_for(std::uint32_t capability, std::uint32_t context,
                    std::uint32_t source, std::uint32_t round,
                    std::uint32_t sequence, bool end = true) {
  auto value = syndrome(round, sequence, end);
  value.header.route_capability_id = capability;
  value.header.context_id = context;
  value.header.source_endpoint_id = source;
  return value;
}

record correction(std::uint32_t round, std::uint32_t version,
                  std::uint32_t source, std::uint32_t sequence = 0,
                  bool end = true) {
  record value;
  value.header.type = record_class::correction;
  value.header.flags = end ? flag_end_of_round : 0;
  value.header.context_id = 7;
  value.header.round_id = round;
  value.header.schema_id = 0x10002;
  value.header.source_endpoint_id = source;
  value.header.destination_endpoint_id = 0x21;
  value.header.route_capability_id = 0x1234;
  value.header.route_version = version;
  value.header.record_sequence = sequence;
  return value;
}

route_install base_route(std::uint32_t initial_round = 10,
                         std::uint32_t initial_version = 7,
                         std::uint32_t window = 1,
                         std::uint32_t queue_limit = 8) {
  return {0x1234,     7,       0x11,          0x101,           0x21,
          0x10001,    0x10002, initial_round, initial_version, window,
          queue_limit};
}

reference_model make_model(std::size_t queue_limit = 8,
                           std::uint32_t initial_round = 10,
                           std::uint32_t initial_version = 7,
                           std::uint32_t window = 1) {
  reference_model model;
  assert(model.add_service(service_state{0x101, queue_limit, true, false}));
  assert(model.add_service(service_state{0x102, queue_limit, true, false}));
  failure error;
  if (!model.install_route(base_route(initial_round, initial_version, window,
                                      static_cast<std::uint32_t>(queue_limit)),
                           &error)) {
    throw std::runtime_error("failed to install base route: code=" +
                             std::to_string(static_cast<unsigned>(error.code)) +
                             " observed=" + std::to_string(error.observed) +
                             " expected=" + std::to_string(error.expected));
  }
  return model;
}

} // namespace

int main() {
  {
    auto model = make_model();
    assert(model.stage_route(0x1234, 0x102));

    const auto first = model.accept_syndrome(syndrome(10, 0));
    assert(first.accepted);
    assert(first.forwarded.header.destination_endpoint_id == 0x101);
    assert(first.forwarded.header.route_version == 7);
    assert(model.active_endpoint(0x1234) == 0x101);

    const auto last = model.accept_syndrome(syndrome(10, 1, true));
    assert(last.accepted);
    assert(last.forwarded.header.destination_endpoint_id == 0x101);
    assert(last.forwarded.header.route_version == 7);
    assert(model.active_endpoint(0x1234) == 0x102);
    assert(model.active_version(0x1234) == 8);
    assert(model.statistics().route_commits == 1);

    const auto scheduled0 = model.schedule_next(0x101);
    const auto scheduled1 = model.schedule_next(0x101);
    assert(scheduled0 && scheduled1);
    assert(scheduled0->header.record_sequence == 0);
    assert(scheduled1->header.record_sequence == 1);
    assert(!model.schedule_next(0x101));

    const auto wrong_version =
        model.accept_correction(correction(10, 8, 0x101));
    assert(!wrong_version.accepted);
    assert(wrong_version.error.code == error_code::correction_version_mismatch);

    const auto wrong_producer =
        model.accept_correction(correction(10, 7, 0x102));
    assert(!wrong_producer.accepted);
    assert(wrong_producer.error.code ==
           error_code::correction_producer_mismatch);

    const auto delayed = model.accept_correction(correction(10, 7, 0x101));
    assert(delayed.accepted);
    const auto duplicate = model.accept_correction(correction(10, 7, 0x101, 1));
    assert(!duplicate.accepted);
    assert(duplicate.error.code == error_code::correction_duplicate);

    const auto next = model.accept_syndrome(syndrome(11, 0, true));
    assert(next.accepted);
    assert(next.forwarded.header.destination_endpoint_id == 0x102);
    assert(next.forwarded.header.route_version == 8);
  }

  // Installing fallback never activates it. An explicit between-round trigger
  // commits immediately, consumes the one-shot candidate, and retains delayed
  // correction authority for the old owner.
  {
    auto model = make_model();
    assert(model.install_fallback(0x1234, 0x102));
    assert(model.active_endpoint(0x1234) == 0x101);
    assert(model.fallback_endpoint(0x1234) == 0x102);
    assert(model.trigger_fallback(0x1234));
    assert(model.active_endpoint(0x1234) == 0x102);
    assert(model.active_version(0x1234) == 8);
    assert(!model.fallback_endpoint(0x1234).has_value());
    assert(model.last_commit_reason(0x1234) ==
           route_change_reason::explicit_fallback);
    const auto next = model.accept_syndrome(syndrome(10, 0, true));
    assert(next.accepted);
    assert(next.forwarded.header.destination_endpoint_id == 0x102);
    assert(next.forwarded.header.route_version == 8);
  }

  // A trigger during an open round is pending, may be cancelled, is
  // idempotent when repeated, and commits with EOR without changing that
  // round's stamped owner.
  {
    auto model = make_model();
    assert(model.install_fallback(0x1234, 0x102));
    const auto first = model.accept_syndrome(syndrome(10, 0));
    assert(first.accepted &&
           first.forwarded.header.destination_endpoint_id == 0x101);
    assert(model.trigger_fallback(0x1234));
    assert(model.trigger_fallback(0x1234));
    assert(model.pending_reason(0x1234) ==
           route_change_reason::explicit_fallback);
    assert(model.cancel_route_change(0x1234));
    assert(!model.pending_reason(0x1234).has_value());
    assert(model.trigger_fallback(0x1234));
    const auto last = model.accept_syndrome(syndrome(10, 1, true));
    assert(last.accepted &&
           last.forwarded.header.destination_endpoint_id == 0x101 &&
           last.forwarded.header.route_version == 7);
    assert(model.active_endpoint(0x1234) == 0x102);
    assert(model.active_version(0x1234) == 8);
    assert(model.accept_correction(correction(10, 7, 0x101)).accepted);
  }

  // Lifecycle and latency triggers use the same fallback commit operation.
  {
    auto unavailable = make_model();
    assert(unavailable.install_fallback(0x1234, 0x102));
    assert(unavailable.set_service_state(0x101, false, false));
    assert(unavailable.active_endpoint(0x1234) == 0x102);
    assert(unavailable.last_commit_reason(0x1234) ==
           route_change_reason::service_unavailable);

    auto quarantined = make_model();
    assert(quarantined.install_fallback(0x1234, 0x102));
    assert(quarantined.set_service_state(0x101, true, true));
    assert(quarantined.active_endpoint(0x1234) == 0x102);
    assert(quarantined.last_commit_reason(0x1234) ==
           route_change_reason::service_quarantined);

    auto generation = make_model();
    assert(generation.install_fallback(0x1234, 0x102));
    assert(generation.set_service_generation(0x101, 2));
    assert(generation.active_endpoint(0x1234) == 0x102);
    assert(generation.last_commit_reason(0x1234) ==
           route_change_reason::service_generation_changed);

    auto latency = make_model();
    assert(latency.install_fallback(0x1234, 0x102));
    assert(latency.report_latency_violation(0x1234));
    assert(latency.active_endpoint(0x1234) == 0x102);
    assert(latency.last_commit_reason(0x1234) ==
           route_change_reason::latency_threshold);
  }

  // Reconfigured or unhealthy fallback state fails closed, and installation
  // reserves scheduler capacity conservatively.
  {
    auto model = make_model();
    assert(model.install_fallback(0x1234, 0x102));
    assert(model.set_service_generation(0x102, 2));
    assert(!model.trigger_fallback(0x1234));
    assert(model.active_endpoint(0x1234) == 0x101);
    assert(model.active_version(0x1234) == 7);

    auto second = base_route();
    second.capability_id = 0x5678;
    second.decoder_endpoint_id = 0x102;
    assert(!model.install_route(second));
    assert(model.remove_fallback(0x1234));
    assert(model.install_route(second));
  }

  // Queue overflow is a failed handshake: it does not consume sequence state.
  {
    auto model = make_model(1);
    assert(model.accept_syndrome(syndrome(10, 0)).accepted);
    const auto blocked = model.accept_syndrome(syndrome(10, 1, true));
    assert(!blocked.accepted &&
           blocked.error.code == error_code::queue_overflow);
    assert(model.statistics().queue_overflows == 1);
    assert(model.schedule_next(0x101));
    assert(model.accept_syndrome(syndrome(10, 1, true)).accepted);
  }

  // A route's admitted queue limit is enforced even when the service queue is
  // larger.
  {
    reference_model model;
    assert(model.add_service(service_state{0x101, 8, true, false}));
    auto route = base_route();
    route.queue_limit_records = 1;
    assert(model.install_route(route));
    assert(model.accept_syndrome(syndrome(10, 0)).accepted);
    const auto blocked = model.accept_syndrome(syndrome(10, 1, true));
    assert(!blocked.accepted &&
           blocked.error.code == error_code::queue_overflow);
    assert(model.schedule_next(0x101));
    assert(model.accept_syndrome(syndrome(10, 1, true)).accepted);
  }

  // Per-route queues preserve context order while each service uses record
  // round robin. A full route queue rejects without consuming round state.
  {
    reference_model model;
    const service_state shared{0x200, 2, true, false, queue_policy::bounded,
                               2,     4, 8};
    assert(model.add_service(shared));

    auto route_a = base_route(0, 1, 0);
    route_a.capability_id = 0x100;
    route_a.context_id = 1;
    route_a.source_endpoint_id = 0x11;
    route_a.decoder_endpoint_id = 0x200;
    route_a.queue_limit_records = 2;
    auto route_b = route_a;
    route_b.capability_id = 0x200;
    route_b.context_id = 2;
    route_b.source_endpoint_id = 0x12;
    assert(model.install_route(route_a));
    assert(model.install_route(route_b));

    assert(model.accept_syndrome(syndrome_for(0x100, 1, 0x11, 0, 0)).accepted);
    assert(model.accept_syndrome(syndrome_for(0x100, 1, 0x11, 1, 0)).accepted);
    const auto full = model.accept_syndrome(syndrome_for(0x100, 1, 0x11, 2, 0));
    assert(!full.accepted && full.error.code == error_code::queue_overflow);
    assert(model.accept_syndrome(syndrome_for(0x200, 2, 0x12, 0, 0)).accepted);
    assert(model.accept_syndrome(syndrome_for(0x200, 2, 0x12, 1, 0)).accepted);

    const auto a0 = model.schedule_next(0x200);
    const auto b0 = model.schedule_next(0x200);
    const auto a1 = model.schedule_next(0x200);
    const auto b1 = model.schedule_next(0x200);
    assert(a0 && a0->header.route_capability_id == 0x100 &&
           a0->header.round_id == 0);
    assert(b0 && b0->header.route_capability_id == 0x200 &&
           b0->header.round_id == 0);
    assert(a1 && a1->header.route_capability_id == 0x100 &&
           a1->header.round_id == 1);
    assert(b1 && b1->header.route_capability_id == 0x200 &&
           b1->header.round_id == 1);
    assert(!model.schedule_next(0x200));
    assert(model.accept_syndrome(syndrome_for(0x100, 1, 0x11, 2, 0)).accepted);
  }

  // Exclusive services reject a second admitted stream.
  {
    reference_model model;
    assert(model.add_service(service_state{0x200, 2, true, false}));
    auto route_a = base_route();
    route_a.capability_id = 0x100;
    route_a.decoder_endpoint_id = 0x200;
    route_a.queue_limit_records = 2;
    auto route_b = route_a;
    route_b.capability_id = 0x200;
    assert(model.install_route(route_a));
    assert(!model.install_route(route_b));
  }

  assert(queue_delay_cycles(2, 3, 4, 10, shared_scheduler_latency_cycles) ==
         61);
  // At p=1 the issue gap, not just fixed startup, bounds every queued record.
  assert(queue_delay_cycles(
             2, 3, 1, 1, shared_scheduler_latency_cycles,
             qshell::model::shared_scheduler_record_gap_cycles) == 36);
  assert(queue_delay_cycles(
             1, 3, 1, 1, qshell::model::exclusive_scheduler_latency_cycles,
             qshell::model::exclusive_scheduler_record_gap_cycles) == 12);
  bool gap_overflow = false;
  try {
    (void)queue_delay_cycles(1, 1, std::numeric_limits<std::uint64_t>::max(), 1,
                             7, 3);
  } catch (const std::overflow_error &) {
    gap_overflow = true;
  }
  assert(gap_overflow);
  bool invalid_bound = false;
  try {
    (void)queue_delay_cycles(0, 1, 1, 1, 0);
  } catch (const std::invalid_argument &) {
    invalid_bound = true;
  }
  assert(invalid_bound);

  // Exact modulo progression permits round wrap but rejects replay.
  {
    auto model = make_model(4, std::numeric_limits<std::uint32_t>::max(), 3, 0);
    assert(model
               .accept_syndrome(
                   syndrome(std::numeric_limits<std::uint32_t>::max(), 0, true))
               .accepted);
    const auto replay = model.accept_syndrome(
        syndrome(std::numeric_limits<std::uint32_t>::max(), 0, true));
    assert(!replay.accepted && replay.error.code == error_code::round_replay);
    assert(model.accept_syndrome(syndrome(0, 0, true)).accepted);
  }

  // A zero output window retains only the latest closed ownership entry.
  {
    auto model = make_model(8, 10, 7, 0);
    assert(model.accept_syndrome(syndrome(10, 0, true)).accepted);
    assert(model.accept_syndrome(syndrome(11, 0, true)).accepted);
    const auto stale = model.accept_correction(correction(10, 7, 0x101));
    assert(!stale.accepted && stale.error.code == error_code::stale_correction);
  }

  // State-transition failures are atomic and fail closed.
  {
    reference_model model;
    assert(model.add_service(service_state{0x101, 4, true, false}));
    assert(!model.install_route(route_install{}));
    assert(model.install_route(
        base_route(10, std::numeric_limits<std::uint32_t>::max(), 1, 4)));
    assert(!model.stage_route(0x1234, 0x101));
    assert(model.accept_syndrome(syndrome(10, 0)).accepted);
    assert(!model.remove_route(0x1234));
    assert(model.active_endpoint(0x1234) == 0x101);
  }

  // Exhaust every fallback trigger position around a three-record round. An
  // idle trigger before the round owns all records immediately; every trigger
  // after the round opens leaves all records with the old owner and commits no
  // earlier than EOR.
  for (std::uint32_t trigger_before_record = 0; trigger_before_record <= 3;
       ++trigger_before_record) {
    auto model = make_model();
    assert(model.install_fallback(0x1234, 0x102));
    std::vector<record> forwarded;
    for (std::uint32_t sequence = 0; sequence < 3; ++sequence) {
      if (trigger_before_record == sequence) {
        assert(model.trigger_fallback(0x1234));
      }
      const auto result =
          model.accept_syndrome(syndrome(10, sequence, sequence == 2));
      assert(result.accepted);
      forwarded.push_back(result.forwarded);
    }
    if (trigger_before_record == 3) {
      assert(model.trigger_fallback(0x1234));
    }
    const auto expected_endpoint = trigger_before_record == 0 ? 0x102u : 0x101u;
    const auto expected_version = trigger_before_record == 0 ? 8u : 7u;
    for (const auto &value : forwarded) {
      assert(value.header.destination_endpoint_id == expected_endpoint);
      assert(value.header.route_version == expected_version);
    }
    assert(model.active_endpoint(0x1234) == 0x102);
    assert(model.active_version(0x1234) == 8);
    assert(model
               .accept_correction(
                   correction(10, expected_version, expected_endpoint))
               .accepted);
  }

  // Exhaust each possible staging point and prove one endpoint/version owns all
  // accepted records in a round.
  for (std::uint32_t stage_before_record = 0; stage_before_record <= 3;
       ++stage_before_record) {
    auto model = make_model();
    std::vector<record> forwarded;
    for (std::uint32_t sequence = 0; sequence < 3; ++sequence) {
      if (stage_before_record == sequence) {
        assert(model.stage_route(0x1234, 0x102));
      }
      const auto result =
          model.accept_syndrome(syndrome(10, sequence, sequence == 2));
      assert(result.accepted);
      forwarded.push_back(result.forwarded);
      assert(model.schedule_next(0x101));
    }
    if (stage_before_record == 3) {
      assert(model.stage_route(0x1234, 0x102));
    }
    for (const auto &value : forwarded) {
      assert(value.header.destination_endpoint_id == 0x101);
      assert(value.header.route_version == 7);
    }
    if (stage_before_record < 3) {
      assert(model.active_endpoint(0x1234) == 0x102);
      assert(model.active_version(0x1234) == 8);
    } else {
      assert(model.active_endpoint(0x1234) == 0x101);
      assert(model.active_version(0x1234) == 7);
    }
  }
}
