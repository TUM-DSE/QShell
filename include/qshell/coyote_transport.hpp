#pragma once

#include <chrono>
#include <cstddef>
#include <cstdint>
#include <vector>

#include <coyote/cThread.hpp>

namespace qshell {

class coyote_transport {
public:
  explicit coyote_transport(std::int32_t vfpga_id = 0,
                            std::uint32_t device = 0);

  std::vector<std::uint8_t> roundtrip(
      const std::vector<std::uint8_t> &tx_bytes, std::size_t rx_window_bytes,
      std::chrono::milliseconds timeout,
      std::chrono::microseconds poll_interval = std::chrono::microseconds(50));

  // Issue one transfer per record back to back, then wait for all of them.
  // Each record keeps its own framing (Coyote marks only a transfer's end).
  std::vector<std::vector<std::uint8_t>>
  roundtrip_many(const std::vector<std::vector<std::uint8_t>> &tx_records,
                 std::size_t rx_window_bytes, std::chrono::milliseconds timeout,
                 std::chrono::microseconds poll_interval);

  // Post one host receive per entry of rx_lengths, then send every record,
  // and wait for all of them. Receives and records need not pair up: a host
  // receive is filled by length, so its bytes may span several records.
  std::vector<std::vector<std::uint8_t>>
  exchange(const std::vector<std::vector<std::uint8_t>> &tx_records,
           const std::vector<std::size_t> &rx_lengths,
           std::chrono::milliseconds timeout);

  // Host -> FPGA only: one read transfer per record, no receive posted.
  // Returns after every read completed.
  void send_many(const std::vector<std::vector<std::uint8_t>> &tx_records,
                 std::chrono::milliseconds timeout);

  // Aggregate aligned response records on Coyote's QShell host-output channel.
  std::vector<std::uint8_t> roundtrip_packed_many(
      const std::vector<std::vector<std::uint8_t>> &tx_records,
      const std::vector<std::uint8_t> &rx_initial_contents,
      std::chrono::milliseconds timeout,
      std::chrono::microseconds poll_interval);

private:
  coyote::cThread thread_;
  std::vector<std::uint8_t *> batch_src_;
  std::vector<std::uint8_t *> batch_dst_;
  std::size_t batch_capacity_ = 0;
  // exchange() buffers, reused across calls; each holds exchange_capacity_.
  std::vector<std::uint8_t *> exchange_src_;
  std::vector<std::uint8_t *> exchange_dst_;
  std::size_t exchange_capacity_ = 0;
  std::uint8_t *src_mem_;
  std::uint8_t *dst_mem_;
  std::size_t capacity_;

  void ensure_capacity(std::size_t bytes);
};

} // namespace qshell
