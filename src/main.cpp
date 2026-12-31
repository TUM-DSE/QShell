#include "qshell/abi.hpp"
#include "qshell/control.hpp"
#include "qshell/coyote_transport.hpp"
#include "qshell/hardware_test_results.hpp"
#include "qshell/qshell.hpp"
#include "qshell/replay_validation.hpp"

#include <coyote/cCoprocessor.hpp>
#include <coyote/cResidentServiceControl.hpp>

#include <boost/program_options.hpp>

#include <algorithm>
#include <chrono>
#include <fstream>
#include <iostream>
#include <iterator>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>

int replay_records(int argc, char **argv);
int mixed_replay_records(int argc, char **argv);
int windowed_replay(int argc, char **argv);
int service_request_command(int argc, char **argv);
int service_list_command(int argc, char **argv);
int service_release_command(int argc, char **argv);
int peer_status_command(int argc, char **argv);
int peer_control_command(int argc, char **argv);
int peer_admit_command(int argc, char **argv);
int peer_partner_command(int argc, char **argv);

namespace {

std::vector<std::uint8_t> read_file(const std::string &path) {
  std::ifstream in(path, std::ios::binary);
  if (!in) {
    throw std::runtime_error("failed to open input file: " + path);
  }
  return {std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>()};
}

void write_file(const std::string &path,
                const std::vector<std::uint8_t> &bytes) {
  std::ofstream out(path, std::ios::binary);
  if (!out) {
    throw std::runtime_error("failed to open output file: " + path);
  }
  out.write(reinterpret_cast<const char *>(bytes.data()),
            static_cast<std::streamsize>(bytes.size()));
}

std::vector<std::uint8_t>
flatten_beats(const std::vector<qshell::abi::axis_beat> &beats) {
  std::vector<std::uint8_t> bytes;
  for (const auto &beat : beats) {
    std::size_t valid_bytes = 0;
    while (valid_bytes < qshell::abi::beat_bytes &&
           (beat.keep & (std::uint64_t{1} << valid_bytes)) != 0) {
      ++valid_bytes;
    }
    bytes.insert(bytes.end(), beat.data.begin(),
                 beat.data.begin() + static_cast<std::ptrdiff_t>(valid_bytes));
  }
  return bytes;
}

std::uint32_t read_u32_le(const std::vector<std::uint8_t> &bytes,
                          std::size_t offset) {
  if (offset + 4 > bytes.size()) {
    throw std::runtime_error("received QShell record is truncated");
  }
  std::uint32_t value = 0;
  for (std::size_t index = 0; index < 4; ++index) {
    value |= static_cast<std::uint32_t>(bytes[offset + index]) << (index * 8);
  }
  return value;
}

std::vector<qshell::abi::axis_beat>
frame_received_bytes(const std::vector<std::uint8_t> &window) {
  if (window.size() < qshell::abi::header_bytes) {
    throw std::runtime_error("received QShell record has no complete header");
  }
  const auto payload_bytes =
      read_u32_le(window, qshell::abi::offset::payload_bytes);
  const auto total_bytes = qshell::abi::header_bytes + payload_bytes;
  if (total_bytes > window.size()) {
    throw std::runtime_error(
        "receive window is smaller than the QShell record");
  }

  std::vector<qshell::abi::axis_beat> beats;
  for (std::size_t offset = 0; offset < total_bytes;
       offset += qshell::abi::beat_bytes) {
    const auto count = std::min(qshell::abi::beat_bytes, total_bytes - offset);
    qshell::abi::axis_beat beat;
    std::copy_n(window.begin() + static_cast<std::ptrdiff_t>(offset), count,
                beat.data.begin());
    beat.keep = count == qshell::abi::beat_bytes
                    ? std::numeric_limits<std::uint64_t>::max()
                    : (std::uint64_t{1} << count) - 1;
    beat.last = offset + count == total_bytes;
    beats.push_back(beat);
  }
  return beats;
}

int raw_roundtrip(int argc, char **argv) {
  namespace po = boost::program_options;

  std::string payload_hex;
  std::string payload_file;
  std::string output_file;
  std::uint32_t record_class =
      static_cast<std::uint32_t>(qshell::abi::record_class::syndrome);
  std::uint32_t flags = 0;
  std::uint32_t context_id = 0;
  std::uint32_t round_id = 0;
  std::uint32_t schema_id = 0;
  std::uint32_t source_endpoint_id = 0;
  std::uint32_t destination_endpoint_id = 0;
  std::uint32_t capability_id = 0;
  std::uint32_t route_version = 0;
  std::uint32_t record_sequence = 0;
  std::uint32_t rx_window = qshell::abi::beat_bytes;
  std::uint32_t timeout_ms = 1000;
  std::int32_t vfpga = 0;
  bool verbose = false;

  po::options_description opts("qshell raw-roundtrip options");
  opts.add_options()("help,h", "show help")(
      "payload-hex", po::value<std::string>(&payload_hex),
      "opaque service payload as hex bytes")(
      "payload-file", po::value<std::string>(&payload_file),
      "opaque service payload from a binary file")(
      "output-file", po::value<std::string>(&output_file),
      "write the exact received QShell record bytes")(
      "record-class",
      po::value<std::uint32_t>(&record_class)->default_value(record_class),
      "record class number")("flags",
                             po::value<std::uint32_t>(&flags)->default_value(0),
                             "record flags")(
      "context", po::value<std::uint32_t>(&context_id)->default_value(0),
      "context id")("round",
                    po::value<std::uint32_t>(&round_id)->default_value(0),
                    "round id")(
      "schema", po::value<std::uint32_t>(&schema_id)->default_value(0),
      "schema id")(
      "source", po::value<std::uint32_t>(&source_endpoint_id)->default_value(0),
      "source endpoint id")(
      "destination",
      po::value<std::uint32_t>(&destination_endpoint_id)->default_value(0),
      "destination endpoint id")(
      "capability", po::value<std::uint32_t>(&capability_id)->default_value(0),
      "route capability id")(
      "route-version",
      po::value<std::uint32_t>(&route_version)->default_value(0),
      "route version")(
      "sequence", po::value<std::uint32_t>(&record_sequence)->default_value(0),
      "record sequence")("rx-window",
                         po::value<std::uint32_t>(&rx_window)
                             ->default_value(qshell::abi::beat_bytes),
                         "receive window in bytes")(
      "timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(1000),
      "transfer timeout in milliseconds")(
      "vfpga", po::value<std::int32_t>(&vfpga)->default_value(0),
      "Coyote vFPGA id")("verbose,v", po::bool_switch(&verbose),
                         "print TX/RX records");

  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, opts), vm);
  if (vm.count("help")) {
    std::cout << opts << '\n';
    return 0;
  }
  po::notify(vm);

  if (payload_hex.empty() == payload_file.empty()) {
    throw std::runtime_error(
        "provide exactly one of --payload-hex or --payload-file");
  }
  if (record_class > std::numeric_limits<std::uint8_t>::max() ||
      flags > std::numeric_limits<std::uint16_t>::max()) {
    throw std::runtime_error("record class or flags exceed their wire width");
  }

  qshell::abi::record tx_record;
  tx_record.header.type = static_cast<qshell::abi::record_class>(record_class);
  tx_record.header.flags = static_cast<std::uint16_t>(flags);
  tx_record.header.context_id = context_id;
  tx_record.header.round_id = round_id;
  tx_record.header.schema_id = schema_id;
  tx_record.header.source_endpoint_id = source_endpoint_id;
  tx_record.header.destination_endpoint_id = destination_endpoint_id;
  tx_record.header.route_capability_id = capability_id;
  tx_record.header.route_version = route_version;
  tx_record.header.record_sequence = record_sequence;
  tx_record.payload = payload_hex.empty()
                          ? read_file(payload_file)
                          : qshell::parse_hex_bytes(payload_hex);

  const auto tx_bytes = flatten_beats(qshell::abi::encode_record(tx_record));
  if (verbose) {
    std::cout << "TX record bytes: " << tx_bytes.size() << '\n';
    std::cout << "TX: " << qshell::to_hex_string(tx_bytes) << '\n';
  }

  qshell::coyote_control_io control_io(0);
  qshell::control_client control(control_io);
  qshell::validate_replay_return_mode(false,
                                      control.supports_packed_host_return());
  qshell::coyote_transport transport(vfpga);
  const auto rx_window_bytes = transport.roundtrip(
      tx_bytes, rx_window, std::chrono::milliseconds(timeout_ms));
  const auto rx_record =
      qshell::abi::decode_record(frame_received_bytes(rx_window_bytes));
  const auto rx_bytes = flatten_beats(qshell::abi::encode_record(rx_record));

  if (!output_file.empty()) {
    write_file(output_file, rx_bytes);
  }

  std::cout << "class=" << static_cast<unsigned>(rx_record.header.type)
            << " context=" << rx_record.header.context_id
            << " round=" << rx_record.header.round_id
            << " schema=" << rx_record.header.schema_id
            << " source=" << rx_record.header.source_endpoint_id
            << " destination=" << rx_record.header.destination_endpoint_id
            << " capability=" << rx_record.header.route_capability_id
            << " route_version=" << rx_record.header.route_version
            << " sequence=" << rx_record.header.record_sequence << " flags=0x"
            << std::hex << rx_record.header.flags << std::dec
            << " payload_bytes=" << rx_record.payload.size() << '\n';
  std::cout << "payload: " << qshell::to_hex_string(rx_record.payload) << '\n';

  if (verbose) {
    std::cout << "RX raw: " << qshell::to_hex_string(rx_bytes) << '\n';
  }

  return 0;
}

