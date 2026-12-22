// Deployment-automation bench (Table 3): the QShell host runtime drives the
// Verilator model of the resident QShell service over its AXI-Lite control port.
//
// The runtime code is the production code (control_client, control_plane_driver,
// admission_executor, registry). Only the transport differs: on a board each
// control_io::transact() batch is one Coyote ioctl whose reads and writes are
// PCIe MMIO; here they are AXI-Lite transactions on the simulated control port.
// Image loading and decoder contexts are deployment backends without a concrete
// implementation in the runtime, so the bench uses no-op backends; reuse never
// loads an image.
//
// Measured per operation: host software time (wall time outside transact()),
// control batches (ioctls on a board), MMIO reads and writes, and FPGA
// mailbox cycles from the doorbell to the response at the 250 MHz shell clock.
// The PCIe round trips of the reads are not simulated. After a doorbell the
// bench lets the mailbox finish before the next transfer, as a board does:
// one PCIe read takes longer than any of these commands.

#include "Vcontrol_top.h"
#include "verilated.h"

#include "qshell/admission_executor.hpp"
#include "qshell/control_plane_driver.hpp"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <utility>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

using namespace qshell::os;
using clock_type = std::chrono::steady_clock;

constexpr double cycle_ns = 4.0; // 250 MHz shell clock

// Running totals of the transport. A snapshot is cheap to take: the command
// log is shared and referenced by index.
struct counters {
  std::uint64_t batches = 0;
  std::uint64_t reads = 0;
  std::uint64_t writes = 0;
  std::uint64_t commands = 0;
  std::uint64_t command_cycles = 0;
  std::uint64_t bus_cycles = 0;
  clock_type::duration inside{};
};

// Traffic of one measured interval.
struct traffic {
  counters totals;
  std::vector<std::pair<unsigned, std::uint64_t>> commands_run; // opcode, mailbox cycles
};

using command_log = std::vector<std::pair<unsigned, std::uint64_t>>;

traffic between(const counters &a, const counters &b, const command_log &log) {
  traffic d;
  d.totals.batches = a.batches - b.batches;
  d.totals.reads = a.reads - b.reads;
  d.totals.writes = a.writes - b.writes;
  d.totals.commands = a.commands - b.commands;
  d.totals.command_cycles = a.command_cycles - b.command_cycles;
  d.totals.bus_cycles = a.bus_cycles - b.bus_cycles;
  d.totals.inside = a.inside - b.inside;
  d.commands_run.assign(log.begin() + static_cast<long>(b.commands),
                        log.begin() + static_cast<long>(a.commands));
  return d;
}

class rtl_control_io final : public qshell::control_io {
public:
  explicit rtl_control_io(VerilatedContext &context) : top_(&context) {
    top_.aresetn = 0;
    idle();
    for (int i = 0; i < 16; ++i) tick();
    top_.aresetn = 1;
    for (int i = 0; i < 64; ++i) tick();
  }

  ~rtl_control_io() override { top_.final(); }

  void transact(std::vector<qshell::control_transfer> &transfers) override {
    const auto start = clock_type::now();
    ++stats.batches;
    for (auto &transfer : transfers) {
      if (transfer.kind == qshell::control_transfer_kind::write) {
        write(transfer.offset, transfer.value);
      } else {
        transfer.value = read(transfer.offset);
      }
    }
    stats.inside += clock_type::now() - start;
  }

  counters stats;
  command_log log;

private:
  static constexpr std::uint32_t doorbell = 0x018;
  static constexpr std::uint32_t command_base = 0x100;
  static constexpr std::uint8_t state_idle = 0;
  static constexpr std::uint8_t state_done = 2;
  static constexpr int limit = 1 << 20;

  Vcontrol_top top_;
  std::uint64_t command_word0_ = 0;

  void idle() {
    top_.awvalid = 0;
    top_.wvalid = 0;
    top_.bready = 0;
    top_.arvalid = 0;
    top_.rready = 0;
    top_.wstrb = 0xff;
  }

  void tick() {
    top_.aclk = 0;
    top_.eval();
    top_.aclk = 1;
    top_.eval();
  }

