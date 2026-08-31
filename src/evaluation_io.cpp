#include "qshell/evaluation.hpp"

#include <nlohmann/json.hpp>

#include <fstream>
#include <limits>
#include <set>

namespace qshell::evaluation {
namespace {

using json = nlohmann::json;

void require_keys(const json &value,
                  std::initializer_list<const char *> expected,
                  const std::string &path) {
  if (!value.is_object()) {
    throw simulation_error(path + " must be an object");
  }
  std::set<std::string> wanted;
  for (const auto *key : expected) {
    wanted.emplace(key);
  }
  std::set<std::string> actual;
  for (const auto &[key, unused] : value.items()) {
    (void)unused;
    actual.emplace(key);
  }
  if (wanted != actual) {
    throw simulation_error(path + " has missing or unknown fields");
  }
}

template <typename T>
T unsigned_value(const json &value, const std::string &path, T minimum = 0) {
  if (!value.is_number_unsigned()) {
    throw simulation_error(path + " must be an unsigned integer");
  }
  const auto number = value.get<std::uint64_t>();
  if (number < minimum ||
      number > static_cast<std::uint64_t>(std::numeric_limits<T>::max())) {
    throw simulation_error(path + " is out of range");
  }
  return static_cast<T>(number);
}

std::uint64_t checked_multiply(std::uint64_t left, std::uint64_t right,
                               const std::string &path) {
  if (left != 0 && right > std::numeric_limits<std::uint64_t>::max() / left) {
    throw simulation_error(path + " overflows");
  }
  return left * right;
}

std::uint64_t checked_add(std::uint64_t left, std::uint64_t right,
                          const std::string &path) {
  if (right > std::numeric_limits<std::uint64_t>::max() - left) {
    throw simulation_error(path + " overflows");
  }
  return left + right;
}

std::uint32_t checked_product_u32(std::uint32_t left, std::uint32_t right,
                                  const std::string &path) {
  const auto result = checked_multiply(left, right, path);
  if (result > std::numeric_limits<std::uint32_t>::max()) {
    throw simulation_error(path + " is out of range");
  }
  return static_cast<std::uint32_t>(result);
}

std::string string_value(const json &value, const std::string &path) {
  if (!value.is_string() || value.get<std::string>().empty()) {
    throw simulation_error(path + " must be a nonempty string");
  }
  return value.get<std::string>();
}

bool boolean_value(const json &value, const std::string &path) {
  if (!value.is_boolean()) {
    throw simulation_error(path + " must be a boolean");
  }
  return value.get<bool>();
}

deployment_policy parse_policy(const std::string &value) {
  if (value == "static") {
    return deployment_policy::static_full_device;
  }
  if (value == "generic") {
    return deployment_policy::generic_first_fit;
  }
  if (value == "qshell") {
    return deployment_policy::qshell;
  }
  if (value == "qshell-timeshare") {
    return deployment_policy::qshell_time_share;
  }
  if (value == "qshell-fallback") {
    return deployment_policy::qshell_fallback;
  }
  throw simulation_error("policy has an unsupported value");
}

} // namespace

scenario load_scenario(const std::string &path) {
  std::ifstream input(path);
  if (!input) {
    throw simulation_error("failed to open scenario: " + path);
  }
  json root;
  try {
    input >> root;
  } catch (const json::exception &error) {
    throw simulation_error("invalid scenario JSON: " +
                           std::string(error.what()));
  }
  const bool has_fallback_service = root.contains("fallback_service");
  if (has_fallback_service) {
    require_keys(root,
                 {"format", "name", "policy", "platform", "service",
                  "fallback_service", "workload"},
                 "scenario");
  } else {
    require_keys(
        root, {"format", "name", "policy", "platform", "service", "workload"},
        "scenario");
  }
  const auto format =
      unsigned_value<std::uint32_t>(root.at("format"), "format", 1);
  if (format != 1) {
    throw simulation_error("unsupported scenario format");
  }
  const auto name = string_value(root.at("name"), "name");
  const auto policy = parse_policy(string_value(root.at("policy"), "policy"));
  if (policy == deployment_policy::qshell_fallback && !has_fallback_service) {
    throw simulation_error(
        "fallback policy requires fallback_service configuration");
  }

  const auto &platform = root.at("platform");
  require_keys(platform,
               {"target", "slots", "clock_hz", "dispatch_cycles",
                "return_cycles", "peer_ns"},
               "platform");
  const auto target = string_value(platform.at("target"), "platform.target");
  const auto slot_count =
      unsigned_value<std::uint32_t>(platform.at("slots"), "platform.slots", 1);
  if (slot_count > std::numeric_limits<std::uint16_t>::max() ||
      slot_count > std::numeric_limits<std::uint32_t>::max() - 100) {
    throw simulation_error("platform.slots is out of range");
  }
  if (policy == deployment_policy::qshell_fallback && slot_count < 2) {
    throw simulation_error("fallback scenarios require at least two slots");
  }
  const auto clock_hz = unsigned_value<std::uint64_t>(platform.at("clock_hz"),
                                                      "platform.clock_hz", 1);
  const auto dispatch_cycles = unsigned_value<std::uint64_t>(
      platform.at("dispatch_cycles"), "platform.dispatch_cycles");
  const auto return_cycles = unsigned_value<std::uint64_t>(
      platform.at("return_cycles"), "platform.return_cycles");
  const auto peer_ns =
      unsigned_value<std::uint64_t>(platform.at("peer_ns"), "platform.peer_ns");

  const auto &service = root.at("service");
  const bool has_static_queue_records =
      service.contains("static_queue_records");
  const bool has_service_identity =
      service.contains("service_name") || service.contains("code_family") ||
      service.contains("problem_size") || service.contains("decoder_class") ||
      service.contains("quality_class");
  if (has_static_queue_records && has_service_identity) {
    require_keys(service,
                 {"service_name", "code_family", "problem_size",
                  "decoder_class", "quality_class", "decoder_latency_ns",
                  "service_rate_records_per_second", "max_streams",
                  "queue_records", "static_queue_records",
                  "output_window_rounds"},
                 "service");
  } else if (has_static_queue_records) {
    require_keys(service,
                 {"decoder_latency_ns", "service_rate_records_per_second",
                  "max_streams", "queue_records", "static_queue_records",
                  "output_window_rounds"},
                 "service");
  } else if (has_service_identity) {
    require_keys(service,
                 {"service_name", "code_family", "problem_size",
                  "decoder_class", "quality_class", "decoder_latency_ns",
                  "service_rate_records_per_second", "max_streams",
                  "queue_records", "output_window_rounds"},
                 "service");
  } else {
    require_keys(service,
                 {"decoder_latency_ns", "service_rate_records_per_second",
                  "max_streams", "queue_records", "output_window_rounds"},
                 "service");
  }
  const auto service_name =
      has_service_identity
          ? string_value(service.at("service_name"), "service.service_name")
          : "evaluation-decoder";
  const auto code_family =
      has_service_identity
          ? string_value(service.at("code_family"), "service.code_family")
          : "surface";
  const auto problem_size =
      has_service_identity
          ? unsigned_value<std::uint32_t>(service.at("problem_size"),
                                          "service.problem_size", 1)
          : 3;
  const auto decoder_class =
      has_service_identity
          ? string_value(service.at("decoder_class"), "service.decoder_class")
          : "mwpm";
  const auto quality_class =
      has_service_identity
          ? string_value(service.at("quality_class"), "service.quality_class")
          : "exact";
  const auto decoder_latency_ns = unsigned_value<std::uint64_t>(
      service.at("decoder_latency_ns"), "service.decoder_latency_ns", 1);
  const auto service_rate = unsigned_value<std::uint64_t>(
      service.at("service_rate_records_per_second"),
      "service.service_rate_records_per_second", 1);
  const auto maximum_streams = unsigned_value<std::uint32_t>(
      service.at("max_streams"), "service.max_streams", 1);
  const auto queue_records = unsigned_value<std::uint32_t>(
      service.at("queue_records"), "service.queue_records", 1);
  const auto static_queue_records =
      has_static_queue_records
          ? unsigned_value<std::uint32_t>(service.at("static_queue_records"),
                                          "service.static_queue_records", 1)
          : queue_records;
  const auto output_window_rounds = unsigned_value<std::uint32_t>(
      service.at("output_window_rounds"), "service.output_window_rounds");

  std::string fallback_service_name;
  std::string fallback_code_family;
  std::uint32_t fallback_problem_size = 0;
  std::string fallback_decoder_class;
  std::string fallback_quality_class;
  std::uint64_t fallback_decoder_latency_ns = 0;
  std::uint64_t fallback_service_rate = 0;
  std::uint32_t fallback_maximum_streams = 0;
  std::uint32_t fallback_queue_records = 0;
  std::uint32_t fallback_output_window_rounds = 0;
  if (has_fallback_service) {
    const auto &fallback = root.at("fallback_service");
    require_keys(fallback,
                 {"service_name", "code_family", "problem_size",
                  "decoder_class", "quality_class", "decoder_latency_ns",
                  "service_rate_records_per_second", "max_streams",
                  "queue_records", "output_window_rounds"},
                 "fallback_service");
    fallback_service_name = string_value(fallback.at("service_name"),
                                         "fallback_service.service_name");
    fallback_code_family = string_value(fallback.at("code_family"),
                                        "fallback_service.code_family");
    fallback_problem_size = unsigned_value<std::uint32_t>(
        fallback.at("problem_size"), "fallback_service.problem_size", 1);
    fallback_decoder_class = string_value(fallback.at("decoder_class"),
                                          "fallback_service.decoder_class");
    fallback_quality_class = string_value(fallback.at("quality_class"),
                                          "fallback_service.quality_class");
    fallback_decoder_latency_ns =
        unsigned_value<std::uint64_t>(fallback.at("decoder_latency_ns"),
                                      "fallback_service.decoder_latency_ns", 1);
    fallback_service_rate = unsigned_value<std::uint64_t>(
        fallback.at("service_rate_records_per_second"),
        "fallback_service.service_rate_records_per_second", 1);
    fallback_maximum_streams = unsigned_value<std::uint32_t>(
        fallback.at("max_streams"), "fallback_service.max_streams", 1);
    fallback_queue_records = unsigned_value<std::uint32_t>(
        fallback.at("queue_records"), "fallback_service.queue_records", 1);
    fallback_output_window_rounds =
        unsigned_value<std::uint32_t>(fallback.at("output_window_rounds"),
                                      "fallback_service.output_window_rounds");
  }

  const auto &workload = root.at("workload");
  const bool has_fallback_trigger_round =
      workload.contains("fallback_trigger_round");
  const bool has_fallback_on_predicted_miss =
      workload.contains("fallback_on_predicted_miss");
  const bool has_primary_failure_round =
      workload.contains("primary_failure_round");
  std::set<std::string> workload_keys = {"contexts", "rounds_per_context",
                                         "request_spacing_ns",
                                         "round_spacing_ns", "deadline_ns"};
  if (has_fallback_trigger_round) {
    workload_keys.insert("fallback_trigger_round");
  }
  if (has_fallback_on_predicted_miss) {
    workload_keys.insert("fallback_on_predicted_miss");
  }
  if (has_primary_failure_round) {
    workload_keys.insert("primary_failure_round");
  }
  if (!workload.is_object()) {
    throw simulation_error("workload must be an object");
  }
  std::set<std::string> actual_workload_keys;
  for (const auto &[key, unused] : workload.items()) {
    (void)unused;
    actual_workload_keys.insert(key);
  }
  if (actual_workload_keys != workload_keys) {
    throw simulation_error("workload has missing or unknown fields");
  }
  if (has_fallback_service !=
      (has_fallback_trigger_round || has_fallback_on_predicted_miss)) {
    throw simulation_error(
        "fallback_service requires an explicit or predicted-miss trigger");
  }
  const auto context_count = unsigned_value<std::uint32_t>(
      workload.at("contexts"), "workload.contexts", 1);
  const auto rounds = unsigned_value<std::uint32_t>(
      workload.at("rounds_per_context"), "workload.rounds_per_context", 1);
  const auto request_spacing = unsigned_value<std::uint64_t>(
      workload.at("request_spacing_ns"), "workload.request_spacing_ns");
  const auto round_spacing = unsigned_value<std::uint64_t>(
      workload.at("round_spacing_ns"), "workload.round_spacing_ns", 1);
  const auto deadline = unsigned_value<std::uint64_t>(
      workload.at("deadline_ns"), "workload.deadline_ns", 1);
  std::vector<std::uint32_t> fallback_trigger_rounds;
  if (has_fallback_trigger_round) {
    fallback_trigger_rounds.push_back(
        unsigned_value<std::uint32_t>(workload.at("fallback_trigger_round"),
                                      "workload.fallback_trigger_round"));
  }
  const bool fallback_on_predicted_miss =
      has_fallback_on_predicted_miss
          ? boolean_value(workload.at("fallback_on_predicted_miss"),
                          "workload.fallback_on_predicted_miss")
          : false;
  if (has_fallback_on_predicted_miss && !fallback_on_predicted_miss) {
    throw simulation_error(
        "fallback_on_predicted_miss must be true when present");
  }
  std::vector<std::uint32_t> primary_failure_rounds;
  if (has_primary_failure_round) {
    primary_failure_rounds.push_back(
        unsigned_value<std::uint32_t>(workload.at("primary_failure_round"),
                                      "workload.primary_failure_round"));
  }

  const auto capacity_streams =
      std::max(maximum_streams, fallback_maximum_streams);
  const auto capacity_queue_records =
      std::max(queue_records, fallback_queue_records);

  scenario result;
  result.name = name;
  result.policy = policy;
  result.static_queue_records = static_queue_records;
  result.fleet.shell = {
      "fpga-0",
      target,
      "evaluation-shell",
      true,
      clock_hz,
      dispatch_cycles,
      return_cycles,
      checked_product_u32(slot_count, capacity_streams, "route capacity"),
      checked_product_u32(capacity_queue_records, capacity_streams,
                          "queue capacity"),
      1};
  result.fleet.endpoints = {
      {10, true, false, true, peer_ns, {0x10001}, {}},
      {11, false, true, true, 0, {}, {0x30001}},
  };

  os::decoder_contract artifact;
  artifact.artifact_id = service_name;
  artifact.source_revision = "scenario";
  artifact.shell_compatibility_id = "evaluation-shell";
  artifact.service_name = service_name;
  artifact.service_family = "evaluation";
  artifact.quality_class = quality_class;
  artifact.code_family = code_family;
  artifact.problem_sizes = {problem_size};
  artifact.decoder_class = decoder_class;
  artifact.targets = {target};
  artifact.slot_classes = {"evaluation-slot"};
  artifact.resources = {1, 1, 0, 0, 0};
  artifact.syndrome = {0x10001, "evaluation-syndrome", 16, true};
  artifact.correction = {0x30001, "evaluation-correction", 16, true};
  artifact.contexts = {maximum_streams > 1 ? os::context_kind::banked
                                           : os::context_kind::single,
                       maximum_streams, true};
  artifact.queue = {maximum_streams > 1 ? os::queue_kind::bounded
                                        : os::queue_kind::exclusive,
                    maximum_streams, queue_records,
                    maximum_streams > 1 ? "record_round_robin" : "none",
                    maximum_streams > 1 ? "qshell-conservative" : ""};
  artifact.timing = {true,
                     clock_hz,
                     decoder_latency_ns,
                     service_rate,
                     output_window_rounds,
                     "scenario-bound"};
  artifact.lifecycle = {{"identify", "quiesce", "reset", "health"}, true, true};
  artifact.record_abi = 2;
  artifact.control_abi = 1;
  result.fleet.artifacts.push_back(artifact);
  if (has_fallback_service) {
    auto fallback_artifact = artifact;
    fallback_artifact.artifact_id = fallback_service_name;
    fallback_artifact.service_name = fallback_service_name;
    fallback_artifact.code_family = fallback_code_family;
    fallback_artifact.problem_sizes = {fallback_problem_size};
    fallback_artifact.quality_class = fallback_quality_class;
    fallback_artifact.decoder_class = fallback_decoder_class;
    fallback_artifact.contexts = {fallback_maximum_streams > 1
                                      ? os::context_kind::banked
                                      : os::context_kind::single,
                                  fallback_maximum_streams, true};
    fallback_artifact.queue = {
        fallback_maximum_streams > 1 ? os::queue_kind::bounded
                                     : os::queue_kind::exclusive,
        fallback_maximum_streams, fallback_queue_records,
        fallback_maximum_streams > 1 ? "record_round_robin" : "none",
        fallback_maximum_streams > 1 ? "qshell-conservative" : ""};
    fallback_artifact.timing = {true,
                                clock_hz,
                                fallback_decoder_latency_ns,
                                fallback_service_rate,
                                fallback_output_window_rounds,
                                "scenario-bound"};
    result.fleet.artifacts.push_back(std::move(fallback_artifact));
  }

  for (std::uint32_t index = 0; index < slot_count; ++index) {
    os::slot_state slot;
    slot.slot_id = "slot-" + std::to_string(index);
    slot.physical_slot = static_cast<std::uint16_t>(index);
    slot.fpga_id = "fpga-0";
    slot.slot_class = "evaluation-slot";
    slot.service_endpoint_id = 100 + index;
    slot.capacity = {1, 1, 0, 0, 0};
    result.fleet.slots.push_back(std::move(slot));
  }

  for (std::uint32_t index = 0; index < context_count; ++index) {
    context_trace trace;
    trace.request.context_id = index + 1;
    trace.request.code_family = code_family;
    trace.request.problem_size = problem_size;
    trace.request.decoder_class = decoder_class;
    trace.request.quality_classes = {quality_class};
    trace.request.syndrome_schema_id = 0x10001;
    trace.request.correction_schema_id = 0x30001;
    trace.request.maximum_syndrome_payload_bytes = 16;
    trace.request.maximum_correction_payload_bytes = 16;
    trace.request.source_endpoint_id = 10;
    trace.request.correction_endpoint_id = 11;
    trace.request.deadline_ns = deadline;
    trace.request.queue_limit_records = queue_records;
    trace.request.initial_round_id = 0;
    trace.request.initial_route_version = 1;
    trace.request.allow_time_sharing =
        policy == deployment_policy::qshell_time_share ||
        policy == deployment_policy::qshell_fallback;
    if (has_fallback_service) {
      trace.request.fallback.required = true;
      trace.request.fallback.decoder_classes = {fallback_decoder_class};
      trace.request.fallback.quality_classes = {fallback_quality_class};
      trace.fallback_trigger_rounds = fallback_trigger_rounds;
      trace.fallback_on_predicted_miss = fallback_on_predicted_miss;
    }
    trace.primary_failure_rounds = primary_failure_rounds;
    trace.request_time_ns =
        checked_multiply(static_cast<std::uint64_t>(index), request_spacing,
                         "workload request time");
    for (std::uint32_t round = 0; round < rounds; ++round) {
      const auto round_offset =
          checked_multiply(static_cast<std::uint64_t>(round), round_spacing,
                           "workload round offset");
      trace.syndrome_arrivals_ns.push_back(checked_add(
          trace.request_time_ns, round_offset, "workload round time"));
    }
    result.contexts.push_back(std::move(trace));
  }
  return result;
}

void write_result_json(const simulation_result &result, std::ostream &output) {
  json backlog = json::array();
  for (const auto &sample : result.backlog) {
    backlog.push_back(
        {{"time_ns", sample.time_ns}, {"queued_rounds", sample.queued_rounds}});
  }
  const json value = {
      {"format", 1},
      {"scenario", result.scenario_name},
      {"policy", to_string(result.policy)},
      {"requests",
       {{"total", result.requests},
        {"admitted", result.requests_admitted},
        {"rejected", result.requests_rejected},
        {"rejection_reasons", result.request_rejections}}},
      {"rounds",
       {{"offered", result.rounds_offered},
        {"completed", result.rounds_completed},
        {"rejected", result.rounds_rejected},
        {"deadline_misses", result.deadline_misses},
        {"completed_deadline_misses", result.completed_deadline_misses}}},
      {"fallback_activations", result.fallback_activations},
      {"maximum_backlog", result.maximum_backlog},
      {"backlog", std::move(backlog)},
      {"latency_ns",
       {{"mean", result.mean_latency_ns},
        {"p99", result.p99_latency_ns},
        {"samples", result.latencies_ns}}},
  };
  output << value.dump(2) << '\n';
}

} // namespace qshell::evaluation
