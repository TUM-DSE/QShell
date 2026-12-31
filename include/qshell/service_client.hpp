#pragma once

// Client side of qshelld: a local Unix stream socket carrying one JSON object
// per line. A connection is a session; when it closes, qshelld releases the
// session's routes. Syndromes and corrections do not pass through qshelld:
// a handle's decode() sends them through Coyote directly.

#include "qshell/decoder_service.hpp"

#include <nlohmann/json.hpp>

#include <chrono>
#include <cstdint>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace qshell {
class coyote_transport;
}

namespace qshell::service {

// $QSHELL_SOCKET, or /run/qshell/qshelld.sock.
std::string default_socket_path();

class client_error : public std::runtime_error {
public:
  client_error(std::string code, const std::string &message)
      : std::runtime_error(message), code_(std::move(code)) {}
  // The service's error code ("refused", "not_found", ...) or
  // "connection" when the service cannot be reached or went away.
  const std::string &code() const noexcept { return code_; }

private:
  std::string code_;
};

// One line-delimited JSON connection.
class connection {
public:
  explicit connection(const std::string &socket_path);
  ~connection();
  connection(const connection &) = delete;
  connection &operator=(const connection &) = delete;

  // Send one request and wait for its response; throws client_error for an
  // error response.
  nlohmann::json call(const nlohmann::json &request);
  int fd() const noexcept { return fd_; }

private:
  int fd_ = -1;
  std::string buffer_;
};

// Low-level line I/O shared with the server.
void write_line(int fd, const std::string &line);
// Reads one line (without the newline); false on end of stream.
bool read_line(int fd, std::string &buffer, std::string &line);

struct decoder_options {
  std::string family;
  std::uint32_t distance = 0;
  std::string decoder_class;
  std::uint64_t deadline_ns = 0;
  std::string socket;
};

struct decoder_endpoint {
  admitted_route route;
  std::string shell_identity;
  bool packed_host_return = false;
  std::uint32_t device = 0;
  std::int32_t gateway_vfpga = 0;
  // Serializes data-path batches of all clients of the board.
  std::string data_lock;
};

decoder_endpoint endpoint_from_json(const nlohmann::json &value);
nlohmann::json to_json(const decoder_endpoint &endpoint);

class decoder_handle {
public:
  decoder_handle(std::unique_ptr<connection> session,
                 decoder_endpoint endpoint);
  decoder_handle(decoder_handle &&) noexcept;
  decoder_handle &operator=(decoder_handle &&) noexcept;
  ~decoder_handle();

  const decoder_endpoint &endpoint() const noexcept { return endpoint_; }

  // Send one syndrome record (the next round of the route) and return the
  // correction payload. `correction_bytes` defaults to the decoder's.
  std::vector<std::uint8_t>
  decode(const std::vector<std::uint8_t> &syndrome,
         std::chrono::milliseconds timeout = std::chrono::milliseconds(1000),
         std::uint32_t correction_bytes = 0);
  // Host round trip of the last decode.
  std::uint64_t last_host_ns() const noexcept { return last_host_ns_; }
  std::uint32_t next_round() const noexcept { return next_round_; }

  // Hold the data path for several decode() calls.
  void lock_data_path();
  void unlock_data_path();

  // Release the route; the handle becomes empty.
  void release();
  bool valid() const noexcept { return session_ != nullptr; }
  // The session's connection (to watch for the service going away).
  int session_fd() const noexcept;

private:
  std::unique_ptr<connection> session_;
  decoder_endpoint endpoint_;
  std::unique_ptr<coyote_transport> transport_;
  std::uint32_t next_round_ = 0;
  std::uint64_t last_host_ns_ = 0;
  int lock_fd_ = -1;
  int lock_depth_ = 0;
};

decoder_handle open_decoder(const decoder_options &options);
nlohmann::json list_service(const std::string &socket_path);
void release_route(const std::string &socket_path, std::uint32_t capability);

} // namespace qshell::service
