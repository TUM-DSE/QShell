#pragma once

#include "qshell/host_os.hpp"

#include <cstdint>
#include <iosfwd>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

namespace qshell::evaluation {

enum class deployment_policy {
  static_full_device,
  generic_first_fit,
  qshell,
  qshell_time_share,
  qshell_fallback,
};

const char *to_string(deployment_policy policy) noexcept;

struct explicit_trace_event {
  std::string event_id;
  std::string sample_id;
  std::uint32_t round_id = 0;
  std::uint64_t arrival_ns = 0;
  std::uint64_t deadline_ns = 0;
};

struct context_trace {
  os::decoder_request request;
  std::string patch_id;
  std::uint64_t request_time_ns = 0;
  std::vector<std::uint64_t> syndrome_arrivals_ns;
  std::vector<explicit_trace_event> explicit_events;
  std::vector<std::uint32_t> fallback_trigger_rounds;
  bool fallback_on_predicted_miss = false;
  std::vector<std::uint32_t> primary_failure_rounds;
};

struct scenario {
  std::uint32_t format = 1;
  std::string name;
  std::optional<std::string> trace_id;
  deployment_policy policy = deployment_policy::qshell;
  os::fleet_snapshot fleet;
  std::uint32_t static_queue_records = 0;
  std::vector<context_trace> contexts;
};

struct backlog_sample {
  std::uint64_t time_ns = 0;
  std::uint64_t queued_rounds = 0;
};

struct trace_event_result {
  std::string event_id;
  std::string sample_id;
  std::string patch_id;
  std::uint32_t context_id = 0;
  std::uint32_t round_id = 0;
  std::uint64_t arrival_ns = 0;
  std::uint64_t deadline_ns = 0;
  std::string status;
  std::optional<std::uint64_t> completion_ns;
  std::optional<std::uint64_t> latency_ns;
  bool deadline_missed = false;
  std::string rejection_reason;
};

struct simulation_result {
  std::string scenario_name;
  std::optional<std::string> trace_id;
  deployment_policy policy = deployment_policy::qshell;
  std::uint64_t requests = 0;
  std::uint64_t requests_admitted = 0;
  std::uint64_t requests_rejected = 0;
  std::uint64_t rounds_offered = 0;
  std::uint64_t rounds_completed = 0;
  std::uint64_t rounds_rejected = 0;
  std::uint64_t deadline_misses = 0;
  std::uint64_t completed_deadline_misses = 0;
  std::uint64_t fallback_activations = 0;
  std::uint64_t maximum_backlog = 0;
  std::uint64_t mean_latency_ns = 0;
  std::uint64_t p99_latency_ns = 0;
  std::vector<std::uint64_t> latencies_ns;
  std::vector<backlog_sample> backlog;
  std::vector<std::string> request_rejections;
  std::vector<trace_event_result> events;
};

class simulation_error : public std::runtime_error {
public:
  using std::runtime_error::runtime_error;
};

class simulator {
public:
  simulation_result run(const scenario &input) const;
};

scenario load_scenario(const std::string &path);
void write_result_json(const simulation_result &result, std::ostream &output);

} // namespace qshell::evaluation