int route_install(int argc, char **argv) {
  namespace po = boost::program_options;
  qshell::abi::install_route_body route;
  std::uint32_t device = 0;
  std::uint32_t timeout_ms = 100;

  po::options_description opts("qshell route-install options");
  opts.add_options()("help,h", "show help")(
      "capability", po::value<std::uint32_t>(&route.capability_id)->required(),
      "route capability id")(
      "context", po::value<std::uint32_t>(&route.context_id)->required(),
      "context id")(
      "source", po::value<std::uint32_t>(&route.source_endpoint_id)->required(),
      "source endpoint id")(
      "decoder",
      po::value<std::uint32_t>(&route.decoder_endpoint_id)->required(),
      "decoder endpoint id")(
      "correction",
      po::value<std::uint32_t>(&route.correction_endpoint_id)->required(),
      "correction endpoint id")(
      "syndrome-schema",
      po::value<std::uint32_t>(&route.syndrome_schema_id)->required(),
      "syndrome schema id")(
      "correction-schema",
      po::value<std::uint32_t>(&route.correction_schema_id)->required(),
      "correction schema id")(
      "initial-round",
      po::value<std::uint32_t>(&route.initial_round_id)->default_value(0),
      "initial round id")(
      "initial-version",
      po::value<std::uint32_t>(&route.initial_route_version)->required(),
      "initial nonzero route version")(
      "output-window",
      po::value<std::uint32_t>(&route.output_window_rounds)->default_value(0),
      "retained output window in rounds")(
      "queue-limit",
      po::value<std::uint32_t>(&route.queue_limit_records)->required(),
      "route queue limit in records")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "physical FPGA device")(
      "timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(100),
      "control timeout in milliseconds");

  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, opts), vm);
  if (vm.count("help")) {
    std::cout << opts << '\n';
    return 0;
  }
  po::notify(vm);

  qshell::coyote_control_io io(device);
  qshell::control_client client(io, std::chrono::milliseconds(timeout_ms));
  const auto committed = client.install_route(route);
  std::cout << "installed capability=" << committed.capability_id
            << " context=" << committed.context_id
            << " decoder=" << committed.decoder_endpoint_id
            << " version=" << committed.initial_route_version << '\n';
  return 0;
}

