#include "qshell/decoder_service.hpp"

#include <coyote/cRcnfg.hpp>

#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iostream>
#include <set>
#include <sstream>
#include <thread>
#include <unistd.h>

namespace qshell::service {
namespace {

using json = nlohmann::json;

constexpr std::uint8_t lifecycle_healthy = 3;
constexpr std::uint8_t lifecycle_faulty = 5;
constexpr std::uint64_t default_deadline_ns = 1000000000ull;

// ------------------------------------------------------------------ sha256

class sha256 {
public:
  void update(const std::uint8_t *data, std::size_t size) {
    for (std::size_t i = 0; i < size; ++i) {
      block_[used_++] = data[i];
      if (used_ == 64) {
        transform();
        used_ = 0;
      }
    }
    bits_ += static_cast<std::uint64_t>(size) * 8;
  }

  std::string hex() {
    const auto bits = bits_;
    const std::uint8_t one = 0x80;
    update(&one, 1);
    const std::uint8_t zero = 0;
    while (used_ != 56) {
      update(&zero, 1);
    }
    for (int i = 7; i >= 0; --i) {
      const auto byte = static_cast<std::uint8_t>(bits >> (i * 8));
      update(&byte, 1);
    }
    static constexpr char digits[] = "0123456789abcdef";
    std::string result;
    for (const auto word : state_) {
      for (int shift = 28; shift >= 0; shift -= 4) {
        result.push_back(digits[(word >> shift) & 0xfu]);
      }
    }
    return result;
  }

private:
  static std::uint32_t rotate(std::uint32_t value, int bits) {
    return (value >> bits) | (value << (32 - bits));
  }

  void transform() {
    static constexpr std::array<std::uint32_t, 64> k{
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
        0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
        0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
        0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
        0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
        0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2};
    std::array<std::uint32_t, 64> w{};
    for (int i = 0; i < 16; ++i) {
      w[i] = static_cast<std::uint32_t>(block_[4 * i]) << 24 |
             static_cast<std::uint32_t>(block_[4 * i + 1]) << 16 |
             static_cast<std::uint32_t>(block_[4 * i + 2]) << 8 |
             static_cast<std::uint32_t>(block_[4 * i + 3]);
    }
    for (int i = 16; i < 64; ++i) {
      const auto s0 =
          rotate(w[i - 15], 7) ^ rotate(w[i - 15], 18) ^ (w[i - 15] >> 3);
      const auto s1 =
          rotate(w[i - 2], 17) ^ rotate(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    auto a = state_[0], b = state_[1], c = state_[2], d = state_[3];
    auto e = state_[4], f = state_[5], g = state_[6], h = state_[7];
    for (int i = 0; i < 64; ++i) {
      const auto s1 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25);
      const auto choose = (e & f) ^ (~e & g);
      const auto t1 = h + s1 + choose + k[i] + w[i];
      const auto s0 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22);
      const auto majority = (a & b) ^ (a & c) ^ (b & c);
      const auto t2 = s0 + majority;
      h = g;
      g = f;
      f = e;
      e = d + t1;
      d = c;
      c = b;
      b = a;
      a = t1 + t2;
    }
    state_[0] += a;
    state_[1] += b;
    state_[2] += c;
    state_[3] += d;
    state_[4] += e;
    state_[5] += f;
    state_[6] += g;
    state_[7] += h;
  }

  std::array<std::uint32_t, 8> state_{0x6a09e667, 0xbb67ae85, 0x3c6ef372,
                                      0xa54ff53a, 0x510e527f, 0x9b05688c,
                                      0x1f83d9ab, 0x5be0cd19};
  std::array<std::uint8_t, 64> block_{};
  std::size_t used_ = 0;
  std::uint64_t bits_ = 0;
};

// ------------------------------------------------------------------ json

template <typename T> T get(const json &value, const char *key) {
  if (!value.is_object() || !value.contains(key)) {
    throw std::runtime_error(std::string("missing field ") + key);
  }
  return value.at(key).get<T>();
}

bool is_identity(const std::string &value) {
  return value.size() == 64 &&
         std::all_of(value.begin(), value.end(), [](unsigned char c) {
           return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
         });
}

std::uint32_t record_beats(std::uint32_t payload_bytes) {
  // A record's first beat carries the 48-byte header and 16 payload bytes.
  if (payload_bytes <= 16) {
    return 1;
  }
  return 1 + (payload_bytes - 16 + 63) / 64;
}

std::string slot_id(std::uint16_t region) {
  return "slot-" + std::to_string(region);
}

bool control_not_found(const control_error &error) {
  return error.result() == control_result::not_found;
}

// ------------------------------------------------------------------ backends

// Coyote has no unload: stop and unload only drop bookkeeping. A slot's
// content is unknown while a load is in progress and after a failed one.
class catalog_image_backend final : public os::image_backend {
public:
  catalog_image_backend(const catalog_index &catalog,
                        partial_reconfigurator &reconfigurator,
                        service_control &control,
                        std::vector<slot_record> &slots,
                        const std::string &board_identity)
      : catalog_(catalog), reconfigurator_(reconfigurator), control_(control),
        slots_(slots), board_identity_(board_identity) {}

