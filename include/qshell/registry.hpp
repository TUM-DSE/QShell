#pragma once

#include "qshell/host_os.hpp"

#include <cstdint>
#include <mutex>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

namespace qshell::os {

enum class registry_result {
  invalid_state,
  conflict,
  stale_generation,
  busy,
  not_found,
  capacity_exhausted,
};

class admission_error : public std::runtime_error {
public:
  explicit admission_error(admission_failure failure);
  const admission_failure &failure() const noexcept { return failure_; }

private:
  admission_failure failure_;
};

class registry_error : public std::runtime_error {
public:
  registry_error(registry_result result, const std::string &message);
  registry_result result() const noexcept { return result_; }

private:
  registry_result result_;
};

class capability_handle {
public:
  capability_handle() = default;

  bool operator==(const capability_handle &other) const noexcept {
    return registry_tag_ == other.registry_tag_ && nonce_ == other.nonce_ &&
           hardware_capability_id_ == other.hardware_capability_id_;
  }

private:
  std::uint64_t registry_tag_ = 0;
  std::uint64_t nonce_ = 0;
  std::uint32_t hardware_capability_id_ = 0;

  friend class host_registry;
};

class reservation_handle {
public:
  reservation_handle() = default;

private:
  std::uint64_t registry_tag_ = 0;
  std::uint64_t nonce_ = 0;

  friend class host_registry;
};

struct admission_reservation {
  reservation_handle handle;
  std::uint32_t hardware_capability_id = 0;
  admission_plan plan;
};

struct route_capability_view {
  std::uint32_t hardware_capability_id = 0;
  std::uint32_t context_id = 0;
  decoder_request request;
  std::string primary_service_id;
  std::optional<std::string> fallback_service_id;
  std::optional<resident_frame_binding> resident_frame;
  admission_plan plan;
};

class host_registry {
public:
  explicit host_registry(fleet_snapshot initial_state,
                         std::uint64_t registry_secret);

  fleet_snapshot snapshot() const;
  void register_loaded_service(loaded_service_state service);
  void update_service_state(const std::string &service_id,
                            std::uint32_t expected_generation,
                            service_health health,
                            std::uint32_t new_generation);
  void update_contained_service(const std::string &service_id,
                                std::uint32_t expected_generation,
                                service_health health,
                                std::uint32_t new_generation,
                                coprocessor_binding_state binding);
  void detach_coprocessor(const std::string &service_id,
                          std::uint32_t expected_generation,
                          std::uint32_t expected_binding_generation);
  void update_detached_service(const std::string &service_id,
                               std::uint32_t expected_generation,
                               service_health health,
                               std::uint32_t new_generation,
                               std::uint32_t expected_binding_generation);
  void remove_loaded_service(const std::string &service_id,
                             std::uint32_t expected_generation);
  void complete_service_eviction(const std::string &service_id,
                                 std::uint32_t expected_generation,
                                 std::uint32_t expected_binding_generation);

  admission_reservation reserve(const decoder_request &request);
  void cancel(const reservation_handle &reservation);
  void abandon(const reservation_handle &reservation);
  void require_recovery();
  bool recovery_required() const;
  void begin_maintenance();
  void end_maintenance();
  void reconcile(fleet_snapshot authoritative_state);
  capability_handle
  commit(const reservation_handle &reservation,
         const std::string &primary_service_id,
         const std::optional<std::string> &fallback_service_id,
         std::optional<resident_frame_binding> resident_frame = std::nullopt);

  route_capability_view lookup(const capability_handle &handle) const;
  void release(const capability_handle &handle);

private:
  struct pending_admission {
    reservation_handle handle;
    std::uint32_t hardware_capability_id = 0;
    decoder_request request;
    admission_plan plan;
  };

  struct route_entry {
    capability_handle handle;
    route_capability_view view;
  };

  static std::uint64_t make_nonce(std::uint64_t secret, std::uint64_t sequence,
                                  std::uint32_t hardware_capability_id);
  void validate_initial_state() const;
  loaded_service_state &find_service(const std::string &service_id);
  const loaded_service_state &find_service(const std::string &service_id) const;
  const slot_state &find_slot(const std::string &slot_id) const;
  void validate_service_for_plan(const loaded_service_state &service,
                                 const service_plan &plan) const;
  void validate_reservation(const reservation_handle &reservation) const;
  route_entry &find_route(const capability_handle &handle);
  const route_entry &find_route(const capability_handle &handle) const;

  mutable std::mutex mutex_;
  fleet_snapshot state_;
  std::uint64_t secret_ = 0;
  std::uint64_t registry_tag_ = 0;
  std::uint64_t sequence_ = 0;
  std::uint32_t next_hardware_capability_id_ = 1;
  std::optional<pending_admission> pending_;
  std::vector<route_entry> routes_;
  bool recovery_required_ = false;
  bool maintenance_active_ = false;
};

} // namespace qshell::os