  void write(std::uint32_t offset, std::uint64_t value) {
    ++stats.writes;
    if (offset == command_base) command_word0_ = value;
    top_.awaddr = offset;
    top_.wdata = value;
    top_.wstrb = 0xff;
    top_.awvalid = 1;
    top_.wvalid = 1;
    for (int n = 0; top_.awvalid || top_.wvalid; ++n) {
      if (n == limit) throw std::runtime_error("AXI-Lite write stalled");
      top_.aclk = 0;
      top_.eval();
      const bool aw = top_.awvalid && top_.awready;
      const bool w = top_.wvalid && top_.wready;
      top_.aclk = 1;
      top_.eval();
      ++stats.bus_cycles;
      if (aw) top_.awvalid = 0;
      if (w) top_.wvalid = 0;
    }
    top_.bready = 1;
    for (int n = 0;; ++n) {
      if (n == limit) throw std::runtime_error("AXI-Lite response stalled");
      top_.aclk = 0;
      top_.eval();
      const bool b = top_.bvalid;
      const auto resp = top_.bresp;
      top_.aclk = 1;
      top_.eval();
      ++stats.bus_cycles;
      if (b) {
        if (resp != 0) throw std::runtime_error("AXI-Lite write error");
        break;
      }
    }
    top_.bready = 0;
    if (offset == doorbell) settle();
  }

  std::uint64_t read(std::uint32_t offset) {
    ++stats.reads;
    top_.araddr = offset;
    top_.arvalid = 1;
    for (int n = 0; top_.arvalid; ++n) {
      if (n == limit) throw std::runtime_error("AXI-Lite read stalled");
      top_.aclk = 0;
      top_.eval();
      const bool ar = top_.arready;
      top_.aclk = 1;
      top_.eval();
      ++stats.bus_cycles;
      if (ar) top_.arvalid = 0;
    }
    top_.rready = 1;
    std::uint64_t value = 0;
    for (int n = 0;; ++n) {
      if (n == limit) throw std::runtime_error("AXI-Lite read data stalled");
      top_.aclk = 0;
      top_.eval();
      const bool r = top_.rvalid;
      value = top_.rdata;
      top_.aclk = 1;
      top_.eval();
      ++stats.bus_cycles;
      if (r) break;
    }
    top_.rready = 0;
    return value;
  }

  // Cycles from the accepted doorbell until the response is ready.
  void settle() {
    ++stats.commands;
    std::uint64_t cycles = 0;
    while (top_.control_state != state_done && top_.control_state != state_idle) {
      if (cycles == limit) throw std::runtime_error("control command stalled");
      tick();
      ++cycles;
    }
    // A command that completes in the doorbell cycle is still one cycle.
    cycles = std::max<std::uint64_t>(cycles, 1);
    stats.command_cycles += cycles;
    log.emplace_back(static_cast<unsigned>(command_word0_ & 0xffffu), cycles);
  }
};

// Forwards every driver call and records the counters of the ones measured.
class timed_driver final : public qshell_driver {
public:
  timed_driver(qshell_driver &inner, rtl_control_io &io) : inner_(inner), io_(io) {}

  struct sample {
    traffic io;
    clock_type::duration wall{};
  };
  std::map<std::string, std::vector<sample>> samples;
  bool recording = false;

  template <typename F> auto timed(const char *name, F &&call) {
    const auto before = io_.stats;
    const auto start = clock_type::now();
    auto result = call();
    const auto wall = clock_type::now() - start;
    if (recording) samples[name].push_back({between(io_.stats, before, io_.log), wall});
    return result;
  }

