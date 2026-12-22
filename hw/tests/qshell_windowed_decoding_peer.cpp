// DPI link between the windowed-decoding testbench and an external peer
// process that produces syndrome windows and runs the software decoder.
//
// Messages on both pipes are framed as: kind (1 byte), length (u32 LE),
// payload bytes. The peer passes the pipe descriptors in
// QSHELL_PEER_READ_FD and QSHELL_PEER_WRITE_FD.

#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <unistd.h>
#include <vector>

namespace {

int read_fd = -1;
int write_fd = -1;
std::vector<std::uint8_t> outgoing;
std::uint8_t outgoing_kind = 0;
std::vector<std::uint8_t> incoming;
std::uint8_t incoming_kind = 0;

[[noreturn]] void fail(const char *what) {
  std::fprintf(stderr, "qshell peer link: %s (%s)\n", what,
               std::strerror(errno));
  std::exit(2);
}

void open_link() {
  if (read_fd >= 0) {
    return;
  }
  const char *read_name = std::getenv("QSHELL_PEER_READ_FD");
  const char *write_name = std::getenv("QSHELL_PEER_WRITE_FD");
  if (read_name == nullptr || write_name == nullptr) {
    errno = EINVAL;
    fail("QSHELL_PEER_READ_FD/QSHELL_PEER_WRITE_FD are not set");
  }
  read_fd = std::atoi(read_name);
  write_fd = std::atoi(write_name);
}

void write_all(const std::uint8_t *data, std::size_t bytes) {
  while (bytes != 0) {
    const auto written = ::write(write_fd, data, bytes);
    if (written <= 0) {
      fail("write");
    }
    data += written;
    bytes -= static_cast<std::size_t>(written);
  }
}

void read_all(std::uint8_t *data, std::size_t bytes) {
  while (bytes != 0) {
    const auto got = ::read(read_fd, data, bytes);
    if (got <= 0) {
      fail("read");
    }
    data += got;
    bytes -= static_cast<std::size_t>(got);
  }
}

} // namespace

extern "C" void peer_begin(int kind) {
  outgoing_kind = static_cast<std::uint8_t>(kind);
  outgoing.clear();
}

extern "C" void peer_put(int value) {
  outgoing.push_back(static_cast<std::uint8_t>(value));
}

// Sends the staged message and blocks for the reply; returns its length.
extern "C" int peer_call() {
  open_link();
  std::uint8_t header[5] = {outgoing_kind};
  const auto length = static_cast<std::uint32_t>(outgoing.size());
  std::memcpy(header + 1, &length, 4);
  write_all(header, sizeof header);
  write_all(outgoing.data(), outgoing.size());
  read_all(header, sizeof header);
  incoming_kind = header[0];
  std::uint32_t reply_length = 0;
  std::memcpy(&reply_length, header + 1, 4);
  incoming.resize(reply_length);
  read_all(incoming.data(), reply_length);
  return static_cast<int>(reply_length);
}

extern "C" int peer_kind() { return incoming_kind; }

extern "C" int peer_get(int index) {
  return index >= 0 && static_cast<std::size_t>(index) < incoming.size()
             ? incoming[static_cast<std::size_t>(index)]
             : 0;
}
