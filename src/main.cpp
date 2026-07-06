#include "qshell/qshell.hpp"
#include "qshell/coyote_transport.hpp"

#include <boost/program_options.hpp>

#include <chrono>
#include <fstream>
#include <iostream>
#include <iterator>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

std::vector<std::uint8_t> read_file(const std::string& path) {
  std::ifstream in(path, std::ios::binary);
  if (!in) {
    throw std::runtime_error("failed to open input file: " + path);
  }
  return {std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>()};
}

void write_file(const std::string& path, const std::vector<std::uint8_t>& bytes) {
  std::ofstream out(path, std::ios::binary);
  if (!out) {
    throw std::runtime_error("failed to open output file: " + path);
  }
  out.write(reinterpret_cast<const char*>(bytes.data()), static_cast<std::streamsize>(bytes.size()));
}

int raw_roundtrip(int argc, char** argv) {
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
  opts.add_options()
      ("help,h", "show help")
      ("payload-hex", po::value<std::string>(&payload_hex), "opaque service payload as hex bytes")
      ("payload-file", po::value<std::string>(&payload_file), "opaque service payload from a binary file")
      ("output-file", po::value<std::string>(&output_file), "write raw received QShell record bytes")
      ("context", po::value<std::uint32_t>(&context_id)->default_value(0), "QShell context id")
      ("round", po::value<std::uint32_t>(&round_id)->default_value(0), "QShell round id")
      ("schema", po::value<std::uint32_t>(&schema_id)->default_value(0), "QShell schema id")
      ("route", po::value<std::uint32_t>(&route_id)->default_value(0), "QShell route id")
      ("flags", po::value<std::uint32_t>(&flags)->default_value(0), "QShell flags byte")
      ("rx-window", po::value<std::uint32_t>(&rx_window)->default_value(qshell::coyote_stream_beat_bytes), "receive window in bytes")
      ("timeout-ms", po::value<std::uint32_t>(&timeout_ms)->default_value(1000), "transfer timeout in milliseconds")
      ("vfpga", po::value<std::int32_t>(&vfpga)->default_value(0), "Coyote vFPGA id")
      ("no-trim", po::bool_switch(&no_trim), "do not trim trailing zero padding from decoded payload")
      ("verbose,v", po::bool_switch(&verbose), "print TX/RX records");

  po::variables_map vm;
  po::store(po::parse_command_line(argc, argv, opts), vm);
  po::notify(vm);

  if (vm.count("help")) {
    std::cout << opts << '\n';
    return 0;
  }

  if (payload_hex.empty() == payload_file.empty()) {
    throw std::runtime_error("provide exactly one of --payload-hex or --payload-file");
  }
  if (context_id > 0xffffu || schema_id > 0xffffu || route_id > 0xffffu || flags > 0xffu) {
    throw std::runtime_error("context/schema/route must fit in 16 bits and flags must fit in 8 bits");
  }

  qshell::record tx_record;
  tx_record.header.context_id = static_cast<std::uint16_t>(context_id);
  tx_record.header.round_id = round_id;
  tx_record.header.schema_id = static_cast<std::uint16_t>(schema_id);
  tx_record.header.flags = static_cast<std::uint8_t>(flags);
  tx_record.header.route_id = static_cast<std::uint16_t>(route_id);
  tx_record.payload = payload_hex.empty() ? read_file(payload_file) : qshell::parse_hex_bytes(payload_hex);

  const auto tx_bytes = qshell::encode_record(tx_record);
  if (tx_bytes.size() > qshell::coyote_stream_beat_bytes) {
    throw std::runtime_error("raw-roundtrip currently supports one 64-byte QShell beat; max payload is 52 bytes");
  }

  if (verbose) {
    std::cout << "TX record bytes: " << tx_bytes.size() << '\n';
    std::cout << "TX: " << qshell::to_hex_string(tx_bytes) << '\n';
  }

  qshell::coyote_transport transport(vfpga);
  const auto rx_bytes = transport.roundtrip(tx_bytes, rx_window, std::chrono::milliseconds(timeout_ms));
  const auto rx_record = qshell::decode_record(rx_bytes, !no_trim);

  if (!output_file.empty()) {
    write_file(output_file, rx_bytes);
  }

  std::cout << "context=" << rx_record.header.context_id
            << " round=" << rx_record.header.round_id
            << " schema=" << rx_record.header.schema_id
            << " route=" << rx_record.header.route_id
            << " abi=" << static_cast<unsigned>(rx_record.header.abi_version)
            << " flags=0x" << std::hex << static_cast<unsigned>(rx_record.header.flags) << std::dec
            << " payload_bytes=" << rx_record.payload.size() << '\n';
  std::cout << "payload: " << qshell::to_hex_string(rx_record.payload) << '\n';

  if (verbose) {
    std::cout << "RX raw: " << qshell::to_hex_string(rx_bytes) << '\n';
  }

  return 0;
}

void print_top_level_help() {
  std::cout << "QShell host CLI\n\n"
            << "Commands:\n"
            << "  raw-roundtrip   send one opaque QShell record through Coyote\n"
            << "  help            show this help\n";
}

} // namespace

int main(int argc, char** argv) {
  try {
    if (argc < 2 || std::string(argv[1]) == "help" || std::string(argv[1]) == "--help" || std::string(argv[1]) == "-h") {
      print_top_level_help();
      return 0;
    }

    const std::string command = argv[1];
    if (command == "raw-roundtrip") {
      return raw_roundtrip(argc - 1, argv + 1);
    }

    throw std::runtime_error("unknown command: " + command);
  } catch (const std::exception& e) {
    std::cerr << "error: " << e.what() << '\n';
    return 1;
  }
}
