#include "qshell/control.hpp"

#include <coyote/cResidentServiceControl.hpp>

#include <array>
#include <cstring>
#include <sstream>
#include <thread>

namespace qshell {
namespace {

template <typename T>
T read_le(const std::vector<std::uint8_t> &bytes, std::size_t offset) {
  if (offset + sizeof(T) > bytes.size()) {
    throw abi::codec_error("QShell control response is truncated");
  }
  T value = 0;
  for (std::size_t index = 0; index < sizeof(T); ++index) {
    value |= static_cast<T>(bytes[offset + index]) << (index * 8);
  }
  return value;
}

void append_u16(std::vector<std::uint8_t> &bytes, std::uint16_t value) {
  bytes.push_back(static_cast<std::uint8_t>(value));
  bytes.push_back(static_cast<std::uint8_t>(value >> 8));
}

void append_u32(std::vector<std::uint8_t> &bytes, std::uint32_t value) {
  for (std::size_t index = 0; index < sizeof(value); ++index) {
    bytes.push_back(static_cast<std::uint8_t>(value >> (index * 8)));
  }
}

std::uint64_t bytes_to_word(const std::vector<std::uint8_t> &bytes,
                            std::size_t offset) {
  std::uint64_t value = 0;
  for (std::size_t index = 0; index < 8 && offset + index < bytes.size();
       ++index) {
    value |= static_cast<std::uint64_t>(bytes[offset + index]) << (index * 8);
  }
  return value;
}

std::vector<std::uint8_t>
response_body(const std::vector<std::uint8_t> &payload,
              abi::control_opcode expected_opcode,
              std::uint32_t expected_request_id) {
  const auto header = abi::decode_control_header(payload);
  if (header.opcode != expected_opcode ||
      header.flags != abi::control_flag_response ||
      header.request_id != expected_request_id || header.body_version != 1) {
    throw abi::codec_error("QShell control response provenance mismatch");
  }
  return {payload.begin() + abi::control_header_bytes, payload.end()};
}

} // namespace

class coyote_control_io::implementation {
public:
  explicit implementation(std::uint32_t device) : control(device) {}
  coyote::cResidentServiceControl control;
};

coyote_control_io::coyote_control_io(std::uint32_t device)
    : implementation_(std::make_unique<implementation>(device)) {}

coyote_control_io::~coyote_control_io() = default;

void coyote_control_io::transact(std::vector<control_transfer> &transfers) {
  std::vector<coyote::ResidentControlTransfer> coyote_transfers;
  coyote_transfers.reserve(transfers.size());
  for (const auto &transfer : transfers) {
    coyote_transfers.push_back({
        transfer.kind == control_transfer_kind::write
            ? coyote::ResidentControlOperation::Write
            : coyote::ResidentControlOperation::Read,
        transfer.offset,
        transfer.value,
    });
  }
  implementation_->control.transact(coyote_transfers);
  for (std::size_t index = 0; index < transfers.size(); ++index) {
    if (transfers[index].kind == control_transfer_kind::read) {
      transfers[index].value = coyote_transfers[index].value;
    }
  }
}

control_error::control_error(control_result result, const std::string &message)
    : std::runtime_error(message), result_(result) {}

control_client::control_client(control_io &io,
                               std::chrono::milliseconds timeout)
    : io_(io), timeout_(timeout) {
  std::vector<control_transfer> identity{
      {control_transfer_kind::read, control_register::magic, 0},
      {control_transfer_kind::read, control_register::version, 0},
  };
  io_.transact(identity);
  const auto version = identity[1].value;
  packed_host_return_capable_ =
      (version & control_feature_packed_host_return) != 0;
  shell_identity_capable_ = (version & control_feature_shell_identity) != 0;
  if (identity[0].value != control_magic ||
      (version & 0xffffu) != control_abi_version ||
      ((version >> 16) & 0xffffu) != control_command_bytes ||
      ((version >> 32) & 0xffffu) != control_response_bytes) {
    throw std::runtime_error("QShell resident control ABI mismatch");
  }
}

std::string control_client::read_shell_identity() {
  if (!shell_identity_capable_) {
    return {};
  }
  std::vector<control_transfer> words;
  for (std::uint32_t word = 0; word < 4; ++word) {
    words.push_back({control_transfer_kind::read,
                     control_register::shell_identity + 8 * word, 0});
  }
  {
    std::lock_guard<std::mutex> lock(mutex_);
    io_.transact(words);
  }
  static constexpr char digits[] = "0123456789abcdef";
  std::string identity;
  bool nonzero = false;
  for (std::size_t word = 4; word-- > 0;) {
    const auto value = words[word].value;
    nonzero = nonzero || value != 0;
    for (int shift = 60; shift >= 0; shift -= 4) {
      identity.push_back(digits[(value >> shift) & 0xfu]);
    }
  }
  return nonzero ? identity : std::string{};
}

std::vector<std::uint8_t>
control_client::execute(abi::control_opcode opcode,
                        const std::vector<std::uint8_t> &body) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (body.size() + abi::control_header_bytes > control_command_bytes) {
    throw std::invalid_argument("QShell control command exceeds mailbox size");
  }

  std::vector<control_transfer> status_read{
      {control_transfer_kind::read, control_register::status, 0}};
  io_.transact(status_read);
  if ((status_read[0].value & 0x3u) != 0) {
    throw std::runtime_error("QShell control mailbox is not idle");
  }

  const std::uint32_t request_id = next_request_id_++;
  if (next_request_id_ == 0) {
    next_request_id_ = 1;
  }
  abi::control_header header;
  header.opcode = opcode;
  header.request_id = request_id;
  header.body_version = 1;
  header.body_bytes = static_cast<std::uint16_t>(body.size());
  const auto command = abi::encode_control_payload(header, body);

  std::vector<control_transfer> writes;
  writes.reserve(9);
  for (std::size_t word = 0; word < control_command_bytes / 8; ++word) {
    writes.push_back(
        {control_transfer_kind::write,
         control_register::command_base + static_cast<std::uint32_t>(word * 8),
         bytes_to_word(command, word * 8)});
  }
  writes.push_back({control_transfer_kind::write, control_register::doorbell,
                    0x8000000000000000ull | command.size()});
  io_.transact(writes);

