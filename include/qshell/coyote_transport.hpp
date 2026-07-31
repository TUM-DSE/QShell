#pragma once

#include <chrono>
#include <cstddef>
#include <cstdint>
#include <vector>

#include <coyote/cThread.hpp>

namespace qshell {

class coyote_transport {
public:
  explicit coyote_transport(std::int32_t vfpga_id = 0);

  std::vector<std::uint8_t> roundtrip(const std::vector<std::uint8_t> &tx_bytes,
                                      std::size_t rx_window_bytes,
                                      std::chrono::milliseconds timeout);

private:
  coyote::cThread thread_;
  std::uint8_t *src_mem_;
  std::uint8_t *dst_mem_;
  std::size_t capacity_;

  void ensure_capacity(std::size_t bytes);
};

} // namespace qshell
