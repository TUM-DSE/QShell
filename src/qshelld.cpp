// qshelld: the host decoder service of one board. A foreground server: it
// runs until SIGINT or SIGTERM, logs to stderr, prints one "ready" JSON line
// on stdout and never forks.

#include "qshell/control.hpp"
#include "qshell/decoder_service.hpp"
#include "qshell/service_client.hpp"
#include "qshell/service_server.hpp"

#include <boost/program_options.hpp>
#include <nlohmann/json.hpp>

#include <csignal>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <pwd.h>
#include <sys/signalfd.h>
#include <sys/wait.h>
#include <unistd.h>

namespace {

namespace po = boost::program_options;

// Run PROGRAM ARGS..., return its exit status and stdout.
int run(const std::vector<std::string> &command, std::string &output) {
  int pipe_fds[2];
  if (::pipe(pipe_fds) != 0) {
    throw std::runtime_error("pipe failed");
  }
  const pid_t child = ::fork();
  if (child < 0) {
    throw std::runtime_error("fork failed");
  }
  if (child == 0) {
    ::dup2(pipe_fds[1], STDOUT_FILENO);
    ::close(pipe_fds[0]);
    ::close(pipe_fds[1]);
    sigset_t none;
    sigemptyset(&none);
    ::sigprocmask(SIG_SETMASK, &none, nullptr);
    std::vector<char *> argv;
    for (const auto &argument : command) {
      argv.push_back(const_cast<char *>(argument.c_str()));
    }
    argv.push_back(nullptr);
    ::execvp(argv[0], argv.data());
    std::cerr << "qshelld: cannot run " << command[0] << ": "
              << std::strerror(errno) << '\n';
    ::_exit(127);
  }
  ::close(pipe_fds[1]);
  char chunk[4096];
  ssize_t count;
  while ((count = ::read(pipe_fds[0], chunk, sizeof(chunk))) != 0) {
    if (count < 0) {
      if (errno == EINTR) {
        continue;
      }
      break;
    }
    output.append(chunk, static_cast<std::size_t>(count));
  }
  ::close(pipe_fds[0]);
  int status = 0;
  while (::waitpid(child, &status, 0) < 0 && errno == EINTR) {
  }
  return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}

// A claim this process created (empty token: the caller already held the
// board, or claiming is off).
struct claim {
  std::string command;
  std::string token;

  void acquire(const std::string &program, const std::string &board) {
    command = program;
    std::string output;
    const auto status = run({program, "--board", board}, output);
    if (status != 0) {
      throw std::runtime_error("claiming board " + board + " with " + program +
                               " failed (exit " + std::to_string(status) + ")");
    }
    // claim prints a new claim's token as its only stdout line.
    while (!output.empty() && (output.back() == '\n' || output.back() == ' ')) {
      output.pop_back();
    }
    token = output.substr(output.find_last_of('\n') + 1);
    std::cerr << "qshelld: board " << board
              << (token.empty() ? " already held by the caller; not claimed"
                                : " claimed (token " + token + ")")
              << '\n';
  }

  void release() {
    if (token.empty()) {
      return;
    }
    std::string output;
    const auto status = run({command, "release", "--token", token}, output);
    if (status != 0) {
      std::cerr << "qshelld: releasing the claim failed; recover with: "
                << command << " release --token " << token << '\n';
    } else {
      std::cerr << "qshelld: claim released\n";
    }
    token.clear();
  }
};

} // namespace