  const auto deadline = std::chrono::steady_clock::now() + timeout_;
  do {
    status_read[0].value = 0;
    io_.transact(status_read);
    if ((status_read[0].value & (1ull << 2)) != 0) {
      break;
    }
    if (std::chrono::steady_clock::now() >= deadline) {
      throw std::runtime_error("Timed out waiting for QShell control response");
    }
    std::this_thread::sleep_for(std::chrono::microseconds(50));
  } while (true);

  std::vector<control_transfer> info{
      {control_transfer_kind::read, control_register::response_info, 0}};
  io_.transact(info);
  const auto result = static_cast<control_result>(info[0].value & 0xffffu);
  const auto response_size =
      static_cast<std::size_t>((info[0].value >> 16) & 0xffffu);
  const auto observed_request_id =
      static_cast<std::uint32_t>(info[0].value >> 32);
  if (observed_request_id != request_id ||
      response_size < abi::control_header_bytes ||
      response_size > control_response_bytes) {
    throw abi::codec_error("QShell control response info is invalid");
  }

  std::vector<control_transfer> reads;
  reads.reserve(control_response_bytes / 8);
  for (std::size_t word = 0; word < control_response_bytes / 8; ++word) {
    reads.push_back(
        {control_transfer_kind::read,
         control_register::response_base + static_cast<std::uint32_t>(word * 8),
         0});
  }
  io_.transact(reads);
  std::vector<std::uint8_t> payload(response_size);
  for (std::size_t byte = 0; byte < response_size; ++byte) {
    payload[byte] =
        static_cast<std::uint8_t>(reads[byte / 8].value >> ((byte % 8) * 8));
  }
  auto body_result = response_body(payload, opcode, request_id);

  std::vector<control_transfer> acknowledge{{
      control_transfer_kind::write,
      control_register::acknowledge,
      0x8000000000000000ull | request_id,
  }};
  io_.transact(acknowledge);

  if (result != control_result::success) {
    std::ostringstream message;
    message << "QShell control opcode " << static_cast<std::uint16_t>(opcode)
            << " failed with result " << static_cast<std::uint16_t>(result);
    throw control_error(result, message.str());
  }
  return body_result;
}

abi::install_route_body
control_client::install_route(const abi::install_route_body &route) {
  return abi::decode_install_route_body(
      execute(abi::control_opcode::install_route,
              abi::encode_install_route_body(route)));
}

abi::stage_route_body
control_client::stage_route(const abi::stage_route_body &route) {
  return abi::decode_stage_route_body(execute(
      abi::control_opcode::stage_route, abi::encode_stage_route_body(route)));
}

abi::install_route_body
control_client::read_route(std::uint32_t capability_id) {
  std::vector<std::uint8_t> body;
  append_u32(body, capability_id);
  return abi::decode_install_route_body(
      execute(abi::control_opcode::read_route, body));
}

void control_client::remove_route(std::uint32_t capability_id) {
  abi::remove_route_body body{capability_id};
  (void)execute(abi::control_opcode::remove_route,
                abi::encode_remove_route_body(body));
}

void control_client::fence_route(std::uint32_t capability_id) {
  std::vector<std::uint8_t> request;
  append_u32(request, capability_id);
  const auto body = execute(abi::control_opcode::fence_route, request);
  if (body != request) {
    throw abi::codec_error("QShell route-fence response mismatch");
  }
}

void control_client::install_route_fallback(std::uint32_t capability_id,
                                            std::uint32_t decoder_endpoint_id) {
  std::vector<std::uint8_t> request;
  append_u32(request, capability_id);
  append_u32(request, decoder_endpoint_id);
  const auto body =
      execute(abi::control_opcode::install_route_fallback, request);
  if (body != request) {
    throw abi::codec_error("QShell fallback installation response mismatch");
  }
}

void control_client::remove_route_fallback(std::uint32_t capability_id) {
  std::vector<std::uint8_t> request;
  append_u32(request, capability_id);
  const auto body =
      execute(abi::control_opcode::remove_route_fallback, request);
  if (body != request) {
    throw abi::codec_error("QShell fallback removal response mismatch");
  }
}

void control_client::trigger_route_fallback(std::uint32_t capability_id) {
  std::vector<std::uint8_t> request;
  append_u32(request, capability_id);
  const auto body =
      execute(abi::control_opcode::trigger_route_fallback, request);
  if (body != request) {
    throw abi::codec_error("QShell fallback trigger response mismatch");
  }
}

void control_client::cancel_route_change(std::uint32_t capability_id) {
  std::vector<std::uint8_t> request;
  append_u32(request, capability_id);
  const auto body = execute(abi::control_opcode::cancel_route_change, request);
  if (body != request) {
    throw abi::codec_error(
        "QShell route-change cancellation response mismatch");
  }
}

