#include "qshell/evaluation.hpp"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <cctype>
#include <filesystem>
#include <fstream>
#include <limits>
#include <map>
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

constexpr const char *trace_schema_id =
    "https://tum-dse.github.io/qshell/schemas/"
    "evaluation-trace-manifest-1.json";
constexpr const char *trace_schema_name = "qshell-stim-trace-manifest";
constexpr std::uint64_t trace_deadline_ns = 1000;

bool sha256_value(const std::string &value, bool identity) {
  const std::size_t prefix = identity ? 7 : 0;
  if (value.size() != prefix + 64 ||
      (identity && value.compare(0, prefix, "sha256:") != 0)) {
    return false;
  }
  return std::all_of(value.begin() + static_cast<std::ptrdiff_t>(prefix),
                     value.end(), [](unsigned char character) {
                       return std::isdigit(character) != 0 ||
                              (character >= 'a' && character <= 'f');
                     });
}

std::string canonical_sample_id(const std::string &shard_id,
                                std::uint64_t shot_index) {
  auto index = std::to_string(shot_index);
  if (index.size() < 6) {
    index.insert(index.begin(), 6 - index.size(), '0');
  }
  return shard_id + "/shot-" + index;
}

double number_value(const json &value, const std::string &path) {
  if (!value.is_number()) {
    throw simulation_error(path + " must be a number");
  }
  return value.get<double>();
}

std::filesystem::path relative_path(const json &value,
                                    const std::string &path) {
  const auto text = string_value(value, path);
  const std::filesystem::path result(text);
  if (result.is_absolute() || result.empty() ||
      result.lexically_normal().generic_string() != text ||
      std::any_of(result.begin(), result.end(), [](const auto &component) {
        return component == "." || component == "..";
      })) {
    throw simulation_error(path + " must be a normalized relative path");
  }
  return result;
}

json read_json_file(const std::filesystem::path &path,
                    const std::string &subject) {
  std::ifstream input(path);
  if (!input) {
    throw simulation_error("failed to open " + subject + ": " + path.string());
  }
  json value;
  try {
    input >> value;
  } catch (const json::exception &error) {
    throw simulation_error("invalid " + subject +
                           " JSON: " + std::string(error.what()));
  }
  return value;
}

struct manifest_workload {
  std::string trace_id;
  std::string code_family;
  std::uint32_t distance = 0;
  std::vector<context_trace> contexts;
};

struct artifact_description {
  std::string kind;
};

struct shard_description {
  std::uint64_t shots = 0;
  std::string detector_artifact_id;
  std::string observable_artifact_id;
};

struct sample_reference {
  std::string artifact_id;
  std::uint64_t shot_index = 0;
};

sample_reference parse_sample_reference(
    const json &value, const std::string &path,
    const std::map<std::string, artifact_description> &artifacts,
    const std::string &expected_kind, std::uint64_t bytes_per_shot,
    std::uint64_t bit_count) {
  require_keys(value,
               {"artifact_id", "shot_index", "byte_offset", "byte_count",
                "bit_count", "sha256"},
               path);
  sample_reference result;
  result.artifact_id =
      string_value(value.at("artifact_id"), path + ".artifact_id");
  const auto artifact = artifacts.find(result.artifact_id);
  if (artifact == artifacts.end() || artifact->second.kind != expected_kind) {
    throw simulation_error(path + " references an incompatible artifact");
  }
  result.shot_index = unsigned_value<std::uint64_t>(value.at("shot_index"),
                                                    path + ".shot_index");
  const auto byte_offset = unsigned_value<std::uint64_t>(
      value.at("byte_offset"), path + ".byte_offset");
  if (byte_offset != checked_multiply(result.shot_index, bytes_per_shot,
                                      path + ".byte_offset")) {
    throw simulation_error(path + " has a noncanonical byte offset");
  }
  if (unsigned_value<std::uint64_t>(
          value.at("byte_count"), path + ".byte_count", 1) != bytes_per_shot ||
      unsigned_value<std::uint64_t>(value.at("bit_count"), path + ".bit_count",
                                    1) != bit_count) {
    throw simulation_error(path + " dimensions differ from the manifest");
  }
  if (!sha256_value(string_value(value.at("sha256"), path + ".sha256"),
                    false)) {
    throw simulation_error(path + ".sha256 is invalid");
  }
  return result;
}

