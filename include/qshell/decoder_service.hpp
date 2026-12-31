#pragma once

// The decoder service behind qshelld: it owns one board's QShell control, its
// partial reconfiguration and its slot state, and admits decoder requests of
// client sessions with the catalog, the admission planner and the route
// registry. It is independent of the socket server and of Coyote, so it can
// run against simulated control.

#include "qshell/admission_executor.hpp"
#include "qshell/control.hpp"
#include "qshell/control_plane_driver.hpp"
#include "qshell/decoder_catalog.hpp"

#include <nlohmann/json.hpp>

#include <cstdint>
#include <map>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

namespace qshell::service {

// ------------------------------------------------------------------ catalog

struct catalog_image {
  std::uint16_t region = 0;
  std::string image;
  std::string sha256;
  std::string package;
};

struct catalog_decoder {
  std::string name;
  os::decoder_contract contract;
  std::vector<catalog_image> images;
};

struct catalog_slot {
  std::uint16_t region = 0;
  std::string slot_class;
};

struct catalog_shell {
  std::string identity;
  std::string package;
  std::string target;
  std::uint64_t clock_hz = 0;
  std::uint64_t dispatch_cycles = 0;
  std::uint64_t return_cycles = 0;
  std::uint32_t route_capacity = 0;
  std::uint32_t queue_records = 0;
  std::uint32_t record_beats = 0;
  std::uint32_t host_endpoint = 0;
  std::uint64_t host_transport_bound_ns = 0;
  std::vector<catalog_slot> slots;
};

// The index a catalog derivation writes (lib.mkDecoderCatalog).
struct catalog_index {
  catalog_shell shell;
  std::vector<catalog_decoder> decoders;

  const catalog_decoder *find(const std::string &artifact_id) const noexcept;
  const catalog_image *image(const std::string &artifact_id,
                             std::uint16_t region) const noexcept;
};

catalog_index parse_catalog_index(const std::string &json_text);
catalog_index load_catalog_index(const std::string &path);

std::string sha256_file(const std::string &path);

// ------------------------------------------------------------------ state

// What a slot holds. An empty artifact means unknown content.
struct slot_record {
  std::uint16_t region = 0;
  std::uint32_t endpoint = 0;
  std::uint32_t generation = 0;
  std::string artifact_id;
  std::string image_sha256;
  std::string image;
};

struct route_record {
  std::uint32_t capability = 0;
  std::uint32_t endpoint = 0;
  std::uint16_t region = 0;
  std::string artifact_id;
  std::uint64_t session = 0;
};

struct state_file {
  std::string shell_identity;
  std::vector<slot_record> slots;
  std::vector<route_record> routes;
};

nlohmann::json to_json(const state_file &state);
state_file state_from_json(const nlohmann::json &value);
std::optional<state_file> load_state(const std::string &path);
// Written to a temporary file in the same directory, synced, then renamed.
void save_state(const std::string &path, const state_file &state);

// ------------------------------------------------------------------ board

class partial_reconfigurator {
public:
  virtual ~partial_reconfigurator() = default;
  // Returns once the image is loaded and the slot is coupled again.
  virtual void reconfigure_app(const std::string &image,
                               std::uint16_t region) = 0;
};

class coyote_partial_reconfigurator final : public partial_reconfigurator {
public:
  explicit coyote_partial_reconfigurator(std::uint32_t device = 0);
  ~coyote_partial_reconfigurator() override;
  void reconfigure_app(const std::string &image, std::uint16_t region) override;

private:
  class implementation;
  std::unique_ptr<implementation> implementation_;
};

// The QShell control qshelld uses: the resident control of the admission
// path plus the reads and resets it needs to reconcile a board.
class service_control : public os::resident_control {
public:
  virtual std::string shell_identity() = 0;
  virtual bool packed_host_return() = 0;
  virtual void reset_epoch() = 0;
  // Empty when the endpoint is bound to no slot.
  virtual std::optional<service_binding>
  find_service_binding(std::uint32_t endpoint_id) = 0;
  virtual abi::service_scheduler_policy_body
  read_service_scheduler(std::uint32_t endpoint_id) = 0;
  virtual bool route_table_empty() = 0;
};

class control_client_service_control final : public service_control {
public:
  explicit control_client_service_control(control_client &client)
      : client_(client), resident_(client) {}