route_binding control_client::read_route_binding(std::uint32_t capability_id) {
  std::vector<std::uint8_t> request;
  append_u32(request, capability_id);
  const auto body = execute(abi::control_opcode::read_route_binding, request);
  if (body.size() != abi::route_binding_bytes ||
      body[abi::route_binding_offset::pending_valid] > 1 ||
      body[abi::route_binding_offset::fallback_valid] > 1 ||
      read_le<std::uint16_t>(
          body, abi::route_binding_offset::pending_reserved) != 0 ||
      read_le<std::uint16_t>(
          body, abi::route_binding_offset::fallback_reserved) != 0) {
    throw abi::codec_error("QShell route-binding response is malformed");
  }
  route_binding result;
  result.capability_id =
      read_le<std::uint32_t>(body, abi::route_binding_offset::capability_id);
  result.active_endpoint_id = read_le<std::uint32_t>(
      body, abi::route_binding_offset::active_endpoint_id);
  result.active_route_version = read_le<std::uint32_t>(
      body, abi::route_binding_offset::active_route_version);
  result.active_service_generation = read_le<std::uint32_t>(
      body, abi::route_binding_offset::active_service_generation);
  result.pending_valid = body[abi::route_binding_offset::pending_valid] != 0;
  result.pending_reason = static_cast<abi::route_change_reason>(
      body[abi::route_binding_offset::pending_reason]);
  result.pending_endpoint_id = read_le<std::uint32_t>(
      body, abi::route_binding_offset::pending_endpoint_id);
  result.pending_service_generation = read_le<std::uint32_t>(
      body, abi::route_binding_offset::pending_service_generation);
  result.fallback_valid = body[abi::route_binding_offset::fallback_valid] != 0;
  result.last_commit_reason = static_cast<abi::route_change_reason>(
      body[abi::route_binding_offset::last_commit_reason]);
  result.fallback_endpoint_id = read_le<std::uint32_t>(
      body, abi::route_binding_offset::fallback_endpoint_id);
  result.fallback_service_generation = read_le<std::uint32_t>(
      body, abi::route_binding_offset::fallback_service_generation);
  result.last_commit_route_version = read_le<std::uint32_t>(
      body, abi::route_binding_offset::last_commit_route_version);
  result.last_commit_endpoint_id = read_le<std::uint32_t>(
      body, abi::route_binding_offset::last_commit_endpoint_id);
  const auto pending_reason = static_cast<std::uint8_t>(result.pending_reason);
  const auto commit_reason =
      static_cast<std::uint8_t>(result.last_commit_reason);
  if (result.capability_id != capability_id || result.active_endpoint_id == 0 ||
      result.active_route_version == 0 ||
      result.active_service_generation == 0 || pending_reason > 6 ||
      commit_reason > 6 ||
      (result.pending_valid !=
       (result.pending_reason != abi::route_change_reason::none)) ||
      (result.pending_valid != (result.pending_endpoint_id != 0)) ||
      (result.pending_valid != (result.pending_service_generation != 0)) ||
      (result.fallback_valid != (result.fallback_endpoint_id != 0)) ||
      (result.fallback_valid != (result.fallback_service_generation != 0)) ||
      ((result.last_commit_reason == abi::route_change_reason::none) !=
       (result.last_commit_route_version == 0 &&
        result.last_commit_endpoint_id == 0)) ||
      (result.last_commit_reason != abi::route_change_reason::none &&
       (result.last_commit_route_version == 0 ||
        result.last_commit_endpoint_id == 0))) {
    throw abi::codec_error("QShell route-binding response is not canonical");
  }
  return result;
}

abi::set_service_state_body
control_client::set_service_state(const abi::set_service_state_body &state) {
  return abi::decode_set_service_state_body(
      execute(abi::control_opcode::set_service_state,
              abi::encode_set_service_state_body(state)));
}

abi::set_service_state_body
control_client::read_service_state(std::uint32_t endpoint_id) {
  std::vector<std::uint8_t> body;
  append_u32(body, endpoint_id);
  return abi::decode_set_service_state_body(
      execute(abi::control_opcode::read_service_state, body));
}

abi::service_scheduler_policy_body control_client::configure_service_scheduler(
    const abi::service_scheduler_policy_body &policy) {
  return abi::decode_service_scheduler_policy_body(
      execute(abi::control_opcode::configure_service_scheduler,
              abi::encode_service_scheduler_policy_body(policy)));
}

abi::service_scheduler_policy_body
control_client::read_service_scheduler(std::uint32_t endpoint_id) {
  std::vector<std::uint8_t> body;
  append_u32(body, endpoint_id);
  return abi::decode_service_scheduler_policy_body(
      execute(abi::control_opcode::read_service_scheduler, body));
}

service_binding
control_client::read_service_binding(std::uint32_t endpoint_id) {
  std::vector<std::uint8_t> request;
  append_u32(request, endpoint_id);
  const auto body = execute(abi::control_opcode::read_service_binding, request);
  if (body.size() != abi::service_binding_bytes) {
    throw abi::codec_error("QShell service binding has the wrong size");
  }
  service_binding result{
      read_le<std::uint32_t>(body, abi::service_binding_offset::endpoint_id),
      read_le<std::uint32_t>(body,
                             abi::service_binding_offset::service_generation),
      read_le<std::uint16_t>(body, abi::service_binding_offset::physical_slot),
      body.at(abi::service_binding_offset::lifecycle),
      body.at(abi::service_binding_offset::available) != 0,
      body.at(abi::service_binding_offset::quarantined) != 0,
      body.at(abi::service_binding_offset::scheduler_configured) != 0,
      body.at(abi::service_binding_offset::decoupled) != 0,
  };
  if (result.endpoint_id != endpoint_id || result.service_generation == 0 ||
      result.lifecycle > 5 ||
      body.at(abi::service_binding_offset::available) > 1 ||
      body.at(abi::service_binding_offset::quarantined) > 1 ||
      body.at(abi::service_binding_offset::scheduler_configured) > 1 ||
      body.at(abi::service_binding_offset::decoupled) > 1 ||
      body.at(abi::service_binding_offset::reserved) != 0 ||
      (result.available && result.quarantined)) {
    throw abi::codec_error("QShell service binding is not canonical");
  }
  return result;
}

counter_snapshot control_client::snapshot_counters() {
  const auto body = execute(abi::control_opcode::snapshot_counters, {});
  if (body.size() != abi::counter_snapshot_bytes) {
    throw abi::codec_error("QShell counter snapshot has the wrong size");
  }
  return {
      read_le<std::uint32_t>(body,
                             abi::counter_snapshot_offset::snapshot_generation),
      read_le<std::uint32_t>(body,
                             abi::counter_snapshot_offset::reset_generation),
      read_le<std::uint64_t>(body,
                             abi::counter_snapshot_offset::accepted_commands),
      read_le<std::uint64_t>(body,
                             abi::counter_snapshot_offset::rejected_commands),
      read_le<std::uint64_t>(body,
                             abi::counter_snapshot_offset::readback_commands),
  };
}

datapath_snapshot control_client::snapshot_datapath() {
  const auto body = execute(abi::control_opcode::snapshot_datapath, {});
  if (body.size() != abi::datapath_snapshot_bytes) {
    throw abi::codec_error("QShell datapath snapshot has the wrong size");
  }
  return {
      read_le<std::uint32_t>(
          body, abi::datapath_snapshot_offset::snapshot_generation),
      read_le<std::uint32_t>(body,
                             abi::datapath_snapshot_offset::reset_generation),
      read_le<std::uint64_t>(body, abi::datapath_snapshot_offset::shell_cycles),
      read_le<std::uint64_t>(body,
                             abi::datapath_snapshot_offset::ingress_accepted),
      read_le<std::uint64_t>(body,
                             abi::datapath_snapshot_offset::ingress_rejected),
      read_le<std::uint64_t>(
          body, abi::datapath_snapshot_offset::corrections_accepted),
      read_le<std::uint64_t>(
          body, abi::datapath_snapshot_offset::corrections_rejected),
  };
}

