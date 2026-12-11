#include "qshell/coyote_transport.hpp"

#include <algorithm>
#include <cstring>
#include <limits>
#include <stdexcept>
#include <thread>
#include <unistd.h>

namespace qshell {

coyote_transport::coyote_transport(std::int32_t vfpga_id, std::uint32_t device)
    : thread_(vfpga_id, getpid(), device), src_mem_(nullptr), dst_mem_(nullptr),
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
                            std::chrono::milliseconds timeout,
                            std::chrono::microseconds poll_interval) {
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
    if (poll_interval.count() > 0) {
      std::this_thread::sleep_for(poll_interval);
    }
  }

  return std::vector<std::uint8_t>(dst_mem_, dst_mem_ + rx_window_bytes);
}

std::vector<std::vector<std::uint8_t>> coyote_transport::roundtrip_many(
    const std::vector<std::vector<std::uint8_t>> &tx_records,
    std::size_t rx_window_bytes, std::chrono::milliseconds timeout,
    std::chrono::microseconds poll_interval) {
  return roundtrip_many(
      tx_records, std::vector<std::size_t>(tx_records.size(), rx_window_bytes),
      std::vector<std::uint32_t>(tx_records.size(), 0), timeout, poll_interval);
}

std::vector<std::vector<std::uint8_t>> coyote_transport::roundtrip_many(
    const std::vector<std::vector<std::uint8_t>> &tx_records,
    const std::vector<std::size_t> &rx_window_bytes,
    const std::vector<std::uint32_t> &rx_destinations,
    std::chrono::milliseconds timeout,
    std::chrono::microseconds poll_interval) {
  return roundtrip_many(tx_records, rx_window_bytes, rx_destinations, {},
                        timeout, poll_interval);
}

std::vector<std::vector<std::uint8_t>> coyote_transport::roundtrip_many(
    const std::vector<std::vector<std::uint8_t>> &tx_records,
    const std::vector<std::size_t> &rx_window_bytes,
    const std::vector<std::uint32_t> &rx_destinations,
    const std::vector<std::vector<std::uint8_t>> &rx_initial_contents,
    std::chrono::milliseconds timeout,
    std::chrono::microseconds poll_interval) {
  if (tx_records.empty() || rx_window_bytes.size() != tx_records.size() ||
      rx_destinations.size() != tx_records.size() ||
      (!rx_initial_contents.empty() &&
       rx_initial_contents.size() != tx_records.size())) {
    throw std::runtime_error("invalid batched transfer geometry");
  }
  std::size_t largest = 0;
  for (std::size_t i = 0; i < tx_records.size(); ++i) {
    const auto &tx = tx_records[i];
    if (tx.empty() || tx.size() > std::numeric_limits<std::uint32_t>::max() ||
        rx_window_bytes[i] == 0 ||
        rx_window_bytes[i] > std::numeric_limits<std::uint32_t>::max() ||
        rx_destinations[i] >= 4 ||
        (!rx_initial_contents.empty() &&
         rx_initial_contents[i].size() != rx_window_bytes[i])) {
      throw std::runtime_error("invalid batched TX/RX descriptor");
    }
    largest = std::max(largest, std::max(tx.size(), rx_window_bytes[i]));
  }
  if (batch_src_.size() < tx_records.size() || batch_capacity_ < largest) {
    const auto bytes = static_cast<std::uint32_t>(largest);
    batch_src_.clear();
    batch_dst_.clear();
    for (std::size_t i = 0; i < tx_records.size(); ++i) {
      batch_src_.push_back(reinterpret_cast<std::uint8_t *>(
          thread_.getMem({coyote::CoyoteAllocType::HPF, bytes})));
      batch_dst_.push_back(reinterpret_cast<std::uint8_t *>(
          thread_.getMem({coyote::CoyoteAllocType::HPF, bytes})));
      if (!batch_src_.back() || !batch_dst_.back()) {
        throw std::runtime_error("Failed to allocate Coyote buffers");
      }
    }
    batch_capacity_ = largest;
  }
  for (std::size_t i = 0; i < tx_records.size(); ++i) {
    std::memcpy(batch_src_[i], tx_records[i].data(), tx_records[i].size());
    std::memset(batch_dst_[i], 0xa5, rx_window_bytes[i]);
    if (!rx_initial_contents.empty()) {
      std::memcpy(batch_dst_[i], rx_initial_contents[i].data(),
                  rx_initial_contents[i].size());
    }
  }
  thread_.clearCompleted();
  for (std::size_t i = 0; i < tx_records.size(); ++i) {
    coyote::localSg src_sg = {
        .addr = batch_src_[i],
        .len = static_cast<std::uint32_t>(tx_records[i].size()),
        .stream = 1};
    coyote::localSg dst_sg = {
        .addr = batch_dst_[i],
        .len = static_cast<std::uint32_t>(rx_window_bytes[i]),
        .stream = 1,
        .dest = rx_destinations[i]};
    thread_.invoke(coyote::CoyoteOper::LOCAL_TRANSFER, src_sg, dst_sg);
  }
  const auto expected = static_cast<int>(tx_records.size());
  const auto t0 = std::chrono::steady_clock::now();
  while (thread_.checkCompleted(coyote::CoyoteOper::LOCAL_TRANSFER) <
         expected) {
    if (std::chrono::steady_clock::now() - t0 > timeout) {
      throw std::runtime_error(
          "Timed out waiting for LOCAL_TRANSFER completion");
    }
    if (poll_interval.count() > 0) {
      std::this_thread::sleep_for(poll_interval);
    }
  }
  std::vector<std::vector<std::uint8_t>> rx;
  for (std::size_t i = 0; i < tx_records.size(); ++i) {
    rx.emplace_back(batch_dst_[i], batch_dst_[i] + rx_window_bytes[i]);
  }
  return rx;
}

} // namespace qshell
