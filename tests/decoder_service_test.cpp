// The decoder service against a simulated QShell board: requests, sharing,
// refusal when full, session release, restart reconciliation, shell identity
// checks, and the socket protocol with the client library.

#include "qshell/decoder_service.hpp"
#include "qshell/service_client.hpp"
#include "qshell/service_server.hpp"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <cassert>
#include <condition_variable>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <mutex>
#include <optional>
#include <thread>
#include <tuple>
#include <unistd.h>

namespace {

using json = nlohmann::json;
using namespace qshell;
using namespace qshell::service;

const std::string identity_a(64, 'a');
const std::string identity_b(64, 'b');

// QShell's service and route semantics as the decoder service relies on
// them: an endpoint binds to the first unbound slot, state changes and
// decoupling advance the generation, scheduler changes need an empty route
// table, routes need a healthy bound service.
class fake_board final : public service_control {
public:
  struct service {
    std::uint16_t slot = 0;
    std::uint32_t generation = 1;
    bool available = false;
    bool quarantined = false;
    bool scheduler_configured = false;
    abi::service_scheduler_policy_body scheduler{};
  };

  std::string identity = identity_a;
  std::size_t slots = 3;
  std::map<std::uint32_t, service> services;
  std::map<std::uint32_t, abi::install_route_body> routes;
  std::map<std::uint16_t, std::string> images;
  std::size_t reconfigurations = 0;
  std::size_t epoch_resets = 0;

  // A programmed shell: nothing bound, the shell's initial images.
  void program() {
    services.clear();
    routes.clear();
    images.clear();
  }

  void decouple(std::uint16_t slot) {
    for (auto &[endpoint, state] : services) {
      if (state.slot == slot) {
        ++state.generation;
      }
    }
  }

  std::string shell_identity() override { return identity; }
  bool packed_host_return() override { return true; }
  void reset_epoch() override {
    ++epoch_resets;
    services.clear();
    routes.clear();
  }
  std::optional<service_binding>
  find_service_binding(std::uint32_t endpoint) override {
    if (services.count(endpoint) == 0) {
      return std::nullopt;
    }
    return read_service_binding(endpoint);
  }
  abi::service_scheduler_policy_body
  read_service_scheduler(std::uint32_t endpoint) override {
    return bound(endpoint).scheduler;
  }
  bool route_table_empty() override { return routes.empty(); }