  void load(const os::service_plan &plan) override {
    reconfigured_ = false;
    reconfigure_ns_ = 0;
    const auto *decoder = catalog_.find(plan.artifact_id);
    if (decoder == nullptr) {
      throw os::registry_error(os::registry_result::not_found,
                               "artifact " + plan.artifact_id +
                                   " is not in the catalog");
    }
    if (catalog_.shell.identity != board_identity_ ||
        decoder->contract.shell_compatibility_id != board_identity_) {
      throw os::registry_error(os::registry_result::invalid_state,
                               "decoder " + decoder->name +
                                   " is built for shell " +
                                   decoder->contract.shell_compatibility_id +
                                   "; the board runs shell " + board_identity_);
    }
    const auto *image = catalog_.image(plan.artifact_id, plan.physical_slot);
    if (image == nullptr) {
      throw os::registry_error(os::registry_result::not_found,
                               "decoder " + decoder->name +
                                   " has no image for slot " +
                                   std::to_string(plan.physical_slot));
    }
    auto &slot = slot_at(plan.physical_slot);
    if (slot.artifact_id == plan.artifact_id &&
        slot.image_sha256 == image->sha256) {
      return;
    }
    const auto actual = sha256_file(image->image);
    if (actual != image->sha256) {
      throw os::registry_error(os::registry_result::invalid_state,
                               "image " + image->image + " has sha256 " +
                                   actual + ", the catalog records " +
                                   image->sha256);
    }
    slot.artifact_id.clear();
    slot.image_sha256.clear();
    slot.image.clear();
    std::cerr << "qshelld: loading " << decoder->name << " into slot "
              << plan.physical_slot << " (" << image->image << ")\n";
    const auto start = std::chrono::steady_clock::now();
    reconfigurator_.reconfigure_app(image->image, plan.physical_slot);
    // The slot's decoupler state reaches QShell through a synchronizer.
    for (int poll = 0; poll < 1000; ++poll) {
      const auto binding = control_.find_service_binding(plan.endpoint_id);
      if (!binding.has_value() || !binding->decoupled) {
        break;
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    reconfigure_ns_ = static_cast<std::uint64_t>(
        std::chrono::duration_cast<std::chrono::nanoseconds>(
            std::chrono::steady_clock::now() - start)
            .count());
    slot.artifact_id = plan.artifact_id;
    slot.image_sha256 = image->sha256;
    slot.image = image->image;
    reconfigured_ = true;
  }

  os::service_image_identity identify(const os::service_plan &plan) override {
    const auto &slot = slot_at(plan.physical_slot);
    if (slot.artifact_id != plan.artifact_id) {
      throw os::registry_error(os::registry_result::invalid_state,
                               "slot " + std::to_string(plan.physical_slot) +
                                   " does not hold the planned decoder");
    }
    return {next_service_id(plan.physical_slot, plan.artifact_id),
            plan.artifact_id, plan.slot_id, plan.endpoint_id};
  }

  void stop(const os::loaded_service_state &) override {}
  void unload(const os::service_plan &) override {}

  std::string next_service_id(std::uint16_t region,
                              const std::string &artifact_id) {
    const auto *decoder = catalog_.find(artifact_id);
    return slot_id(region) + "/" +
           (decoder == nullptr ? artifact_id.substr(0, 12) : decoder->name) +
           "/" + std::to_string(++services_);
  }

  bool reconfigured() const noexcept { return reconfigured_; }
  std::uint64_t reconfigure_ns() const noexcept { return reconfigure_ns_; }

private:
  slot_record &slot_at(std::uint16_t region) {
    if (region >= slots_.size()) {
      throw os::registry_error(os::registry_result::invalid_state,
                               "slot " + std::to_string(region) +
                                   " is not a slot of the shell");
    }
    return slots_[region];
  }

  const catalog_index &catalog_;
  partial_reconfigurator &reconfigurator_;
  service_control &control_;
  std::vector<slot_record> &slots_;
  const std::string &board_identity_;
  bool reconfigured_ = false;
  std::uint64_t reconfigure_ns_ = 0;
  std::uint64_t services_ = 0;
};

// Helios and loopback keep no per-context state: a context needs only a
// healthy service with the request's schemas.
class stateless_context_backend final : public os::context_backend {
public:
  explicit stateless_context_backend(const catalog_index &catalog)
      : catalog_(catalog) {}

  void initialize(const os::loaded_service_state &service,
                  const os::decoder_request &request,
                  const std::optional<os::resident_frame_binding> &) override {
    const auto *decoder = catalog_.find(service.artifact_id);
    if (decoder == nullptr || service.health != os::service_health::healthy ||
        service.generation == 0 ||
        decoder->contract.contexts.kind != os::context_kind::stateless ||
        decoder->contract.syndrome.schema_id != request.syndrome_schema_id ||
        decoder->contract.correction.schema_id !=
            request.correction_schema_id) {
      throw os::registry_error(os::registry_result::invalid_state,
                               "context does not match a healthy stateless "
                               "service with the request's schemas");
    }
  }

  void release(const os::loaded_service_state &, std::uint32_t) override {}

private:
  const catalog_index &catalog_;
};

// The control-plane driver, except that slots keep the scheduler configured
// at start: QShell rejects scheduler changes while any route is installed.
class service_driver final : public os::qshell_driver {
public:
  service_driver(
      os::control_plane_driver &base, service_control &control,
      std::function<abi::service_scheduler_policy_body(std::uint32_t)>
          slot_policy)
      : base_(base), control_(control), slot_policy_(std::move(slot_policy)) {}

  void load_image(const os::service_plan &plan) override {
    base_.load_image(plan);
  }
  os::loaded_service_state
  verify_loaded_service(const os::service_plan &plan) override {
    return base_.verify_loaded_service(plan);
  }
  os::loaded_service_state
  start_service(const os::service_plan &plan) override {
    return base_.start_service(plan);
  }
  os::loaded_service_state
  configure_scheduler(const os::loaded_service_state &service,
                      const os::scheduler_policy_state &scheduler) override {
    const auto before = control_.read_service_binding(service.endpoint_id);
    if (before.endpoint_id != service.endpoint_id ||
        before.physical_slot != service.physical_slot ||
        before.service_generation != service.generation || before.available ||
        before.quarantined || before.decoupled) {
      throw os::registry_error(os::registry_result::stale_generation,
                               "service changed before it was started");
    }
    const auto expected = slot_policy_(service.endpoint_id);
    const auto configured =
        control_.read_service_scheduler(service.endpoint_id);
    if (!before.scheduler_configured || configured.mode != expected.mode ||
        configured.max_streams != expected.max_streams ||
        configured.max_records_per_stream != expected.max_records_per_stream ||
        configured.max_record_beats != expected.max_record_beats ||
        configured.service_interval_cycles !=
            expected.service_interval_cycles) {
      throw os::registry_error(os::registry_result::invalid_state,
                               "slot " + std::to_string(service.physical_slot) +
                                   " lost its scheduler configuration");
    }
    const auto binding =
        make_available(control_, service.endpoint_id, service.physical_slot);
    auto result = service;
    result.generation = binding.service_generation;
    result.health = os::service_health::healthy;
    result.scheduler = scheduler;
    return result;
  }
  void stop_service(const os::loaded_service_state &service) override {
    base_.stop_service(service);
  }
  void unload_image(const os::service_plan &plan) override {
    base_.unload_image(plan);
  }
  os::resident_frame_binding initialize_frame(std::uint32_t context_id,
                                              std::uint16_t qubits) override {
    return base_.initialize_frame(context_id, qubits);
  }
  void release_frame(const os::resident_frame_binding &frame) override {
    base_.release_frame(frame);
  }
  void initialize_context(
      const os::loaded_service_state &service,
      const os::decoder_request &request,
      const std::optional<os::resident_frame_binding> &frame) override {
    base_.initialize_context(service, request, frame);
  }
  void release_context(const os::loaded_service_state &service,
                       std::uint32_t context_id) override {
    base_.release_context(service, context_id);
  }
  void install_route(const abi::install_route_body &route,
                     std::uint32_t expected_generation) override {
    base_.install_route(route, expected_generation);
  }
  void remove_route(std::uint32_t capability) override {
    base_.remove_route(capability);
  }
  void fence_route(std::uint32_t capability) override {
    base_.fence_route(capability);
  }
  void install_fallback(std::uint32_t capability, std::uint32_t endpoint,
                        std::uint32_t expected_generation) override {
    base_.install_fallback(capability, endpoint, expected_generation);
  }
  void remove_fallback(std::uint32_t capability) override {
    base_.remove_fallback(capability);
  }
  void quiesce_routing() override { base_.quiesce_routing(); }
  os::loaded_service_state
  quarantine_service(const os::loaded_service_state &service) override {
    return base_.quarantine_service(service);
  }
  os::coprocessor_binding_state
  bind_coprocessor(const os::service_plan &plan,
                   const os::loaded_service_state &service) override {
    return base_.bind_coprocessor(plan, service);
  }
  os::coprocessor_binding_state
  verify_coprocessor(const os::service_plan &plan,
                     const os::loaded_service_state &service) override {
    return base_.verify_coprocessor(plan, service);
  }
  os::coprocessor_binding_state
  quiesce_coprocessor(const os::loaded_service_state &service) override {
    return base_.quiesce_coprocessor(service);
  }
  os::coprocessor_binding_state
  contain_coprocessor(const os::loaded_service_state &service) override {
    return base_.contain_coprocessor(service);
  }
  void unbind_coprocessor(const os::loaded_service_state &service) override {
    base_.unbind_coprocessor(service);
  }
  void recover_coprocessor(const os::loaded_service_state &service) override {
    base_.recover_coprocessor(service);
  }

  static service_binding make_available(service_control &control,
                                        std::uint32_t endpoint,
                                        std::uint16_t region) {
    const auto committed = control.set_service_state({endpoint, true, false});
    if (!committed.available || committed.quarantined ||
        committed.endpoint_id != endpoint) {
      throw os::registry_error(os::registry_result::invalid_state,
                               "available service state readback mismatch");
    }
    for (int poll = 0; poll < 2000; ++poll) {
      const auto binding = control.read_service_binding(endpoint);
      if (binding.endpoint_id != endpoint || binding.physical_slot != region) {
        throw os::registry_error(os::registry_result::invalid_state,
                                 "service binding moved while starting");
      }
      if (binding.quarantined || binding.lifecycle == lifecycle_faulty) {
        throw os::registry_error(os::registry_result::invalid_state,
                                 "service faulted while starting");
      }
      if (binding.available && !binding.decoupled &&
          binding.lifecycle == lifecycle_healthy &&
          binding.scheduler_configured) {
        return binding;
      }
      if (poll >= 64) {
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
      }
    }
    throw os::registry_error(os::registry_result::invalid_state,
                             "service did not become healthy");
  }

private:
  os::control_plane_driver &base_;
  service_control &control_;
  std::function<abi::service_scheduler_policy_body(std::uint32_t)> slot_policy_;
};

std::string describe(const os::admission_failure &failure) {
  std::string text = os::to_string(failure.reason);
  if (!failure.subject.empty()) {
    text += " (" + failure.subject + ")";
  }
  if (failure.limit != 0 || failure.observed != 0) {
    text += ": " + std::to_string(failure.observed) + " of " +
            std::to_string(failure.limit);
  }
  return text;
}

} // namespace

// ------------------------------------------------------------------ catalog

const catalog_decoder *
catalog_index::find(const std::string &artifact_id) const noexcept {
  for (const auto &decoder : decoders) {
    if (decoder.contract.artifact_id == artifact_id) {
      return &decoder;
    }
  }
  return nullptr;
}

const catalog_image *catalog_index::image(const std::string &artifact_id,
                                          std::uint16_t region) const noexcept {
  const auto *decoder = find(artifact_id);
  if (decoder == nullptr) {
    return nullptr;
  }
  for (const auto &image : decoder->images) {
    if (image.region == region) {
      return &image;
    }
  }
  return nullptr;
}

catalog_index parse_catalog_index(const std::string &json_text) {
  try {
    const auto root = json::parse(json_text);
    if (get<std::uint32_t>(root, "catalog_version") != 1) {
      throw std::runtime_error("unsupported catalog_version");
    }
    catalog_index index;
    const auto &shell = root.at("shell");
    index.shell.identity = get<std::string>(shell, "identity");
    if (!is_identity(index.shell.identity)) {
      throw std::runtime_error(
          "shell identity must be 64 lowercase hexadecimal digits");
    }
    index.shell.package = get<std::string>(shell, "package");
    index.shell.target = get<std::string>(shell, "target");
    index.shell.clock_hz = get<std::uint64_t>(shell, "clock_hz");
    index.shell.dispatch_cycles = get<std::uint64_t>(shell, "dispatch_cycles");
    index.shell.return_cycles = get<std::uint64_t>(shell, "return_cycles");
    index.shell.route_capacity = get<std::uint32_t>(shell, "route_capacity");
    index.shell.queue_records = get<std::uint32_t>(shell, "queue_records");
    index.shell.record_beats = get<std::uint32_t>(shell, "record_beats");
    index.shell.host_endpoint = get<std::uint32_t>(shell, "host_endpoint");
    index.shell.host_transport_bound_ns =
        get<std::uint64_t>(shell, "host_transport_bound_ns");
    if (index.shell.clock_hz == 0 || index.shell.route_capacity == 0 ||
        index.shell.queue_records == 0 || index.shell.record_beats == 0 ||
        index.shell.host_endpoint == 0) {
      throw std::runtime_error("shell parameters must be positive");
    }
    std::set<std::string> classes;
    for (const auto &slot : shell.at("slots")) {
      catalog_slot parsed{get<std::uint16_t>(slot, "region"),
                          get<std::string>(slot, "slot_class")};
      if (parsed.region != index.shell.slots.size() ||
          parsed.slot_class.empty() ||
          !classes.insert(parsed.slot_class).second) {
        throw std::runtime_error(
            "shell slots must be regions 0..n-1 with distinct slot classes");
      }
      index.shell.slots.push_back(parsed);
    }
    if (index.shell.slots.empty()) {
      throw std::runtime_error("the shell has no slots");
    }
    std::set<std::string> names, artifacts;
    for (const auto &entry : root.at("decoders")) {
      catalog_decoder decoder;
      decoder.name = get<std::string>(entry, "name");
      decoder.contract =
          os::parse_decoder_contract(entry.at("contract").dump());
      if (decoder.name.empty() || !names.insert(decoder.name).second ||
          !artifacts.insert(decoder.contract.artifact_id).second) {
        throw std::runtime_error("decoder names and artifacts must be unique");
      }
      if (decoder.contract.shell_compatibility_id != index.shell.identity) {
        throw std::runtime_error("decoder " + decoder.name +
                                 " is built for another shell");
      }
      std::set<std::string> image_classes;
      for (const auto &image : entry.at("images")) {
        catalog_image parsed{get<std::uint16_t>(image, "region"),
                             get<std::string>(image, "image"),
                             get<std::string>(image, "sha256"),
                             image.value("package", std::string{})};
        if (parsed.region >= index.shell.slots.size() ||
            !is_identity(parsed.sha256) || parsed.image.empty() ||
            !image_classes.insert(index.shell.slots[parsed.region].slot_class)
                 .second) {
          throw std::runtime_error("decoder " + decoder.name +
                                   " has an invalid image entry");
        }
        decoder.images.push_back(parsed);
      }
      if (decoder.images.empty() ||
          image_classes !=
              std::set<std::string>(decoder.contract.slot_classes.begin(),
                                    decoder.contract.slot_classes.end())) {
        throw std::runtime_error(
            "decoder " + decoder.name +
            " must have exactly one image per slot class of its contract");
      }
      index.decoders.push_back(std::move(decoder));
    }
    return index;
  } catch (const os::catalog_error &error) {
    throw service_error("invalid_request",
                        std::string("invalid catalog: ") + error.what());
  } catch (const std::exception &error) {
    throw service_error("invalid_request",
                        std::string("invalid catalog: ") + error.what());
  }
}

catalog_index load_catalog_index(const std::string &path) {
  std::ifstream input(path);
  if (!input) {
    throw service_error("invalid_request", "cannot read catalog " + path);
  }
  std::stringstream text;
  text << input.rdbuf();
  return parse_catalog_index(text.str());
}

std::string sha256_file(const std::string &path) {
  std::ifstream input(path, std::ios::binary);
  if (!input) {
    throw std::runtime_error("cannot read " + path);
  }
  sha256 digest;
  std::vector<char> buffer(1 << 20);
  while (input) {
    input.read(buffer.data(), static_cast<std::streamsize>(buffer.size()));
    digest.update(reinterpret_cast<const std::uint8_t *>(buffer.data()),
                  static_cast<std::size_t>(input.gcount()));
  }
  return digest.hex();
}

// ------------------------------------------------------------------ state

json to_json(const state_file &state) {
  json slots = json::array();
  for (const auto &slot : state.slots) {
    slots.push_back({{"region", slot.region},
                     {"endpoint", slot.endpoint},
                     {"generation", slot.generation},
                     {"artifact_id", slot.artifact_id},
                     {"image_sha256", slot.image_sha256},
                     {"image", slot.image}});
  }
  json routes = json::array();
  for (const auto &route : state.routes) {
    routes.push_back({{"capability", route.capability},
                      {"endpoint", route.endpoint},
                      {"region", route.region},
                      {"artifact_id", route.artifact_id},
                      {"session", route.session}});
  }
  return {{"state_version", 1},
          {"shell_identity", state.shell_identity},
          {"slots", slots},
          {"routes", routes}};
}

state_file state_from_json(const json &value) {
  if (get<std::uint32_t>(value, "state_version") != 1) {
    throw std::runtime_error("unsupported state_version");
  }
  state_file state;
  state.shell_identity = get<std::string>(value, "shell_identity");
  for (const auto &slot : value.at("slots")) {
    state.slots.push_back({get<std::uint16_t>(slot, "region"),
                           get<std::uint32_t>(slot, "endpoint"),
                           get<std::uint32_t>(slot, "generation"),
                           get<std::string>(slot, "artifact_id"),
                           get<std::string>(slot, "image_sha256"),
                           get<std::string>(slot, "image")});
  }
  for (const auto &route : value.at("routes")) {
    state.routes.push_back({get<std::uint32_t>(route, "capability"),
                            get<std::uint32_t>(route, "endpoint"),
                            get<std::uint16_t>(route, "region"),
                            get<std::string>(route, "artifact_id"),
                            get<std::uint64_t>(route, "session")});
  }
  return state;
}

std::optional<state_file> load_state(const std::string &path) {
  std::ifstream input(path);
  if (!input) {
    if (!std::filesystem::exists(path)) {
      return std::nullopt;
    }
    throw service_error("startup", "cannot read state file " + path);
  }
  try {
    return state_from_json(json::parse(input));
  } catch (const std::exception &error) {
    throw service_error("startup", "state file " + path +
                                       " is not valid: " + error.what());
  }
}

void save_state(const std::string &path, const state_file &state) {
  const auto text = to_json(state).dump(1) + "\n";
  const auto temporary = path + ".tmp";
  const int fd = ::open(temporary.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0600);
  if (fd < 0) {
    throw std::runtime_error("cannot write " + temporary + ": " +
                             std::strerror(errno));
  }
  std::size_t written = 0;
  while (written < text.size()) {
    const auto count =
        ::write(fd, text.data() + written, text.size() - written);
    if (count < 0) {
      if (errno == EINTR) {
        continue;
      }
      ::close(fd);
      throw std::runtime_error("cannot write " + temporary);
    }
    written += static_cast<std::size_t>(count);
  }
  if (::fsync(fd) != 0 || ::close(fd) != 0) {
    throw std::runtime_error("cannot sync " + temporary);
  }
  if (std::rename(temporary.c_str(), path.c_str()) != 0) {
    throw std::runtime_error("cannot replace " + path + ": " +
                             std::strerror(errno));
  }
}

// ------------------------------------------------------------------ routes

json to_json(const admitted_route &route) {
  return {{"session", route.session},
          {"capability", route.capability},
          {"context", route.context},
          {"initial_round", route.initial_round},
          {"route_version", route.route_version},
          {"endpoint", route.endpoint},
          {"region", route.region},
          {"decoder", route.decoder},
          {"artifact_id", route.artifact_id},
          {"family", route.family},
          {"distance", route.distance},
          {"decoder_class", route.decoder_class},
          {"source_endpoint", route.source_endpoint},
          {"correction_endpoint", route.correction_endpoint},
          {"syndrome_schema", route.syndrome_schema},
          {"correction_schema", route.correction_schema},
          {"syndrome_bytes", route.syndrome_bytes},
          {"correction_bytes", route.correction_bytes},
          {"shared", route.shared},
          {"reconfigured", route.reconfigured},
          {"reconfigure_ns", route.reconfigure_ns}};
}

admitted_route route_from_json(const json &value) {
  admitted_route route;
  route.session = get<std::uint64_t>(value, "session");
  route.capability = get<std::uint32_t>(value, "capability");
  route.context = get<std::uint32_t>(value, "context");
  route.initial_round = get<std::uint32_t>(value, "initial_round");
  route.route_version = get<std::uint32_t>(value, "route_version");
  route.endpoint = get<std::uint32_t>(value, "endpoint");
  route.region = get<std::uint16_t>(value, "region");
  route.decoder = get<std::string>(value, "decoder");
  route.artifact_id = get<std::string>(value, "artifact_id");
  route.family = get<std::string>(value, "family");
  route.distance = get<std::uint32_t>(value, "distance");
  route.decoder_class = get<std::string>(value, "decoder_class");
  route.source_endpoint = get<std::uint32_t>(value, "source_endpoint");
  route.correction_endpoint = get<std::uint32_t>(value, "correction_endpoint");
  route.syndrome_schema = get<std::uint32_t>(value, "syndrome_schema");
  route.correction_schema = get<std::uint32_t>(value, "correction_schema");
  route.syndrome_bytes = get<std::uint32_t>(value, "syndrome_bytes");
  route.correction_bytes = get<std::uint32_t>(value, "correction_bytes");
  route.shared = get<bool>(value, "shared");
  route.reconfigured = get<bool>(value, "reconfigured");
  route.reconfigure_ns = get<std::uint64_t>(value, "reconfigure_ns");
  return route;
}

// ------------------------------------------------------------------ board

class coyote_partial_reconfigurator::implementation {
public:
  explicit implementation(std::uint32_t device) : reconfiguration(device) {}
  coyote::cRcnfg reconfiguration;
};

coyote_partial_reconfigurator::coyote_partial_reconfigurator(
    std::uint32_t device)
    : implementation_(std::make_unique<implementation>(device)) {}

coyote_partial_reconfigurator::~coyote_partial_reconfigurator() = default;

void coyote_partial_reconfigurator::reconfigure_app(const std::string &image,
                                                    std::uint16_t region) {
  implementation_->reconfiguration.reconfigureApp(image,
                                                  static_cast<int>(region));
}

std::string control_client_service_control::shell_identity() {
  return client_.read_shell_identity();
}

bool control_client_service_control::packed_host_return() {
  return client_.supports_packed_host_return();
}

void control_client_service_control::reset_epoch() { client_.reset_epoch(); }

std::optional<service_binding>
control_client_service_control::find_service_binding(std::uint32_t endpoint) {
  try {
    return client_.read_service_binding(endpoint);
  } catch (const control_error &error) {
    if (control_not_found(error)) {
      return std::nullopt;
    }
    throw;
  }
}

abi::service_scheduler_policy_body
control_client_service_control::read_service_scheduler(std::uint32_t endpoint) {
  return client_.read_service_scheduler(endpoint);
}

bool control_client_service_control::route_table_empty() {
  return !client_.status().route_valid;
}

abi::set_service_state_body control_client_service_control::set_service_state(
    const abi::set_service_state_body &state) {
  return resident_.set_service_state(state);
}
service_binding
control_client_service_control::read_service_binding(std::uint32_t endpoint) {
  return resident_.read_service_binding(endpoint);
}
abi::service_scheduler_policy_body
control_client_service_control::configure_service_scheduler(
    const abi::service_scheduler_policy_body &policy) {
  return resident_.configure_service_scheduler(policy);
}
resident_frame_context
control_client_service_control::initialize_frame_context(std::uint32_t context,
                                                         std::uint16_t qubits) {
  return resident_.initialize_frame_context(context, qubits);
}
void control_client_service_control::release_frame_context(
    std::uint32_t context, std::uint32_t generation) {
  resident_.release_frame_context(context, generation);
}
abi::install_route_body control_client_service_control::install_route(
    const abi::install_route_body &route) {
  return resident_.install_route(route);
}
void control_client_service_control::remove_route(std::uint32_t capability) {
  resident_.remove_route(capability);
}
void control_client_service_control::fence_route(std::uint32_t capability) {
  resident_.fence_route(capability);
}
void control_client_service_control::install_route_fallback(
    std::uint32_t capability, std::uint32_t endpoint) {
  resident_.install_route_fallback(capability, endpoint);
}
void control_client_service_control::remove_route_fallback(
    std::uint32_t capability) {
  resident_.remove_route_fallback(capability);
}
route_binding
control_client_service_control::read_route_binding(std::uint32_t capability) {
  return resident_.read_route_binding(capability);
}
bool control_client_service_control::set_quiesced(bool value) {
  return resident_.set_quiesced(value);
}

// ------------------------------------------------------------------ service

class decoder_service::implementation {
public:
  implementation(const catalog_index &catalog, service_control &control,
                 partial_reconfigurator &reconfigurator,
                 service_settings settings)
      : catalog_(catalog), control_(control), settings_(std::move(settings)),
        images_(catalog_, reconfigurator, control_, state_.slots, identity_),
        contexts_(catalog_), base_driver_(control_, images_, contexts_),
        driver_(base_driver_, control_, [this](std::uint32_t endpoint) {
          return slot_policy(static_cast<std::uint16_t>(endpoint - 1));
        }) {}