datapath_route_snapshot
control_client::read_datapath_route(std::uint32_t snapshot_generation,
                                    std::uint32_t route_slot) {
  std::vector<std::uint8_t> request;
  append_u32(request, snapshot_generation);
  append_u32(request, route_slot);
  const auto body = execute(abi::control_opcode::read_datapath_route, request);
  if (body.size() != abi::datapath_route_snapshot_bytes) {
    throw abi::codec_error("QShell datapath route snapshot has the wrong size");
  }
  return {
      read_le<std::uint32_t>(
          body, abi::datapath_route_snapshot_offset::snapshot_generation),
      route_slot,
      read_le<std::uint32_t>(
          body, abi::datapath_route_snapshot_offset::route_capability_id),
      read_le<std::uint32_t>(
          body, abi::datapath_route_snapshot_offset::current_occupancy),
      read_le<std::uint32_t>(
          body, abi::datapath_route_snapshot_offset::high_water_occupancy),
      read_le<std::uint64_t>(
          body, abi::datapath_route_snapshot_offset::enqueued_records),
      read_le<std::uint64_t>(
          body, abi::datapath_route_snapshot_offset::dequeued_records),
      read_le<std::uint64_t>(
          body, abi::datapath_route_snapshot_offset::overflow_attempts),
      read_le<std::uint64_t>(
          body, abi::datapath_route_snapshot_offset::backpressure_cycles),
  };
}

datapath_service_snapshot control_client::read_datapath_service(
    std::uint32_t snapshot_generation, std::uint32_t service_slot,
    std::uint32_t endpoint_id, std::uint32_t service_generation) {
  std::vector<std::uint8_t> request;
  append_u32(request, snapshot_generation);
  append_u32(request, service_slot);
  append_u32(request, endpoint_id);
  append_u32(request, service_generation);
  const auto body =
      execute(abi::control_opcode::read_datapath_service, request);
  if (body.size() != abi::datapath_service_snapshot_bytes ||
      body[abi::datapath_service_snapshot_offset::reserved] != 0 ||
      body[abi::datapath_service_snapshot_offset::lifecycle] > 5) {
    throw abi::codec_error("QShell datapath service snapshot is malformed");
  }
  const auto observed_generation = read_le<std::uint32_t>(
      body, abi::datapath_service_snapshot_offset::snapshot_generation);
  const auto observed_slot = read_le<std::uint16_t>(
      body, abi::datapath_service_snapshot_offset::service_slot);
  const auto observed_endpoint = read_le<std::uint32_t>(
      body, abi::datapath_service_snapshot_offset::endpoint_id);
  const auto observed_service_generation = read_le<std::uint32_t>(
      body, abi::datapath_service_snapshot_offset::service_generation);
  if (observed_generation != snapshot_generation ||
      observed_slot != service_slot || observed_endpoint != endpoint_id ||
      observed_service_generation != service_generation) {
    throw abi::codec_error("QShell datapath service snapshot key mismatch");
  }
  return {
      observed_generation,
      observed_slot,
      body[abi::datapath_service_snapshot_offset::lifecycle],
      observed_endpoint,
      observed_service_generation,
      read_le<std::uint64_t>(
          body, abi::datapath_service_snapshot_offset::request_records),
      read_le<std::uint64_t>(
          body, abi::datapath_service_snapshot_offset::output_beats),
      read_le<std::uint64_t>(
          body, abi::datapath_service_snapshot_offset::backpressure_cycles),
      read_le<std::uint64_t>(
          body, abi::datapath_service_snapshot_offset::invalidated_records),
  };
}

datapath_service_health_snapshot control_client::read_datapath_service_health(
    std::uint32_t snapshot_generation, std::uint32_t service_slot,
    std::uint32_t endpoint_id, std::uint32_t service_generation) {
  std::vector<std::uint8_t> request;
  append_u32(request, snapshot_generation);
  append_u32(request, service_slot);
  append_u32(request, endpoint_id);
  append_u32(request, service_generation);
  const auto body =
      execute(abi::control_opcode::read_datapath_service_health, request);
  if (body.size() != abi::datapath_service_health_snapshot_bytes ||
      body[abi::datapath_service_health_snapshot_offset::reserved] != 0 ||
      body[abi::datapath_service_health_snapshot_offset::lifecycle] > 5) {
    throw abi::codec_error(
        "QShell datapath service health snapshot is malformed");
  }
  const auto observed_generation = read_le<std::uint32_t>(
      body, abi::datapath_service_health_snapshot_offset::snapshot_generation);
  const auto observed_slot = read_le<std::uint16_t>(
      body, abi::datapath_service_health_snapshot_offset::service_slot);
  const auto observed_endpoint = read_le<std::uint32_t>(
      body, abi::datapath_service_health_snapshot_offset::endpoint_id);
  const auto observed_service_generation = read_le<std::uint32_t>(
      body, abi::datapath_service_health_snapshot_offset::service_generation);
  if (observed_generation != snapshot_generation ||
      observed_slot != service_slot || observed_endpoint != endpoint_id ||
      observed_service_generation != service_generation) {
    throw abi::codec_error(
        "QShell datapath service health snapshot key mismatch");
  }
  return {
      observed_generation,
      observed_slot,
      body[abi::datapath_service_health_snapshot_offset::lifecycle],
      observed_endpoint,
      observed_service_generation,
      read_le<std::uint64_t>(
          body,
          abi::datapath_service_health_snapshot_offset::lifecycle_changes),
      read_le<std::uint64_t>(
          body,
          abi::datapath_service_health_snapshot_offset::generation_changes),
      read_le<std::uint64_t>(
          body, abi::datapath_service_health_snapshot_offset::healthy_entries),
      read_le<std::uint64_t>(
          body, abi::datapath_service_health_snapshot_offset::fault_entries),
  };
}

