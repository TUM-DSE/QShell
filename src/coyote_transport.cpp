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
  if (tx_records.empty() || rx_window_bytes == 0 ||
      rx_window_bytes > std::numeric_limits<std::uint32_t>::max()) {
    throw std::runtime_error("invalid batched transfer geometry");
  }
  std::size_t largest = rx_window_bytes;
  for (const auto &tx : tx_records) {
    if (tx.empty() || tx.size() > std::numeric_limits<std::uint32_t>::max()) {
      throw std::runtime_error("invalid batched TX record");
    }
    largest = std::max(largest, tx.size());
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
    std::memset(batch_dst_[i], 0, rx_window_bytes);
  }
  thread_.clearCompleted();
  for (std::size_t i = 0; i < tx_records.size(); ++i) {
    coyote::localSg src_sg = {
        .addr = batch_src_[i],
        .len = static_cast<std::uint32_t>(tx_records[i].size()),
        .stream = 1};
    coyote::localSg dst_sg = {.addr = batch_dst_[i],
                              .len =
                                  static_cast<std::uint32_t>(rx_window_bytes),
                              .stream = 1};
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
    rx.emplace_back(batch_dst_[i], batch_dst_[i] + rx_window_bytes);
  }
  return rx;
}

std::vector<std::vector<std::uint8_t>> coyote_transport::exchange(
    const std::vector<std::vector<std::uint8_t>> &tx_records,
    const std::vector<std::size_t> &rx_lengths,
    std::chrono::milliseconds timeout) {
  if (tx_records.empty() || rx_lengths.empty()) {
    throw std::runtime_error("invalid exchange geometry");
  }
  std::size_t largest = 0;
  for (const auto length : rx_lengths) {
    if (length == 0 || length > std::numeric_limits<std::uint32_t>::max()) {
      throw std::runtime_error("invalid receive length");
    }
    largest = std::max(largest, length);
  }
  for (const auto &tx : tx_records) {
    if (tx.empty() || tx.size() > std::numeric_limits<std::uint32_t>::max()) {
      throw std::runtime_error("invalid TX record");
    }
    largest = std::max(largest, tx.size());
  }
  // Buffers are allocated once and reused, so a long run of exchanges does
  // not cycle huge pages through the allocator.
  if (exchange_capacity_ < largest) {
    for (auto *buffer : exchange_src_) {
      thread_.freeMem(buffer);
    }
    for (auto *buffer : exchange_dst_) {
      thread_.freeMem(buffer);
    }
    exchange_src_.clear();
    exchange_dst_.clear();
    exchange_capacity_ = largest;
  }
  const auto bytes = static_cast<std::uint32_t>(exchange_capacity_);
  auto grow = [&](std::vector<std::uint8_t *> &buffers, std::size_t count) {
    while (buffers.size() < count) {
      buffers.push_back(reinterpret_cast<std::uint8_t *>(
          thread_.getMem({coyote::CoyoteAllocType::HPF, bytes})));
      if (!buffers.back()) {
        buffers.pop_back();
        throw std::runtime_error("Failed to allocate Coyote buffers");
      }
    }
  };
  grow(exchange_dst_, rx_lengths.size());
  grow(exchange_src_, tx_records.size());
  for (std::size_t i = 0; i < rx_lengths.size(); ++i) {
    std::memset(exchange_dst_[i], 0, rx_lengths[i]);
  }
  for (std::size_t i = 0; i < tx_records.size(); ++i) {
    std::memcpy(exchange_src_[i], tx_records[i].data(), tx_records[i].size());
  }
  thread_.clearCompleted();
  for (std::size_t i = 0; i < rx_lengths.size(); ++i) {
    coyote::localSg sg = {.addr = exchange_dst_[i],
                          .len = static_cast<std::uint32_t>(rx_lengths[i]),
                          .stream = 1,
                          .dest = 0};
    thread_.invoke(coyote::CoyoteOper::LOCAL_WRITE, sg);
  }
  for (std::size_t i = 0; i < tx_records.size(); ++i) {
    coyote::localSg sg = {.addr = exchange_src_[i],
                          .len =
                              static_cast<std::uint32_t>(tx_records[i].size()),
                          .stream = 1,
                          .dest = 0};
    thread_.invoke(coyote::CoyoteOper::LOCAL_READ, sg);
  }
  const auto t0 = std::chrono::steady_clock::now();
  while (thread_.checkCompleted(coyote::CoyoteOper::LOCAL_READ) <
             static_cast<int>(tx_records.size()) ||
         thread_.checkCompleted(coyote::CoyoteOper::LOCAL_WRITE) <
             static_cast<int>(rx_lengths.size())) {
    if (std::chrono::steady_clock::now() - t0 > timeout) {
      // The buffers may still be DMA targets: drop them without freeing,
      // so a later exchange allocates fresh ones.
      exchange_src_.clear();
      exchange_dst_.clear();
      exchange_capacity_ = 0;
      throw std::runtime_error("Timed out waiting for the exchange");
    }
  }
  std::vector<std::vector<std::uint8_t>> rx;
  for (std::size_t i = 0; i < rx_lengths.size(); ++i) {
    rx.emplace_back(exchange_dst_[i], exchange_dst_[i] + rx_lengths[i]);
  }
  return rx;
}