manifest_workload
load_manifest_workload(const std::filesystem::path &scenario_path,
                       const json &reference_value) {
  const auto reference =
      relative_path(reference_value, "workload.trace_manifest");
  const auto manifest_path = scenario_path.parent_path() / reference;
  const auto manifest = read_json_file(manifest_path, "trace manifest");
  require_keys(manifest,
               {"$schema", "schema", "format", "trace_id", "generator",
                "experiment", "workload_contract", "dimensions", "bit_ordering",
                "sampling", "artifacts", "patches", "events"},
               "trace manifest");
  if (string_value(manifest.at("$schema"), "trace manifest.$schema") !=
          trace_schema_id ||
      string_value(manifest.at("schema"), "trace manifest.schema") !=
          trace_schema_name ||
      unsigned_value<std::uint32_t>(manifest.at("format"),
                                    "trace manifest.format", 1) != 1) {
    throw simulation_error("trace manifest schema or format is unsupported");
  }

  manifest_workload result;
  result.trace_id =
      string_value(manifest.at("trace_id"), "trace manifest.trace_id");
  if (!sha256_value(result.trace_id, true)) {
    throw simulation_error("trace manifest.trace_id is invalid");
  }

  const auto &generator = manifest.at("generator");
  require_keys(generator,
               {"name", "format", "stim_version", "configuration_sha256"},
               "trace manifest.generator");
  if (string_value(generator.at("name"), "trace manifest.generator.name") !=
          "qshell-stim-trace-generator" ||
      unsigned_value<std::uint32_t>(
          generator.at("format"), "trace manifest.generator.format", 1) != 1 ||
      string_value(generator.at("stim_version"),
                   "trace manifest.generator.stim_version")
          .empty() ||
      !sha256_value(
          string_value(generator.at("configuration_sha256"),
                       "trace manifest.generator.configuration_sha256"),
          false)) {
    throw simulation_error("trace manifest generator identity is invalid");
  }

  const auto &experiment = manifest.at("experiment");
  require_keys(experiment,
               {"circuit_family", "code_family", "basis", "distance", "rounds",
                "noise", "detector_error_model"},
               "trace manifest.experiment");
  if (string_value(experiment.at("circuit_family"),
                   "trace manifest.experiment.circuit_family") !=
          "surface_code:rotated_memory_z" ||
      string_value(experiment.at("basis"), "trace manifest.experiment.basis") !=
          "z") {
    throw simulation_error("trace manifest circuit must be rotated_memory_z");
  }
  result.code_family = string_value(experiment.at("code_family"),
                                    "trace manifest.experiment.code_family");
  if (result.code_family != "surface") {
    throw simulation_error("trace manifest code family must be surface");
  }
  result.distance = unsigned_value<std::uint32_t>(
      experiment.at("distance"), "trace manifest.experiment.distance", 3);
  const auto rounds = unsigned_value<std::uint32_t>(
      experiment.at("rounds"), "trace manifest.experiment.rounds", 1);
  if ((result.distance != 3 && result.distance != 9) ||
      rounds != result.distance) {
    throw simulation_error(
        "trace manifest requires d3 or d9 and rounds=distance");
  }
  const auto &noise = experiment.at("noise");
  require_keys(
      noise,
      {"after_clifford_depolarization", "before_round_data_depolarization",
       "before_measure_flip_probability", "after_reset_flip_probability"},
      "trace manifest.experiment.noise");
  for (const auto *key :
       {"after_clifford_depolarization", "before_round_data_depolarization",
        "before_measure_flip_probability", "after_reset_flip_probability"}) {
    if (number_value(noise.at(key),
                     std::string("trace manifest.experiment.noise.") + key) !=
        0.001) {
      throw simulation_error(
          "trace manifest noise probabilities must be 0.001");
    }
  }
  const auto &dem = experiment.at("detector_error_model");
  require_keys(dem,
               {"decompose_errors", "flatten_loops", "allow_gauge_detectors",
                "approximate_disjoint_errors", "ignore_decomposition_failures",
                "block_decomposition_from_introducing_remnant_edges"},
               "trace manifest.experiment.detector_error_model");
  for (const auto *key :
       {"decompose_errors", "flatten_loops", "allow_gauge_detectors",
        "approximate_disjoint_errors", "ignore_decomposition_failures",
        "block_decomposition_from_introducing_remnant_edges"}) {
    (void)boolean_value(
        dem.at(key),
        std::string("trace manifest.experiment.detector_error_model.") + key);
  }

  const auto &contract = manifest.at("workload_contract");
  require_keys(contract,
               {"work_unit", "stim_rounds_per_work_unit", "deadline_ns",
                "deadline_boundary", "patch_context_mapping"},
               "trace manifest.workload_contract");
  if (string_value(contract.at("work_unit"),
                   "trace manifest.workload_contract.work_unit") !=
          "one-stim-shot" ||
      unsigned_value<std::uint32_t>(
          contract.at("stim_rounds_per_work_unit"),
          "trace manifest.workload_contract.stim_rounds_per_work_unit",
          1) != result.distance ||
      unsigned_value<std::uint64_t>(
          contract.at("deadline_ns"),
          "trace manifest.workload_contract.deadline_ns",
          1) != trace_deadline_ns ||
      string_value(contract.at("deadline_boundary"),
                   "trace manifest.workload_contract.deadline_boundary") !=
          "completion-at-or-after-deadline-is-late" ||
      string_value(contract.at("patch_context_mapping"),
                   "trace manifest.workload_contract.patch_context_mapping") !=
          "one-memory-patch-per-context-and-logical-qubit") {
    throw simulation_error("trace manifest workload contract is invalid");
  }

  const auto &dimensions = manifest.at("dimensions");
  require_keys(dimensions,
               {"qubits", "measurements", "detectors", "observables",
                "detector_bytes_per_shot", "observable_bytes_per_shot"},
               "trace manifest.dimensions");
  (void)unsigned_value<std::uint64_t>(dimensions.at("qubits"),
                                      "trace manifest.dimensions.qubits", 1);
  (void)unsigned_value<std::uint64_t>(dimensions.at("measurements"),
                                      "trace manifest.dimensions.measurements",
                                      1);
  const auto detector_bits = unsigned_value<std::uint64_t>(
      dimensions.at("detectors"), "trace manifest.dimensions.detectors", 1);
  const auto observable_bits = unsigned_value<std::uint64_t>(
      dimensions.at("observables"), "trace manifest.dimensions.observables", 1);
  const auto detector_bytes = unsigned_value<std::uint64_t>(
      dimensions.at("detector_bytes_per_shot"),
      "trace manifest.dimensions.detector_bytes_per_shot", 1);
  const auto observable_bytes = unsigned_value<std::uint64_t>(
      dimensions.at("observable_bytes_per_shot"),
      "trace manifest.dimensions.observable_bytes_per_shot", 1);
  const auto expected_detector_bytes =
      detector_bits / 8 + (detector_bits % 8 != 0 ? 1 : 0);
  const auto expected_observable_bytes =
      observable_bits / 8 + (observable_bits % 8 != 0 ? 1 : 0);
  if (detector_bytes != expected_detector_bytes ||
      observable_bytes != expected_observable_bytes) {
    throw simulation_error("trace manifest packed dimensions are invalid");
  }

  const auto &ordering = manifest.at("bit_ordering");
  require_keys(ordering,
               {"encoding", "sample_layout", "detector_bits", "observable_bits",
                "padding_bits"},
               "trace manifest.bit_ordering");
  if (string_value(ordering.at("encoding"),
                   "trace manifest.bit_ordering.encoding") !=
          "packed-little-endian-bits" ||
      string_value(ordering.at("sample_layout"),
                   "trace manifest.bit_ordering.sample_layout") !=
          "shot-major-contiguous") {
    throw simulation_error("trace manifest bit packing is unsupported");
  }
  (void)string_value(ordering.at("detector_bits"),
                     "trace manifest.bit_ordering.detector_bits");
  (void)string_value(ordering.at("observable_bits"),
                     "trace manifest.bit_ordering.observable_bits");
  (void)string_value(ordering.at("padding_bits"),
                     "trace manifest.bit_ordering.padding_bits");

  const auto &artifact_values = manifest.at("artifacts");
  if (!artifact_values.is_array() || artifact_values.empty()) {
    throw simulation_error("trace manifest.artifacts must be a nonempty array");
  }
  std::map<std::string, artifact_description> artifacts;
  std::set<std::string> artifact_paths;
  for (std::size_t index = 0; index < artifact_values.size(); ++index) {
    const auto &artifact = artifact_values[index];
    const auto path = "trace manifest.artifacts[" + std::to_string(index) + "]";
    require_keys(artifact, {"artifact_id", "kind", "path", "bytes", "sha256"},
                 path);
    const auto artifact_id =
        string_value(artifact.at("artifact_id"), path + ".artifact_id");
    const auto kind = string_value(artifact.at("kind"), path + ".kind");
    const auto artifact_path =
        relative_path(artifact.at("path"), path + ".path");
    (void)unsigned_value<std::uint64_t>(artifact.at("bytes"), path + ".bytes");
    if (!sha256_value(string_value(artifact.at("sha256"), path + ".sha256"),
                      false) ||
        !artifacts.emplace(artifact_id, artifact_description{kind}).second ||
        !artifact_paths.insert(artifact_path.generic_string()).second) {
      throw simulation_error("trace manifest artifact identity is invalid");
    }
  }

  const auto &sampling = manifest.at("sampling");
  require_keys(sampling, {"total_shots", "shards"}, "trace manifest.sampling");
  const auto declared_total = unsigned_value<std::uint64_t>(
      sampling.at("total_shots"), "trace manifest.sampling.total_shots", 1);
  const auto &shard_values = sampling.at("shards");
  if (!shard_values.is_array() || shard_values.empty()) {
    throw simulation_error("trace manifest shards must be a nonempty array");
  }
  std::map<std::string, shard_description> shards;
  std::map<std::string, std::string> detector_shards;
  std::map<std::string, std::string> observable_shards;
  std::set<std::uint64_t> seeds;
  std::uint64_t total_shots = 0;
  for (std::size_t index = 0; index < shard_values.size(); ++index) {
    const auto &shard = shard_values[index];
    const auto path =
        "trace manifest.sampling.shards[" + std::to_string(index) + "]";
    require_keys(shard,
                 {"shard_id", "seed", "shots", "detector_artifact_id",
                  "observable_artifact_id"},
                 path);
    const auto shard_id =
        string_value(shard.at("shard_id"), path + ".shard_id");
    const auto seed =
        unsigned_value<std::uint64_t>(shard.at("seed"), path + ".seed");
    const auto shots =
        unsigned_value<std::uint64_t>(shard.at("shots"), path + ".shots", 1);
    const auto detector_artifact = string_value(
        shard.at("detector_artifact_id"), path + ".detector_artifact_id");
    const auto observable_artifact = string_value(
        shard.at("observable_artifact_id"), path + ".observable_artifact_id");
    if (!seeds.insert(seed).second ||
        artifacts.find(detector_artifact) == artifacts.end() ||
        artifacts.at(detector_artifact).kind != "packed-detector-samples" ||
        artifacts.find(observable_artifact) == artifacts.end() ||
        artifacts.at(observable_artifact).kind != "packed-observable-samples" ||
        !detector_shards.emplace(detector_artifact, shard_id).second ||
        !observable_shards.emplace(observable_artifact, shard_id).second ||
        !shards
             .emplace(shard_id, shard_description{shots, detector_artifact,
                                                  observable_artifact})
             .second) {
      throw simulation_error("trace manifest shard identity is invalid");
    }
    total_shots = checked_add(total_shots, shots, "trace manifest total shots");
  }
  if (total_shots != declared_total) {
    throw simulation_error("trace manifest total_shots is inconsistent");
  }

  const auto &patch_values = manifest.at("patches");
  if (!patch_values.is_array() || patch_values.empty()) {
    throw simulation_error("trace manifest.patches must be a nonempty array");
  }
  std::map<std::string, std::size_t> patch_indices;
  std::set<std::uint32_t> context_ids;
  for (std::size_t index = 0; index < patch_values.size(); ++index) {
    const auto &patch = patch_values[index];
    const auto path = "trace manifest.patches[" + std::to_string(index) + "]";
    require_keys(patch, {"patch_id", "context_id", "request_time_ns"}, path);
    context_trace context;
    context.patch_id = string_value(patch.at("patch_id"), path + ".patch_id");
    context.request.context_id = unsigned_value<std::uint32_t>(
        patch.at("context_id"), path + ".context_id", 1);
    context.request_time_ns = unsigned_value<std::uint64_t>(
        patch.at("request_time_ns"), path + ".request_time_ns");
    if (!patch_indices.emplace(context.patch_id, index).second ||
        !context_ids.insert(context.request.context_id).second) {
      throw simulation_error("trace manifest patch identity is duplicate");
    }
    result.contexts.push_back(std::move(context));
  }

  const auto &event_values = manifest.at("events");
  if (!event_values.is_array() || event_values.empty()) {
    throw simulation_error("trace manifest.events must be a nonempty array");
  }
  std::set<std::string> event_ids;
  std::set<std::string> sample_ids;
  std::set<std::pair<std::string, std::uint64_t>> used_samples;
  for (std::size_t index = 0; index < event_values.size(); ++index) {
    const auto &event = event_values[index];
    const auto path = "trace manifest.events[" + std::to_string(index) + "]";
    require_keys(event,
                 {"event_id", "sample_id", "patch_id", "context_id", "round_id",
                  "arrival_ns", "deadline_ns", "detectors", "observables"},
                 path);
    explicit_trace_event trace_event;
    trace_event.event_id =
        string_value(event.at("event_id"), path + ".event_id");
    trace_event.sample_id =
        string_value(event.at("sample_id"), path + ".sample_id");
    const auto patch_id =
        string_value(event.at("patch_id"), path + ".patch_id");
    const auto patch = patch_indices.find(patch_id);
    if (patch == patch_indices.end()) {
      throw simulation_error(path + " references an unknown patch");
    }
    auto &context = result.contexts.at(patch->second);
    const auto context_id = unsigned_value<std::uint32_t>(
        event.at("context_id"), path + ".context_id", 1);
    trace_event.round_id =
        unsigned_value<std::uint32_t>(event.at("round_id"), path + ".round_id");
    trace_event.arrival_ns = unsigned_value<std::uint64_t>(
        event.at("arrival_ns"), path + ".arrival_ns");
    trace_event.deadline_ns = unsigned_value<std::uint64_t>(
        event.at("deadline_ns"), path + ".deadline_ns", 1);
    if (context_id != context.request.context_id ||
        trace_event.arrival_ns < context.request_time_ns ||
        trace_event.deadline_ns <= trace_event.arrival_ns ||
        trace_event.deadline_ns - trace_event.arrival_ns != trace_deadline_ns ||
        !event_ids.insert(trace_event.event_id).second ||
        !sample_ids.insert(trace_event.sample_id).second) {
      throw simulation_error(path + " identity or deadline is invalid");
    }
    const auto detector = parse_sample_reference(
        event.at("detectors"), path + ".detectors", artifacts,
        "packed-detector-samples", detector_bytes, detector_bits);
    const auto observable = parse_sample_reference(
        event.at("observables"), path + ".observables", artifacts,
        "packed-observable-samples", observable_bytes, observable_bits);
    const auto detector_shard = detector_shards.find(detector.artifact_id);
    const auto observable_shard =
        observable_shards.find(observable.artifact_id);
    if (detector_shard == detector_shards.end() ||
        observable_shard == observable_shards.end() ||
        detector_shard->second != observable_shard->second ||
        detector.shot_index != observable.shot_index ||
        detector.shot_index >= shards.at(detector_shard->second).shots ||
        trace_event.sample_id !=
            canonical_sample_id(detector_shard->second, detector.shot_index) ||
        !used_samples.emplace(detector_shard->second, detector.shot_index)
             .second) {
      throw simulation_error(path + " sample association is invalid");
    }
    context.syndrome_arrivals_ns.push_back(trace_event.arrival_ns);
    context.explicit_events.push_back(std::move(trace_event));
  }
  if (event_values.size() != total_shots ||
      used_samples.size() != total_shots) {
    throw simulation_error("trace manifest events do not cover every shot");
  }
  for (auto &context : result.contexts) {
    if (context.explicit_events.empty()) {
      throw simulation_error("trace manifest patch has no events");
    }
    for (std::size_t index = 0; index < context.explicit_events.size();
         ++index) {
      const auto &event = context.explicit_events[index];
      if (index > std::numeric_limits<std::uint32_t>::max() -
                      context.explicit_events.front().round_id ||
          event.round_id != context.explicit_events.front().round_id + index ||
          (index != 0 &&
           event.arrival_ns < context.explicit_events[index - 1].arrival_ns)) {
        throw simulation_error(
            "trace manifest patch events must have ordered contiguous rounds");
      }
    }
    context.request.deadline_ns = trace_deadline_ns;
    context.request.initial_round_id = context.explicit_events.front().round_id;
  }
  return result;
}

} // namespace