datapath_route_latency_snapshot control_client::read_datapath_route_latency(
    std::uint32_t snapshot_generation, std::uint32_t route_slot,
    std::uint32_t route_capability_id, route_latency_metric metric) {
  const auto metric_value = static_cast<std::uint8_t>(metric);
  if (metric_value <
          static_cast<std::uint8_t>(route_latency_metric::dispatch) ||
      metric_value >
          static_cast<std::uint8_t>(route_latency_metric::return_path)) {
    throw std::invalid_argument("invalid QShell route latency metric");
  }
  std::vector<std::uint8_t> request;
  append_u32(request, snapshot_generation);
  append_u32(request, route_slot);
  append_u32(request, route_capability_id);
  request.push_back(metric_value);
  request.insert(request.end(), 3, 0);
  const auto body =
      execute(abi::control_opcode::read_datapath_route_latency, request);
  if (body.size() != abi::datapath_route_latency_snapshot_bytes ||
      body[abi::datapath_route_latency_snapshot_offset::reserved] != 0 ||
      read_le<std::uint32_t>(
          body,
          abi::datapath_route_latency_snapshot_offset::identity_reserved) !=
          0) {
    throw abi::codec_error(
        "QShell datapath route latency snapshot is malformed");
  }
  const auto observed_generation = read_le<std::uint32_t>(
      body, abi::datapath_route_latency_snapshot_offset::snapshot_generation);
  const auto observed_slot = read_le<std::uint16_t>(
      body, abi::datapath_route_latency_snapshot_offset::route_slot);
  const auto observed_metric =
      body[abi::datapath_route_latency_snapshot_offset::metric];
  const auto observed_capability = read_le<std::uint32_t>(
      body, abi::datapath_route_latency_snapshot_offset::route_capability_id);
  if (observed_generation != snapshot_generation ||
      observed_slot != route_slot || observed_metric != metric_value ||
      observed_capability != route_capability_id) {
    throw abi::codec_error(
        "QShell datapath route latency snapshot key mismatch");
  }
  return {
      observed_generation,
      observed_slot,
      metric,
      observed_capability,
      {
          read_le<std::uint64_t>(
              body, abi::datapath_route_latency_snapshot_offset::samples),
          read_le<std::uint64_t>(
              body,
              abi::datapath_route_latency_snapshot_offset::minimum_cycles),
          read_le<std::uint64_t>(
              body,
              abi::datapath_route_latency_snapshot_offset::maximum_cycles),
          read_le<std::uint64_t>(
              body, abi::datapath_route_latency_snapshot_offset::total_cycles),
      },
  };
}

datapath_service_latency_snapshot control_client::read_datapath_service_latency(
    std::uint32_t snapshot_generation, std::uint32_t service_slot,
    std::uint32_t endpoint_id, std::uint32_t service_generation) {
  std::vector<std::uint8_t> request;
  append_u32(request, snapshot_generation);
  append_u32(request, service_slot);
  append_u32(request, endpoint_id);
  append_u32(request, service_generation);
  const auto body =
      execute(abi::control_opcode::read_datapath_service_latency, request);
  if (body.size() != abi::datapath_service_latency_snapshot_bytes ||
      body[abi::datapath_service_latency_snapshot_offset::reserved] != 0 ||
      body[abi::datapath_service_latency_snapshot_offset::lifecycle] > 5) {
    throw abi::codec_error(
        "QShell datapath service latency snapshot is malformed");
  }
  const auto observed_generation = read_le<std::uint32_t>(
      body, abi::datapath_service_latency_snapshot_offset::snapshot_generation);
  const auto observed_slot = read_le<std::uint16_t>(
      body, abi::datapath_service_latency_snapshot_offset::service_slot);
  const auto observed_endpoint = read_le<std::uint32_t>(
      body, abi::datapath_service_latency_snapshot_offset::endpoint_id);
  const auto observed_service_generation = read_le<std::uint32_t>(
      body, abi::datapath_service_latency_snapshot_offset::service_generation);
  if (observed_generation != snapshot_generation ||
      observed_slot != service_slot || observed_endpoint != endpoint_id ||
      observed_service_generation != service_generation) {
    throw abi::codec_error(
        "QShell datapath service latency snapshot key mismatch");
  }
  return {
      observed_generation,
      observed_slot,
      body[abi::datapath_service_latency_snapshot_offset::lifecycle],
      observed_endpoint,
      observed_service_generation,
      {
          read_le<std::uint64_t>(
              body, abi::datapath_service_latency_snapshot_offset::samples),
          read_le<std::uint64_t>(
              body,
              abi::datapath_service_latency_snapshot_offset::minimum_cycles),
          read_le<std::uint64_t>(
              body,
              abi::datapath_service_latency_snapshot_offset::maximum_cycles),
          read_le<std::uint64_t>(
              body,
              abi::datapath_service_latency_snapshot_offset::total_cycles),
      },
  };
}

abi::route_health_threshold_body
control_client::configure_route_health_threshold(
    const abi::route_health_threshold_body &threshold) {
  return abi::decode_route_health_threshold_body(
      execute(abi::control_opcode::configure_route_health_threshold,
              abi::encode_route_health_threshold_body(threshold)));
}

abi::route_health_threshold_body
control_client::read_route_health_threshold(std::uint32_t capability_id) {
  std::vector<std::uint8_t> request;
  append_u32(request, capability_id);
  return abi::decode_route_health_threshold_body(
      execute(abi::control_opcode::read_route_health_threshold, request));
}