  // --------------------------------------------------------------- start
  void start() {
    identity_ = control_.shell_identity();
    if (identity_.empty()) {
      throw service_error(
          "startup", "the board's shell reports no identity (a shell without "
                     "the identity registers or built without "
                     "QSHELL_SHELL_IDENTITY); refusing to manage it");
    }
    if (identity_ != catalog_.shell.identity) {
      throw service_error("startup", "the catalog is for shell " +
                                         catalog_.shell.identity +
                                         ", the board runs shell " + identity_);
    }
    packed_ = control_.packed_host_return();
    auto previous = load_state(settings_.state_path);
    if (previous.has_value() && previous->shell_identity != identity_) {
      if (!settings_.reset_state) {
        throw service_error(
            "startup", "state file " + settings_.state_path +
                           " records shell " + previous->shell_identity +
                           ", the board runs shell " + identity_ +
                           "; refusing to start (--reset-state discards it)");
      }
      std::cerr << "qshelld: discarding the state of shell "
                << previous->shell_identity << '\n';
      previous.reset();
    }

    // Routes of the previous run belong to clients that are gone.
    if (previous.has_value()) {
      for (const auto &route : previous->routes) {
        remove_hardware_route(route.capability);
        std::cerr << "qshelld: removed route " << route.capability
                  << " of a previous session\n";
      }
    }

    const auto regions = catalog_.shell.slots.size();
    state_.shell_identity = identity_;
    state_.slots.assign(regions, {});
    state_.routes.clear();
    for (std::uint16_t region = 0; region < regions; ++region) {
      auto &slot = state_.slots[region];
      slot.region = region;
      slot.endpoint = region + 1u;
      if (!previous.has_value()) {
        continue;
      }
      const auto recorded = std::find_if(
          previous->slots.begin(), previous->slots.end(),
          [&](const auto &candidate) { return candidate.region == region; });
      if (recorded == previous->slots.end() || recorded->artifact_id.empty()) {
        continue;
      }
      const auto binding = control_.find_service_binding(slot.endpoint);
      const auto *image = catalog_.image(recorded->artifact_id, region);
      if (binding.has_value() && binding->physical_slot == region &&
          binding->service_generation == recorded->generation &&
          !binding->decoupled && image != nullptr &&
          image->sha256 == recorded->image_sha256) {
        slot.artifact_id = recorded->artifact_id;
        slot.image_sha256 = recorded->image_sha256;
        slot.image = recorded->image;
        std::cerr << "qshelld: slot " << region << " holds "
                  << catalog_.find(slot.artifact_id)->name << '\n';
      } else {
        std::cerr << "qshelld: slot " << region
                  << " changed since the state was written; its content is "
                     "unknown\n";
      }
    }

    bool configured = control_.route_table_empty();
    for (std::uint16_t region = 0; configured && region < regions; ++region) {
      const auto binding = control_.find_service_binding(region + 1u);
      configured = binding.has_value() && binding->physical_slot == region &&
                   !binding->quarantined && binding->scheduler_configured &&
                   policy_equal(control_.read_service_scheduler(region + 1u),
                                slot_policy(region));
    }
    if (!configured) {
      std::cerr << "qshelld: binding and configuring " << regions << " slots\n";
      control_.reset_epoch();
      for (std::uint16_t region = 0; region < regions; ++region) {
        const std::uint32_t endpoint = region + 1u;
        control_.set_service_state({endpoint, false, false});
        const auto binding = control_.read_service_binding(endpoint);
        if (binding.physical_slot != region) {
          throw service_error("startup",
                              "endpoint " + std::to_string(endpoint) +
                                  " bound to slot " +
                                  std::to_string(binding.physical_slot) +
                                  ", expected slot " + std::to_string(region));
        }
        const auto policy = slot_policy(region);
        if (!policy_equal(control_.configure_service_scheduler(policy),
                          policy)) {
          throw service_error("startup", "slot " + std::to_string(region) +
                                             " scheduler readback mismatch");
        }
      }
    }

    registry_ = std::make_unique<os::host_registry>(fleet(), registry_secret());
    executor_ = std::make_unique<os::admission_executor>(*registry_, driver_);
    for (std::uint16_t region = 0; region < regions; ++region) {
      if (state_.slots[region].artifact_id.empty()) {
        control_.set_service_state({region + 1u, false, false});
      } else {
        register_idle(region);
      }
      refresh_generation(region);
    }
    save();
  }