scenario load_scenario(const std::string &path) {
  const std::filesystem::path scenario_path(path);
  const auto root = read_json_file(scenario_path, "scenario");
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
  if (!workload.is_object()) {
    throw simulation_error("workload must be an object");
  }
  const bool has_explicit_trace = workload.contains("trace_manifest");
  bool has_fallback_trigger_round = false;
  bool has_fallback_on_predicted_miss = false;
  bool has_primary_failure_round = false;
  std::uint32_t context_count = 0;
  std::uint32_t rounds = 0;
  std::uint64_t request_spacing = 0;
  std::uint64_t round_spacing = 0;
  std::uint64_t deadline = 0;
  std::vector<std::uint32_t> fallback_trigger_rounds;
  bool fallback_on_predicted_miss = false;
  std::vector<std::uint32_t> primary_failure_rounds;
  std::optional<manifest_workload> explicit_workload;

  if (has_explicit_trace) {
    require_keys(workload, {"trace_manifest"}, "workload");
    if (has_fallback_service || policy == deployment_policy::qshell_fallback) {
      throw simulation_error("explicit traces do not support fallback");
    }
    explicit_workload =
        load_manifest_workload(scenario_path, workload.at("trace_manifest"));
    if (explicit_workload->code_family != code_family ||
        explicit_workload->distance != problem_size) {
      throw simulation_error(
          "trace manifest and configured decoder service are incompatible");
    }
    if (explicit_workload->contexts.size() >
        std::numeric_limits<std::uint32_t>::max()) {
      throw simulation_error("trace manifest has too many patches");
    }
    context_count =
        static_cast<std::uint32_t>(explicit_workload->contexts.size());
    deadline = trace_deadline_ns;
  } else {
    has_fallback_trigger_round = workload.contains("fallback_trigger_round");
    has_fallback_on_predicted_miss =
        workload.contains("fallback_on_predicted_miss");
    has_primary_failure_round = workload.contains("primary_failure_round");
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
    context_count = unsigned_value<std::uint32_t>(workload.at("contexts"),
                                                  "workload.contexts", 1);
    rounds = unsigned_value<std::uint32_t>(workload.at("rounds_per_context"),
                                           "workload.rounds_per_context", 1);
    request_spacing = unsigned_value<std::uint64_t>(
        workload.at("request_spacing_ns"), "workload.request_spacing_ns");
    round_spacing = unsigned_value<std::uint64_t>(
        workload.at("round_spacing_ns"), "workload.round_spacing_ns", 1);
    deadline = unsigned_value<std::uint64_t>(workload.at("deadline_ns"),
                                             "workload.deadline_ns", 1);
    if (has_fallback_trigger_round) {
      fallback_trigger_rounds.push_back(
          unsigned_value<std::uint32_t>(workload.at("fallback_trigger_round"),
                                        "workload.fallback_trigger_round"));
    }
    fallback_on_predicted_miss =
        has_fallback_on_predicted_miss
            ? boolean_value(workload.at("fallback_on_predicted_miss"),
                            "workload.fallback_on_predicted_miss")
            : false;
    if (has_fallback_on_predicted_miss && !fallback_on_predicted_miss) {
      throw simulation_error(
          "fallback_on_predicted_miss must be true when present");
    }
    if (has_primary_failure_round) {
      primary_failure_rounds.push_back(
          unsigned_value<std::uint32_t>(workload.at("primary_failure_round"),
                                        "workload.primary_failure_round"));
    }
  }

  const auto capacity_streams =
      std::max(maximum_streams, fallback_maximum_streams);
  const auto capacity_queue_records =
      std::max(queue_records, fallback_queue_records);

  scenario result;
  result.name = name;
  result.policy = policy;
  if (explicit_workload.has_value()) {
    result.trace_id = explicit_workload->trace_id;
  }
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

  auto configure_request = [&](context_trace &trace) {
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
    trace.request.initial_route_version = 1;
    trace.request.allow_time_sharing =
        policy == deployment_policy::qshell_time_share ||
        policy == deployment_policy::qshell_fallback;
  };

  if (explicit_workload.has_value()) {
    result.contexts = std::move(explicit_workload->contexts);
    for (auto &trace : result.contexts) {
      configure_request(trace);
    }
  } else {
    for (std::uint32_t index = 0; index < context_count; ++index) {
      context_trace trace;
      trace.request.context_id = index + 1;
      configure_request(trace);
      trace.request.initial_round_id = 0;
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
  }
  return result;
}

void write_result_json(const simulation_result &result, std::ostream &output) {
  json backlog = json::array();
  for (const auto &sample : result.backlog) {
    backlog.push_back(
        {{"time_ns", sample.time_ns}, {"queued_rounds", sample.queued_rounds}});
  }
  json trace_events = json::array();
  for (const auto &event : result.events) {
    trace_events.push_back(
        {{"event_id", event.event_id},
         {"sample_id", event.sample_id},
         {"patch_id", event.patch_id},
         {"context_id", event.context_id},
         {"round_id", event.round_id},
         {"arrival_ns", event.arrival_ns},
         {"deadline_ns", event.deadline_ns},
         {"status", event.status},
         {"completion_ns", event.completion_ns.has_value()
                               ? json(*event.completion_ns)
                               : json(nullptr)},
         {"latency_ns", event.latency_ns.has_value() ? json(*event.latency_ns)
                                                     : json(nullptr)},
         {"deadline_missed", event.deadline_missed},
         {"rejection_reason", event.rejection_reason.empty()
                                  ? json(nullptr)
                                  : json(event.rejection_reason)}});
  }
  const json value = {
      {"format", 1},
      {"scenario", result.scenario_name},
      {"trace_id",
       result.trace_id.has_value() ? json(*result.trace_id) : json(nullptr)},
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
      {"events", std::move(trace_events)},
      {"latency_ns",
       {{"mean", result.mean_latency_ns},
        {"p99", result.p99_latency_ns},
        {"samples", result.latencies_ns}}},
  };
  output << value.dump(2) << '\n';
}

} // namespace qshell::evaluation