route_health_event
control_client::read_route_health_event(std::uint32_t snapshot_generation,
                                        std::uint32_t route_slot,
                                        std::uint32_t capability_id) {
  std::vector<std::uint8_t> request;
  append_u32(request, snapshot_generation);
  append_u32(request, route_slot);
  append_u32(request, capability_id);
  const auto body =
      execute(abi::control_opcode::read_route_health_event, request);
  if (body.size() != abi::route_health_event_bytes ||
      body[abi::route_health_event_offset::event_valid] > 1 ||
      body[abi::route_health_event_offset::reserved] != 0 ||
      body[abi::route_health_event_offset::reserved + 1] != 0 ||
      body[abi::route_health_event_offset::reserved + 2] != 0 ||
      read_le<std::uint16_t>(
          body, abi::route_health_event_offset::identity_reserved) != 0) {
    throw abi::codec_error("QShell route health event is malformed");
  }
  const auto observed_snapshot = read_le<std::uint32_t>(
      body, abi::route_health_event_offset::snapshot_generation);
  const auto observed_slot =
      read_le<std::uint16_t>(body, abi::route_health_event_offset::route_slot);
  const auto observed_capability = read_le<std::uint32_t>(
      body, abi::route_health_event_offset::route_capability_id);
  const auto valid = body[abi::route_health_event_offset::event_valid] != 0;
  const auto route_version = read_le<std::uint32_t>(
      body, abi::route_health_event_offset::route_version);
  const auto service_generation = read_le<std::uint32_t>(
      body, abi::route_health_event_offset::service_generation);
  const auto observed_cycles = read_le<std::uint64_t>(
      body, abi::route_health_event_offset::observed_round_trip_cycles);
  const auto threshold_cycles = read_le<std::uint64_t>(
      body, abi::route_health_event_offset::threshold_cycles);
  const auto event_cycle =
      read_le<std::uint64_t>(body, abi::route_health_event_offset::event_cycle);
  if (observed_snapshot != snapshot_generation || observed_slot != route_slot ||
      observed_capability != capability_id) {
    throw abi::codec_error("QShell route health event key mismatch");
  }
  if ((!valid &&
       (route_version != 0 || service_generation != 0 || observed_cycles != 0 ||
        threshold_cycles != 0 || event_cycle != 0)) ||
      (valid && (route_version == 0 || service_generation == 0 ||
                 observed_cycles <= threshold_cycles))) {
    throw abi::codec_error("QShell route health event state is malformed");
  }
  return {
      observed_snapshot,   observed_slot,
      observed_capability, valid,
      route_version,       service_generation,
      observed_cycles,     threshold_cycles,
      event_cycle,
  };
}

void control_client::clear_route_health_event(std::uint32_t capability_id) {
  std::vector<std::uint8_t> request;
  append_u32(request, capability_id);
  const auto body =
      execute(abi::control_opcode::clear_route_health_event, request);
  if (body.size() != abi::route_health_threshold_key_bytes ||
      read_le<std::uint32_t>(body, 0) != capability_id) {
    throw abi::codec_error("QShell clear route health event response mismatch");
  }
}

datapath_rejection_reason_snapshot
control_client::read_datapath_rejection_reason(
    std::uint32_t snapshot_generation, abi::telemetry_path path,
    abi::error_code code) {
  const auto path_value = static_cast<std::uint8_t>(path);
  const auto code_value = static_cast<std::uint16_t>(code);
  if ((path != abi::telemetry_path::ingress &&
       path != abi::telemetry_path::correction) ||
      code_value == 0 || code_value >= abi::error_code_count) {
    throw std::invalid_argument("invalid QShell rejection-reason key");
  }
  std::vector<std::uint8_t> request;
  append_u32(request, snapshot_generation);
  request.push_back(path_value);
  request.push_back(0);
  request.push_back(static_cast<std::uint8_t>(code_value));
  request.push_back(static_cast<std::uint8_t>(code_value >> 8));
  const auto body =
      execute(abi::control_opcode::read_datapath_rejection_reason, request);
  if (body.size() != abi::datapath_rejection_reason_bytes ||
      body[abi::datapath_rejection_reason_offset::reserved] != 0) {
    throw abi::codec_error("QShell rejection-reason snapshot is malformed");
  }
  const auto observed_generation = read_le<std::uint32_t>(
      body, abi::datapath_rejection_reason_offset::snapshot_generation);
  const auto observed_path = body[abi::datapath_rejection_reason_offset::path];
  const auto observed_code = read_le<std::uint16_t>(
      body, abi::datapath_rejection_reason_offset::error_code);
  if (observed_generation != snapshot_generation ||
      observed_path != path_value || observed_code != code_value) {
    throw abi::codec_error("QShell rejection-reason snapshot key mismatch");
  }
  return {
      observed_generation,
      path,
      code,
      read_le<std::uint64_t>(body,
                             abi::datapath_rejection_reason_offset::count),
  };
}

datapath_control_event_snapshot control_client::read_datapath_control_events(
    std::uint32_t snapshot_generation) {
  std::vector<std::uint8_t> request;
  append_u32(request, snapshot_generation);
  const auto body =
      execute(abi::control_opcode::read_datapath_control_events, request);
  if (body.size() != abi::datapath_control_event_snapshot_bytes) {
    throw abi::codec_error("QShell control-event snapshot is malformed");
  }
  const auto observed_generation = read_le<std::uint32_t>(
      body, abi::datapath_control_event_snapshot_offset::snapshot_generation);
  if (observed_generation != snapshot_generation) {
    throw abi::codec_error("QShell control-event snapshot key mismatch");
  }
  return {
      observed_generation,
      read_le<std::uint32_t>(
          body, abi::datapath_control_event_snapshot_offset::reset_generation),
      read_le<std::uint64_t>(
          body, abi::datapath_control_event_snapshot_offset::route_installs),
      read_le<std::uint64_t>(
          body, abi::datapath_control_event_snapshot_offset::route_commits),
      read_le<std::uint64_t>(
          body, abi::datapath_control_event_snapshot_offset::route_removals),
      read_le<std::uint64_t>(
          body, abi::datapath_control_event_snapshot_offset::quiesce_changes),
      read_le<std::uint64_t>(
          body,
          abi::datapath_control_event_snapshot_offset::threshold_crossings),
  };
}

void control_client::clear_slot_trace() {
  const auto body = execute(abi::control_opcode::clear_slot_trace, {});
  if (!body.empty())
    throw abi::codec_error("QShell slot-trace clear response is malformed");
}

void control_client::arm_slot_trace() {
  const auto body = execute(abi::control_opcode::arm_slot_trace, {});
  if (!body.empty())
    throw abi::codec_error("QShell slot-trace arm response is malformed");
}

void control_client::freeze_slot_trace() {
  const auto body = execute(abi::control_opcode::freeze_slot_trace, {});
  if (!body.empty())
    throw abi::codec_error("QShell slot-trace freeze response is malformed");
}

