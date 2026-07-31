#include "qshell/coyote_transport.hpp"

#include <algorithm>
#include <cstring>
#include <limits>
#include <stdexcept>
#include <thread>
#include <unistd.h>

namespace qshell {

coyote_transport::coyote_transport(std::int32_t vfpga_id)
    : thread_(vfpga_id, getpid()), src_mem_(nullptr), dst_mem_(nullptr),
      capacity_(0) {}

void coyote_transport::ensure_capacity(std::size_t bytes) {
  if (bytes <= capacity_) {
    return;
  }

  if (bytes > std::numeric_limits<std::uint32_t>::max()) {
    throw std::runtime_error(
        "Requested Coyote buffer exceeds allocation size limit");
  }

  const auto alloc_bytes = static_cast<std::uint32_t>(bytes);
  src_mem_ = reinterpret_cast<std::uint8_t *>(
      thread_.getMem({coyote::CoyoteAllocType::HPF, alloc_bytes}));
  dst_mem_ = reinterpret_cast<std::uint8_t *>(
      thread_.getMem({coyote::CoyoteAllocType::HPF, alloc_bytes}));

  if (!src_mem_ || !dst_mem_) {
    throw std::runtime_error("Failed to allocate Coyote buffers");
  }

  capacity_ = bytes;
}

std::vector<std::uint8_t>
coyote_transport::roundtrip(const std::vector<std::uint8_t> &tx_bytes,
                            std::size_t rx_window_bytes,
                            std::chrono::milliseconds timeout) {
  if (tx_bytes.empty()) {
    throw std::runtime_error("TX payload must not be empty");
  }
  if (rx_window_bytes == 0) {
    throw std::runtime_error("RX window must be greater than zero");
  }
  if (tx_bytes.size() > std::numeric_limits<std::uint32_t>::max() ||
      rx_window_bytes > std::numeric_limits<std::uint32_t>::max()) {
    throw std::runtime_error(
        "Transfer exceeds Coyote LOCAL_TRANSFER size limit");
  }

  const std::size_t alloc_len = std::max(tx_bytes.size(), rx_window_bytes);
  ensure_capacity(alloc_len);

  std::memset(src_mem_, 0, tx_bytes.size());
  std::memset(dst_mem_, 0, rx_window_bytes);
  std::memcpy(src_mem_, tx_bytes.data(), tx_bytes.size());

  coyote::localSg src_sg = {.addr = src_mem_,
                            .len = static_cast<std::uint32_t>(tx_bytes.size()),
                            .stream = 1};
  coyote::localSg dst_sg = {.addr = dst_mem_,
                            .len = static_cast<std::uint32_t>(rx_window_bytes),
                            .stream = 1};

  thread_.clearCompleted();
  thread_.invoke(coyote::CoyoteOper::LOCAL_TRANSFER, src_sg, dst_sg);

  const auto t0 = std::chrono::steady_clock::now();
  while (thread_.checkCompleted(coyote::CoyoteOper::LOCAL_TRANSFER) != 1) {
    if (std::chrono::steady_clock::now() - t0 > timeout) {
      throw std::runtime_error(
          "Timed out waiting for LOCAL_TRANSFER completion");
    }
    std::this_thread::sleep_for(std::chrono::microseconds(50));
  }

  return std::vector<std::uint8_t>(dst_mem_, dst_mem_ + rx_window_bytes);
}

} // namespace qshell
