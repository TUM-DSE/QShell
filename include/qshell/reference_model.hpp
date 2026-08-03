#pragma once

#include "qshell/abi.hpp"

#include <cstdint>
#include <deque>
#include <map>
#include <optional>
#include <vector>

namespace qshell::model {

enum class queue_policy { exclusive, bounded };

inline constexpr std::size_t shared_scheduler_latency_cycles = 2;
inline constexpr std::size_t exclusive_scheduler_latency_cycles = 0;

struct service_state {
  std::uint32_t endpoint_id = 0;
  std::size_t queue_limit_records = 1;
  bool available = true;
  bool quarantined = false;
  queue_policy policy = queue_policy::exclusive;
  std::size_t max_streams = 1;
  std::size_t max_record_beats = 1;
  std::size_t service_interval_cycles = 1;
};

std::uint64_t queue_delay_cycles(std::size_t admitted_streams,
                                 std::size_t records_per_stream,
                                 std::size_t max_record_beats,
                                 std::size_t service_interval_cycles,
                                 std::size_t scheduler_latency_cycles);

struct route_install {
  std::uint32_t capability_id = 0;
  std::uint32_t context_id = 0;
  std::uint32_t source_endpoint_id = 0;
  std::uint32_t decoder_endpoint_id = 0;
  std::uint32_t correction_endpoint_id = 0;
  std::uint32_t syndrome_schema_id = 0;
  std::uint32_t correction_schema_id = 0;
  std::uint32_t initial_round_id = 0;
  std::uint32_t initial_route_version = 1;
  std::uint32_t output_window_rounds = 0;
  std::uint32_t queue_limit_records = 1;
};

struct failure {
  abi_v2::error_code code = abi_v2::error_code::malformed_record;
  abi_v2::error_scope scope = abi_v2::error_scope::drop_record;
  std::uint64_t observed = 0;
  std::uint64_t expected = 0;
};

struct dispatch_result {
  bool accepted = false;
  abi_v2::record forwarded;
  failure error;
};

struct counters {
  std::uint64_t ingress_accepted = 0;
  std::uint64_t ingress_rejected = 0;
  std::uint64_t corrections_accepted = 0;
  std::uint64_t corrections_rejected = 0;
  std::uint64_t route_commits = 0;
  std::uint64_t queue_overflows = 0;
};

class reference_model {
public:
  bool add_service(const service_state &service, failure *error = nullptr);
  bool set_service_state(std::uint32_t endpoint_id, bool available,
                         bool quarantined, failure *error = nullptr);
  bool install_route(const route_install &route, failure *error = nullptr);
  bool stage_route(std::uint32_t capability_id,
                   std::uint32_t decoder_endpoint_id, failure *error = nullptr);
  bool remove_route(std::uint32_t capability_id, failure *error = nullptr);

  dispatch_result accept_syndrome(const abi_v2::record &input);
  dispatch_result accept_correction(const abi_v2::record &input);
  std::optional<abi_v2::record>
  schedule_next(std::uint32_t decoder_endpoint_id);

  std::optional<std::uint32_t>
  active_endpoint(std::uint32_t capability_id) const;
  std::optional<std::uint32_t>
  active_version(std::uint32_t capability_id) const;
  std::size_t queued_records(std::uint32_t decoder_endpoint_id) const;
  const counters &statistics() const { return counters_; }
  void reset_epoch();

private:
  struct ownership {
    std::uint32_t round_id = 0;
    std::uint32_t route_version = 0;
    std::uint32_t decoder_endpoint_id = 0;
    std::uint32_t expected_correction_sequence = 0;
    bool correction_closed = false;
  };

  struct route_state {
    route_install contract;
    std::uint32_t active_endpoint_id = 0;
    std::uint32_t active_version = 0;
    std::optional<std::uint32_t> pending_endpoint_id;
    std::uint32_t expected_round_id = 0;
    std::uint32_t expected_syndrome_sequence = 0;
    bool round_open = false;
    bool enabled = true;
    ownership open_owner;
    std::deque<ownership> retained;
  };

  dispatch_result reject_syndrome(abi_v2::error_code code,
                                  std::uint64_t observed = 0,
                                  std::uint64_t expected = 0);
  dispatch_result reject_correction(abi_v2::error_code code,
                                    std::uint64_t observed = 0,
                                    std::uint64_t expected = 0);
  static void assign_failure(failure *target, abi_v2::error_code code,
                             abi_v2::error_scope scope,
                             std::uint64_t observed = 0,
                             std::uint64_t expected = 0);

  std::size_t admitted_streams(std::uint32_t endpoint_id,
                               std::uint32_t excluded_capability = 0) const;

  std::map<std::uint32_t, service_state> services_;
  std::map<std::uint32_t, route_state> routes_;
  std::map<std::uint32_t, std::deque<abi_v2::record>> queues_;
  std::map<std::uint32_t, std::uint32_t> scheduler_cursor_;
  counters counters_;
};

} // namespace qshell::model
