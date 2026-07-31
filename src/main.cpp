#include "qshell/control.hpp"
#include "qshell/coyote_transport.hpp"
#include "qshell/qshell.hpp"

#include <boost/program_options.hpp>

#include <chrono>
#include <fstream>
#include <iostream>
#include <iterator>
#include <stdexcept>
#include <string>
#include <vector>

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

int raw_roundtrip(int argc, char **argv) {
  namespace po = boost::program_options;

  std::string payload_hex;
  std::string payload_file;
  std::string output_file;
  std::uint32_t context_id = 0;
  std::uint32_t round_id = 0;
  std::uint32_t schema_id = 0;
  std::uint32_t route_id = 0;
  std::uint32_t flags = 0;
  std::uint32_t rx_window = qshell::coyote_stream_beat_bytes;
  std::uint32_t timeout_ms = 1000;
  std::int32_t vfpga = 0;
  bool no_trim = false;
  bool verbose = false;

  po::options_description opts("qshell raw-roundtrip options");
  opts.add_options()("help,h", "show help")(
      "payload-hex", po::value<std::string>(&payload_hex),
      "opaque service payload as hex bytes")(
      "payload-file", po::value<std::string>(&payload_file),
      "opaque service payload from a binary file")(
      "output-file", po::value<std::string>(&output_file),
      "write raw received QShell record bytes")(
      "context", po::value<std::uint32_t>(&context_id)->default_value(0),
      "QShell context id")(
      "round", po::value<std::uint32_t>(&round_id)->default_value(0),
      "QShell round id")("schema",
                         po::value<std::uint32_t>(&schema_id)->default_value(0),
                         "QShell schema id")(
      "route", po::value<std::uint32_t>(&route_id)->default_value(0),
      "QShell route id")("flags",
                         po::value<std::uint32_t>(&flags)->default_value(0),
                         "QShell flags byte")(
      "rx-window",
      po::value<std::uint32_t>(&rx_window)
          ->default_value(qshell::coyote_stream_beat_bytes),
      "receive window in bytes")(
      "timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(1000),
      "transfer timeout in milliseconds")(
      "vfpga", po::value<std::int32_t>(&vfpga)->default_value(0),
      "Coyote vFPGA id")(
      "no-trim", po::bool_switch(&no_trim),
      "do not trim trailing zero padding from decoded payload")(
      "verbose,v", po::bool_switch(&verbose), "print TX/RX records");

  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, opts), vm);
  po::notify(vm);

  if (vm.count("help")) {
    std::cout << opts << '\n';
    return 0;
  }

  if (payload_hex.empty() == payload_file.empty()) {
    throw std::runtime_error(
        "provide exactly one of --payload-hex or --payload-file");
  }
  if (context_id > 0xffffu || schema_id > 0xffffu || route_id > 0xffffu ||
      flags > 0xffu) {
    throw std::runtime_error("context/schema/route must fit in 16 bits and "
                             "flags must fit in 8 bits");
  }

  qshell::record tx_record;
  tx_record.header.context_id = static_cast<std::uint16_t>(context_id);
  tx_record.header.round_id = round_id;
  tx_record.header.schema_id = static_cast<std::uint16_t>(schema_id);
  tx_record.header.flags = static_cast<std::uint8_t>(flags);
  tx_record.header.route_id = static_cast<std::uint16_t>(route_id);
  tx_record.payload = payload_hex.empty()
                          ? read_file(payload_file)
                          : qshell::parse_hex_bytes(payload_hex);

  const auto tx_bytes = qshell::encode_record(tx_record);
  if (tx_bytes.size() > qshell::coyote_stream_beat_bytes) {
    throw std::runtime_error("raw-roundtrip currently supports one 64-byte "
                             "QShell beat; max payload is 52 bytes");
  }

  if (verbose) {
    std::cout << "TX record bytes: " << tx_bytes.size() << '\n';
    std::cout << "TX: " << qshell::to_hex_string(tx_bytes) << '\n';
  }

  qshell::coyote_transport transport(vfpga);
  const auto rx_bytes = transport.roundtrip(
      tx_bytes, rx_window, std::chrono::milliseconds(timeout_ms));
  const auto rx_record = qshell::decode_record(rx_bytes, !no_trim);

  if (!output_file.empty()) {
    write_file(output_file, rx_bytes);
  }

  std::cout << "context=" << rx_record.header.context_id
            << " round=" << rx_record.header.round_id
            << " schema=" << rx_record.header.schema_id
            << " route=" << rx_record.header.route_id
            << " abi=" << static_cast<unsigned>(rx_record.header.abi_version)
            << " flags=0x" << std::hex
            << static_cast<unsigned>(rx_record.header.flags) << std::dec
            << " payload_bytes=" << rx_record.payload.size() << '\n';
  std::cout << "payload: " << qshell::to_hex_string(rx_record.payload) << '\n';

  if (verbose) {
    std::cout << "RX raw: " << qshell::to_hex_string(rx_bytes) << '\n';
  }

  return 0;
}

int route_install(int argc, char **argv) {
  namespace po = boost::program_options;
  qshell::abi_v2::install_route_body route;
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
  qshell::abi_v2::stage_route_body route;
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

void print_top_level_help() {
  std::cout
      << "QShell host CLI\n\n"
      << "Commands:\n"
      << "  raw-roundtrip   send one opaque QShell record through Coyote\n"
      << "  route-install   atomically install one typed resident route\n"
      << "  route-stage     stage a decoder owner for round-boundary commit\n"
      << "  route-read      read one committed resident route\n"
      << "  control-status  read coherent resident control status\n"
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
    if (command == "control-status") {
      return control_status(argc - 1, argv + 1);
    }

    throw std::runtime_error("unknown command: " + command);
  } catch (const std::exception &e) {
    std::cerr << "error: " << e.what() << '\n';
    return 1;
  }
}