  void load_image(const service_plan &p) override { inner_.load_image(p); }
  loaded_service_state verify_loaded_service(const service_plan &p) override {
    return timed("verify_loaded_service", [&] { return inner_.verify_loaded_service(p); });
  }
  loaded_service_state start_service(const service_plan &p) override {
    return inner_.start_service(p);
  }
  loaded_service_state configure_scheduler(const loaded_service_state &s,
                                           const scheduler_policy_state &c) override {
    return timed("configure_scheduler", [&] { return inner_.configure_scheduler(s, c); });
  }
  void stop_service(const loaded_service_state &s) override { inner_.stop_service(s); }
  void unload_image(const service_plan &p) override { inner_.unload_image(p); }
  resident_frame_binding initialize_frame(std::uint32_t c, std::uint16_t q) override {
    return timed("initialize_frame", [&] { return inner_.initialize_frame(c, q); });
  }
  void release_frame(const resident_frame_binding &f) override { inner_.release_frame(f); }
  void initialize_context(const loaded_service_state &s, const decoder_request &r,
                          const std::optional<resident_frame_binding> &f) override {
    timed("initialize_context", [&] { inner_.initialize_context(s, r, f); return 0; });
  }
  void release_context(const loaded_service_state &s, std::uint32_t c) override {
    inner_.release_context(s, c);
  }
  void install_route(const qshell::abi::install_route_body &r, std::uint32_t g) override {
    timed("install_route", [&] { inner_.install_route(r, g); return 0; });
  }
  void remove_route(std::uint32_t c) override { inner_.remove_route(c); }
  void fence_route(std::uint32_t c) override { inner_.fence_route(c); }
  void install_fallback(std::uint32_t c, std::uint32_t e, std::uint32_t g) override {
    inner_.install_fallback(c, e, g);
  }
  void remove_fallback(std::uint32_t c) override { inner_.remove_fallback(c); }
  void quiesce_routing() override { inner_.quiesce_routing(); }
  loaded_service_state quarantine_service(const loaded_service_state &s) override {
    return inner_.quarantine_service(s);
  }
  coprocessor_binding_state bind_coprocessor(const service_plan &p,
                                             const loaded_service_state &s) override {
    return inner_.bind_coprocessor(p, s);
  }
  coprocessor_binding_state verify_coprocessor(const service_plan &p,
                                               const loaded_service_state &s) override {
    return inner_.verify_coprocessor(p, s);
  }
  coprocessor_binding_state quiesce_coprocessor(const loaded_service_state &s) override {
    return inner_.quiesce_coprocessor(s);
  }
  coprocessor_binding_state contain_coprocessor(const loaded_service_state &s) override {
    return inner_.contain_coprocessor(s);
  }
  void unbind_coprocessor(const loaded_service_state &s) override {
    inner_.unbind_coprocessor(s);
  }
  void recover_coprocessor(const loaded_service_state &s) override {
    inner_.recover_coprocessor(s);
  }

private:
  qshell_driver &inner_;
  rtl_control_io &io_;

};

class no_images final : public image_backend {
public:
  int loads = 0;
  void load(const service_plan &) override { ++loads; }
  service_image_identity identify(const service_plan &plan) override {
    return {"service-" + plan.slot_id, plan.artifact_id, plan.slot_id, plan.endpoint_id};
  }
  void stop(const loaded_service_state &) override {}
  void unload(const service_plan &) override {}
};

class no_contexts final : public context_backend {
public:
  void initialize(const loaded_service_state &, const decoder_request &,
                  const std::optional<resident_frame_binding> &) override {}
  void release(const loaded_service_state &, std::uint32_t) override {}
};

decoder_contract artifact() {
  decoder_contract value;
  value.artifact_id = "helios-d3";
  value.shell_compatibility_id = "shell";
  value.service_name = "helios";
  value.service_family = "helios";
  value.quality_class = "exact";
  value.code_family = "surface";
  value.problem_sizes = {3};
  value.decoder_class = "union-find";
  value.targets = {"v80"};
  value.slot_classes = {"small"};
  value.resources = {10, 10, 0, 0, 0};
  value.syndrome = {0x10001, "syndrome", 64, true};
  value.correction = {0x30001, "frame", 88, true};
  value.contexts = {context_kind::single, 1, true};
  value.queue = {queue_kind::exclusive, 1, 1, "none", {}};
  value.timing = {true, 250000000, 100, 50000000, 1, "worst_case"};
  return value;
}

fleet_snapshot fleet() {
  fleet_snapshot value;
  value.shell = {"fpga-0", "v80", "shell", true, 250000000, 3, 5, 4, 8, 65};
  value.endpoints = {
      {10, true, false, true, 20, {0x10001}, {}},
      {11, false, true, true, 10, {}, {0x30001}, true, 256},
  };
  value.artifacts = {artifact()};
  slot_state slot;
  slot.slot_id = "slot-0";
  slot.physical_slot = 0;
  slot.fpga_id = "fpga-0";
  slot.slot_class = "small";
  slot.service_endpoint_id = 100;
  slot.capacity = {100, 100, 10, 10, 10};
  value.slots = {slot};
  return value;
}

decoder_request request(std::uint32_t context, std::uint32_t version) {
  decoder_request value;
  value.context_id = context;
  value.code_family = "surface";
  value.problem_size = 3;
  value.decoder_class = "union-find";
  value.quality_classes = {"exact"};
  value.syndrome_schema_id = 0x10001;
  value.correction_schema_id = 0x30001;
  value.maximum_syndrome_payload_bytes = 64;
  value.maximum_correction_payload_bytes = 48;
  value.source_endpoint_id = 10;
  value.correction_endpoint_id = 11;
  value.deadline_ns = 1000;
  value.queue_limit_records = 1;
  value.initial_round_id = 9;
  value.initial_route_version = version;
  value.resident_frame_qubits = 130;
  return value;
}