  // --------------------------------------------------------------- request
  admitted_route request(std::uint64_t session, const decoder_query &query) {
    if (query.family.empty() || query.distance == 0) {
      throw service_error("invalid_request",
                          "a request needs a code family and a distance");
    }
    std::vector<const catalog_decoder *> matches;
    std::vector<std::string> classes;
    for (const auto &decoder : catalog_.decoders) {
      const auto &contract = decoder.contract;
      if (contract.code_family != query.family ||
          std::find(contract.problem_sizes.begin(),
                    contract.problem_sizes.end(),
                    query.distance) == contract.problem_sizes.end() ||
          (!query.decoder_class.empty() &&
           contract.decoder_class != query.decoder_class)) {
        continue;
      }
      matches.push_back(&decoder);
      if (std::find(classes.begin(), classes.end(), contract.decoder_class) ==
          classes.end()) {
        classes.push_back(contract.decoder_class);
      }
    }
    if (matches.empty()) {
      throw service_error("refused",
                          "the catalog has no decoder for " + query.family +
                              " distance " + std::to_string(query.distance) +
                              (query.decoder_class.empty()
                                   ? std::string{}
                                   : " of class " + query.decoder_class));
    }
    std::string last_failure;
    for (const auto &decoder_class : classes) {
      const auto *example = *std::find_if(
          matches.begin(), matches.end(), [&](const auto *candidate) {
            return candidate->contract.decoder_class == decoder_class;
          });
      os::decoder_request request;
      request.context_id = next_context_++;
      request.code_family = query.family;
      request.problem_size = query.distance;
      request.decoder_class = decoder_class;
      request.syndrome_schema_id = example->contract.syndrome.schema_id;
      request.correction_schema_id = example->contract.correction.schema_id;
      request.maximum_syndrome_payload_bytes =
          example->contract.syndrome.maximum_payload_bytes;
      request.maximum_correction_payload_bytes =
          example->contract.correction.maximum_payload_bytes;
      request.source_endpoint_id = catalog_.shell.host_endpoint;
      request.correction_endpoint_id = catalog_.shell.host_endpoint;
      request.deadline_ns =
          query.deadline_ns == 0 ? default_deadline_ns : query.deadline_ns;
      request.queue_limit_records = 1;
      request.initial_round_id = 0;
      request.initial_route_version = 1;
      request.allow_time_sharing = true;
      try {
        return admit(session, request, query);
      } catch (const service_error &error) {
        if (error.code() != "refused") {
          throw;
        }
        last_failure = error.what();
      }
    }
    throw service_error("refused", last_failure);
  }