  abi::set_service_state_body
  set_service_state(const abi::set_service_state_body &state) override {
    auto found = services.find(state.endpoint_id);
    if (found == services.end()) {
      std::uint16_t slot = 0;
      while (slot < slots && std::any_of(
                                 services.begin(), services.end(),
                                 [&](const auto &entry) {
                                   return entry.second.slot == slot;
                                 })) {
        ++slot;
      }
      if (slot == slots) {
        throw control_error(control_result::conflict, "no free slot");
      }
      found = services.emplace(state.endpoint_id, service{slot}).first;
    } else if (found->second.available != state.available ||
               found->second.quarantined != state.quarantined) {
      ++found->second.generation;
    }
    found->second.available = state.available;
    found->second.quarantined = state.quarantined;
    return state;
  }
  service_binding read_service_binding(std::uint32_t endpoint) override {
    const auto &state = bound(endpoint);
    service_binding binding;
    binding.endpoint_id = endpoint;
    binding.service_generation = state.generation;
    binding.physical_slot = state.slot;
    binding.lifecycle = state.quarantined ? 5 : state.available ? 3 : 0;
    binding.available = state.available;
    binding.quarantined = state.quarantined;
    binding.scheduler_configured = state.scheduler_configured;
    return binding;
  }
  abi::service_scheduler_policy_body configure_service_scheduler(
      const abi::service_scheduler_policy_body &policy) override {
    auto &state = bound(policy.endpoint_id);
    if (state.available || !routes.empty()) {
      throw control_error(control_result::conflict, "scheduler busy");
    }
    state.scheduler = policy;
    state.scheduler_configured = true;
    ++state.generation;
    return policy;
  }
  resident_frame_context initialize_frame_context(std::uint32_t,
                                                  std::uint16_t) override {
    throw std::logic_error("no frames");
  }
  void release_frame_context(std::uint32_t, std::uint32_t) override {}
  abi::install_route_body
  install_route(const abi::install_route_body &route) override {
    const auto &state = bound(route.decoder_endpoint_id);
    if (!state.available || state.quarantined || routes.size() >= 4 ||
        routes.count(route.capability_id) != 0) {
      throw control_error(control_result::conflict, "route refused");
    }
    routes[route.capability_id] = route;
    return route;
  }
  void remove_route(std::uint32_t capability) override {
    if (routes.erase(capability) == 0) {
      throw control_error(control_result::not_found, "no route");
    }
  }
  void fence_route(std::uint32_t) override {}
  void install_route_fallback(std::uint32_t, std::uint32_t) override {}
  void remove_route_fallback(std::uint32_t) override {}
  route_binding read_route_binding(std::uint32_t capability) override {
    const auto found = routes.find(capability);
    if (found == routes.end()) {
      throw control_error(control_result::not_found, "no route");
    }
    route_binding binding;
    binding.capability_id = capability;
    binding.active_endpoint_id = found->second.decoder_endpoint_id;
    binding.active_route_version = found->second.initial_route_version;
    binding.active_service_generation =
        bound(found->second.decoder_endpoint_id).generation;
    return binding;
  }
  bool set_quiesced(bool value) override { return value; }

private:
  service &bound(std::uint32_t endpoint) {
    const auto found = services.find(endpoint);
    if (found == services.end()) {
      throw control_error(control_result::not_found, "unbound endpoint");
    }
    return found->second;
  }
};

class fake_reconfigurator final : public partial_reconfigurator {
public:
  explicit fake_reconfigurator(fake_board &board) : board_(board) {}
  void reconfigure_app(const std::string &image, std::uint16_t slot) override {
    ++board_.reconfigurations;
    board_.decouple(slot);
    board_.images[slot] = image;
  }

private:
  fake_board &board_;
};

json contract(const std::string &family, std::uint32_t distance,
              const std::string &decoder_class, std::uint32_t schema,
              std::uint32_t syndrome_bytes, std::uint32_t correction_bytes,
              std::uint32_t streams) {
  json queue = streams == 1 ? json{{"kind", "exclusive"},
                                   {"max_streams", 1},
                                   {"max_records_per_stream", 1},
                                   {"arbitration", "none"},
                                   {"bound_formula", nullptr}}
                            : json{{"kind", "bounded"},
                                   {"max_streams", streams},
                                   {"max_records_per_stream", 1},
                                   {"arbitration", "record_round_robin"},
                                   {"bound_formula", "streams * record_beats"}};
  return {{"contract_version", 1},
          {"service",
           {{"name", decoder_class},
            {"family", "test"},
            {"quality_class", "exact"}}},
          {"qec",
           {{"code_family", family},
            {"problem_sizes", json::array({distance})},
            {"decoder_class", decoder_class}}},
          {"placement",
           {{"targets", json::array({"v80"})},
            {"slot_classes", json::array()},
            {"bitstream_id", std::string(64, '0')}}},
          {"resources",
           {{"luts", 0},
            {"registers", 0},
            {"bram36", 0},
            {"uram", 0},
            {"dsps", 0}}},
          {"auxiliary",
           {{"kind", "none"},
            {"exclusive", false},
            {"runtime", nullptr},
            {"time_sharing_model", "none"}}},
          {"syndrome_interface",
           {{"schema_id", schema},
            {"schema_name", "syndrome"},
            {"record_classes", json::array({"syndrome"})},
            {"max_payload_bytes", syndrome_bytes},
            {"requires_end_of_round", true}}},
          {"correction_interface",
           {{"schema_id", schema + 1},
            {"schema_name", "correction"},
            {"record_classes", json::array({"correction"})},
            {"max_payload_bytes", correction_bytes},
            {"requires_end_of_round", true}}},
          {"context_model",
           {{"kind", "stateless"},
            {"max_contexts", streams},
            {"reset_between_tenants", true}}},
          {"queue_model", queue},
          {"timing",
           {{"clock_hz", 250000000},
            {"latency_bound_ns", 1000},
            {"service_rate_records_per_second", 1000000},
            {"output_window_rounds", 0},
            {"bound_kind", "admitted_percentile"}}},
          {"lifecycle",
           {{"commands", {"identify", "quiesce", "reset", "health"}},
            {"quiesce_requires_empty", true},
            {"reset_clears_context", true}}},
          {"provenance",
           {{"record_abi", 2},
            {"control_abi", 1},
            {"shell_compatibility_id", identity_a},
            {"source_revision", "0000000"}}}};
}

struct fixture {
  std::filesystem::path directory;
  std::string catalog_text;
  std::map<std::string, std::string> artifacts;
};

// d3 fits every slot, d9 slots 1 and 2, loopback every slot (exclusive).
fixture make_fixture(const std::string &name) {
  fixture result;
  result.directory =
      std::filesystem::temp_directory_path() /
      ("qshell-decoder-service-" + name + "-" + std::to_string(::getpid()));
  std::filesystem::remove_all(result.directory);
  std::filesystem::create_directories(result.directory);
  json decoders = json::array();
  const std::vector<std::tuple<std::string, json, std::vector<int>>> specs{
      {"helios-d3",
       contract("surface_code", 3, "helios", 65537, 5, 9, 2),
       {0, 1, 2}},
      {"helios-d9",
       contract("surface_code", 9, "helios", 65537, 47, 228, 2),
       {1, 2}},
      {"loopback",
       contract("opaque_loopback", 1, "loopback", 1, 64, 64, 1),
       {0, 1, 2}},
  };
  int counter = 0;
  for (const auto &[decoder, base, regions] : specs) {
    auto entry = base;
    json images = json::array();
    for (const auto region : regions) {
      const auto path =
          result.directory / (decoder + "-" + std::to_string(region) + ".pdi");
      std::ofstream(path) << decoder << region;
      images.push_back({{"region", region},
                        {"image", path.string()},
                        {"sha256", sha256_file(path.string())}});
      entry["placement"]["slot_classes"].push_back("region-" +
                                                   std::to_string(region));
    }
    const auto artifact = std::string(63, '0') + std::to_string(++counter);
    entry["placement"]["bitstream_id"] = artifact;
    result.artifacts[decoder] = artifact;
    decoders.push_back(
        {{"name", decoder}, {"contract", entry}, {"images", images}});
  }
  json catalog{{"catalog_version", 1},
               {"shell",
                {{"identity", identity_a},
                 {"package", "/nix/store/shell"},
                 {"target", "v80"},
                 {"clock_hz", 250000000},
                 {"dispatch_cycles", 32},
                 {"return_cycles", 32},
                 {"route_capacity", 4},
                 {"queue_records", 8},
                 {"record_beats", 65},
                 {"host_endpoint", 100},
                 {"host_transport_bound_ns", 100000},
                 {"slots",
                  {{{"region", 0}, {"slot_class", "region-0"}},
                   {{"region", 1}, {"slot_class", "region-1"}},
                   {{"region", 2}, {"slot_class", "region-2"}}}}}},
               {"decoders", decoders}};
  result.catalog_text = catalog.dump();
  return result;
}

decoder_query query(const std::string &family, std::uint32_t distance) {
  decoder_query result;
  result.family = family;
  result.distance = distance;
  return result;
}

template <typename F> std::string error_code(F action) {
  try {
    action();
  } catch (const service_error &error) {
    return error.code();
  } catch (const client_error &error) {
    return error.code();
  }
  return "none";
}

void test_sha256() {
  const auto path = std::filesystem::temp_directory_path() /
                    ("qshell-sha256-" + std::to_string(::getpid()));
  std::ofstream(path) << "abc";
  assert(sha256_file(path.string()) ==
         "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
  std::ofstream(path, std::ios::trunc);
  assert(sha256_file(path.string()) ==
         "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
  std::filesystem::remove(path);
}

void test_catalog_validation(const fixture &data) {
  assert(parse_catalog_index(data.catalog_text).decoders.size() == 3);
  auto broken = json::parse(data.catalog_text);
  broken["decoders"][1]["contract"]["provenance"]["shell_compatibility_id"] =
      identity_b;
  assert(error_code([&] { parse_catalog_index(broken.dump()); }) ==
         "invalid_request");
  broken = json::parse(data.catalog_text);
  broken["decoders"][1]["images"].erase(0);
  assert(error_code([&] { parse_catalog_index(broken.dump()); }) ==
         "invalid_request");
}

void test_requests_and_restart(const fixture &data) {
  const auto state = (data.directory / "state.json").string();
  fake_board board;
  fake_reconfigurator reconfigurator(board);
  std::uint16_t d9_slot = 0, d3_slot = 0;
  {
    decoder_service service(parse_catalog_index(data.catalog_text), board,
                            reconfigurator, {"v80", state, false});
    service.start();
    assert(board.services.size() == 3 && board.reconfigurations == 0);
    for (const auto &[endpoint, state_of] : board.services) {
      assert(state_of.slot + 1u == endpoint && state_of.scheduler_configured);
    }

    const auto a = service.request(1, query("surface_code", 9));
    assert(a.reconfigured && !a.shared && (a.region == 1 || a.region == 2));
    assert(a.decoder == "helios-d9" && a.correction_bytes == 228);
    d9_slot = a.region;
    const auto b = service.request(2, query("surface_code", 3));
    assert(b.reconfigured && b.region != a.region);
    d3_slot = b.region;
    // A second d9 client shares the loaded decoder.
    const auto c = service.request(3, query("surface_code", 9));
    assert(c.shared && !c.reconfigured && c.region == a.region &&
           c.capability != a.capability && c.context != a.context);
    const auto d = service.request(4, query("opaque_loopback", 1));
    assert(d.reconfigured && d.region != a.region && d.region != b.region);
    assert(board.reconfigurations == 3 && board.routes.size() == 4);

    // Every slot and the route table are in use: a clear refusal, and the
    // board is unchanged.
    assert(error_code([&] { service.request(5, query("surface_code", 3)); }) ==
           "refused");
    assert(error_code([&] { service.request(5, query("color_code", 5)); }) ==
           "refused");
    assert(board.routes.size() == 4 && board.reconfigurations == 3);

    // A crashed client: its session closes and its route goes away; the slot
    // keeps its decoder, which the next d3 request reuses.
    assert(service.release_session(2) == 1);
    assert(board.routes.size() == 3);
    const auto listed = service.list();
    assert(listed.at("slots").at(d3_slot).at("status") == "idle");
    const auto e = service.request(5, query("surface_code", 3));
    assert(!e.reconfigured && e.region == d3_slot);
    assert(error_code([&] { service.release(9, 999); }) == "not_found");

    // A loopback route holds the third slot exclusively.
    assert(error_code([&] {
             service.request(6, query("opaque_loopback", 1));
           }) == "refused");
    // The process ends without releasing (SIGKILL): routes stay recorded.
  }

  // Restart: routes of the previous run are removed, the slots keep their
  // decoders, and a request for a loaded decoder loads nothing.
  {
    decoder_service service(parse_catalog_index(data.catalog_text), board,
                            reconfigurator, {"v80", state, false});
    service.start();
    assert(board.routes.empty() && board.epoch_resets == 1);
    const auto listed = service.list();
    assert(listed.at("slots").at(d9_slot).at("decoder") == "helios-d9");
    assert(listed.at("slots").at(d3_slot).at("decoder") == "helios-d3");
    const auto a = service.request(1, query("surface_code", 9));
    assert(!a.reconfigured && a.region == d9_slot);
    // A free slot holding another decoder is reloaded for a new one.
    const auto b = service.request(2, query("surface_code", 9));
    const auto c = service.request(3, query("surface_code", 9));
    assert(b.shared && c.reconfigured && c.region != d9_slot && c.region != 0);
    service.release_all();
    assert(board.routes.empty());
  }

  // A clean stop keeps the board's state: no epoch reset on the next start.
  {
    decoder_service service(parse_catalog_index(data.catalog_text), board,
                            reconfigurator, {"v80", state, false});
    service.start();
    assert(board.epoch_resets == 1);
    const auto before = board.reconfigurations;
    service.request(1, query("surface_code", 9));
    assert(board.reconfigurations == before);
    service.release_all();
  }

  // The board was programmed again (same shell): bindings are gone, so the
  // recorded images are no longer trusted.
  board.program();
  {
    decoder_service service(parse_catalog_index(data.catalog_text), board,
                            reconfigurator, {"v80", state, false});
    service.start();
    for (const auto &slot : service.list().at("slots")) {
      assert(slot.at("status") == "unknown");
    }
    const auto before = board.reconfigurations;
    assert(service.request(1, query("surface_code", 9)).reconfigured);
    assert(board.reconfigurations == before + 1);
    service.release_all();
  }

  // Another shell on the board: the state and the catalog are refused.
  board.identity = identity_b;
  {
    decoder_service service(parse_catalog_index(data.catalog_text), board,
                            reconfigurator, {"v80", state, false});
    assert(error_code([&] { service.start(); }) == "startup");
  }
  board.identity.clear();
  {
    decoder_service service(parse_catalog_index(data.catalog_text), board,
                            reconfigurator, {"v80", state, false});
    assert(error_code([&] { service.start(); }) == "startup");
  }
  board.identity = identity_a;
  auto recorded = load_state(state).value();
  recorded.shell_identity = identity_b;
  save_state(state, recorded);
  {
    decoder_service service(parse_catalog_index(data.catalog_text), board,
                            reconfigurator, {"v80", state, false});
    assert(error_code([&] { service.start(); }) == "startup");
  }
  {
    decoder_service service(parse_catalog_index(data.catalog_text), board,
                            reconfigurator, {"v80", state, true});
    service.start();
    assert(load_state(state)->shell_identity == identity_a);
  }

  // An image that does not match its recorded hash is not loaded.
  board.program();
  std::ofstream(data.directory / "helios-d9-1.pdi") << "tampered";
  std::ofstream(data.directory / "helios-d9-2.pdi") << "tampered";
  {
    decoder_service service(parse_catalog_index(data.catalog_text), board,
                            reconfigurator, {"v80", state, true});
    service.start();
    const auto before = board.reconfigurations;
    assert(error_code([&] { service.request(1, query("surface_code", 9)); }) !=
           "none");
    assert(board.reconfigurations == before && board.routes.empty());
    // The service keeps serving other decoders.
    assert(service.request(2, query("surface_code", 3)).reconfigured);
  }
}

void test_socket_sessions(const fixture &data) {
  fake_board board;
  fake_reconfigurator reconfigurator(board);
  decoder_service service(
      parse_catalog_index(data.catalog_text), board, reconfigurator,
      {"v80", (data.directory / "socket-state.json").string(), false});
  service.start();
  server_settings settings;
  settings.socket_path = (data.directory / "qshelld.sock").string();
  int stop[2];
  assert(::pipe(stop) == 0);
  bool ready = false;
  std::mutex mutex;
  std::condition_variable ready_changed;
  settings.ready = [&] {
    std::lock_guard<std::mutex> lock(mutex);
    ready = true;
    ready_changed.notify_all();
  };
  std::thread server([&] { run_server(service, settings, stop[0]); });
  {
    std::unique_lock<std::mutex> lock(mutex);
    ready_changed.wait(lock, [&] { return ready; });
  }
  assert(std::filesystem::status(settings.socket_path).permissions() ==
         (std::filesystem::perms::owner_read |
          std::filesystem::perms::owner_write));

  decoder_options options;
  options.socket = settings.socket_path;
  options.family = "surface_code";
  options.distance = 9;
  {
    auto first = open_decoder(options);
    auto second = open_decoder(options);
    assert(first.endpoint().packed_host_return &&
           first.endpoint().shell_identity == identity_a);
    assert(second.endpoint().route.shared &&
           second.endpoint().route.region == first.endpoint().route.region);
    assert(first.endpoint().data_lock == data_lock_path(settings.socket_path));
    // A third d9 client needs the other d9 slot, a fourth shares it, and a
    // fifth finds no slot (slot 0 has no d9 image) and no route capacity.
    auto third = open_decoder(options);
    auto fourth = open_decoder(options);
    assert(third.endpoint().route.region != first.endpoint().route.region &&
           third.endpoint().route.reconfigured);
    assert(fourth.endpoint().route.shared &&
           fourth.endpoint().route.region == third.endpoint().route.region);
    assert(error_code([&] { open_decoder(options); }) == "refused");
    assert(board.routes.size() == 4);
    const auto listed = list_service(settings.socket_path);
    // The listing connection is a session too.
    assert(listed.at("routes").size() == 4 &&
           listed.at("sessions").size() >= 5);
    second.release();
    assert(!second.valid());
    assert(list_service(settings.socket_path).at("routes").size() == 3);
    release_route(settings.socket_path, third.endpoint().route.capability);
    assert(board.routes.size() == 2);
  }
  // Destroying the handles closed their sessions.
  for (int poll = 0; poll < 100 && !board.routes.empty(); ++poll) {
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
  }
  assert(board.routes.empty());
  {
    // A session that just closes (a crashed client) loses its route.
    connection raw(settings.socket_path);
    raw.call({{"op", "request"}, {"family", "surface_code"}, {"distance", 3}});
    assert(board.routes.size() == 1);
  }
  for (int poll = 0; poll < 100 && !board.routes.empty(); ++poll) {
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
  }
  assert(board.routes.empty());
  assert(error_code([&] {
           connection raw(settings.socket_path);
           raw.call({{"op", "unknown"}});
         }) == "invalid_request");

  assert(::write(stop[1], "x", 1) == 1);
  server.join();
  assert(!std::filesystem::exists(settings.socket_path));
  ::close(stop[0]);
  ::close(stop[1]);
}

} // namespace

int main() {
  test_sha256();
  const auto data = make_fixture("requests");
  test_catalog_validation(data);
  test_requests_and_restart(data);
  const auto socket_data = make_fixture("socket");
  test_socket_sessions(socket_data);
  std::filesystem::remove_all(data.directory);
  std::filesystem::remove_all(socket_data.directory);
  std::cout << "decoder_service_test: PASS\n";
  return 0;
}
