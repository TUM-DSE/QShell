#pragma once

#include "qshell/abi.hpp"
#include "qshell/registry.hpp"

#include <cstdint>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

namespace qshell::os {

class qshell_driver {
public:
  virtual ~qshell_driver() = default;

  virtual void load_image(const service_plan &plan) = 0;
  virtual loaded_service_state
  verify_loaded_service(const service_plan &plan) = 0;
  virtual loaded_service_state start_service(const service_plan &plan) = 0;
  virtual loaded_service_state
  configure_scheduler(const loaded_service_state &service,
                      const scheduler_policy_state &scheduler) = 0;
  virtual void stop_service(const loaded_service_state &service) = 0;
  virtual void unload_image(const service_plan &plan) = 0;

  virtual resident_frame_binding
  initialize_frame(std::uint32_t context_id, std::uint16_t qubit_count) = 0;
  virtual void release_frame(const resident_frame_binding &frame) = 0;
  virtual void
  initialize_context(const loaded_service_state &service,
                     const decoder_request &request,
                     const std::optional<resident_frame_binding> &frame) = 0;
  virtual void release_context(const loaded_service_state &service,
                               std::uint32_t context_id) = 0;

  virtual void install_route(const abi::install_route_body &route,
                             std::uint32_t expected_service_generation) = 0;
  virtual void remove_route(std::uint32_t hardware_capability_id) = 0;
  virtual void fence_route(std::uint32_t hardware_capability_id) = 0;
  virtual void install_fallback(std::uint32_t hardware_capability_id,
                                std::uint32_t decoder_endpoint_id,
                                std::uint32_t expected_service_generation) = 0;
  virtual void remove_fallback(std::uint32_t hardware_capability_id) = 0;
  virtual void quiesce_routing() = 0;
  virtual loaded_service_state
  quarantine_service(const loaded_service_state &service) = 0;

  virtual coprocessor_binding_state
  bind_coprocessor(const service_plan &plan,
                   const loaded_service_state &service) = 0;
  virtual coprocessor_binding_state
  verify_coprocessor(const service_plan &plan,
                     const loaded_service_state &service) = 0;
  virtual coprocessor_binding_state
  quiesce_coprocessor(const loaded_service_state &service) = 0;
  virtual coprocessor_binding_state
  contain_coprocessor(const loaded_service_state &service) = 0;
  virtual void unbind_coprocessor(const loaded_service_state &service) = 0;
  virtual void recover_coprocessor(const loaded_service_state &service) = 0;
};

class route_authority_error : public std::runtime_error {
public:
  route_authority_error(const std::string &message, bool authority_may_remain)
      : std::runtime_error(message),
        authority_may_remain_(authority_may_remain) {}
  bool authority_may_remain() const noexcept { return authority_may_remain_; }

private:
  bool authority_may_remain_ = false;
};

class coprocessor_lifecycle_error : public std::runtime_error {
public:
  coprocessor_lifecycle_error(const std::string &message,
                              bool binding_may_remain)
      : std::runtime_error(message), binding_may_remain_(binding_may_remain) {}
  bool binding_may_remain() const noexcept { return binding_may_remain_; }

private:
  bool binding_may_remain_ = false;
};

class transaction_error : public std::runtime_error {
public:
  transaction_error(std::string primary_failure,
                    std::vector<std::string> rollback_failures,
                    bool recovery_required);

  const std::string &primary_failure() const noexcept {
    return primary_failure_;
  }
  const std::vector<std::string> &rollback_failures() const noexcept {
    return rollback_failures_;
  }
  bool recovery_required() const noexcept { return recovery_required_; }

private:
  std::string primary_failure_;
  std::vector<std::string> rollback_failures_;
  bool recovery_required_ = false;
};

class admission_executor {
public:
  admission_executor(host_registry &registry, qshell_driver &driver)
      : registry_(registry), driver_(driver) {}

  capability_handle admit(const decoder_request &request);
  void release(const capability_handle &handle);
  void evict(const std::string &service_id);

private:
  host_registry &registry_;
  qshell_driver &driver_;
};

} // namespace qshell::os