  void release(std::uint64_t session, std::uint32_t capability) {
    (void)session;
    const auto found = routes_.find(capability);
    if (found == routes_.end()) {
      throw service_error("not_found", "no route with capability " +
                                           std::to_string(capability));
    }
    try {
      executor_->release(found->second.handle);
    } catch (const std::exception &error) {
      routes_.erase(found);
      record_routes();
      save();
      throw service_error("failed", std::string("releasing route ") +
                                        std::to_string(capability) +
                                        " failed: " + error.what());
    }
    std::cerr << "qshelld: released route " << capability << " ("
              << found->second.route.decoder << ", slot "
              << found->second.route.region << ")\n";
    const auto region = found->second.route.region;
    routes_.erase(found);
    refresh_generation(region);
    record_routes();
    save();
  }

  std::size_t release_session(std::uint64_t session) {
    std::vector<std::uint32_t> capabilities;
    for (const auto &[capability, entry] : routes_) {
      if (entry.route.session == session) {
        capabilities.push_back(capability);
      }
    }
    for (const auto capability : capabilities) {
      try {
        release(session, capability);
      } catch (const std::exception &error) {
        std::cerr << "qshelld: " << error.what() << '\n';
      }
    }
    return capabilities.size();
  }

  void release_all() {
    std::vector<std::uint32_t> capabilities;
    for (const auto &[capability, entry] : routes_) {
      capabilities.push_back(capability);
    }
    for (const auto capability : capabilities) {
      try {
        release(0, capability);
      } catch (const std::exception &error) {
        std::cerr << "qshelld: " << error.what() << '\n';
      }
    }
  }