  std::string shell_identity() override;
  bool packed_host_return() override;
  void reset_epoch() override;
  std::optional<service_binding>
  find_service_binding(std::uint32_t endpoint_id) override;
  abi::service_scheduler_policy_body
  read_service_scheduler(std::uint32_t endpoint_id) override;
  bool route_table_empty() override;

  abi::set_service_state_body
  set_service_state(const abi::set_service_state_body &state) override;
  service_binding read_service_binding(std::uint32_t endpoint_id) override;
  abi::service_scheduler_policy_body configure_service_scheduler(
      const abi::service_scheduler_policy_body &policy) override;
  resident_frame_context
  initialize_frame_context(std::uint32_t context_id,
                           std::uint16_t qubit_count) override;
  void release_frame_context(std::uint32_t context_id,
                             std::uint32_t frame_generation) override;
  abi::install_route_body
  install_route(const abi::install_route_body &route) override;
  void remove_route(std::uint32_t capability_id) override;
  void fence_route(std::uint32_t capability_id) override;
  void install_route_fallback(std::uint32_t capability_id,
                              std::uint32_t endpoint_id) override;
  void remove_route_fallback(std::uint32_t capability_id) override;
  route_binding read_route_binding(std::uint32_t capability_id) override;
  bool set_quiesced(bool value) override;

private:
  control_client &client_;
  os::control_client_resident_control resident_;
};

// ------------------------------------------------------------------ service

class service_error : public std::runtime_error {
public:
  service_error(std::string code, const std::string &message)
      : std::runtime_error(message), code_(std::move(code)) {}
  // "refused" (admission), "not_found", "invalid_request", "startup",
  // "failed" (board or transaction failure).
  const std::string &code() const noexcept { return code_; }

private:
  std::string code_;
};

struct decoder_query {
  std::string family;
  std::uint32_t distance = 0;
  // Empty: any decoder class of the catalog for family and distance.
  std::string decoder_class;
  // Zero: no deadline beyond the catalog's bounds.
  std::uint64_t deadline_ns = 0;
};

// A route a session holds; the client's view of its decoder.
struct admitted_route {
  std::uint64_t session = 0;
  std::uint32_t capability = 0;
  std::uint32_t context = 0;
  std::uint32_t initial_round = 0;
  std::uint32_t route_version = 0;
  std::uint32_t endpoint = 0;
  std::uint16_t region = 0;
  std::string decoder;
  std::string artifact_id;
  std::string family;
  std::uint32_t distance = 0;
  std::string decoder_class;
  std::uint32_t source_endpoint = 0;
  std::uint32_t correction_endpoint = 0;
  std::uint32_t syndrome_schema = 0;
  std::uint32_t correction_schema = 0;
  std::uint32_t syndrome_bytes = 0;
  std::uint32_t correction_bytes = 0;
  bool shared = false;
  bool reconfigured = false;
  std::uint64_t reconfigure_ns = 0;
};

nlohmann::json to_json(const admitted_route &route);
admitted_route route_from_json(const nlohmann::json &value);

struct service_settings {
  std::string fpga_id;
  std::string state_path;
  // Discard a state file that does not match the board.
  bool reset_state = false;
};

class decoder_service {
public:
  decoder_service(catalog_index catalog, service_control &control,
                  partial_reconfigurator &reconfigurator,
                  service_settings settings);
  ~decoder_service();

  // Reconcile the board with the state file and the catalog; throws
  // service_error("startup") on a mismatch.
  void start();

  admitted_route request(std::uint64_t session, const decoder_query &query);
  void release(std::uint64_t session, std::uint32_t capability);
  // Every route of the session (a closed connection).
  std::size_t release_session(std::uint64_t session);
  // Every route (shutdown). Slots keep their decoders.
  void release_all();

  nlohmann::json list() const;
  const std::string &shell_identity() const noexcept;
  bool packed_host_return() const noexcept { return packed_host_return_; }
  const catalog_index &catalog() const noexcept { return catalog_; }

private:
  class implementation;
  std::unique_ptr<implementation> implementation_;
  catalog_index catalog_;
  bool packed_host_return_ = false;
};

} // namespace qshell::service