int route_stage(int argc, char **argv) {
  namespace po = boost::program_options;
  qshell::abi::stage_route_body route;
  std::uint32_t device = 0;
  std::uint32_t timeout_ms = 100;

  po::options_description opts("qshell route-stage options");
  opts.add_options()("help,h", "show help")(
      "capability", po::value<std::uint32_t>(&route.capability_id)->required(),
      "route capability id")(
      "decoder",
      po::value<std::uint32_t>(&route.decoder_endpoint_id)->required(),
      "pending decoder endpoint id")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "physical FPGA device")(
      "timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(100),
      "control timeout in milliseconds");

  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, opts), vm);
  if (vm.count("help")) {
    std::cout << opts << '\n';
    return 0;
  }
  po::notify(vm);

  qshell::coyote_control_io io(device);
  qshell::control_client client(io, std::chrono::milliseconds(timeout_ms));
  const auto staged = client.stage_route(route);
  std::cout << "staged capability=" << staged.capability_id
            << " decoder=" << staged.decoder_endpoint_id << '\n';
  return 0;
}

int route_read(int argc, char **argv) {
  namespace po = boost::program_options;
  std::uint32_t capability = 0;
  std::uint32_t device = 0;
  std::uint32_t timeout_ms = 100;

  po::options_description opts("qshell route-read options");
  opts.add_options()("help,h", "show help")(
      "capability", po::value<std::uint32_t>(&capability)->required(),
      "route capability id")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "physical FPGA device")(
      "timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(100),
      "control timeout in milliseconds");

  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, opts), vm);
  if (vm.count("help")) {
    std::cout << opts << '\n';
    return 0;
  }
  po::notify(vm);

  qshell::coyote_control_io io(device);
  qshell::control_client client(io, std::chrono::milliseconds(timeout_ms));
  const auto route = client.read_route(capability);
  std::cout << "capability=" << route.capability_id
            << " context=" << route.context_id
            << " source=" << route.source_endpoint_id
            << " decoder=" << route.decoder_endpoint_id
            << " correction=" << route.correction_endpoint_id
            << " syndrome_schema=" << route.syndrome_schema_id
            << " correction_schema=" << route.correction_schema_id
            << " initial_round=" << route.initial_round_id
            << " version=" << route.initial_route_version
            << " output_window=" << route.output_window_rounds
            << " queue_limit=" << route.queue_limit_records << '\n';
  return 0;
}