  json list() const {
    json slots = json::array();
    const auto snapshot = registry_->snapshot();
    for (const auto &slot : state_.slots) {
      const auto *decoder =
          slot.artifact_id.empty() ? nullptr : catalog_.find(slot.artifact_id);
      json routes = json::array();
      for (const auto &[capability, entry] : routes_) {
        if (entry.route.region == slot.region) {
          routes.push_back(capability);
        }
      }
      const bool registered =
          std::any_of(snapshot.services.begin(), snapshot.services.end(),
                      [&](const auto &service) {
                        return service.physical_slot == slot.region;
                      });
      std::string status = decoder == nullptr ? "unknown"
                           : !routes.empty()  ? "busy"
                           : registered       ? "idle"
                                              : "stopped";
      slots.push_back(
          {{"region", slot.region},
           {"slot_class", catalog_.shell.slots[slot.region].slot_class},
           {"endpoint", slot.endpoint},
           {"generation", slot.generation},
           {"status", status},
           {"decoder",
            decoder == nullptr ? json(nullptr) : json(decoder->name)},
           {"artifact_id", slot.artifact_id},
           {"routes", routes}});
    }
    json routes = json::array();
    for (const auto &[capability, entry] : routes_) {
      routes.push_back(to_json(entry.route));
    }
    return {{"shell_identity", identity_},
            {"packed_host_return", packed_},
            {"route_capacity", catalog_.shell.route_capacity},
            {"slots", slots},
            {"routes", routes}};
  }