slot_trace_status control_client::read_slot_trace_status() {
  const auto body = execute(abi::control_opcode::read_slot_trace_status, {});
  if (body.size() != abi::slot_trace_status_bytes ||
      read_le<std::uint64_t>(body, abi::slot_trace_status_offset::reserved) !=
          0)
    throw abi::codec_error("QShell slot-trace status response is malformed");
  const auto flags =
      read_le<std::uint32_t>(body, abi::slot_trace_status_offset::flags);
  const auto result = slot_trace_status{
      read_le<std::uint32_t>(body, abi::slot_trace_status_offset::epoch),
      read_le<std::uint32_t>(body, abi::slot_trace_status_offset::capacity),
      read_le<std::uint32_t>(body, abi::slot_trace_status_offset::count),
      (flags & 1u) != 0,
      (flags & 2u) != 0,
      (flags & 4u) != 0,
      (flags & 8u) != 0};
  if ((flags & ~15u) != 0 || result.capacity == 0 ||
      result.count > result.capacity || (result.enabled && result.frozen))
    throw abi::codec_error("QShell slot-trace status values are invalid");
  return result;
}

slot_trace_record
control_client::read_slot_trace_record(std::uint32_t expected_epoch,
                                       std::uint32_t index) {
  std::vector<std::uint8_t> request;
  append_u32(request, expected_epoch);
  append_u32(request, index);
  append_u32(request, 0);
  const auto body =
      execute(abi::control_opcode::read_slot_trace_record, request);
  if (body.size() != abi::slot_trace_record_bytes)
    throw abi::codec_error("QShell slot-trace record response is malformed");
  slot_trace_record record{
      read_le<std::uint32_t>(body, abi::slot_trace_record_offset::slot),
      read_le<std::uint32_t>(body, abi::slot_trace_record_offset::endpoint_id),
      read_le<std::uint32_t>(body, abi::slot_trace_record_offset::context_id),
      read_le<std::uint32_t>(body, abi::slot_trace_record_offset::round_id),
      read_le<std::uint32_t>(body, abi::slot_trace_record_offset::schema_id),
      read_le<std::uint32_t>(body,
                             abi::slot_trace_record_offset::capability_id),
      read_le<std::uint32_t>(body,
                             abi::slot_trace_record_offset::route_version),
      read_le<std::uint32_t>(body,
                             abi::slot_trace_record_offset::owner_generation),
      0,
      read_le<std::uint64_t>(body, abi::slot_trace_record_offset::start_cycle),
      read_le<std::uint64_t>(body, abi::slot_trace_record_offset::end_cycle)};
  if (record.endpoint_id == 0 || record.start_cycle > record.end_cycle)
    throw abi::codec_error("QShell slot-trace record values are invalid");

  request.clear();
  append_u32(request, expected_epoch);
  append_u32(request, index);
  append_u32(request, 1);
  const auto sequence_body =
      execute(abi::control_opcode::read_slot_trace_record, request);
  if (sequence_body.size() != abi::slot_trace_record_sequence_bytes)
    throw abi::codec_error("QShell slot-trace sequence response is malformed");
  record.record_sequence = read_le<std::uint32_t>(
      sequence_body, abi::slot_trace_record_sequence_offset::record_sequence);
  return record;
}

std::vector<slot_trace_record>
control_client::read_slot_trace_snapshot(std::uint32_t expected_epoch) {
  const auto initial = read_slot_trace_status();
  if (initial.epoch != expected_epoch || !initial.frozen || initial.enabled ||
      initial.invalid || initial.overflow)
    throw abi::codec_error("QShell slot-trace snapshot is not coherent");

  std::vector<slot_trace_record> records;
  records.reserve(initial.count);
  for (std::uint32_t index = 0; index < initial.count; ++index)
    records.push_back(read_slot_trace_record(expected_epoch, index));

  const auto final = read_slot_trace_status();
  if (final.epoch != initial.epoch || final.capacity != initial.capacity ||
      final.count != initial.count || final.enabled != initial.enabled ||
      final.frozen != initial.frozen || final.overflow != initial.overflow ||
      final.invalid != initial.invalid)
    throw abi::codec_error("QShell slot-trace snapshot changed while reading");
  return records;
}

datapath_route_change_reason_snapshot
control_client::read_datapath_route_change_reason(
    std::uint32_t snapshot_generation, abi::route_change_reason reason) {
  const auto reason_value = static_cast<std::uint8_t>(reason);
  if (reason == abi::route_change_reason::none ||
      reason_value >= abi::route_change_reason_count) {
    throw std::invalid_argument("invalid QShell route-change reason");
  }
  std::vector<std::uint8_t> request;
  append_u32(request, snapshot_generation);
  request.push_back(reason_value);
  request.insert(request.end(), 3, 0);
  const auto body =
      execute(abi::control_opcode::read_datapath_route_change_reason, request);
  if (body.size() != abi::datapath_route_change_reason_bytes ||
      body[abi::datapath_route_change_reason_offset::reserved] != 0 ||
      body[abi::datapath_route_change_reason_offset::reserved + 1] != 0 ||
      body[abi::datapath_route_change_reason_offset::reserved + 2] != 0) {
    throw abi::codec_error("QShell route-change reason snapshot is malformed");
  }
  const auto observed_generation = read_le<std::uint32_t>(
      body, abi::datapath_route_change_reason_offset::snapshot_generation);
  const auto observed_reason =
      body[abi::datapath_route_change_reason_offset::reason];
  if (observed_generation != snapshot_generation ||
      observed_reason != reason_value) {
    throw abi::codec_error("QShell route-change reason snapshot key mismatch");
  }
  return {
      observed_generation,
      reason,
      read_le<std::uint64_t>(body,
                             abi::datapath_route_change_reason_offset::commits),
  };
}