double median(std::vector<double> v) {
  std::sort(v.begin(), v.end());
  return v.empty() ? 0.0 : v[v.size() / 2];
}

double ns(clock_type::duration d) {
  return std::chrono::duration<double, std::nano>(d).count();
}

std::string entry(const char *name, const std::vector<timed_driver::sample> &samples) {
  std::vector<double> host;
  for (const auto &s : samples) host.push_back(ns(s.wall - s.io.totals.inside));
  const auto &first = samples.front().io.totals;
  const auto &first_commands = samples.front().io.commands_run;
  for (const auto &s : samples) {
    if (s.io.totals.reads != first.reads || s.io.totals.writes != first.writes ||
        s.io.totals.batches != first.batches || s.io.commands_run != first_commands) {
      throw std::runtime_error(std::string(name) + ": control traffic differs between repetitions");
    }
  }
  std::string commands;
  for (const auto &[opcode, cycles] : first_commands) {
    commands += (commands.empty() ? "" : ", ") + std::string("{\"opcode\": ") +
                std::to_string(opcode) + ", \"mailbox_cycles\": " + std::to_string(cycles) + "}";
  }
  std::printf("  %-22s host %7.2f us  ioctls %3llu  MMIO reads %3llu  writes %3llu  "
              "commands %2llu  mailbox %4llu cycles\n",
              name, median(host) / 1000.0, (unsigned long long)first.batches,
              (unsigned long long)first.reads, (unsigned long long)first.writes,
              (unsigned long long)first.commands, (unsigned long long)first.command_cycles);
  char buffer[512];
  std::snprintf(buffer, sizeof buffer,
                "\"%s\": {\"repetitions\": %zu, \"host_software_ns_median\": %.0f, "
                "\"control_batches\": %llu, \"mmio_reads\": %llu, \"mmio_writes\": %llu, "
                "\"mailbox_cycles\": %llu, \"commands\": [",
                name, samples.size(), median(host), (unsigned long long)first.batches,
                (unsigned long long)first.reads, (unsigned long long)first.writes,
                (unsigned long long)first.command_cycles);
  return std::string(buffer) + commands + "]}";
}

} // namespace

int main(int argc, char **argv) {
  const char *output = argc > 1 ? argv[1] : "automation.json";
  const int repetitions = argc > 2 ? std::atoi(argv[2]) : 200;
  VerilatedContext context;
  rtl_control_io io(context);
  qshell::control_client client(io);
  control_client_resident_control control(client);
  no_images images;
  no_contexts contexts;
  control_plane_driver driver(control, images, contexts);
  timed_driver timed(driver, io);
  host_registry registry(fleet(), 0x1234);
  admission_executor executor(registry, timed);

  // Cold admission loads the image once; every later admission reuses it.
  executor.release(executor.admit(request(0x40, 1)));
  if (images.loads != 1) throw std::runtime_error("cold admission did not load the image");

  // First pass: whole reuses. Second pass: the driver calls inside them (the
  // per-call bookkeeping stays out of the first pass).
  std::vector<timed_driver::sample> reuse;
  for (int pass = 0; pass < 2; ++pass) {
    timed.recording = pass == 1;
    for (int i = 0; i < repetitions; ++i) {
      const auto before = io.stats;
      const auto start = clock_type::now();
      const auto handle = executor.admit(request(0x41 + i, 2 + i + pass * repetitions));
      const auto wall = clock_type::now() - start;
      if (pass == 0) reuse.push_back({between(io.stats, before, io.log), wall});
      executor.release(handle);
    }
  }
  if (images.loads != 1) throw std::runtime_error("reuse loaded an image");

  std::printf("automation bench: %d repetitions, resident QShell RTL in Verilator\n", repetitions);
  std::vector<std::string> entries{entry("reuse_running_service", reuse)};
  for (const char *part : {"verify_loaded_service", "configure_scheduler", "initialize_frame",
                           "initialize_context", "install_route"}) {
    auto found = timed.samples.find(part);
    if (found != timed.samples.end()) entries.push_back(entry(part, found->second));
  }
  std::FILE *json = std::fopen(output, "w");
  if (json == nullptr) throw std::runtime_error("cannot write output");
  std::fprintf(json, "{\"repetitions\": %d, \"shell_clock_mhz\": 250, \"operations\": {", repetitions);
  for (std::size_t i = 0; i < entries.size(); ++i)
    std::fprintf(json, "%s\n  %s", i ? "," : "", entries[i].c_str());
  std::fprintf(json, "\n}}\n");
  std::fclose(json);
  return 0;
}
