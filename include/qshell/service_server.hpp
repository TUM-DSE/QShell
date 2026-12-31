#pragma once

#include "qshell/decoder_service.hpp"

#include <sys/types.h>

#include <cstdint>
#include <functional>
#include <string>

namespace qshell::service {

struct server_settings {
  std::string socket_path;
  // The one user who may connect (with root); the socket and the data-path
  // lock are owned by this user, mode 0600. -1: the server's own user.
  uid_t owner_uid = static_cast<uid_t>(-1);
  gid_t owner_gid = static_cast<gid_t>(-1);
  std::uint32_t device = 0;
  // Called once the socket accepts connections.
  std::function<void()> ready;
};

// The data-path lock clients share: <socket>.data-lock.
std::string data_lock_path(const std::string &socket_path);

// Serve clients until stop_fd becomes readable (a signalfd in qshelld).
// Every session's routes are released when its connection closes; on return
// the socket is removed and every route released.
void run_server(decoder_service &service, const server_settings &settings,
                int stop_fd);

} // namespace qshell::service
