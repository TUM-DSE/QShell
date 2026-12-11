#include "qshell/replay_manifest.hpp"

#include <cassert>
#include <functional>
#include <sstream>
#include <stdexcept>

namespace {
std::string row(unsigned endpoint, unsigned region, unsigned context,
                unsigned capability) {
  std::ostringstream out;
  out << endpoint << '\t' << region << "\t10\t11\t" << capability << '\t'
      << context << "\t31\t32\tpayload.hex\texpected.hex\t1024\n";
  return out.str();
}

void must_fail(const std::function<void()> &fn) {
  bool failed = false;
  try {
    fn();
  } catch (const std::runtime_error &) {
    failed = true;
  }
  assert(failed);
}
} // namespace

int main() {
  std::istringstream input("# endpoint region source correction capability "
                           "context syndrome-schema correction-schema input "
                           "expected response-bound\n" +
                           row(21, 2, 103, 3) + row(20, 0, 101, 1) +
                           row(22, 1, 102, 2));
  const auto streams = qshell::parse_replay_manifest(input);
  assert(streams.size() == 3);
  assert(streams[0].region == 0 && streams[1].region == 1 &&
         streams[2].region == 2);
  qshell::validate_replay_regions(streams, true);

  auto sparse = streams;
  sparse.erase(sparse.begin() + 1);
  qshell::validate_replay_regions(sparse, false);
  must_fail([&] { qshell::validate_replay_regions(sparse, true); });

  std::istringstream duplicate(row(20, 0, 101, 1) + row(20, 1, 102, 2));
  must_fail([&] { qshell::parse_replay_manifest(duplicate); });
  std::istringstream bad("20\t0\t10\t11\t1\t101\t31\t32\tx\ty\t4\n");
  must_fail([&] { qshell::parse_replay_manifest(bad); });
}