  const std::string &identity() const noexcept { return identity_; }
  bool packed() const noexcept { return packed_; }

private:
  struct route_entry {
    os::capability_handle handle;
    admitted_route route;
  };

  admitted_route admit(std::uint64_t session,
                       const os::decoder_request &request,
                       const decoder_query &query) {
    std::vector<os::loaded_service_state> retired;
    os::capability_handle handle;
    try {
      handle = executor_->admit(request);
    } catch (const os::admission_error &first) {
      // No eviction: only decoders without routes give up their slot.
      const auto snapshot = registry_->snapshot();
      for (const auto &service : snapshot.services) {
        if (service.admitted_routes.empty() &&
            service.fallback_reservations.empty()) {
          retired.push_back(service);
        }
      }
      if (retired.empty()) {
        throw service_error(
            "refused", "no " + request.decoder_class + " " +
                           request.code_family +
                           " d=" + std::to_string(request.problem_size) +
                           " can be admitted: " + describe(first.failure()));
      }
      for (const auto &service : retired) {
        retire(service);
      }
      try {
        handle = executor_->admit(request);
      } catch (const os::admission_error &second) {
        restore_idle();
        save();
        throw service_error(
            "refused", "no " + request.decoder_class + " " +
                           request.code_family +
                           " d=" + std::to_string(request.problem_size) +
                           " can be admitted: " + describe(second.failure()));
      } catch (const std::exception &error) {
        restore_idle();
        save();
        throw service_error("failed", error.what());
      }
    } catch (const service_error &) {
      throw;
    } catch (const std::exception &error) {
      save();
      throw service_error("failed", error.what());
    }

    const auto view = registry_->lookup(handle);
    const auto &plan = view.plan.primary;
    const auto *decoder = catalog_.find(plan.artifact_id);
    admitted_route route;
    route.session = session;
    route.capability = view.hardware_capability_id;
    route.context = request.context_id;
    route.initial_round = request.initial_round_id;
    route.route_version = request.initial_route_version;
    route.endpoint = plan.endpoint_id;
    route.region = plan.physical_slot;
    route.decoder = decoder->name;
    route.artifact_id = plan.artifact_id;
    route.family = query.family;
    route.distance = query.distance;
    route.decoder_class = decoder->contract.decoder_class;
    route.source_endpoint = request.source_endpoint_id;
    route.correction_endpoint = request.correction_endpoint_id;
    route.syndrome_schema = request.syndrome_schema_id;
    route.correction_schema = request.correction_schema_id;
    route.syndrome_bytes = decoder->contract.syndrome.maximum_payload_bytes;
    route.correction_bytes = decoder->contract.correction.maximum_payload_bytes;
    route.shared = plan.kind == os::candidate_kind::loaded_shared;
    const bool placed = plan.kind == os::candidate_kind::cached_placement;
    route.reconfigured = placed && images_.reconfigured();
    route.reconfigure_ns = route.reconfigured ? images_.reconfigure_ns() : 0;
    routes_[route.capability] = {handle, route};
    // Decoders retired for this request that kept their slot stay usable.
    restore_idle();
    refresh_generation(route.region);
    record_routes();
    save();
    std::cerr << "qshelld: route " << route.capability << " -> "
              << route.decoder << " in slot " << route.region
              << (route.shared ? " (shared)" : "")
              << (route.reconfigured ? " (reconfigured)" : "") << '\n';
    return route;
  }

  void register_idle(std::uint16_t region) {
    auto &slot = state_.slots[region];
    const auto *decoder = catalog_.find(slot.artifact_id);
    const auto binding =
        service_driver::make_available(control_, slot.endpoint, region);
    os::loaded_service_state service;
    service.service_id = images_.next_service_id(region, slot.artifact_id);
    service.artifact_id = slot.artifact_id;
    service.slot_id = slot_id(region);
    service.physical_slot = region;
    service.endpoint_id = slot.endpoint;
    service.generation = binding.service_generation;
    service.health = os::service_health::healthy;
    service.scheduler = admission_scheduler(decoder->contract);
    registry_->register_loaded_service(service);
    slot.generation = binding.service_generation;
  }

  void retire(const os::loaded_service_state &service) {
    base_driver_.stop_service(service);
    registry_->remove_loaded_service(service.service_id, service.generation);
    refresh_generation(service.physical_slot);
  }

  // Slots that hold a known decoder but no registered service.
  void restore_idle() {
    const auto snapshot = registry_->snapshot();
    for (auto &slot : state_.slots) {
      if (slot.artifact_id.empty() ||
          std::any_of(snapshot.services.begin(), snapshot.services.end(),
                      [&](const auto &service) {
                        return service.physical_slot == slot.region;
                      })) {
        continue;
      }
      try {
        register_idle(slot.region);
      } catch (const std::exception &error) {
        std::cerr << "qshelld: slot " << slot.region
                  << " could not be restarted: " << error.what() << '\n';
        slot.artifact_id.clear();
        slot.image_sha256.clear();
        slot.image.clear();
      }
      refresh_generation(slot.region);
    }
  }

  // The scheduler admission assumes for a decoder (as the planner places it).
  os::scheduler_policy_state
  admission_scheduler(const os::decoder_contract &contract) const {
    os::scheduler_policy_state scheduler;
    scheduler.kind = contract.queue.kind;
    scheduler.maximum_streams = contract.queue.kind == os::queue_kind::bounded
                                    ? contract.queue.maximum_streams
                                    : 1;
    scheduler.maximum_records_per_stream =
        contract.queue.maximum_records_per_stream;
    scheduler.maximum_record_beats =
        record_beats(contract.syndrome.maximum_payload_bytes);
    const auto rate = contract.timing.service_rate_records_per_second;
    scheduler.service_interval_cycles =
        (catalog_.shell.clock_hz + rate - 1) / rate;
    return scheduler;
  }