int main(int argc, char **argv) {
  std::string catalog_path, state_path, socket_path, board, claim_command,
      socket_user;
  std::uint32_t device = 0;
  bool no_claim = false, reset_state = false, check_catalog = false;
  po::options_description options(
      "qshelld: serve decoders of one board to local clients\n\n"
      "Runs in the foreground until SIGINT or SIGTERM. Options");
  options.add_options()("help,h", "show help")(
      "catalog", po::value<std::string>(&catalog_path)->required(),
      "decoder catalog index (index.json of a catalog derivation)")(
      "state", po::value<std::string>(&state_path)->required(),
      "slot state file, kept across restarts")(
      "socket",
      po::value<std::string>(&socket_path)
          ->default_value(qshell::service::default_socket_path()),
      "Unix socket clients connect to")(
      "socket-user", po::value<std::string>(&socket_user),
      "the user who may connect (default: SUDO_USER under sudo, else the "
      "current user)")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "Coyote device")("board", po::value<std::string>(&board),
                       "board name for claim (default: the catalog's target)")(
      "claim-command",
      po::value<std::string>(&claim_command)->default_value("claim"),
      "coyote-nix claim program")("no-claim", po::bool_switch(&no_claim),
                                  "do not claim the board")(
      "reset-state", po::bool_switch(&reset_state),
      "discard a state file written for another shell")(
      "check-catalog", po::bool_switch(&check_catalog),
      "print the catalog's decoders and exit without touching a board");
  po::variables_map vm;
  try {
    po::store(po::parse_command_line(argc, argv, options), vm);
    if (vm.count("help")) {
      std::cout << options << '\n';
      return 0;
    }
    if (vm.count("check-catalog") && vm["check-catalog"].as<bool>()) {
      catalog_path = vm.count("catalog") ? vm["catalog"].as<std::string>() : "";
      const auto catalog = qshell::service::load_catalog_index(catalog_path);
      nlohmann::json decoders = nlohmann::json::array();
      for (const auto &decoder : catalog.decoders) {
        nlohmann::json regions = nlohmann::json::array();
        for (const auto &image : decoder.images) {
          regions.push_back(image.region);
        }
        decoders.push_back({{"name", decoder.name},
                            {"family", decoder.contract.code_family},
                            {"distances", decoder.contract.problem_sizes},
                            {"decoder_class", decoder.contract.decoder_class},
                            {"regions", regions}});
      }
      std::cout << nlohmann::json{{"shell_identity", catalog.shell.identity},
                                  {"slots", catalog.shell.slots.size()},
                                  {"decoders", decoders}}
                       .dump()
                << std::endl;
      return 0;
    }
    po::notify(vm);
  } catch (const std::exception &error) {
    std::cerr << "qshelld: " << error.what() << '\n';
    return 2;
  }

  sigset_t signals;
  sigemptyset(&signals);
  sigaddset(&signals, SIGINT);
  sigaddset(&signals, SIGTERM);
  ::sigprocmask(SIG_BLOCK, &signals, nullptr);
  std::signal(SIGPIPE, SIG_IGN);
  const int stop_fd = ::signalfd(-1, &signals, SFD_CLOEXEC);

  claim held;
  int status = 0;
  try {
    auto catalog = qshell::service::load_catalog_index(catalog_path);
    if (board.empty()) {
      board = catalog.shell.target;
    }
    qshell::service::server_settings server;
    server.socket_path = socket_path;
    server.device = device;
    if (socket_user.empty()) {
      const char *sudo_user = std::getenv("SUDO_USER");
      if (::getuid() == 0 && sudo_user != nullptr && *sudo_user != '\0') {
        socket_user = sudo_user;
      }
    }
    if (!socket_user.empty()) {
      const auto *user = ::getpwnam(socket_user.c_str());
      if (user == nullptr) {
        throw std::runtime_error("unknown user " + socket_user);
      }
      server.owner_uid = user->pw_uid;
      server.owner_gid = user->pw_gid;
    }
    if (!no_claim) {
      held.acquire(claim_command, board);
    }

    qshell::coyote_control_io io(device);
    qshell::control_client client(io);
    qshell::service::control_client_service_control control(client);
    qshell::service::coyote_partial_reconfigurator reconfigurator(device);
    qshell::service::decoder_service service(std::move(catalog), control,
                                             reconfigurator,
                                             {board, state_path, reset_state});
    service.start();
    const auto shell_identity = service.shell_identity();
    server.ready = [&]() {
      auto state = service.list();
      std::cout << nlohmann::json{{"ready", true},
                                  {"socket", socket_path},
                                  {"pid", ::getpid()},
                                  {"shell_identity", shell_identity},
                                  {"claimed", !held.token.empty()},
                                  {"slots", state.at("slots")}}
                       .dump()
                << std::endl;
    };
    qshell::service::run_server(service, server, stop_fd);
    std::cerr << "qshelld: stopped\n";
  } catch (const qshell::service::service_error &error) {
    std::cerr << "qshelld: " << error.what() << '\n';
    status = 1;
  } catch (const std::exception &error) {
    std::cerr << "qshelld: " << error.what() << '\n';
    status = 1;
  }
  held.release();
  return status;
}
