#include "qshell/decoder_catalog.hpp"

#include <cassert>
#include <fstream>
#include <sstream>
#include <string>

#ifndef QSHELL_SOURCE_DIR
#error "QSHELL_SOURCE_DIR is required"
#endif

namespace {

std::string fixture_path(const std::string &name) {
  return std::string(QSHELL_SOURCE_DIR) + "/contracts/fixtures/" + name;
}

std::string read_file(const std::string &path) {
  std::ifstream input(path);
  assert(input);
  std::ostringstream contents;
  contents << input.rdbuf();
  return contents.str();
}

template <typename Function> void expect_catalog_error(Function function) {
  bool rejected = false;
  try {
    function();
  } catch (const qshell::os::catalog_error &) {
    rejected = true;
  }
  assert(rejected);
}

} // namespace

int main() {
  using namespace qshell::os;

  const auto synthetic =
      load_decoder_contract(fixture_path("synthetic-exclusive-d3.json"));
  assert(synthetic.artifact_id ==
         "7f0100017f0100017f0100017f0100017f0100017f0100017f0100017f010001");
  assert(synthetic.service_family == "synthetic");
  assert(synthetic.code_family == "surface-phenomenological");
  assert(synthetic.problem_sizes == std::vector<std::uint32_t>({3}));
  assert(synthetic.targets == std::vector<std::string>({"u280"}));
  assert(synthetic.resources.luts == 6000);
  assert(synthetic.auxiliary.kind == auxiliary_kind::none);
  assert(synthetic.syndrome.schema_id == 2130771969);
  assert(synthetic.syndrome.schema_name == "synthetic-d3-syndrome");
  assert(synthetic.correction.schema_id == 2130771970);
  assert(synthetic.contexts.kind == context_kind::single);
  assert(synthetic.queue.kind == queue_kind::exclusive);
  assert(synthetic.queue.arbitration == "none");
  assert(synthetic.queue.bound_formula.empty());
  assert(synthetic.timing.decoder_latency_ns == 1000);
  assert(synthetic.timing.bound_kind == "worst_case");
  assert(synthetic.lifecycle.commands.size() == 5);
  assert(synthetic.record_abi == 2 && synthetic.control_abi == 1);

  const auto host_assisted =
      load_decoder_contract(fixture_path("synthetic-host-assisted-d3.json"));
  assert(host_assisted.service_name == "synthetic-host-assisted-d3");
  assert(host_assisted.service_family == "synthetic");
  assert(host_assisted.auxiliary.kind == auxiliary_kind::hard_cpu);
  assert(host_assisted.auxiliary.exclusive);
  assert(host_assisted.targets.size() == 2);
  assert(host_assisted.auxiliary.resource_id == "hard_cpu");
  assert(host_assisted.auxiliary.time_sharing_model == "exclusive");
  assert(host_assisted.auxiliary.runtime == "synthetic-host-runtime");
  assert(host_assisted.syndrome.schema_id == 0x7f020001);
  assert(host_assisted.correction.schema_id == 0x7f020002);
  assert(host_assisted.queue.maximum_records_per_stream == 16);

  const auto hybrid =
      load_decoder_contract(fixture_path("hybrid-coprocessor.json"));
  assert(hybrid.auxiliary.kind == auxiliary_kind::coprocessor);
  assert(hybrid.auxiliary.exclusive);
  assert(hybrid.auxiliary.coprocessor.has_value());
  assert(hybrid.auxiliary.coprocessor->logical_port == 0);
  assert(hybrid.auxiliary.coprocessor->stream_abi == 1);
  assert(hybrid.auxiliary.coprocessor->mmio_abi == 1);
  assert(hybrid.auxiliary.coprocessor->runtime_abi == "baremetal");
  assert(hybrid.auxiliary.coprocessor->firmware_abi == "fixture-provider-v1");
  assert(hybrid.auxiliary.coprocessor->image_identity ==
         "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef");
  assert(hybrid.auxiliary.coprocessor->maximum_packet_beats == 4);
  assert(hybrid.auxiliary.coprocessor->exclusive);

  const auto loopback = load_decoder_contract(fixture_path("loopback.json"));
  assert(loopback.contexts.kind == context_kind::stateless);
  assert(loopback.syndrome.maximum_payload_bytes == 1048576);

  decoder_catalog catalog;
  catalog.register_artifact(synthetic);
  catalog.register_artifact(host_assisted);
  catalog.register_artifact(hybrid);
  catalog.register_artifact(loopback);
  assert(catalog.artifacts().size() == 4);
  assert(catalog.find(synthetic.artifact_id) != nullptr);
  assert(catalog.find("missing") == nullptr);
  for (std::size_t index = 1; index < catalog.artifacts().size(); ++index) {
    assert(catalog.artifacts()[index - 1].artifact_id <
           catalog.artifacts()[index].artifact_id);
  }
  expect_catalog_error([&] { catalog.register_artifact(synthetic); });

  fleet_snapshot fleet;
  fleet.shell = {"fpga-0", "u280",    synthetic.shell_compatibility_id,
                 true,     250000000, 3,
                 5,        4,         8,
                 65};
  fleet.endpoints = {
      {10, true, false, true, 20, {2130771969}, {}},
      {11, false, true, true, 10, {}, {2130771970}},
  };
  fleet.artifacts = catalog.artifacts();
  slot_state slot;
  slot.slot_id = "slot-0";
  slot.fpga_id = "fpga-0";
  slot.slot_class = "coyote-region-0";
  slot.service_endpoint_id = 100;
  slot.capacity = {100000, 100000, 100, 100, 100};
  fleet.slots = {slot};
  decoder_request request;
  request.context_id = 1;
  request.code_family = "surface-phenomenological";
  request.problem_size = 3;
  request.decoder_class = "mwpm";
  request.quality_classes = {"mwpm-exact"};
  request.syndrome_schema_id = 2130771969;
  request.correction_schema_id = 2130771970;
  request.maximum_syndrome_payload_bytes = 64;
  request.maximum_correction_payload_bytes = 64;
  request.source_endpoint_id = 10;
  request.correction_endpoint_id = 11;
  request.deadline_ns = 2000;
  request.queue_limit_records = 1;
  const auto admitted = admission_planner().plan(fleet, request);
  assert(admitted.accepted());
  assert(admitted.plan->primary.artifact_id == synthetic.artifact_id);
  // 20 peer + 3*4 dispatch + 4*4 exclusive startup + 1000 decoder
  // + (5*4 shell return + 10 transport) = 1078 ns; q=1 has no backlog.
  assert(admitted.plan->primary.timing.peer_ns == 20);
  assert(admitted.plan->primary.timing.dispatch_ns == 12);
  assert(admitted.plan->primary.timing.queue_ns == 16);
  assert(admitted.plan->primary.timing.decoder_ns == 1000);
  assert(admitted.plan->primary.timing.return_ns == 30);
  assert(admitted.plan->primary.timing.total_ns == 1078);

  auto future_family = read_file(fixture_path("loopback.json"));
  const auto family_position = future_family.find("\"family\": \"loopback\"");
  assert(family_position != std::string::npos);
  future_family.replace(family_position,
                        std::string("\"family\": \"loopback\"").size(),
                        "\"family\": \"future-decoder-family\"");
  assert(parse_decoder_contract(future_family).service_family ==
         "future-decoder-family");

  auto unknown_field = read_file(fixture_path("loopback.json"));
  const auto object_end = unknown_field.rfind('}');
  assert(object_end != std::string::npos);
  unknown_field.insert(object_end, ", \"unknown\": true");
  expect_catalog_error([&] { parse_decoder_contract(unknown_field); });

  auto wrong_record_class = read_file(fixture_path("loopback.json"));
  const auto correction_class =
      wrong_record_class.find("\"record_classes\": [\"correction\"]");
  assert(correction_class != std::string::npos);
  wrong_record_class.replace(
      correction_class,
      std::string("\"record_classes\": [\"correction\"]").size(),
      "\"record_classes\": [\"syndrome\"]");
  expect_catalog_error([&] { parse_decoder_contract(wrong_record_class); });

  auto invalid_exclusive = read_file(fixture_path("loopback.json"));
  const auto maximum_streams = invalid_exclusive.find("\"max_streams\": 1");
  assert(maximum_streams != std::string::npos);
  invalid_exclusive.replace(maximum_streams,
                            std::string("\"max_streams\": 1").size(),
                            "\"max_streams\": 2");
  expect_catalog_error([&] { parse_decoder_contract(invalid_exclusive); });

  auto invalid_coprocessor = read_file(fixture_path("hybrid-coprocessor.json"));
  const auto image_identity = invalid_coprocessor.find(
      "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef");
  assert(image_identity != std::string::npos);
  invalid_coprocessor.replace(image_identity, 64, "invalid");
  expect_catalog_error([&] { parse_decoder_contract(invalid_coprocessor); });

  auto unknown_coprocessor = read_file(fixture_path("hybrid-coprocessor.json"));
  const auto exclusive_field = unknown_coprocessor.find("\"exclusive\": true");
  assert(exclusive_field != std::string::npos);
  unknown_coprocessor.insert(exclusive_field, "\"unknown\": 1, ");
  expect_catalog_error([&] { parse_decoder_contract(unknown_coprocessor); });

  auto missing_firmware = read_file(fixture_path("hybrid-coprocessor.json"));
  const auto firmware_field =
      missing_firmware.find("\"firmware_abi\": \"fixture-provider-v1\",");
  assert(firmware_field != std::string::npos);
  missing_firmware.erase(
      firmware_field,
      std::string("\"firmware_abi\": \"fixture-provider-v1\",").size());
  expect_catalog_error([&] { parse_decoder_contract(missing_firmware); });

  auto zero_packet_bound = read_file(fixture_path("hybrid-coprocessor.json"));
  const auto packet_bound = zero_packet_bound.find("\"max_packet_beats\": 4");
  assert(packet_bound != std::string::npos);
  zero_packet_bound.replace(packet_bound,
                            std::string("\"max_packet_beats\": 4").size(),
                            "\"max_packet_beats\": 0");
  expect_catalog_error([&] { parse_decoder_contract(zero_packet_bound); });

  auto nonexclusive = read_file(fixture_path("hybrid-coprocessor.json"));
  const auto exclusive = nonexclusive.find("\"exclusive\": true");
  assert(exclusive != std::string::npos);
  nonexclusive.replace(exclusive, std::string("\"exclusive\": true").size(),
                       "\"exclusive\": false");
  expect_catalog_error([&] { parse_decoder_contract(nonexclusive); });

  auto version_one_hybrid = read_file(fixture_path("hybrid-coprocessor.json"));
  const auto contract_version =
      version_one_hybrid.find("\"contract_version\": 2");
  assert(contract_version != std::string::npos);
  version_one_hybrid.replace(contract_version,
                             std::string("\"contract_version\": 2").size(),
                             "\"contract_version\": 1");
  expect_catalog_error([&] { parse_decoder_contract(version_one_hybrid); });

  auto invalid_abi = read_file(fixture_path("loopback.json"));
  const auto record_abi = invalid_abi.find("\"record_abi\": 2");
  assert(record_abi != std::string::npos);
  invalid_abi.replace(record_abi, std::string("\"record_abi\": 2").size(),
                      "\"record_abi\": 3");
  expect_catalog_error([&] { parse_decoder_contract(invalid_abi); });

  expect_catalog_error(
      [&] { load_decoder_contract(fixture_path("does-not-exist.json")); });

  return 0;
}