resident_frame_context
control_client::initialize_frame_context(std::uint32_t context_id,
                                         std::uint16_t qubit_count,
                                         bool residual_forwarding) {
  if (context_id == 0 || qubit_count == 0 || qubit_count > 256) {
    throw std::invalid_argument("invalid QShell resident frame context");
  }
  std::vector<std::uint8_t> request;
  append_u32(request, context_id);
  append_u16(request, qubit_count);
  append_u16(request, residual_forwarding ? 1 : 0);
  const auto body =
      execute(abi::control_opcode::initialize_frame_context, request);
  if (body.size() != abi::frame_context_bytes ||
      read_le<std::uint32_t>(body, abi::frame_context_offset::reserved) != 0) {
    throw abi::codec_error("QShell frame context is malformed");
  }
  resident_frame_context context{
      read_le<std::uint32_t>(body, abi::frame_context_offset::context_id),
      read_le<std::uint16_t>(body, abi::frame_context_offset::qubit_count),
      read_le<std::uint16_t>(body, abi::frame_context_offset::physical_slot),
      read_le<std::uint32_t>(body, abi::frame_context_offset::frame_generation),
  };
  if (context.context_id != context_id || context.qubit_count != qubit_count ||
      context.physical_slot >= 4 || context.frame_generation == 0) {
    throw abi::codec_error("QShell frame context response mismatch");
  }
  return context;
}

resident_frame_context
control_client::read_frame_context(std::uint32_t context_id) {
  if (context_id == 0) {
    throw std::invalid_argument("invalid QShell frame context id");
  }
  std::vector<std::uint8_t> request;
  append_u32(request, context_id);
  const auto body = execute(abi::control_opcode::read_frame_context, request);
  if (body.size() != abi::frame_context_bytes ||
      read_le<std::uint32_t>(body, abi::frame_context_offset::reserved) != 0) {
    throw abi::codec_error("QShell frame context is malformed");
  }
  resident_frame_context context{
      read_le<std::uint32_t>(body, abi::frame_context_offset::context_id),
      read_le<std::uint16_t>(body, abi::frame_context_offset::qubit_count),
      read_le<std::uint16_t>(body, abi::frame_context_offset::physical_slot),
      read_le<std::uint32_t>(body, abi::frame_context_offset::frame_generation),
  };
  if (context.context_id != context_id || context.qubit_count == 0 ||
      context.qubit_count > 256 || context.physical_slot >= 4 ||
      context.frame_generation == 0) {
    throw abi::codec_error("QShell frame context response mismatch");
  }
  return context;
}

resident_frame_word
control_client::read_frame_word(std::uint32_t context_id,
                                std::uint32_t frame_generation,
                                std::uint16_t word_index) {
  if (context_id == 0 || frame_generation == 0 || word_index >= 4) {
    throw std::invalid_argument("invalid QShell resident frame word key");
  }
  std::vector<std::uint8_t> request;
  append_u32(request, context_id);
  append_u32(request, frame_generation);
  append_u16(request, word_index);
  append_u16(request, 0);
  const auto body = execute(abi::control_opcode::read_frame_word, request);
  if (body.size() != abi::frame_word_bytes ||
      read_le<std::uint32_t>(body, abi::frame_word_offset::reserved) != 0) {
    throw abi::codec_error("QShell resident frame word is malformed");
  }
  resident_frame_word word{
      read_le<std::uint32_t>(body, abi::frame_word_offset::context_id),
      read_le<std::uint32_t>(body, abi::frame_word_offset::frame_generation),
      read_le<std::uint16_t>(body, abi::frame_word_offset::physical_slot),
      read_le<std::uint16_t>(body, abi::frame_word_offset::word_index),
      read_le<std::uint64_t>(body, abi::frame_word_offset::x_value),
      read_le<std::uint64_t>(body, abi::frame_word_offset::z_value),
  };
  if (word.context_id != context_id ||
      word.frame_generation != frame_generation ||
      word.word_index != word_index || word.physical_slot >= 4) {
    throw abi::codec_error("QShell resident frame word key mismatch");
  }
  return word;
}

void control_client::clear_frame_context(std::uint32_t context_id,
                                         std::uint32_t frame_generation) {
  if (context_id == 0 || frame_generation == 0) {
    throw std::invalid_argument("invalid QShell resident frame context key");
  }
  std::vector<std::uint8_t> request;
  append_u32(request, context_id);
  append_u32(request, frame_generation);
  const auto body = execute(abi::control_opcode::clear_frame_context, request);
  if (body != request) {
    throw abi::codec_error("QShell clear frame context response mismatch");
  }
}

void control_client::release_frame_context(std::uint32_t context_id,
                                           std::uint32_t frame_generation) {
  if (context_id == 0 || frame_generation == 0) {
    throw std::invalid_argument("invalid QShell resident frame context key");
  }
  std::vector<std::uint8_t> request;
  append_u32(request, context_id);
  append_u32(request, frame_generation);
  const auto body =
      execute(abi::control_opcode::release_frame_context, request);
  if (body != request) {
    throw abi::codec_error("QShell release frame context response mismatch");
  }
}

control_status control_client::status() {
  const auto body = execute(abi::control_opcode::get_control_status, {});
  if (body.size() != abi::control_status_bytes) {
    throw abi::codec_error("QShell control status has the wrong size");
  }
  return {
      read_le<std::uint32_t>(body,
                             abi::control_status_offset::reset_generation),
      body[abi::control_status_offset::route_valid] != 0,
      body[abi::control_status_offset::service_state_valid] != 0,
      body[abi::control_status_offset::quiesced] != 0,
      body[abi::control_status_offset::faulted] != 0,
      read_le<std::uint32_t>(body,
                             abi::control_status_offset::snapshot_generation),
  };
}

bool control_client::set_quiesced(bool value) {
  std::vector<std::uint8_t> body(abi::set_quiesce_bytes, 0);
  body[abi::set_quiesce_offset::quiesced] = value ? 1 : 0;
  const auto response = execute(abi::control_opcode::set_quiesce, body);
  if (response.size() != abi::set_quiesce_bytes) {
    throw abi::codec_error("QShell quiesce response has the wrong size");
  }
  return response[abi::set_quiesce_offset::quiesced] != 0;
}

std::uint32_t control_client::reset_epoch() {
  const auto body = execute(abi::control_opcode::reset_epoch, {});
  if (body.size() != abi::reset_epoch_response_bytes) {
    throw abi::codec_error("QShell reset response has the wrong size");
  }
  return read_le<std::uint32_t>(
      body, abi::reset_epoch_response_offset::reset_generation);
}

} // namespace qshell
