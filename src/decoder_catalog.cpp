#include "qshell/decoder_catalog.hpp"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <cctype>
#include <fstream>
#include <limits>
#include <set>
#include <sstream>
#include <utility>

namespace qshell::os {
namespace {

using json = nlohmann::json;

void require_object_keys(const json &value,
                         std::initializer_list<const char *> expected,
                         const std::string &path) {
  if (!value.is_object()) {
    throw catalog_error(path + " must be an object");
  }
  std::set<std::string> expected_keys;
  for (const auto *key : expected) {
    expected_keys.emplace(key);
  }
  std::set<std::string> actual_keys;
  for (const auto &[key, unused] : value.items()) {
    static_cast<void>(unused);
    actual_keys.insert(key);
  }
  if (actual_keys != expected_keys) {
    throw catalog_error(path + " has missing or unknown fields");
  }
}

std::string require_string(const json &value, const std::string &path,
                           bool allow_empty = false) {
  if (!value.is_string()) {
    throw catalog_error(path + " must be a string");
  }
  auto result = value.get<std::string>();
  if (!allow_empty && result.empty()) {
    throw catalog_error(path + " must not be empty");
  }
  return result;
}

bool require_bool(const json &value, const std::string &path) {
  if (!value.is_boolean()) {
    throw catalog_error(path + " must be a boolean");
  }
  return value.get<bool>();
}

template <typename T>
T require_unsigned(const json &value, const std::string &path, T minimum = 0) {
  if (!value.is_number_unsigned()) {
    throw catalog_error(path + " must be an unsigned integer");
  }
  const auto number = value.get<std::uint64_t>();
  if (number < minimum ||
      number > static_cast<std::uint64_t>(std::numeric_limits<T>::max())) {
    throw catalog_error(path + " is out of range");
  }
  return static_cast<T>(number);
}

std::vector<std::string> require_string_array(const json &value,
                                              const std::string &path) {
  if (!value.is_array() || value.empty()) {
    throw catalog_error(path + " must be a nonempty array");
  }
  std::vector<std::string> result;
  std::set<std::string> unique;
  for (std::size_t index = 0; index < value.size(); ++index) {
    auto item =
        require_string(value[index], path + "[" + std::to_string(index) + "]");
    if (!unique.insert(item).second) {
      throw catalog_error(path + " contains a duplicate");
    }
    result.push_back(std::move(item));
  }
  return result;
}

std::vector<std::uint32_t> require_problem_sizes(const json &value,
                                                 const std::string &path) {
  if (!value.is_array() || value.empty()) {
    throw catalog_error(path + " must be a nonempty array");
  }
  std::vector<std::uint32_t> result;
  std::set<std::uint32_t> unique;
  for (std::size_t index = 0; index < value.size(); ++index) {
    const auto item = require_unsigned<std::uint32_t>(
        value[index], path + "[" + std::to_string(index) + "]", 1);
    if (!unique.insert(item).second) {
      throw catalog_error(path + " contains a duplicate");
    }
    result.push_back(item);
  }
  return result;
}

bool is_hex(const std::string &value, std::size_t minimum,
            std::size_t maximum) {
  return value.size() >= minimum && value.size() <= maximum &&
         std::all_of(value.begin(), value.end(), [](unsigned char character) {
           return std::isdigit(character) ||
                  (character >= 'a' && character <= 'f');
         });
}

void require_enum(const std::string &value,
                  std::initializer_list<const char *> allowed,
                  const std::string &path) {
  if (std::none_of(allowed.begin(), allowed.end(),
                   [&](const auto *item) { return value == item; })) {
    throw catalog_error(path + " has an unsupported value");
  }
}

stream_contract parse_stream(const json &value, const std::string &path,
                             const std::string &record_class) {
  require_object_keys(value,
                      {"schema_id", "schema_name", "record_classes",
                       "max_payload_bytes", "requires_end_of_round"},
                      path);
  if (!value.at("record_classes").is_array() ||
      value.at("record_classes").size() != 1 ||
      require_string(value.at("record_classes").at(0),
                     path + ".record_classes[0]") != record_class) {
    throw catalog_error(path + ".record_classes is invalid");
  }
  return {
      require_unsigned<std::uint32_t>(value.at("schema_id"),
                                      path + ".schema_id", 1),
      require_string(value.at("schema_name"), path + ".schema_name"),
      require_unsigned<std::uint32_t>(value.at("max_payload_bytes"),
                                      path + ".max_payload_bytes"),
      require_bool(value.at("requires_end_of_round"),
                   path + ".requires_end_of_round"),
  };
}

void require_unique_nonempty(const std::vector<std::string> &values,
                             const std::string &path) {
  if (values.empty()) {
    throw catalog_error(path + " must not be empty");
  }
  std::set<std::string> unique;
  for (const auto &value : values) {
    if (value.empty() || !unique.insert(value).second) {
      throw catalog_error(path + " contains an empty or duplicate value");
    }
  }
}

} // namespace

void validate_decoder_contract(const decoder_contract &contract) {
  if (!is_hex(contract.artifact_id, 64, 64)) {
    throw catalog_error("artifact_id must be 64 lowercase hexadecimal digits");
  }
  if (!is_hex(contract.source_revision, 7, 40)) {
    throw catalog_error("source_revision must be lowercase hexadecimal");
  }
  if (!is_hex(contract.shell_compatibility_id, 64, 64)) {
    throw catalog_error(
        "shell_compatibility_id must be 64 lowercase hexadecimal digits");
  }
  if (contract.service_name.empty() || contract.service_family.empty() ||
      contract.quality_class.empty() || contract.code_family.empty() ||
      contract.decoder_class.empty()) {
    throw catalog_error("service and QEC identity fields must not be empty");
  }
  if (contract.problem_sizes.empty() ||
      std::any_of(contract.problem_sizes.begin(), contract.problem_sizes.end(),
                  [](auto value) { return value == 0; }) ||
      std::set<std::uint32_t>(contract.problem_sizes.begin(),
                              contract.problem_sizes.end())
              .size() != contract.problem_sizes.size()) {
    throw catalog_error("problem_sizes must be nonzero and unique");
  }
  require_unique_nonempty(contract.targets, "targets");
  require_unique_nonempty(contract.slot_classes, "slot_classes");
  if (contract.syndrome.schema_id == 0 ||
      contract.syndrome.schema_name.empty() ||
      contract.correction.schema_id == 0 ||
      contract.correction.schema_name.empty()) {
    throw catalog_error("stream schemas must have nonzero IDs and names");
  }
  if (contract.contexts.maximum_contexts == 0 ||
      contract.queue.maximum_streams == 0 ||
      contract.queue.maximum_records_per_stream == 0) {
    throw catalog_error("context and queue bounds must be positive");
  }
  if (contract.queue.kind == queue_kind::exclusive) {
    if (contract.queue.maximum_streams != 1 ||
        contract.queue.arbitration != "none" ||
        !contract.queue.bound_formula.empty()) {
      throw catalog_error("exclusive queue contract is inconsistent");
    }
  } else if (contract.queue.arbitration != "record_round_robin" ||
             contract.queue.bound_formula.empty()) {
    throw catalog_error("bounded queue contract is incomplete");
  }
  if (!contract.timing.bounded || contract.timing.clock_hz == 0 ||
      contract.timing.service_rate_records_per_second == 0 ||
      (contract.timing.bound_kind != "worst_case" &&
       contract.timing.bound_kind != "admitted_percentile")) {
    throw catalog_error("timing contract is incomplete");
  }
  if (contract.auxiliary.kind == auxiliary_kind::none) {
    if (contract.auxiliary.exclusive ||
        !contract.auxiliary.resource_id.empty() ||
        !contract.auxiliary.runtime.empty() ||
        contract.auxiliary.time_sharing_model != "none" ||
        contract.auxiliary.coprocessor.has_value()) {
      throw catalog_error("none auxiliary contract is inconsistent");
    }
  } else if (contract.auxiliary.kind == auxiliary_kind::hard_cpu) {
    if (contract.auxiliary.resource_id != "hard_cpu" ||
        contract.auxiliary.runtime.empty() ||
        contract.auxiliary.coprocessor.has_value() ||
        (contract.auxiliary.time_sharing_model != "exclusive" &&
         contract.auxiliary.time_sharing_model != "bounded")) {
      throw catalog_error("hard_cpu auxiliary contract is incomplete");
    }
  } else {
    if (!contract.auxiliary.exclusive ||
        contract.auxiliary.time_sharing_model != "exclusive" ||
        !contract.auxiliary.resource_id.empty() ||
        !contract.auxiliary.runtime.empty() ||
        !contract.auxiliary.coprocessor.has_value()) {
      throw catalog_error("coprocessor auxiliary contract is incomplete");
    }
    const auto &requirement = *contract.auxiliary.coprocessor;
    if (requirement.logical_port > 7 || requirement.stream_abi == 0 ||
        requirement.mmio_abi == 0 || requirement.runtime_abi.empty() ||
        requirement.firmware_abi.empty() ||
        !is_hex(requirement.image_identity, 64, 64) ||
        requirement.maximum_packet_beats == 0 ||
        requirement.maximum_packet_beats > 64 || !requirement.exclusive) {
      throw catalog_error("coprocessor requirement is invalid");
    }
  }
  require_unique_nonempty(contract.lifecycle.commands, "lifecycle.commands");
  for (const auto &command : contract.lifecycle.commands) {
    require_enum(command, {"identify", "start", "quiesce", "reset", "health"},
                 "lifecycle.commands");
  }
  if (contract.record_abi != 2 || contract.control_abi != 1) {
    throw catalog_error("record or control ABI is unsupported");
  }
}

decoder_contract parse_decoder_contract(const std::string &json_text) {
  try {
    const auto root = json::parse(json_text);
    require_object_keys(root,
                        {"contract_version", "service", "qec", "placement",
                         "resources", "auxiliary", "syndrome_interface",
                         "correction_interface", "context_model", "queue_model",
                         "timing", "lifecycle", "provenance"},
                        "contract");
    const auto contract_version = require_unsigned<std::uint32_t>(
        root.at("contract_version"), "contract.contract_version", 1);
    if (contract_version > 2) {
      throw catalog_error("contract_version is unsupported");
    }

    decoder_contract contract;

    const auto &service = root.at("service");
    require_object_keys(service, {"name", "family", "quality_class"},
                        "contract.service");
    contract.service_name =
        require_string(service.at("name"), "contract.service.name");
    contract.service_family =
        require_string(service.at("family"), "contract.service.family");
    contract.quality_class = require_string(service.at("quality_class"),
                                            "contract.service.quality_class");

    const auto &qec = root.at("qec");
    require_object_keys(qec, {"code_family", "problem_sizes", "decoder_class"},
                        "contract.qec");
    contract.code_family =
        require_string(qec.at("code_family"), "contract.qec.code_family");
    contract.problem_sizes = require_problem_sizes(
        qec.at("problem_sizes"), "contract.qec.problem_sizes");
    contract.decoder_class =
        require_string(qec.at("decoder_class"), "contract.qec.decoder_class");

    const auto &placement = root.at("placement");
    require_object_keys(placement, {"targets", "slot_classes", "bitstream_id"},
                        "contract.placement");
    contract.targets = require_string_array(placement.at("targets"),
                                            "contract.placement.targets");
    contract.slot_classes = require_string_array(
        placement.at("slot_classes"), "contract.placement.slot_classes");
    contract.artifact_id = require_string(placement.at("bitstream_id"),
                                          "contract.placement.bitstream_id");

    const auto &resources = root.at("resources");
    require_object_keys(resources,
                        {"luts", "registers", "bram36", "uram", "dsps"},
                        "contract.resources");
    contract.resources = {
        require_unsigned<std::uint64_t>(resources.at("luts"),
                                        "contract.resources.luts"),
        require_unsigned<std::uint64_t>(resources.at("registers"),
                                        "contract.resources.registers"),
        require_unsigned<std::uint64_t>(resources.at("bram36"),
                                        "contract.resources.bram36"),
        require_unsigned<std::uint64_t>(resources.at("uram"),
                                        "contract.resources.uram"),
        require_unsigned<std::uint64_t>(resources.at("dsps"),
                                        "contract.resources.dsps"),
    };

    const auto &auxiliary = root.at("auxiliary");
    if (!auxiliary.is_object() || !auxiliary.contains("kind")) {
      throw catalog_error("contract.auxiliary is incomplete");
    }
    const auto auxiliary_kind_name =
        require_string(auxiliary.at("kind"), "contract.auxiliary.kind");
    require_enum(auxiliary_kind_name, {"none", "hard_cpu", "coprocessor"},
                 "contract.auxiliary.kind");
    if (auxiliary_kind_name == "coprocessor") {
      require_object_keys(
          auxiliary,
          {"kind", "exclusive", "runtime", "time_sharing_model", "coprocessor"},
          "contract.auxiliary");
      if (contract_version != 2) {
        throw catalog_error("coprocessor contracts require contract_version 2");
      }
      contract.auxiliary.kind = auxiliary_kind::coprocessor;
    } else {
      require_object_keys(
          auxiliary, {"kind", "exclusive", "runtime", "time_sharing_model"},
          "contract.auxiliary");
      if (contract_version != 1) {
        throw catalog_error("contract_version 2 requires a coprocessor");
      }
      contract.auxiliary.kind = auxiliary_kind_name == "none"
                                    ? auxiliary_kind::none
                                    : auxiliary_kind::hard_cpu;
    }
    contract.auxiliary.exclusive =
        require_bool(auxiliary.at("exclusive"), "contract.auxiliary.exclusive");
    if (auxiliary.at("runtime").is_null()) {
      contract.auxiliary.runtime.clear();
    } else {
      contract.auxiliary.runtime =
          require_string(auxiliary.at("runtime"), "contract.auxiliary.runtime");
    }
    contract.auxiliary.time_sharing_model =
        require_string(auxiliary.at("time_sharing_model"),
                       "contract.auxiliary.time_sharing_model");
    require_enum(contract.auxiliary.time_sharing_model,
                 {"none", "exclusive", "bounded"},
                 "contract.auxiliary.time_sharing_model");
    if (contract.auxiliary.kind == auxiliary_kind::hard_cpu) {
      contract.auxiliary.resource_id = "hard_cpu";
    } else if (contract.auxiliary.kind == auxiliary_kind::coprocessor) {
      const auto &coprocessor = auxiliary.at("coprocessor");
      require_object_keys(coprocessor,
                          {"logical_port", "stream_abi", "mmio_abi",
                           "runtime_abi", "firmware_abi", "image_identity",
                           "max_packet_beats", "exclusive"},
                          "contract.auxiliary.coprocessor");
      contract.auxiliary.coprocessor = coprocessor_requirement{
          require_unsigned<std::uint16_t>(
              coprocessor.at("logical_port"),
              "contract.auxiliary.coprocessor.logical_port"),
          require_unsigned<std::uint32_t>(
              coprocessor.at("stream_abi"),
              "contract.auxiliary.coprocessor.stream_abi", 1),
          require_unsigned<std::uint32_t>(
              coprocessor.at("mmio_abi"),
              "contract.auxiliary.coprocessor.mmio_abi", 1),
          require_string(coprocessor.at("runtime_abi"),
                         "contract.auxiliary.coprocessor.runtime_abi"),
          require_string(coprocessor.at("firmware_abi"),
                         "contract.auxiliary.coprocessor.firmware_abi"),
          require_string(coprocessor.at("image_identity"),
                         "contract.auxiliary.coprocessor.image_identity"),
          require_unsigned<std::uint32_t>(
              coprocessor.at("max_packet_beats"),
              "contract.auxiliary.coprocessor.max_packet_beats", 1),
          require_bool(coprocessor.at("exclusive"),
                       "contract.auxiliary.coprocessor.exclusive"),
      };
    }

    contract.syndrome = parse_stream(root.at("syndrome_interface"),
                                     "contract.syndrome_interface", "syndrome");
    contract.correction =
        parse_stream(root.at("correction_interface"),
                     "contract.correction_interface", "correction");

    const auto &context = root.at("context_model");
    require_object_keys(context,
                        {"kind", "max_contexts", "reset_between_tenants"},
                        "contract.context_model");
    const auto context_kind_name =
        require_string(context.at("kind"), "contract.context_model.kind");
    require_enum(context_kind_name, {"stateless", "single", "banked"},
                 "contract.context_model.kind");
    contract.contexts.kind =
        context_kind_name == "stateless" ? context_kind::stateless
        : context_kind_name == "single"  ? context_kind::single
                                         : context_kind::banked;
    contract.contexts.maximum_contexts = require_unsigned<std::uint32_t>(
        context.at("max_contexts"), "contract.context_model.max_contexts", 1);
    contract.contexts.reset_between_tenants =
        require_bool(context.at("reset_between_tenants"),
                     "contract.context_model.reset_between_tenants");

    const auto &queue = root.at("queue_model");
    require_object_keys(queue,
                        {"kind", "max_streams", "max_records_per_stream",
                         "arbitration", "bound_formula"},
                        "contract.queue_model");
    const auto queue_kind_name =
        require_string(queue.at("kind"), "contract.queue_model.kind");
    require_enum(queue_kind_name, {"exclusive", "bounded"},
                 "contract.queue_model.kind");
    contract.queue.kind = queue_kind_name == "exclusive" ? queue_kind::exclusive
                                                         : queue_kind::bounded;
    contract.queue.maximum_streams = require_unsigned<std::uint32_t>(
        queue.at("max_streams"), "contract.queue_model.max_streams", 1);
    contract.queue.maximum_records_per_stream = require_unsigned<std::uint32_t>(
        queue.at("max_records_per_stream"),
        "contract.queue_model.max_records_per_stream", 1);
    contract.queue.arbitration = require_string(
        queue.at("arbitration"), "contract.queue_model.arbitration");
    require_enum(contract.queue.arbitration, {"none", "record_round_robin"},
                 "contract.queue_model.arbitration");
    if (queue.at("bound_formula").is_null()) {
      contract.queue.bound_formula.clear();
    } else {
      contract.queue.bound_formula = require_string(
          queue.at("bound_formula"), "contract.queue_model.bound_formula");
    }

    const auto &timing = root.at("timing");
    require_object_keys(timing,
                        {"clock_hz", "latency_bound_ns",
                         "service_rate_records_per_second",
                         "output_window_rounds", "bound_kind"},
                        "contract.timing");
    contract.timing.bounded = true;
    contract.timing.clock_hz = require_unsigned<std::uint64_t>(
        timing.at("clock_hz"), "contract.timing.clock_hz", 1);
    contract.timing.decoder_latency_ns = require_unsigned<std::uint64_t>(
        timing.at("latency_bound_ns"), "contract.timing.latency_bound_ns");
    contract.timing.service_rate_records_per_second =
        require_unsigned<std::uint64_t>(
            timing.at("service_rate_records_per_second"),
            "contract.timing.service_rate_records_per_second", 1);
    contract.timing.output_window_rounds =
        require_unsigned<std::uint32_t>(timing.at("output_window_rounds"),
                                        "contract.timing.output_window_rounds");
    contract.timing.bound_kind =
        require_string(timing.at("bound_kind"), "contract.timing.bound_kind");
    require_enum(contract.timing.bound_kind,
                 {"worst_case", "admitted_percentile"},
                 "contract.timing.bound_kind");

    const auto &lifecycle = root.at("lifecycle");
    require_object_keys(
        lifecycle,
        {"commands", "quiesce_requires_empty", "reset_clears_context"},
        "contract.lifecycle");
    contract.lifecycle.commands = require_string_array(
        lifecycle.at("commands"), "contract.lifecycle.commands");
    contract.lifecycle.quiesce_requires_empty =
        require_bool(lifecycle.at("quiesce_requires_empty"),
                     "contract.lifecycle.quiesce_requires_empty");
    contract.lifecycle.reset_clears_context =
        require_bool(lifecycle.at("reset_clears_context"),
                     "contract.lifecycle.reset_clears_context");

    const auto &provenance = root.at("provenance");
    require_object_keys(provenance,
                        {"record_abi", "control_abi", "shell_compatibility_id",
                         "source_revision"},
                        "contract.provenance");
    contract.record_abi = require_unsigned<std::uint32_t>(
        provenance.at("record_abi"), "contract.provenance.record_abi");
    contract.control_abi = require_unsigned<std::uint32_t>(
        provenance.at("control_abi"), "contract.provenance.control_abi");
    contract.shell_compatibility_id =
        require_string(provenance.at("shell_compatibility_id"),
                       "contract.provenance.shell_compatibility_id");
    contract.source_revision =
        require_string(provenance.at("source_revision"),
                       "contract.provenance.source_revision");

    validate_decoder_contract(contract);
    return contract;
  } catch (const catalog_error &) {
    throw;
  } catch (const std::exception &error) {
    throw catalog_error(std::string("invalid decoder contract: ") +
                        error.what());
  }
}

decoder_contract load_decoder_contract(const std::string &path) {
  std::ifstream input(path);
  if (!input) {
    throw catalog_error("cannot open decoder contract: " + path);
  }
  std::ostringstream contents;
  contents << input.rdbuf();
  if (!input.good() && !input.eof()) {
    throw catalog_error("cannot read decoder contract: " + path);
  }
  return parse_decoder_contract(contents.str());
}

void decoder_catalog::register_artifact(decoder_contract contract) {
  validate_decoder_contract(contract);
  if (find(contract.artifact_id) != nullptr) {
    throw catalog_error("artifact identity is already registered: " +
                        contract.artifact_id);
  }
  artifacts_.push_back(std::move(contract));
  std::sort(artifacts_.begin(), artifacts_.end(),
            [](const auto &left, const auto &right) {
              return left.artifact_id < right.artifact_id;
            });
}

const decoder_contract *
decoder_catalog::find(const std::string &artifact_id) const noexcept {
  const auto found =
      std::lower_bound(artifacts_.begin(), artifacts_.end(), artifact_id,
                       [](const auto &artifact, const auto &identity) {
                         return artifact.artifact_id < identity;
                       });
  return found == artifacts_.end() || found->artifact_id != artifact_id
             ? nullptr
             : &*found;
}

} // namespace qshell::os
