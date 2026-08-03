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
    throw abi_v2::codec_error("QShell control response is truncated");
  }
  T value = 0;
  for (std::size_t index = 0; index < sizeof(T); ++index) {
    value |= static_cast<T>(bytes[offset + index]) << (index * 8);
  }
  return value;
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
              abi_v2::control_opcode expected_opcode,
              std::uint32_t expected_request_id) {
  const auto header = abi_v2::decode_control_header(payload);
  if (header.opcode != expected_opcode ||
      header.flags != abi_v2::control_flag_response ||
      header.request_id != expected_request_id || header.body_version != 1) {
    throw abi_v2::codec_error("QShell control response provenance mismatch");
  }
  return {payload.begin() + abi_v2::control_header_bytes, payload.end()};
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
  if (identity[0].value != control_magic ||
      (version & 0xffffu) != control_abi_version ||
      ((version >> 16) & 0xffffu) != control_command_bytes ||
      ((version >> 32) & 0xffffu) != control_response_bytes) {
    throw std::runtime_error("QShell resident control ABI mismatch");
  }
}

std::vector<std::uint8_t>
control_client::execute(abi_v2::control_opcode opcode,
                        const std::vector<std::uint8_t> &body) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (body.size() + abi_v2::control_header_bytes > control_command_bytes) {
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
  abi_v2::control_header header;
  header.opcode = opcode;
  header.request_id = request_id;
  header.body_version = 1;
  header.body_bytes = static_cast<std::uint16_t>(body.size());
  const auto command = abi_v2::encode_control_payload(header, body);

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
      response_size < abi_v2::control_header_bytes ||
      response_size > control_response_bytes) {
    throw abi_v2::codec_error("QShell control response info is invalid");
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

abi_v2::install_route_body
control_client::install_route(const abi_v2::install_route_body &route) {
  return abi_v2::decode_install_route_body(
      execute(abi_v2::control_opcode::install_route,
              abi_v2::encode_install_route_body(route)));
}

abi_v2::stage_route_body
control_client::stage_route(const abi_v2::stage_route_body &route) {
  return abi_v2::decode_stage_route_body(
      execute(abi_v2::control_opcode::stage_route,
              abi_v2::encode_stage_route_body(route)));
}

abi_v2::install_route_body
control_client::read_route(std::uint32_t capability_id) {
  std::vector<std::uint8_t> body;
  append_u32(body, capability_id);
  return abi_v2::decode_install_route_body(
      execute(abi_v2::control_opcode::read_route, body));
}

void control_client::remove_route(std::uint32_t capability_id) {
  abi_v2::remove_route_body body{capability_id};
  (void)execute(abi_v2::control_opcode::remove_route,
                abi_v2::encode_remove_route_body(body));
}

abi_v2::set_service_state_body
control_client::set_service_state(const abi_v2::set_service_state_body &state) {
  return abi_v2::decode_set_service_state_body(
      execute(abi_v2::control_opcode::set_service_state,
              abi_v2::encode_set_service_state_body(state)));
}

abi_v2::set_service_state_body
control_client::read_service_state(std::uint32_t endpoint_id) {
  std::vector<std::uint8_t> body;
  append_u32(body, endpoint_id);
  return abi_v2::decode_set_service_state_body(
      execute(abi_v2::control_opcode::read_service_state, body));
}

abi_v2::service_scheduler_policy_body
control_client::configure_service_scheduler(
    const abi_v2::service_scheduler_policy_body &policy) {
  return abi_v2::decode_service_scheduler_policy_body(
      execute(abi_v2::control_opcode::configure_service_scheduler,
              abi_v2::encode_service_scheduler_policy_body(policy)));
}

abi_v2::service_scheduler_policy_body
control_client::read_service_scheduler(std::uint32_t endpoint_id) {
  std::vector<std::uint8_t> body;
  append_u32(body, endpoint_id);
  return abi_v2::decode_service_scheduler_policy_body(
      execute(abi_v2::control_opcode::read_service_scheduler, body));
}

counter_snapshot control_client::snapshot_counters() {
  const auto body = execute(abi_v2::control_opcode::snapshot_counters, {});
  if (body.size() != abi_v2::counter_snapshot_v1_bytes) {
    throw abi_v2::codec_error("QShell counter snapshot has the wrong size");
  }
  return {
      read_le<std::uint32_t>(
          body, abi_v2::counter_snapshot_v1_offset::snapshot_generation),
      read_le<std::uint32_t>(
          body, abi_v2::counter_snapshot_v1_offset::reset_generation),
      read_le<std::uint64_t>(
          body, abi_v2::counter_snapshot_v1_offset::accepted_commands),
      read_le<std::uint64_t>(
          body, abi_v2::counter_snapshot_v1_offset::rejected_commands),
      read_le<std::uint64_t>(
          body, abi_v2::counter_snapshot_v1_offset::readback_commands),
  };
}

datapath_snapshot control_client::snapshot_datapath() {
  const auto body = execute(abi_v2::control_opcode::snapshot_datapath, {});
  if (body.size() != abi_v2::datapath_snapshot_v1_bytes) {
    throw abi_v2::codec_error("QShell datapath snapshot has the wrong size");
  }
  return {
      read_le<std::uint32_t>(
          body, abi_v2::datapath_snapshot_v1_offset::snapshot_generation),
      read_le<std::uint32_t>(
          body, abi_v2::datapath_snapshot_v1_offset::reset_generation),
      read_le<std::uint64_t>(body,
                             abi_v2::datapath_snapshot_v1_offset::shell_cycles),
      read_le<std::uint64_t>(
          body, abi_v2::datapath_snapshot_v1_offset::ingress_accepted),
      read_le<std::uint64_t>(
          body, abi_v2::datapath_snapshot_v1_offset::ingress_rejected),
      read_le<std::uint64_t>(
          body, abi_v2::datapath_snapshot_v1_offset::corrections_accepted),
      read_le<std::uint64_t>(
          body, abi_v2::datapath_snapshot_v1_offset::corrections_rejected),
  };
}

datapath_route_snapshot
control_client::read_datapath_route(std::uint32_t snapshot_generation,
                                    std::uint32_t route_slot) {
  std::vector<std::uint8_t> request;
  append_u32(request, snapshot_generation);
  append_u32(request, route_slot);
  const auto body =
      execute(abi_v2::control_opcode::read_datapath_route, request);
  if (body.size() != abi_v2::datapath_route_snapshot_v1_bytes) {
    throw abi_v2::codec_error(
        "QShell datapath route snapshot has the wrong size");
  }
  return {
      read_le<std::uint32_t>(
          body, abi_v2::datapath_route_snapshot_v1_offset::snapshot_generation),
      route_slot,
      read_le<std::uint32_t>(
          body, abi_v2::datapath_route_snapshot_v1_offset::route_capability_id),
      read_le<std::uint32_t>(
          body, abi_v2::datapath_route_snapshot_v1_offset::current_occupancy),
      read_le<std::uint32_t>(
          body,
          abi_v2::datapath_route_snapshot_v1_offset::high_water_occupancy),
      read_le<std::uint64_t>(
          body, abi_v2::datapath_route_snapshot_v1_offset::enqueued_records),
      read_le<std::uint64_t>(
          body, abi_v2::datapath_route_snapshot_v1_offset::dequeued_records),
      read_le<std::uint64_t>(
          body, abi_v2::datapath_route_snapshot_v1_offset::overflow_attempts),
      read_le<std::uint64_t>(
          body, abi_v2::datapath_route_snapshot_v1_offset::backpressure_cycles),
  };
}

control_status control_client::status() {
  const auto body = execute(abi_v2::control_opcode::get_control_status, {});
  if (body.size() != abi_v2::control_status_v1_bytes) {
    throw abi_v2::codec_error("QShell control status has the wrong size");
  }
  return {
      read_le<std::uint32_t>(
          body, abi_v2::control_status_v1_offset::reset_generation),
      body[abi_v2::control_status_v1_offset::route_valid] != 0,
      body[abi_v2::control_status_v1_offset::service_state_valid] != 0,
      body[abi_v2::control_status_v1_offset::quiesced] != 0,
      body[abi_v2::control_status_v1_offset::faulted] != 0,
      read_le<std::uint32_t>(
          body, abi_v2::control_status_v1_offset::snapshot_generation),
  };
}

bool control_client::set_quiesced(bool value) {
  std::vector<std::uint8_t> body(abi_v2::set_quiesce_v1_bytes, 0);
  body[abi_v2::set_quiesce_v1_offset::quiesced] = value ? 1 : 0;
  const auto response = execute(abi_v2::control_opcode::set_quiesce, body);
  if (response.size() != abi_v2::set_quiesce_v1_bytes) {
    throw abi_v2::codec_error("QShell quiesce response has the wrong size");
  }
  return response[abi_v2::set_quiesce_v1_offset::quiesced] != 0;
}

std::uint32_t control_client::reset_epoch() {
  const auto body = execute(abi_v2::control_opcode::reset_epoch, {});
  if (body.size() != abi_v2::reset_epoch_response_v1_bytes) {
    throw abi_v2::codec_error("QShell reset response has the wrong size");
  }
  return read_le<std::uint32_t>(
      body, abi_v2::reset_epoch_response_v1_offset::reset_generation);
}

} // namespace qshell
