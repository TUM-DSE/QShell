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
  assert(streams[0].region == 2 && streams[1].region == 0 &&
         streams[2].region == 1);
  qshell::validate_replay_regions(streams, true);

  auto sparse = streams;
  sparse.erase(sparse.begin() + 1);
  qshell::validate_replay_regions(sparse, false);
  must_fail([&] { qshell::validate_replay_regions(sparse, true); });
  std::istringstream high_region(row(30, 9, 109, 9));
  const auto sparse_high = qshell::parse_replay_manifest(high_region);
  qshell::validate_replay_regions(sparse_high, false);
  must_fail([&] { qshell::validate_replay_regions(sparse_high, true); });

  std::istringstream same_endpoint(row(20, 0, 101, 1) + row(20, 0, 102, 2));
  const auto endpoint_contexts = qshell::parse_replay_manifest(same_endpoint);
  assert(endpoint_contexts.size() == 2 && endpoint_contexts[0].context == 101 &&
         endpoint_contexts[1].context == 102);
  std::istringstream endpoint_rebound(row(20, 0, 101, 1) + row(20, 1, 102, 2));
  must_fail([&] { qshell::parse_replay_manifest(endpoint_rebound); });
  std::istringstream region_reused(row(20, 0, 101, 1) + row(21, 0, 102, 2));
  must_fail([&] { qshell::parse_replay_manifest(region_reused); });
  std::istringstream bad("20\t0\t10\t11\t1\t101\t31\t32\tx\ty\t4\n");
  must_fail([&] { qshell::parse_replay_manifest(bad); });
}
