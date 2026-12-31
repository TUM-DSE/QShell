// qshell request / list / release: clients of qshelld.

#include "qshell/replay_manifest.hpp"
#include "qshell/service_client.hpp"

#include <boost/program_options.hpp>
#include <nlohmann/json.hpp>

#include <cerrno>
#include <csignal>
#include <fstream>
#include <iostream>
#include <optional>
#include <poll.h>
#include <sys/signalfd.h>
#include <unistd.h>

namespace {

namespace po = boost::program_options;
using json = nlohmann::json;

std::string hex(const std::vector<std::uint8_t> &bytes) {
  static constexpr char digits[] = "0123456789abcdef";
  std::string text;
  for (const auto byte : bytes) {
    text.push_back(digits[byte >> 4]);
    text.push_back(digits[byte & 0xf]);
  }
  return text;
}

int refused(const qshell::service::client_error &error) {
  std::cout << json{{"ok", false},
                    {"error", error.code()},
                    {"message", error.what()}}
                   .dump()
            << std::endl;
  std::cerr << "error: " << error.what() << '\n';
  return error.code() == "refused" ? 4 : 1;
}

} // namespace

int service_request_command(int argc, char **argv) {
  qshell::service::decoder_options request;
  std::string payloads, output;
  std::size_t limit = 0;
  std::uint32_t timeout_ms = 1000;
  bool hold = false;
  po::options_description options(
      "qshell request: obtain a decoder from qshelld, optionally decode a "
      "corpus through it, and optionally hold it until SIGINT/SIGTERM.\n"
      "Prints the handle as one JSON line. Exit status 4: refused");
  options.add_options()("help,h", "show help")(
      "socket",
      po::value<std::string>(&request.socket)
          ->default_value(qshell::service::default_socket_path()),
      "qshelld socket")("family",
                        po::value<std::string>(&request.family)->required(),
                        "code family")(
      "distance", po::value<std::uint32_t>(&request.distance)->required(),
      "code distance")("decoder-class",
                       po::value<std::string>(&request.decoder_class),
                       "decoder class (default: any)")(
      "deadline-ns", po::value<std::uint64_t>(&request.deadline_ns),
      "end-to-end deadline")("payloads", po::value<std::string>(&payloads),
                             "syndrome payloads to decode, one hex per line")(
      "limit", po::value<std::size_t>(&limit)->default_value(0),
      "decode at most this many payloads (0: all)")(
      "output", po::value<std::string>(&output),
      "JSON-lines corrections (with --payloads)")(
      "timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(1000),
      "DMA timeout per record")("hold", po::bool_switch(&hold),
                                "keep the decoder until SIGINT or SIGTERM");
  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, options), vm);
  if (vm.count("help")) {
    std::cout << options << '\n';
    return 0;
  }
  po::notify(vm);
  if (vm.count("payloads") != vm.count("output")) {
    throw std::runtime_error("--payloads and --output go together");
  }

  sigset_t signals;
  sigemptyset(&signals);
  sigaddset(&signals, SIGINT);
  sigaddset(&signals, SIGTERM);
  ::sigprocmask(SIG_BLOCK, &signals, nullptr);
  const int stop_fd = ::signalfd(-1, &signals, SFD_CLOEXEC);

  std::optional<qshell::service::decoder_handle> handle;
  try {
    handle.emplace(qshell::service::open_decoder(request));
  } catch (const qshell::service::client_error &error) {
    return refused(error);
  }
  auto line = qshell::service::to_json(handle->endpoint());
  line["ok"] = true;
  line["pid"] = ::getpid();
  std::cout << line.dump() << std::endl;

  if (!payloads.empty()) {
    const auto records = qshell::read_replay_hex_records(payloads, limit);
    std::ofstream out(output);
    if (!out) {
      throw std::runtime_error("cannot write " + output);
    }
    const auto &route = handle->endpoint().route;
    out << json{{"kind", "setup"},
                {"routes", 1},
                {"endpoint", route.endpoint},
                {"service_slot", route.region},
                {"capability", route.capability},
                {"decoder", route.decoder},
                {"shared", route.shared},
                {"reconfigured", route.reconfigured},
                {"scheduler", nullptr}}
               .dump()
        << '\n';
    handle->lock_data_path();
    for (std::size_t group = 0; group < records.size(); ++group) {
      const auto round = handle->next_round();
      const auto correction =
          handle->decode(records[group], std::chrono::milliseconds(timeout_ms));
      out << json{{"group", group},
                  {"host_ns", handle->last_host_ns()},
                  {"routes", json::array({{{"capability", route.capability},
                                           {"context", route.context},
                                           {"round", round},
                                           {"payload", hex(correction)}}})}}
                 .dump()
          << '\n';
    }
    handle->unlock_data_path();
    out.close();
    std::cout << json{{"decoded", records.size()}, {"output", output}}.dump()
              << std::endl;
  }

  if (hold) {
    pollfd fds[2] = {{stop_fd, POLLIN, 0}, {handle->session_fd(), POLLIN, 0}};
    while (::poll(fds, 2, -1) < 0 && errno == EINTR) {
    }
    if (fds[0].revents == 0) {
      // The service closed the session (it stopped or was restarted).
      std::cerr << "error: qshelld closed the session\n";
      std::cout << json{{"released", false}, {"error", "connection"}}.dump()
                << std::endl;
      return 3;
    }
  }
  try {
    handle->release();
  } catch (const qshell::service::client_error &error) {
    std::cerr << "error: " << error.what() << '\n';
    return 3;
  }
  std::cout << json{{"released", true}}.dump() << std::endl;
  return 0;
}

int service_list_command(int argc, char **argv) {
  std::string socket;
  po::options_description options("qshell list: print qshelld's slots and "
                                  "routes as JSON");
  options.add_options()("help,h", "show help")(
      "socket",
      po::value<std::string>(&socket)->default_value(
          qshell::service::default_socket_path()),
      "qshelld socket");
  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, options), vm);
  if (vm.count("help")) {
    std::cout << options << '\n';
    return 0;
  }
  po::notify(vm);
  try {
    std::cout << qshell::service::list_service(socket).dump() << std::endl;
  } catch (const qshell::service::client_error &error) {
    return refused(error);
  }
  return 0;
}

int service_release_command(int argc, char **argv) {
  std::string socket;
  std::uint32_t capability = 0;
  po::options_description options(
      "qshell release: release one route of any session");
  options.add_options()("help,h", "show help")(
      "socket",
      po::value<std::string>(&socket)->default_value(
          qshell::service::default_socket_path()),
      "qshelld socket")("capability",
                        po::value<std::uint32_t>(&capability)->required(),
                        "route capability (from qshell list)");
  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, options), vm);
  if (vm.count("help")) {
    std::cout << options << '\n';
    return 0;
  }
  po::notify(vm);
  try {
    qshell::service::release_route(socket, capability);
  } catch (const qshell::service::client_error &error) {
    return refused(error);
  }
  std::cout << json{{"ok", true}, {"released", capability}}.dump() << std::endl;
  return 0;
}