int control_status(int argc, char **argv) {
  namespace po = boost::program_options;
  std::uint32_t device = 0;
  std::uint32_t timeout_ms = 100;
  po::options_description opts("qshell control-status options");
  opts.add_options()("help,h", "show help")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "physical FPGA device")(
      "timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(100),
      "control timeout in milliseconds");
  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, opts), vm);
  if (vm.count("help")) {
    std::cout << opts << '\n';
    return 0;
  }
  po::notify(vm);
  qshell::coyote_control_io io(device);
  qshell::control_client client(io, std::chrono::milliseconds(timeout_ms));
  const auto status = client.status();
  std::cout << "reset_generation=" << status.reset_generation
            << " route_valid=" << status.route_valid
            << " service_state_valid=" << status.service_state_valid
            << " quiesced=" << status.quiesced << " faulted=" << status.faulted
            << " snapshot_generation=" << status.snapshot_generation << '\n';
  return 0;
}

int coprocessor_control(int argc, char **argv) {
  namespace po = boost::program_options;
  std::string operation;
  std::string name = "v80-r5-0";
  std::string processor_class = "r5";
  std::string runtime_abi = "baremetal";
  std::string firmware_abi = "coyote-r5-provider-mmio-v1";
  std::uint32_t device = 0;
  std::uint32_t window_offset = 0x2000;
  std::uint32_t port = 0;
  std::uint32_t endpoint = 1;
  std::uint32_t endpoint_generation = 0;
  std::uint32_t binding_generation = 0;
  std::uint32_t stream_abi = 1;
  std::uint32_t mmio_abi = 1;
  std::uint32_t maximum_packet_beats = 4;
  std::uint32_t poll_limit = 64;

  po::options_description opts("qshell coprocessor-control options");
  opts.add_options()("help,h", "show help")(
      "operation", po::value<std::string>(&operation)->required(),
      "info, provider, binding, bind, quiesce, unbind, or recover")(
      "device", po::value<std::uint32_t>(&device)->default_value(0),
      "physical FPGA device")(
      "window-offset",
      po::value<std::uint32_t>(&window_offset)->default_value(0x2000),
      "co-processor control offset in the resident aperture")(
      "port", po::value<std::uint32_t>(&port)->default_value(0),
      "logical co-processor port")(
      "endpoint", po::value<std::uint32_t>(&endpoint)->default_value(1),
      "provider endpoint ID")(
      "endpoint-generation",
      po::value<std::uint32_t>(&endpoint_generation)->default_value(0),
      "expected endpoint generation for bind")(
      "binding-generation",
      po::value<std::uint32_t>(&binding_generation)->default_value(0),
      "expected binding generation for lifecycle commands")(
      "name", po::value<std::string>(&name)->default_value(name),
      "provider name from shell metadata")(
      "processor-class",
      po::value<std::string>(&processor_class)->default_value(processor_class),
      "provider processor class from shell metadata")(
      "runtime-abi",
      po::value<std::string>(&runtime_abi)->default_value(runtime_abi),
      "provider runtime ABI from shell metadata")(
      "firmware-abi",
      po::value<std::string>(&firmware_abi)->default_value(firmware_abi),
      "provider firmware ABI from shell metadata")(
      "stream-abi", po::value<std::uint32_t>(&stream_abi)->default_value(1),
      "logical stream ABI")(
      "mmio-abi", po::value<std::uint32_t>(&mmio_abi)->default_value(1),
      "logical MMIO ABI")(
      "maximum-packet-beats",
      po::value<std::uint32_t>(&maximum_packet_beats)->default_value(4),
      "provider packet capacity")(
      "poll-limit", po::value<std::uint32_t>(&poll_limit)->default_value(64),
      "bounded command completion polls");

  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, opts), vm);
  if (vm.count("help")) {
    std::cout << opts << '\n';
    return 0;
  }
  po::notify(vm);
  if (port > std::numeric_limits<std::uint16_t>::max() ||
      endpoint > std::numeric_limits<std::uint16_t>::max()) {
    throw std::runtime_error("co-processor port or endpoint exceeds 16 bits");
  }

  coyote::CoprocessorProvider descriptor;
  descriptor.endpoint_id = static_cast<std::uint16_t>(endpoint);
  descriptor.name = name;
  descriptor.processor_class = processor_class;
  descriptor.stream_abi = stream_abi;
  descriptor.mmio_abi = mmio_abi;
  descriptor.runtime_abi = runtime_abi;
  descriptor.firmware_abi = firmware_abi;
  descriptor.maximum_packet_beats = maximum_packet_beats;
  coyote::cResidentServiceControl resident(device);
  coyote::ResidentServiceCoprocessorRegisterIo registers(resident,
                                                         window_offset);
  coyote::RegisterCoprocessorControlIo io(registers, descriptor, poll_limit);
  coyote::cCoprocessorControl control(io);
  coyote::CoprocessorControlResponse response;
  if (operation == "info") {
    response = control.info();
  } else if (operation == "provider") {
    response = control.provider(0);
  } else if (operation == "binding") {
    response = control.binding(static_cast<std::uint16_t>(port));
  } else if (operation == "bind") {
    response =
        control.bind(static_cast<std::uint16_t>(port),
                     static_cast<std::uint16_t>(endpoint), endpoint_generation);
  } else if (operation == "quiesce") {
    response =
        control.quiesce(static_cast<std::uint16_t>(port), binding_generation);
  } else if (operation == "unbind") {
    response =
        control.unbind(static_cast<std::uint16_t>(port), binding_generation);
  } else if (operation == "recover") {
    response =
        control.recover(static_cast<std::uint16_t>(port), binding_generation);
  } else {
    throw std::runtime_error("unknown co-processor operation: " + operation);
  }

  std::cout << "result=" << static_cast<unsigned>(response.result)
            << " port_count=" << response.port_count
            << " provider_count=" << response.provider_count;
  if (response.provider.has_value()) {
    const auto &provider = *response.provider;
    std::cout << " endpoint=" << provider.endpoint_id
              << " endpoint_generation=" << provider.generation
              << " available=" << provider.available
              << " healthy=" << provider.healthy << " fault=" << provider.fault
              << " live_runtime_abi=" << provider.live_runtime_abi
              << " live_firmware_abi=" << provider.live_firmware_abi
              << " image_identity=" << provider.image_identity;
  }
  std::cout << " binding_state="
            << static_cast<unsigned>(response.binding.state)
            << " binding_generation=" << response.binding.binding_generation
            << " binding_endpoint=" << response.binding.endpoint_id.value_or(0)
            << " binding_endpoint_generation="
            << response.binding.endpoint_generation
            << " decoupled=" << response.binding.application_decoupled
            << " streams_idle=" << response.binding.streams_idle
            << " mmio_idle=" << response.binding.mmio_idle
            << " provider_idle=" << response.binding.provider_idle << '\n';
  return response.result == coyote::CoprocessorResult::ok ? 0 : 1;
}