  // Every slot runs the same scheduler, configured once while no route
  // exists: bounded, up to the route capacity, the catalog's largest record.
  abi::service_scheduler_policy_body slot_policy(std::uint16_t region) const {
    std::uint32_t beats = 1, records = 1;
    for (const auto &decoder : catalog_.decoders) {
      beats = std::max(
          beats, record_beats(decoder.contract.syndrome.maximum_payload_bytes));
      records =
          std::max(records, decoder.contract.queue.maximum_records_per_stream);
    }
    abi::service_scheduler_policy_body policy;
    policy.endpoint_id = region + 1u;
    policy.mode = catalog_.shell.route_capacity > 1
                      ? abi::scheduler_mode::bounded
                      : abi::scheduler_mode::exclusive;
    policy.max_streams = catalog_.shell.route_capacity;
    policy.max_records_per_stream =
        std::min(records, catalog_.shell.queue_records);
    policy.max_record_beats = std::min(beats, catalog_.shell.record_beats);
    policy.service_interval_cycles = 1;
    return policy;
  }

  static bool policy_equal(const abi::service_scheduler_policy_body &left,
                           const abi::service_scheduler_policy_body &right) {
    return left.endpoint_id == right.endpoint_id && left.mode == right.mode &&
           left.max_streams == right.max_streams &&
           left.max_records_per_stream == right.max_records_per_stream &&
           left.max_record_beats == right.max_record_beats &&
           left.service_interval_cycles == right.service_interval_cycles;
  }

  os::fleet_snapshot fleet() const {
    os::fleet_snapshot fleet;
    fleet.shell.fpga_id = settings_.fpga_id;
    fleet.shell.target = catalog_.shell.target;
    fleet.shell.compatibility_id = identity_;
    fleet.shell.timing_bounded = true;
    fleet.shell.clock_hz = catalog_.shell.clock_hz;
    fleet.shell.dispatch_cycles = catalog_.shell.dispatch_cycles;
    fleet.shell.return_cycles = catalog_.shell.return_cycles;
    fleet.shell.maximum_route_capabilities = catalog_.shell.route_capacity;
    fleet.shell.maximum_queue_records = catalog_.shell.queue_records;
    fleet.shell.maximum_record_beats = catalog_.shell.record_beats;
    os::endpoint_state host;
    host.endpoint_id = catalog_.shell.host_endpoint;
    host.may_source_syndromes = true;
    host.may_receive_corrections = true;
    host.timing_bounded = true;
    host.transport_bound_ns = catalog_.shell.host_transport_bound_ns;
    for (const auto &decoder : catalog_.decoders) {
      fleet.artifacts.push_back(decoder.contract);
      host.syndrome_schema_ids.push_back(decoder.contract.syndrome.schema_id);
      host.correction_schema_ids.push_back(
          decoder.contract.correction.schema_id);
    }
    fleet.endpoints.push_back(host);
    for (const auto &slot : catalog_.shell.slots) {
      os::slot_state state;
      state.slot_id = slot_id(slot.region);
      state.physical_slot = slot.region;
      state.fpga_id = settings_.fpga_id;
      state.slot_class = slot.slot_class;
      state.service_endpoint_id = slot.region + 1u;
      state.available = true;
      fleet.slots.push_back(state);
    }
    return fleet;
  }

  static std::uint64_t registry_secret() {
    const auto now = std::chrono::steady_clock::now().time_since_epoch();
    const auto value = static_cast<std::uint64_t>(now.count()) ^
                       (static_cast<std::uint64_t>(::getpid()) << 32) ^
                       0x9e3779b97f4a7c15ull;
    return value == 0 ? 1 : value;
  }

  void remove_hardware_route(std::uint32_t capability) {
    try {
      control_.remove_route(capability);
    } catch (const control_error &error) {
      if (!control_not_found(error)) {
        throw;
      }
    }
    // A removed route's authority drains before the fence succeeds.
    for (int poll = 0; poll < 1000; ++poll) {
      try {
        control_.fence_route(capability);
        return;
      } catch (const control_error &error) {
        if (control_not_found(error)) {
          return;
        }
        if (error.result() != control_result::conflict) {
          throw;
        }
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    throw service_error("startup", "route " + std::to_string(capability) +
                                       " of a previous session does not drain");
  }

  void refresh_generation(std::uint16_t region) {
    const auto binding = control_.find_service_binding(region + 1u);
    state_.slots[region].generation =
        binding.has_value() ? binding->service_generation : 0;
  }

  void record_routes() {
    state_.routes.clear();
    for (const auto &[capability, entry] : routes_) {
      state_.routes.push_back({capability, entry.route.endpoint,
                               entry.route.region, entry.route.artifact_id,
                               entry.route.session});
    }
  }

  void save() const {
    if (!settings_.state_path.empty()) {
      save_state(settings_.state_path, state_);
    }
  }

  const catalog_index &catalog_;
  service_control &control_;
  service_settings settings_;
  std::string identity_;
  bool packed_ = false;
  state_file state_;
  catalog_image_backend images_;
  stateless_context_backend contexts_;
  os::control_plane_driver base_driver_;
  service_driver driver_;
  std::unique_ptr<os::host_registry> registry_;
  std::unique_ptr<os::admission_executor> executor_;
  std::map<std::uint32_t, route_entry> routes_;
  std::uint32_t next_context_ = 1;
};

decoder_service::decoder_service(catalog_index catalog,
                                 service_control &control,
                                 partial_reconfigurator &reconfigurator,
                                 service_settings settings)
    : catalog_(std::move(catalog)) {
  implementation_ = std::make_unique<implementation>(
      catalog_, control, reconfigurator, std::move(settings));
}

decoder_service::~decoder_service() = default;

void decoder_service::start() {
  implementation_->start();
  packed_host_return_ = implementation_->packed();
}

admitted_route decoder_service::request(std::uint64_t session,
                                        const decoder_query &query) {
  return implementation_->request(session, query);
}

void decoder_service::release(std::uint64_t session, std::uint32_t capability) {
  implementation_->release(session, capability);
}

std::size_t decoder_service::release_session(std::uint64_t session) {
  return implementation_->release_session(session);
}

void decoder_service::release_all() { implementation_->release_all(); }

nlohmann::json decoder_service::list() const { return implementation_->list(); }

const std::string &decoder_service::shell_identity() const noexcept {
  return implementation_->identity();
}

} // namespace qshell::service
