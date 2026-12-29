#include "qshell/abi.hpp"
#include "qshell_golden_fixtures.hpp"

#include <cassert>
#include <cstdint>
#include <functional>
#include <vector>

namespace {

bool rejects(const std::function<void()> &action) {
  try {
    action();
    return false;
  } catch (const qshell::abi::codec_error &) {
    return true;
  }
}

void write_u16(std::array<std::uint8_t, 64> &data, std::size_t offset,
               std::uint16_t value) {
  data[offset] = static_cast<std::uint8_t>(value);
  data[offset + 1] = static_cast<std::uint8_t>(value >> 8);
}

void write_u32(std::array<std::uint8_t, 64> &data, std::size_t offset,
               std::uint32_t value) {
  for (unsigned shift = 0; shift < 32; shift += 8) {
    data[offset + shift / 8] = static_cast<std::uint8_t>(value >> shift);
  }
}

} // namespace

int main() {
  using namespace qshell::abi;
  static_assert(datapath_route_snapshot_request_bytes == 8);
  static_assert(datapath_route_snapshot_bytes == 48);
  static_assert(datapath_route_snapshot_offset::snapshot_generation == 0);
  static_assert(datapath_route_snapshot_offset::route_capability_id == 4);
  static_assert(datapath_route_snapshot_offset::current_occupancy == 8);
  static_assert(datapath_route_snapshot_offset::high_water_occupancy == 12);
  static_assert(datapath_route_snapshot_offset::enqueued_records == 16);
  static_assert(datapath_route_snapshot_offset::dequeued_records == 24);
  static_assert(datapath_route_snapshot_offset::overflow_attempts == 32);
  static_assert(datapath_route_snapshot_offset::backpressure_cycles == 40);
  static_assert(datapath_service_snapshot_request_bytes == 16);
  static_assert(datapath_service_snapshot_bytes == 48);
  static_assert(datapath_service_snapshot_offset::request_records == 16);
  static_assert(datapath_service_snapshot_offset::output_beats == 24);
  static_assert(datapath_service_snapshot_offset::backpressure_cycles == 32);
  static_assert(datapath_service_snapshot_offset::invalidated_records == 40);
  static_assert(datapath_service_health_snapshot_bytes == 48);
  static_assert(datapath_service_health_snapshot_offset::lifecycle_changes ==
                16);
  static_assert(datapath_service_health_snapshot_offset::generation_changes ==
                24);
  static_assert(datapath_service_health_snapshot_offset::healthy_entries == 32);
  static_assert(datapath_service_health_snapshot_offset::fault_entries == 40);
  static_assert(static_cast<std::uint16_t>(
                    control_opcode::read_datapath_route_latency) == 39);
  static_assert(static_cast<std::uint16_t>(
                    control_opcode::read_datapath_service_latency) == 40);
  static_assert(static_cast<std::uint8_t>(latency_metric::dispatch) == 1);
  static_assert(static_cast<std::uint8_t>(latency_metric::queue) == 2);
  static_assert(static_cast<std::uint8_t>(latency_metric::return_path) == 3);
  static_assert(datapath_route_latency_snapshot_request_bytes == 16);
  static_assert(datapath_route_latency_snapshot_bytes == 48);
  static_assert(datapath_route_latency_snapshot_offset::samples == 16);
  static_assert(datapath_route_latency_snapshot_offset::minimum_cycles == 24);
  static_assert(datapath_route_latency_snapshot_offset::maximum_cycles == 32);
  static_assert(datapath_route_latency_snapshot_offset::total_cycles == 40);
  static_assert(datapath_service_latency_snapshot_bytes == 48);
  static_assert(datapath_service_latency_snapshot_offset::samples == 16);
  static_assert(datapath_service_latency_snapshot_offset::minimum_cycles == 24);
  static_assert(datapath_service_latency_snapshot_offset::maximum_cycles == 32);
  static_assert(datapath_service_latency_snapshot_offset::total_cycles == 40);
  static_assert(static_cast<std::uint16_t>(
                    control_opcode::configure_route_health_threshold) == 41);
  static_assert(static_cast<std::uint16_t>(
                    control_opcode::read_route_health_threshold) == 42);
  static_assert(static_cast<std::uint16_t>(
                    control_opcode::read_route_health_event) == 43);
  static_assert(static_cast<std::uint16_t>(
                    control_opcode::clear_route_health_event) == 44);
  static_assert(route_health_threshold_bytes == 16);
  static_assert(route_health_event_request_bytes == 12);
  static_assert(route_health_event_bytes == 48);
  static_assert(route_health_event_offset::route_slot == 20);
  static_assert(route_health_event_offset::observed_round_trip_cycles == 24);
  static_assert(route_health_event_offset::threshold_cycles == 32);
  static_assert(route_health_event_offset::event_cycle == 40);
  static_assert(static_cast<std::uint16_t>(
                    control_opcode::read_datapath_rejection_reason) == 45);
  static_assert(static_cast<std::uint16_t>(
                    control_opcode::read_datapath_control_events) == 46);
  static_assert(static_cast<std::uint8_t>(telemetry_path::ingress) == 1);
  static_assert(static_cast<std::uint8_t>(telemetry_path::correction) == 2);
  static_assert(error_code_count == 66);
  static_assert(datapath_rejection_reason_request_bytes == 8);
  static_assert(datapath_rejection_reason_bytes == 16);
  static_assert(datapath_rejection_reason_offset::count == 8);
  static_assert(datapath_control_event_request_bytes == 4);
  static_assert(datapath_control_event_snapshot_bytes == 48);
  static_assert(datapath_control_event_snapshot_offset::route_installs == 8);
  static_assert(datapath_control_event_snapshot_offset::route_commits == 16);
  static_assert(datapath_control_event_snapshot_offset::route_removals == 24);
  static_assert(datapath_control_event_snapshot_offset::quiesce_changes == 32);
  static_assert(datapath_control_event_snapshot_offset::threshold_crossings ==
                40);
  static_assert(
      static_cast<std::uint16_t>(control_opcode::install_route_fallback) == 47);
  static_assert(
      static_cast<std::uint16_t>(control_opcode::read_route_binding) == 51);
  static_assert(
      static_cast<std::uint8_t>(route_change_reason::planned_rebind) == 1);
  static_assert(static_cast<std::uint8_t>(
                    route_change_reason::service_generation_changed) == 6);
  static_assert(route_fallback_bytes == 8);
  static_assert(route_change_key_bytes == 4);
  static_assert(route_binding_bytes == 48);
  static_assert(route_binding_offset::pending_reason == 17);
  static_assert(route_binding_offset::fallback_endpoint_id == 32);
  static_assert(route_binding_offset::last_commit_route_version == 40);
  static_assert(route_change_reason_count == 7);
  static_assert(static_cast<std::uint16_t>(
                    control_opcode::read_datapath_route_change_reason) == 52);
  static_assert(datapath_route_change_reason_request_bytes == 8);
  static_assert(datapath_route_change_reason_bytes == 16);
  static_assert(datapath_route_change_reason_offset::commits == 8);
  static_assert(schema_pauli_frame_xor == 0x00030001u);
  static_assert(static_cast<std::uint16_t>(
                    control_opcode::initialize_frame_context) == 53);
  static_assert(
      static_cast<std::uint16_t>(control_opcode::release_frame_context) == 57);
  static_assert(pauli_frame_update_prefix_bytes == 8);
  static_assert(pauli_frame_update_entry_bytes == 20);
  static_assert(pauli_frame_update_entry_offset::z_mask == 12);
  static_assert(initialize_frame_context_bytes == 8);
  static_assert(frame_context_bytes == 16);
  static_assert(frame_word_request_bytes == 12);
  static_assert(frame_word_bytes == 32);
  static_assert(
      static_cast<std::uint16_t>(control_opcode::read_service_binding) == 58);
  static_assert(static_cast<std::uint16_t>(control_opcode::fence_route) == 59);
  static_assert(fence_route_bytes == 4);
  static_assert(read_service_binding_bytes == 4);
  static_assert(service_binding_bytes == 16);
  static_assert(service_binding_offset::service_generation == 4);
  static_assert(service_binding_offset::physical_slot == 8);
  static_assert(service_binding_offset::lifecycle == 10);
  static_assert(service_binding_offset::scheduler_configured == 13);
  static_assert(service_binding_offset::decoupled == 14);
  static_assert(service_binding_offset::reserved == 15);
  const auto fixtures = qshell::test::golden_fixtures();
  assert(fixtures.size() == 7);

  for (const auto &fixture : fixtures) {
    const auto encoded = encode_record(fixture.value);
    assert(encoded == fixture.beats);
    assert(decode_record(encoded) == fixture.value);
  }
  const auto &opaque_two_beat = fixtures.at(2);
  assert(opaque_two_beat.value.payload.size() == 64);
  assert(opaque_two_beat.beats.size() == 2);
  assert(opaque_two_beat.beats[0].keep == ~std::uint64_t{0});
  assert(!opaque_two_beat.beats[0].last);
  assert(opaque_two_beat.beats[1].keep == ((std::uint64_t{1} << 48) - 1));
  assert(opaque_two_beat.beats[1].last);

  assert(rejects([&] { decode_record({}); }));

  auto malformed = fixtures.at(1).beats;
  malformed[0].keep &= ~(std::uint64_t{1} << 4);
  assert(rejects([&] { decode_record(malformed); }));

  malformed = fixtures.at(1).beats;
  malformed[0].keep = (std::uint64_t{1} << (header_bytes - 1)) - 1;
  assert(rejects([&] { decode_record(malformed); }));

  malformed = fixtures.at(1).beats;
  malformed[0].data[offset::magic] = 'X';
  assert(rejects([&] { decode_record(malformed); }));

  malformed = fixtures.at(1).beats;
  malformed[0].data[offset::abi_version] = 3;
  assert(rejects([&] { decode_record(malformed); }));

  malformed = fixtures.at(1).beats;
  malformed[0].data[offset::record_class] = 0x7f;
  assert(rejects([&] { decode_record(malformed); }));

  malformed = fixtures.at(1).beats;
  write_u16(malformed[0].data, offset::flags, 0x8000);
  assert(rejects([&] { decode_record(malformed); }));

  malformed = fixtures.at(1).beats;
  write_u16(malformed[0].data, offset::header_bytes, 12);
  assert(rejects([&] { decode_record(malformed); }));

  malformed = fixtures.at(1).beats;
  write_u16(malformed[0].data, offset::reserved, 1);
  assert(rejects([&] { decode_record(malformed); }));

  malformed = fixtures.at(1).beats;
  write_u32(malformed[0].data, offset::payload_bytes, 1025);
  assert(rejects([&] { decode_record(malformed, 1024); }));

  malformed = fixtures.at(2).beats;
  malformed[0].last = true;
  assert(rejects([&] { decode_record(malformed); }));

  malformed = fixtures.at(2).beats;
  malformed.back().last = false;
  assert(rejects([&] { decode_record(malformed); }));

  malformed = fixtures.at(2).beats;
  malformed.pop_back();
  assert(rejects([&] { decode_record(malformed); }));

  malformed = fixtures.at(2).beats;
  malformed.push_back({});
  assert(rejects([&] { decode_record(malformed); }));

  const auto &control_fixture = fixtures.at(5).value;
  const auto fixture_control = decode_control_header(control_fixture.payload);
  assert(fixture_control.opcode == control_opcode::install_route);
  assert(fixture_control.request_id == 0x11223344);
  assert(fixture_control.body_version == 1);
  assert(fixture_control.body_bytes == install_route_bytes);
  const std::vector<std::uint8_t> fixture_control_body(
      control_fixture.payload.begin() + control_header_bytes,
      control_fixture.payload.end());
  const auto install = decode_install_route_body(fixture_control_body);
  assert(install.capability_id == 0x12345678);
  assert(install.context_id == 0x1234);
  assert(install.source_endpoint_id == 0x11);
  assert(install.decoder_endpoint_id == 0x101);
  assert(install.correction_endpoint_id == 0x21);
  assert(install.syndrome_schema_id == 0x7f010001u);
  assert(install.correction_schema_id == 0x7f010002u);
  assert(install.initial_round_id == 0x89abcdef);
  assert(install.initial_route_version == 9);
  assert(install.output_window_rounds == 2);
  assert(install.queue_limit_records == 8);
  assert(encode_control_payload(fixture_control,
                                encode_install_route_body(install)) ==
         control_fixture.payload);

  const auto fixture_error = decode_error_payload(fixtures.at(6).value.payload);
  const error_payload expected_fixture_error{error_code::sequence_mismatch,
                                             error_scope::abort_round,
                                             record_class::syndrome,
                                             9,
                                             4,
                                             3};
  assert(fixture_error == expected_fixture_error);

  control_header control;
  control.opcode = control_opcode::stage_route;
  control.request_id = 0x11223344;
  control.body_version = 1;
  control.body_bytes = 3;
  const std::vector<std::uint8_t> body{1, 2, 3};
  const auto control_payload = encode_control_payload(control, body);
  const auto decoded_control = decode_control_header(control_payload);
  assert(decoded_control.opcode == control.opcode);
  assert(decoded_control.request_id == control.request_id);
  assert(decoded_control.body_bytes == body.size());

  auto bad_control = control_payload;
  bad_control[12] = 1;
  assert(rejects([&] { decode_control_header(bad_control); }));
  bad_control = control_payload;
  bad_control.pop_back();
  assert(rejects([&] { decode_control_header(bad_control); }));

  const stage_route_body stage{0x12345678, 0x102};
  const auto decoded_stage =
      decode_stage_route_body(encode_stage_route_body(stage));
  assert(decoded_stage.capability_id == stage.capability_id);
  assert(decoded_stage.decoder_endpoint_id == stage.decoder_endpoint_id);
  const remove_route_body remove{0x12345678};
  assert(decode_remove_route_body(encode_remove_route_body(remove))
             .capability_id == remove.capability_id);
  const set_service_state_body service{0x101, true, false};
  const auto decoded_service =
      decode_set_service_state_body(encode_set_service_state_body(service));
  assert(decoded_service.endpoint_id == service.endpoint_id);
  assert(decoded_service.available && !decoded_service.quarantined);
  auto bad_service = encode_set_service_state_body(service);
  bad_service[set_service_state_offset::available] = 2;
  assert(rejects([&] { decode_set_service_state_body(bad_service); }));

  const service_scheduler_policy_body policy{
      0x101, scheduler_mode::bounded, 4, 3, 65, 100};
  const auto decoded_policy = decode_service_scheduler_policy_body(
      encode_service_scheduler_policy_body(policy));
  assert(decoded_policy.endpoint_id == policy.endpoint_id);
  assert(decoded_policy.mode == scheduler_mode::bounded);
  assert(decoded_policy.max_streams == 4);
  assert(decoded_policy.max_records_per_stream == 3);
  assert(decoded_policy.max_record_beats == 65);
  assert(decoded_policy.service_interval_cycles == 100);
  auto bad_policy = encode_service_scheduler_policy_body(policy);
  bad_policy[service_scheduler_policy_offset::reserved] = 1;
  assert(rejects([&] { decode_service_scheduler_policy_body(bad_policy); }));
  const service_scheduler_policy_body invalid_exclusive{
      0x101, scheduler_mode::exclusive, 2, 1, 1, 1};
  assert(rejects([&] {
    decode_service_scheduler_policy_body(
        encode_service_scheduler_policy_body(invalid_exclusive));
  }));

  const route_health_threshold_body threshold{0xcafe, true, 100};
  const auto decoded_threshold = decode_route_health_threshold_body(
      encode_route_health_threshold_body(threshold));
  assert(decoded_threshold.capability_id == threshold.capability_id);
  assert(decoded_threshold.enabled);
  assert(decoded_threshold.maximum_round_trip_cycles == 100);
  auto bad_threshold = encode_route_health_threshold_body(threshold);
  bad_threshold[route_health_threshold_offset::reserved] = 1;
  assert(rejects([&] { decode_route_health_threshold_body(bad_threshold); }));
  assert(
      rejects([&] { encode_route_health_threshold_body({0xcafe, false, 1}); }));

  error_payload error{error_code::sequence_mismatch,
                      error_scope::abort_round,
                      record_class::syndrome,
                      9,
                      4,
                      3};
  assert(decode_error_payload(encode_error_payload(error)) == error);
  assert(rejects([&] { decode_error_payload(std::vector<std::uint8_t>(23)); }));

  record oversized;
  oversized.payload.resize(17);
  assert(rejects([&] { encode_record(oversized, 16); }));

  // Host receives for corrections: the bound covers the longest record the
  // shell passes on, and three windows of a 64-qubit frame in flight need six
  // one-beat receives (two stalled the V80 windowed replay).
  for (const std::uint32_t qubits : {64u, 256u, 1024u}) {
    for (const bool forwarding : {false, true}) {
      pauli_frame_update_payload longest{1, {}, {}};
      const std::uint32_t words = (qubits + 63) / 64;
      for (std::uint32_t word = 0;
           word < words &&
           longest.entries.size() < maximum_pauli_frame_update_entries;
           ++word) {
        longest.entries.push_back({word, 1, 0});
      }
      for (std::uint32_t word = 0;
           forwarding && word < maximum_pauli_frame_residual_entries; ++word) {
        longest.residuals.push_back({word, 1});
      }
      record correction;
      correction.header.type = record_class::correction;
      correction.header.schema_id = schema_pauli_frame_xor;
      correction.payload = encode_pauli_frame_update_payload(longest);
      assert(encode_record(correction).size() ==
             maximum_pauli_frame_update_record_beats(qubits, forwarding));
    }
  }
  assert(correction_receive_beats(3, 64, false) == 6);
  assert(correction_receive_beats(3, 64, true) == 6);
  assert(correction_receive_beats(1, 64, false) == 2);
}
