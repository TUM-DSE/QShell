#include "qshell/service_client.hpp"

#include "qshell/abi.hpp"
#include "qshell/coyote_transport.hpp"
#include "qshell/replay_validation.hpp"

#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

namespace qshell::service {
namespace {

using json = nlohmann::json;

std::vector<std::uint8_t> flatten(const std::vector<abi::axis_beat> &beats) {
  std::vector<std::uint8_t> bytes;
  for (const auto &beat : beats) {
    for (std::size_t i = 0; i < abi::beat_bytes; ++i) {
      if ((beat.keep & (std::uint64_t{1} << i)) != 0) {
        bytes.push_back(beat.data[i]);
      }
    }
  }
  return bytes;
}

} // namespace

std::string default_socket_path() {
  if (const char *path = std::getenv("QSHELL_SOCKET");
      path != nullptr && *path != '\0') {
    return path;
  }
  return "/run/qshell/qshelld.sock";
}

void write_line(int fd, const std::string &line) {
  const auto text = line + "\n";
  std::size_t written = 0;
  while (written < text.size()) {
    const auto count =
        ::send(fd, text.data() + written, text.size() - written, MSG_NOSIGNAL);
    if (count < 0) {
      if (errno == EINTR) {
        continue;
      }
      throw client_error("connection",
                         std::string("cannot write: ") + std::strerror(errno));
    }
    written += static_cast<std::size_t>(count);
  }
}

bool read_line(int fd, std::string &buffer, std::string &line) {
  for (;;) {
    const auto newline = buffer.find('\n');
    if (newline != std::string::npos) {
      line = buffer.substr(0, newline);
      buffer.erase(0, newline + 1);
      return true;
    }
    char chunk[4096];
    const auto count = ::read(fd, chunk, sizeof(chunk));
    if (count < 0) {
      if (errno == EINTR) {
        continue;
      }
      throw client_error("connection",
                         std::string("cannot read: ") + std::strerror(errno));
    }
    if (count == 0) {
      return false;
    }
    buffer.append(chunk, static_cast<std::size_t>(count));
    if (buffer.size() > (1u << 24)) {
      throw client_error("connection", "line too long");
    }
  }
}

connection::connection(const std::string &socket_path) {
  sockaddr_un address{};
  if (socket_path.size() >= sizeof(address.sun_path)) {
    throw client_error("connection", "socket path too long: " + socket_path);
  }
  fd_ = ::socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (fd_ < 0) {
    throw client_error("connection",
                       std::string("socket: ") + std::strerror(errno));
  }
  address.sun_family = AF_UNIX;
  std::memcpy(address.sun_path, socket_path.c_str(), socket_path.size() + 1);
  if (::connect(fd_, reinterpret_cast<sockaddr *>(&address), sizeof(address)) !=
      0) {
    const auto error = errno;
    ::close(fd_);
    fd_ = -1;
    throw client_error("connection", "cannot reach qshelld at " + socket_path +
                                         ": " + std::strerror(error));
  }
}

connection::~connection() {
  if (fd_ >= 0) {
    ::close(fd_);
  }
}

json connection::call(const json &request) {
  write_line(fd_, request.dump());
  std::string line;
  if (!read_line(fd_, buffer_, line)) {
    throw client_error("connection", "qshelld closed the connection");
  }
  auto response = json::parse(line);
  if (!response.value("ok", false)) {
    throw client_error(
        response.value("error", std::string("failed")),
        response.value("message", std::string("request failed")));
  }
  return response;
}

decoder_endpoint endpoint_from_json(const json &value) {
  decoder_endpoint endpoint;
  endpoint.route = route_from_json(value.at("route"));
  endpoint.shell_identity = value.at("shell_identity").get<std::string>();
  endpoint.packed_host_return = value.at("packed_host_return").get<bool>();
  endpoint.device = value.at("device").get<std::uint32_t>();
  endpoint.gateway_vfpga = value.at("gateway_vfpga").get<std::int32_t>();
  endpoint.data_lock = value.value("data_lock", std::string{});
  return endpoint;
}

json to_json(const decoder_endpoint &endpoint) {
  return {{"route", to_json(endpoint.route)},
          {"shell_identity", endpoint.shell_identity},
          {"packed_host_return", endpoint.packed_host_return},
          {"device", endpoint.device},
          {"gateway_vfpga", endpoint.gateway_vfpga},
          {"data_lock", endpoint.data_lock}};
}

decoder_handle::decoder_handle(std::unique_ptr<connection> session,
                               decoder_endpoint endpoint)
    : session_(std::move(session)), endpoint_(std::move(endpoint)),
      next_round_(endpoint_.route.initial_round) {}

decoder_handle::decoder_handle(decoder_handle &&other) noexcept
    : session_(std::move(other.session_)),
      endpoint_(std::move(other.endpoint_)),
      transport_(std::move(other.transport_)), next_round_(other.next_round_),
      last_host_ns_(other.last_host_ns_), lock_fd_(other.lock_fd_),
      lock_depth_(other.lock_depth_) {
  other.lock_fd_ = -1;
  other.lock_depth_ = 0;
}

decoder_handle &decoder_handle::operator=(decoder_handle &&other) noexcept {
  if (this != &other) {
    try {
      release();
    } catch (...) {
    }
    session_ = std::move(other.session_);
    endpoint_ = std::move(other.endpoint_);
    transport_ = std::move(other.transport_);
    next_round_ = other.next_round_;
    last_host_ns_ = other.last_host_ns_;
    lock_fd_ = other.lock_fd_;
    lock_depth_ = other.lock_depth_;
    other.lock_fd_ = -1;
    other.lock_depth_ = 0;
  }
  return *this;
}

decoder_handle::~decoder_handle() {
  try {
    release();
  } catch (...) {
    // Closing the connection releases the route as well.
  }
}

int decoder_handle::session_fd() const noexcept {
  return session_ == nullptr ? -1 : session_->fd();
}

void decoder_handle::lock_data_path() {
  if (lock_depth_++ > 0 || endpoint_.data_lock.empty()) {
    return;
  }
  if (lock_fd_ < 0) {
    lock_fd_ = ::open(endpoint_.data_lock.c_str(), O_RDWR | O_CLOEXEC);
    if (lock_fd_ < 0) {
      lock_depth_ = 0;
      throw client_error("connection", "cannot open the data-path lock " +
                                           endpoint_.data_lock + ": " +
                                           std::strerror(errno));
    }
  }
  while (::flock(lock_fd_, LOCK_EX) != 0) {
    if (errno != EINTR) {
      lock_depth_ = 0;
      throw client_error("connection", "cannot lock the data path");
    }
  }
}

void decoder_handle::unlock_data_path() {
  if (lock_depth_ == 0 || --lock_depth_ > 0 || lock_fd_ < 0) {
    return;
  }
  ::flock(lock_fd_, LOCK_UN);
}

std::vector<std::uint8_t>
decoder_handle::decode(const std::vector<std::uint8_t> &syndrome,
                       std::chrono::milliseconds timeout,
                       std::uint32_t correction_bytes) {
  if (!valid()) {
    throw client_error("not_found", "the decoder handle was released");
  }
  const auto &route = endpoint_.route;
  if (correction_bytes == 0) {
    correction_bytes = route.correction_bytes;
  }
  if (!transport_) {
    transport_ = std::make_unique<coyote_transport>(endpoint_.gateway_vfpga,
                                                    endpoint_.device);
  }
  abi::record record;
  record.header.type = abi::record_class::syndrome;
  record.header.flags = abi::flag_end_of_round;
  record.header.context_id = route.context;
  record.header.round_id = next_round_;
  record.header.schema_id = route.syndrome_schema;
  record.header.source_endpoint_id = route.source_endpoint;
  record.header.route_capability_id = route.capability;
  record.header.route_version = 0;
  record.header.record_sequence = 0;
  record.payload = syndrome;
  const auto tx = flatten(abi::encode_record(record));

  abi::record_header identity;
  identity.type = abi::record_class::correction;
  identity.context_id = route.context;
  identity.round_id = next_round_;
  identity.schema_id = route.correction_schema;
  identity.source_endpoint_id = route.endpoint;
  identity.destination_endpoint_id = route.correction_endpoint;
  identity.route_capability_id = route.capability;
  identity.route_version = route.route_version;
  const std::size_t response_bytes = abi::header_bytes + correction_bytes;

  lock_data_path();
  std::vector<abi::record> records;
  const auto start = std::chrono::steady_clock::now();
  try {
    if (endpoint_.packed_host_return) {
      const auto aligned = (response_bytes + abi::beat_bytes - 1) /
                           abi::beat_bytes * abi::beat_bytes;
      const std::vector<std::uint8_t> poison(aligned, 0xa5);
      const auto beats = transport_->roundtrip_packed_many(
          {tx}, poison, timeout, std::chrono::microseconds(0));
      last_host_ns_ = static_cast<std::uint64_t>(
          std::chrono::duration_cast<std::chrono::nanoseconds>(
              std::chrono::steady_clock::now() - start)
              .count());
      records =
          match_packed_replay_responses(beats, {identity}, {response_bytes});
    } else {
      const auto windows = transport_->roundtrip_many(
          {tx}, response_bytes, timeout, std::chrono::microseconds(0));
      last_host_ns_ = static_cast<std::uint64_t>(
          std::chrono::duration_cast<std::chrono::nanoseconds>(
              std::chrono::steady_clock::now() - start)
              .count());
      records = match_replay_responses(windows, {identity}, {response_bytes});
    }
  } catch (...) {
    unlock_data_path();
    ++next_round_;
    throw;
  }
  unlock_data_path();
  ++next_round_;
  if (records.size() != 1 ||
      records.front().payload.size() != correction_bytes) {
    throw client_error("failed", "correction record has the wrong size");
  }
  return records.front().payload;
}

void decoder_handle::release() {
  transport_.reset();
  if (lock_fd_ >= 0) {
    ::close(lock_fd_);
    lock_fd_ = -1;
    lock_depth_ = 0;
  }
  if (!session_) {
    return;
  }
  auto session = std::move(session_);
  session->call(
      {{"op", "release"}, {"capability", endpoint_.route.capability}});
}

decoder_handle open_decoder(const decoder_options &options) {
  auto session = std::make_unique<connection>(
      options.socket.empty() ? default_socket_path() : options.socket);
  json request{{"op", "request"},
               {"family", options.family},
               {"distance", options.distance},
               {"pid", ::getpid()}};
  if (!options.decoder_class.empty()) {
    request["decoder_class"] = options.decoder_class;
  }
  if (options.deadline_ns != 0) {
    request["deadline_ns"] = options.deadline_ns;
  }
  auto endpoint = endpoint_from_json(session->call(request));
  return decoder_handle(std::move(session), std::move(endpoint));
}

json list_service(const std::string &socket_path) {
  connection session(socket_path);
  return session.call({{"op", "list"}}).at("state");
}

void release_route(const std::string &socket_path, std::uint32_t capability) {
  connection session(socket_path);
  session.call({{"op", "release"}, {"capability", capability}});
}

} // namespace qshell::service