void coyote_transport::send_many(
    const std::vector<std::vector<std::uint8_t>> &tx_records,
    std::chrono::milliseconds timeout) {
  if (tx_records.empty()) {
    return;
  }
  std::size_t largest = 0;
  for (const auto &tx : tx_records) {
    if (tx.empty() || tx.size() > std::numeric_limits<std::uint32_t>::max()) {
      throw std::runtime_error("invalid TX record");
    }
    largest = std::max(largest, tx.size());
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
  thread_.clearCompleted();
  for (std::size_t i = 0; i < tx_records.size(); ++i) {
    std::memcpy(batch_src_[i], tx_records[i].data(), tx_records[i].size());
    coyote::localSg tx_sg = {
        .addr = batch_src_[i],
        .len = static_cast<std::uint32_t>(tx_records[i].size()),
        .stream = 1,
        .dest = 0};
    thread_.invoke(coyote::CoyoteOper::LOCAL_READ, tx_sg);
  }
  const auto expected = static_cast<int>(tx_records.size());
  const auto start = std::chrono::steady_clock::now();
  while (thread_.checkCompleted(coyote::CoyoteOper::LOCAL_READ) < expected) {
    if (std::chrono::steady_clock::now() - start > timeout) {
      throw std::runtime_error("Timed out waiting for LOCAL_READ completion");
    }
  }
}

void coyote_transport::stream_open(std::size_t ring_beats) {
  constexpr std::size_t beat_bytes = 64;
  if (ring_beats == 0 || ring_beats * beat_bytes > (1u << 20)) {
    throw std::runtime_error("invalid receive ring size");
  }
  ring_ = reinterpret_cast<std::uint8_t *>(
      thread_.getMem({coyote::CoyoteAllocType::HPF,
                      static_cast<std::uint32_t>(ring_beats * beat_bytes)}));
  if (!ring_) {
    throw std::runtime_error("Failed to allocate the receive ring");
  }
  ring_beats_ = ring_beats;
  beats_posted_ = beats_taken_ = sends_posted_ = 0;
  thread_.clearCompleted();
}

void coyote_transport::post_beat() {
  constexpr std::size_t beat_bytes = 64;
  if (ring_ == nullptr || beats_outstanding() >= ring_beats_) {
    throw std::runtime_error("receive ring is full or not open");
  }
  auto *slot = ring_ + (beats_posted_ % ring_beats_) * beat_bytes;
  std::memset(slot, 0, beat_bytes);
  coyote::localSg sg = {.addr = slot,
                        .len = static_cast<std::uint32_t>(beat_bytes),
                        .stream = 1,
                        .dest = 0};
  thread_.invoke(coyote::CoyoteOper::LOCAL_WRITE, sg);
  ++beats_posted_;
}

std::vector<std::uint8_t>
coyote_transport::next_beat(std::chrono::milliseconds timeout,
                            std::chrono::microseconds poll_interval) {
  constexpr std::size_t beat_bytes = 64;
  if (beats_outstanding() == 0) {
    throw std::runtime_error("no receive is outstanding");
  }
  const auto start = std::chrono::steady_clock::now();
  while (static_cast<std::uint64_t>(static_cast<std::uint32_t>(
             thread_.checkCompleted(coyote::CoyoteOper::LOCAL_WRITE))) <=
         (beats_taken_ & 0xffffffffu)) {
    if (std::chrono::steady_clock::now() - start > timeout) {
      throw std::runtime_error(
          "Timed out waiting for a LOCAL_WRITE completion");
    }
    if (poll_interval.count() > 0) {
      std::this_thread::sleep_for(poll_interval);
    }
  }
  const auto *slot = ring_ + (beats_taken_ % ring_beats_) * beat_bytes;
  ++beats_taken_;
  return {slot, slot + beat_bytes};
}

void coyote_transport::send_many(
    const std::vector<std::vector<std::uint8_t>> &tx_records) {
  if (tx_records.empty()) {
    throw std::runtime_error("no records to send");
  }
  std::size_t largest = 0;
  for (const auto &tx : tx_records) {
    if (tx.empty() || tx.size() > std::numeric_limits<std::uint32_t>::max()) {
      throw std::runtime_error("invalid TX record");
    }
    largest = std::max(largest, tx.size());
  }
  if (static_cast<std::uint64_t>(static_cast<std::uint32_t>(
          thread_.checkCompleted(coyote::CoyoteOper::LOCAL_READ))) !=
      (sends_posted_ & 0xffffffffu)) {
    throw std::runtime_error("previous sends are still in flight");
  }
  if (batch_src_.size() < tx_records.size() || batch_capacity_ < largest) {
    const auto bytes = static_cast<std::uint32_t>(largest);
    batch_src_.clear();
    batch_dst_.clear();
    for (std::size_t i = 0; i < tx_records.size(); ++i) {
      batch_src_.push_back(reinterpret_cast<std::uint8_t *>(
          thread_.getMem({coyote::CoyoteAllocType::HPF, bytes})));
      batch_dst_.push_back(nullptr);
      if (!batch_src_.back()) {
        throw std::runtime_error("Failed to allocate Coyote buffers");
      }
    }
    batch_capacity_ = largest;
  }
  for (std::size_t i = 0; i < tx_records.size(); ++i) {
    std::memcpy(batch_src_[i], tx_records[i].data(), tx_records[i].size());
    coyote::localSg sg = {.addr = batch_src_[i],
                          .len =
                              static_cast<std::uint32_t>(tx_records[i].size()),
                          .stream = 1,
                          .dest = 0};
    thread_.invoke(coyote::CoyoteOper::LOCAL_READ, sg);
    ++sends_posted_;
  }
}

void coyote_transport::wait_sent(std::chrono::milliseconds timeout,
                                 std::chrono::microseconds poll_interval) {
  const auto start = std::chrono::steady_clock::now();
  while (static_cast<std::uint64_t>(static_cast<std::uint32_t>(
             thread_.checkCompleted(coyote::CoyoteOper::LOCAL_READ))) !=
         (sends_posted_ & 0xffffffffu)) {
    if (std::chrono::steady_clock::now() - start > timeout) {
      throw std::runtime_error("Timed out waiting for LOCAL_READ completions");
    }
    if (poll_interval.count() > 0) {
      std::this_thread::sleep_for(poll_interval);
    }
  }
}

std::vector<std::uint8_t> coyote_transport::roundtrip_packed_many(
    const std::vector<std::vector<std::uint8_t>> &tx_records,
    const std::vector<std::uint8_t> &rx_initial_contents,
    std::chrono::milliseconds timeout,
    std::chrono::microseconds poll_interval) {
  constexpr std::size_t beat_bytes = 64;
  constexpr std::size_t max_transfer_bytes = 128u * 1024u * 1024u;
  if (tx_records.empty() || rx_initial_contents.empty() ||
      rx_initial_contents.size() % beat_bytes != 0 ||
      rx_initial_contents.size() > max_transfer_bytes ||
      rx_initial_contents.size() > std::numeric_limits<std::uint32_t>::max()) {
    throw std::runtime_error("invalid packed host-return descriptor geometry");
  }
  std::size_t largest_tx = 0;
  for (const auto &tx : tx_records) {
    if (tx.empty() || tx.size() > max_transfer_bytes ||
        tx.size() > std::numeric_limits<std::uint32_t>::max()) {
      throw std::runtime_error("invalid packed replay TX record");
    }
    largest_tx = std::max(largest_tx, tx.size());
  }
  if (batch_src_.size() < tx_records.size() || batch_capacity_ < largest_tx) {
    const auto bytes = static_cast<std::uint32_t>(largest_tx);
    batch_src_.clear();
    batch_dst_.clear();
    for (std::size_t i = 0; i < tx_records.size(); ++i) {
      batch_src_.push_back(reinterpret_cast<std::uint8_t *>(
          thread_.getMem({coyote::CoyoteAllocType::HPF, bytes})));
      if (!batch_src_.back()) {
        throw std::runtime_error("Failed to allocate packed replay TX buffer");
      }
    }
    batch_capacity_ = largest_tx;
  }
  ensure_capacity(rx_initial_contents.size());
  for (std::size_t i = 0; i < tx_records.size(); ++i) {
    std::memcpy(batch_src_[i], tx_records[i].data(), tx_records[i].size());
  }
  std::memcpy(dst_mem_, rx_initial_contents.data(), rx_initial_contents.size());

  thread_.clearCompleted();
  coyote::localSg rx_sg = {
      .addr = dst_mem_,
      .len = static_cast<std::uint32_t>(rx_initial_contents.size()),
      .stream = 1,
      .dest = 0};
  // The aggregate destination-0 RX descriptor is live before any TX request
  // can cause a service response on the QShell host-output channel.
  thread_.invoke(coyote::CoyoteOper::LOCAL_WRITE, rx_sg);
  for (std::size_t i = 0; i < tx_records.size(); ++i) {
    coyote::localSg tx_sg = {
        .addr = batch_src_[i],
        .len = static_cast<std::uint32_t>(tx_records[i].size()),
        .stream = 1,
        .dest = 0};
    thread_.invoke(coyote::CoyoteOper::LOCAL_READ, tx_sg);
  }

  const auto expected_reads = static_cast<std::uint32_t>(tx_records.size());
  const auto start = std::chrono::steady_clock::now();
  while (thread_.checkCompleted(coyote::CoyoteOper::LOCAL_READ) <
             expected_reads ||
         thread_.checkCompleted(coyote::CoyoteOper::LOCAL_WRITE) < 1) {
    if (std::chrono::steady_clock::now() - start > timeout) {
      throw std::runtime_error(
          "Timed out waiting for packed host-return batch completions (reads " +
          std::to_string(
              thread_.checkCompleted(coyote::CoyoteOper::LOCAL_READ)) +
          "/" + std::to_string(expected_reads) + ", write " +
          std::to_string(
              thread_.checkCompleted(coyote::CoyoteOper::LOCAL_WRITE)) +
          "/1)");
    }
    if (poll_interval.count() > 0) {
      std::this_thread::sleep_for(poll_interval);
    }
  }
  if (thread_.checkCompleted(coyote::CoyoteOper::LOCAL_READ) !=
          expected_reads ||
      thread_.checkCompleted(coyote::CoyoteOper::LOCAL_WRITE) != 1) {
    throw std::runtime_error("unexpected packed replay DMA completion count");
  }
  return {dst_mem_, dst_mem_ + rx_initial_contents.size()};
}

} // namespace qshell