int check_results(int argc, char **argv) {
  namespace po = boost::program_options;
  std::string plan;
  std::string results;
  std::string report;
  po::options_description opts("qshell check-results options");
  opts.add_options()("help,h", "show help")(
      "plan", po::value<std::string>(&plan)->required(),
      "hardware-test plan (plan.json) with the expected results")(
      "results", po::value<std::string>(&results)->required(),
      "directory with the run's output files")(
      "report", po::value<std::string>(&report),
      "also write the JSON report to this file");
  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, opts), vm);
  if (vm.count("help")) {
    std::cout << opts << '\n';
    return 0;
  }
  po::notify(vm);
  const auto outcome = qshell::check_hardware_test_results(plan, results);
  if (!report.empty()) {
    std::ofstream out(report);
    if (!out) {
      throw std::runtime_error("failed to open report file: " + report);
    }
    out << outcome.json << '\n';
  }
  std::cout << outcome.json << '\n';
  return outcome.pass ? 0 : 1;
}

void print_top_level_help() {
  std::cout
      << "QShell host CLI\n\n"
      << "Commands:\n"
      << "  raw-roundtrip   send one current-ABI QShell record through Coyote\n"
      << "  route-install   atomically install one typed resident route\n"
      << "  route-stage     stage a decoder owner for round-boundary commit\n"
      << "  route-read      read one committed resident route\n"
      << "  control-status  read coherent resident control status\n"
      << "  replay          replay service payloads through installed routes "
         "with per-transfer telemetry\n"
      << "  mixed-replay    replay heterogeneous streams from a TSV manifest\n"
      << "  windowed-replay replay decoding windows through one frame context\n"
      << "  coprocessor-control  inspect or change one logical co-processor "
         "binding\n"
      << "  peer-status     read the V80 peer link and QShell peer counters\n"
      << "  peer-control    open/close peer ingress, reset the link\n"
      << "  peer-admit      bind decode contexts to the peer endpoint\n"
      << "  peer-partner    drive QShell over the link from the bridge image\n"
      << "  check-results   compare a hardware-test run's output files with "
         "its plan\n"
      << "  request         obtain a decoder from qshelld (and decode through "
         "it)\n"
      << "  list            show qshelld's slots and routes\n"
      << "  release         release a route held through qshelld\n"
      << "  help            show this help\n";
}

} // namespace

