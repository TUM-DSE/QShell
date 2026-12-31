#include "qshell/service_server.hpp"

#include "qshell/service_client.hpp"

#include <nlohmann/json.hpp>

#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <iostream>
#include <map>
#include <poll.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include <vector>

namespace qshell::service {
namespace {

using json = nlohmann::json;

struct session {
  std::uint64_t id = 0;
  pid_t pid = 0;
  uid_t uid = 0;
  std::string buffer;
};

json error_response(const std::string &code, const std::string &message) {
  return {{"ok", false}, {"error", code}, {"message", message}};
}

int listen_on(const std::string &path) {
  sockaddr_un address{};
  if (path.empty() || path.size() >= sizeof(address.sun_path)) {
    throw std::runtime_error("invalid socket path: " + path);
  }
  // A socket file left by a previous run is replaced, but never one another
  // server still answers on.
  struct stat existing{};
  if (::lstat(path.c_str(), &existing) == 0) {
    if (!S_ISSOCK(existing.st_mode)) {
      throw std::runtime_error(path + " exists and is not a socket");
    }
    bool answered = false;
    try {
      connection probe(path);
      answered = true;
    } catch (const client_error &) {
    }
    if (answered) {
      throw std::runtime_error("another qshelld serves " + path);
    }
    ::unlink(path.c_str());
  }
  const int fd = ::socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (fd < 0) {
    throw std::runtime_error(std::string("socket: ") + std::strerror(errno));
  }
  address.sun_family = AF_UNIX;
  std::memcpy(address.sun_path, path.c_str(), path.size() + 1);
  const auto mask = ::umask(0177);
  const int bound =
      ::bind(fd, reinterpret_cast<sockaddr *>(&address), sizeof(address));
  const auto bind_error = errno;
  ::umask(mask);
  if (bound != 0 || ::listen(fd, 16) != 0) {
    ::close(fd);
    throw std::runtime_error("cannot listen on " + path + ": " +
                             std::strerror(bound != 0 ? bind_error : errno));
  }
  return fd;
}

void own(const std::string &path, const server_settings &settings) {
  if (::chmod(path.c_str(), 0600) != 0) {
    throw std::runtime_error("cannot chmod " + path);
  }
  if (settings.owner_uid != static_cast<uid_t>(-1) &&
      ::chown(path.c_str(), settings.owner_uid, settings.owner_gid) != 0) {
    throw std::runtime_error("cannot chown " + path + ": " +
                             std::strerror(errno));
  }
}

} // namespace

std::string data_lock_path(const std::string &socket_path) {
  return socket_path + ".data-lock";
}

void run_server(decoder_service &service, const server_settings &settings,
                int stop_fd) {
  const int listener = listen_on(settings.socket_path);
  own(settings.socket_path, settings);
  const auto lock_path = data_lock_path(settings.socket_path);
  const int lock_fd =
      ::open(lock_path.c_str(), O_RDWR | O_CREAT | O_CLOEXEC, 0600);
  if (lock_fd < 0) {
    ::close(listener);
    throw std::runtime_error("cannot create " + lock_path);
  }
  ::close(lock_fd);
  own(lock_path, settings);
  const uid_t owner = settings.owner_uid == static_cast<uid_t>(-1)
                          ? ::getuid()
                          : settings.owner_uid;

  std::map<int, session> sessions;
  std::uint64_t next_session = 1;
  const auto close_session = [&](int fd) {
    const auto found = sessions.find(fd);
    if (found == sessions.end()) {
      return;
    }
    const auto released = service.release_session(found->second.id);
    if (released != 0) {
      std::cerr << "qshelld: session " << found->second.id << " (pid "
                << found->second.pid << ") closed; released " << released
                << " route(s)\n";
    }
    ::close(fd);
    sessions.erase(found);
  };

  const auto handle = [&](session &client, const std::string &line) -> json {
    json request;
    try {
      request = json::parse(line);
    } catch (const std::exception &) {
      return error_response("invalid_request", "not a JSON object");
    }
    const auto op = request.value("op", std::string{});
    try {
      if (op == "request") {
        decoder_query query;
        query.family = request.value("family", std::string{});
        query.distance = request.value("distance", 0u);
        query.decoder_class = request.value("decoder_class", std::string{});
        query.deadline_ns = request.value("deadline_ns", std::uint64_t{0});
        const auto route = service.request(client.id, query);
        decoder_endpoint endpoint;
        endpoint.route = route;
        endpoint.shell_identity = service.shell_identity();
        endpoint.packed_host_return = service.packed_host_return();
        endpoint.device = settings.device;
        endpoint.gateway_vfpga = 0;
        endpoint.data_lock = lock_path;
        auto response = to_json(endpoint);
        response["ok"] = true;
        return response;
      }
      if (op == "release") {
        service.release(client.id, request.value("capability", 0u));
        return {{"ok", true}};
      }
      if (op == "list") {
        auto state = service.list();
        json clients = json::array();
        for (const auto &[fd, other] : sessions) {
          clients.push_back(
              {{"session", other.id}, {"pid", other.pid}, {"uid", other.uid}});
        }
        state["sessions"] = clients;
        return {{"ok", true}, {"state", state}};
      }
      return error_response("invalid_request", "unknown op '" + op + "'");
    } catch (const service_error &error) {
      std::cerr << "qshelld: " << op << " for session " << client.id << ": "
                << error.what() << '\n';
      return error_response(error.code(), error.what());
    } catch (const std::exception &error) {
      std::cerr << "qshelld: " << op << " for session " << client.id
                << " failed: " << error.what() << '\n';
      return error_response("failed", error.what());
    }
  };

  if (settings.ready) {
    settings.ready();
  }
  bool running = true;
  while (running) {
    std::vector<pollfd> fds{{stop_fd, POLLIN, 0}, {listener, POLLIN, 0}};
    for (const auto &[fd, client] : sessions) {
      fds.push_back({fd, POLLIN, 0});
    }
    if (::poll(fds.data(), fds.size(), -1) < 0) {
      if (errno == EINTR) {
        continue;
      }
      throw std::runtime_error(std::string("poll: ") + std::strerror(errno));
    }
    if (fds[0].revents != 0) {
      running = false;
      break;
    }
    if ((fds[1].revents & POLLIN) != 0) {
      const int fd = ::accept4(listener, nullptr, nullptr, SOCK_CLOEXEC);
      if (fd >= 0) {
        ucred peer{};
        socklen_t size = sizeof(peer);
        if (::getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &size) != 0 ||
            (peer.uid != 0 && peer.uid != owner && peer.uid != ::getuid())) {
          std::cerr << "qshelld: refused a connection of uid " << peer.uid
                    << '\n';
          ::close(fd);
        } else {
          sessions[fd] = {next_session++, peer.pid, peer.uid, {}};
        }
      }
    }
    for (std::size_t index = 2; index < fds.size(); ++index) {
      if (fds[index].revents == 0) {
        continue;
      }
      const int fd = fds[index].fd;
      auto &client = sessions.at(fd);
      char chunk[4096];
      const auto count = ::read(fd, chunk, sizeof(chunk));
      if (count <= 0) {
        if (count < 0 && errno == EINTR) {
          continue;
        }
        close_session(fd);
        continue;
      }
      client.buffer.append(chunk, static_cast<std::size_t>(count));
      bool alive = true;
      std::size_t newline;
      while (alive &&
             (newline = client.buffer.find('\n')) != std::string::npos) {
        const auto line = client.buffer.substr(0, newline);
        client.buffer.erase(0, newline + 1);
        try {
          write_line(fd, handle(client, line).dump());
        } catch (const std::exception &) {
          alive = false;
        }
      }
      if (!alive || client.buffer.size() > (1u << 20)) {
        close_session(fd);
      }
    }
  }

  std::vector<int> open_sessions;
  for (const auto &[fd, client] : sessions) {
    open_sessions.push_back(fd);
  }
  for (const auto fd : open_sessions) {
    close_session(fd);
  }
  service.release_all();
  ::close(listener);
  ::unlink(settings.socket_path.c_str());
}

} // namespace qshell::service