int main(int argc, char **argv) {
  try {
    if (argc < 2 || std::string(argv[1]) == "help" ||
        std::string(argv[1]) == "--help" || std::string(argv[1]) == "-h") {
      print_top_level_help();
      return 0;
    }

    const std::string command = argv[1];
    if (command == "raw-roundtrip") {
      return raw_roundtrip(argc - 1, argv + 1);
    }
    if (command == "route-install") {
      return route_install(argc - 1, argv + 1);
    }
    if (command == "route-stage") {
      return route_stage(argc - 1, argv + 1);
    }
    if (command == "route-read") {
      return route_read(argc - 1, argv + 1);
    }
    if (command == "peer-status") {
      return peer_status_command(argc - 1, argv + 1);
    }
    if (command == "peer-control") {
      return peer_control_command(argc - 1, argv + 1);
    }
    if (command == "peer-admit") {
      return peer_admit_command(argc - 1, argv + 1);
    }
    if (command == "peer-partner") {
      return peer_partner_command(argc - 1, argv + 1);
    }
    if (command == "control-status") {
      return control_status(argc - 1, argv + 1);
    }
    if (command == "replay") {
      return replay_records(argc - 1, argv + 1);
    }
    if (command == "mixed-replay") {
      return mixed_replay_records(argc - 1, argv + 1);
    }
    if (command == "windowed-replay") {
      return windowed_replay(argc - 1, argv + 1);
    }
    if (command == "check-results") {
      return check_results(argc - 1, argv + 1);
    }
    if (command == "request") {
      return service_request_command(argc - 1, argv + 1);
    }
    if (command == "list") {
      return service_list_command(argc - 1, argv + 1);
    }
    if (command == "release") {
      return service_release_command(argc - 1, argv + 1);
    }
    if (command == "coprocessor-control") {
      return coprocessor_control(argc - 1, argv + 1);
    }

    throw std::runtime_error("unknown command: " + command);
  } catch (const std::exception &e) {
    std::cerr << "error: " << e.what() << '\n';
    return 1;
  }
}
