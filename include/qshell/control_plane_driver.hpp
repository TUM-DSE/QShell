#pragma once

#include "qshell/admission_executor.hpp"
#include "qshell/control.hpp"

#include <cstddef>
#include <optional>
#include <string>

namespace qshell::os {

struct service_image_identity {
  std::string service_id;
  std::string artifact_id;
  std::string slot_id;
  std::uint32_t endpoint_id = 0;
};

// Reconfiguration remains a deployment concern. load() must return only after
// the selected image is present and its resident slot has been recoupled.
class image_backend {
public:
  virtual ~image_backend() = default;
  virtual void load(const service_plan &plan) = 0;
  virtual service_image_identity identify(const service_plan &plan) = 0;
  virtual void stop(const loaded_service_state &service) = 0;
  virtual void unload(const service_plan &plan) = 0;
};

// Decoder-specific context state is intentionally outside the generic QShell
// mailbox. Implementations must make initialize/release synchronously visible.
class context_backend {
public:
  virtual ~context_backend() = default;
  virtual void
  initialize(const loaded_service_state &service,
             const decoder_request &request,
             const std::optional<resident_frame_binding> &frame) = 0;
  virtual void release(const loaded_service_state &service,
                       std::uint32_t context_id) = 0;
};

// Narrow interface implemented by the real control_client adapter and by
// device-free simulated controls used for transactional validation.
class resident_control {
public:
  virtual ~resident_control() = default;
  virtual abi::set_service_state_body
  set_service_state(const abi::set_service_state_body &state) = 0;
  virtual service_binding read_service_binding(std::uint32_t endpoint_id) = 0;
  virtual abi::service_scheduler_policy_body configure_service_scheduler(
      const abi::service_scheduler_policy_body &policy) = 0;
  virtual resident_frame_context
  initialize_frame_context(std::uint32_t context_id,
                           std::uint16_t qubit_count) = 0;
  virtual void release_frame_context(std::uint32_t context_id,
                                     std::uint32_t frame_generation) = 0;
  virtual abi::install_route_body
  install_route(const abi::install_route_body &route) = 0;
  virtual void remove_route(std::uint32_t capability_id) = 0;
  virtual void install_route_fallback(std::uint32_t capability_id,
                                      std::uint32_t endpoint_id) = 0;
  virtual void remove_route_fallback(std::uint32_t capability_id) = 0;
  virtual route_binding read_route_binding(std::uint32_t capability_id) = 0;
};

class control_client_resident_control final : public resident_control {
public:
  explicit control_client_resident_control(control_client &client)
      : client_(client) {}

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
  void install_route_fallback(std::uint32_t capability_id,
                              std::uint32_t endpoint_id) override;
  void remove_route_fallback(std::uint32_t capability_id) override;
  route_binding read_route_binding(std::uint32_t capability_id) override;

private:
  control_client &client_;
};

class control_plane_driver final : public qshell_driver {
public:
  control_plane_driver(resident_control &control, image_backend &images,
                       context_backend &contexts,
                       std::size_t lifecycle_poll_limit = 64)
      : control_(control), images_(images), contexts_(contexts),
        lifecycle_poll_limit_(lifecycle_poll_limit) {}

  void load_image(const service_plan &plan) override;
  loaded_service_state verify_loaded_service(const service_plan &plan) override;
  loaded_service_state start_service(const service_plan &plan) override;
  loaded_service_state
  configure_scheduler(const loaded_service_state &service,
                      const scheduler_policy_state &scheduler) override;
  void stop_service(const loaded_service_state &service) override;
  void unload_image(const service_plan &plan) override;
  resident_frame_binding initialize_frame(std::uint32_t context_id,
                                          std::uint16_t qubit_count) override;
  void release_frame(const resident_frame_binding &frame) override;
  void initialize_context(
      const loaded_service_state &service, const decoder_request &request,
      const std::optional<resident_frame_binding> &frame) override;
  void release_context(const loaded_service_state &service,
                       std::uint32_t context_id) override;
  void install_route(const abi::install_route_body &route) override;
  void remove_route(std::uint32_t hardware_capability_id) override;
  void install_fallback(std::uint32_t hardware_capability_id,
                        std::uint32_t decoder_endpoint_id) override;
  void remove_fallback(std::uint32_t hardware_capability_id) override;

private:
  service_binding wait_for_healthy(std::uint32_t endpoint_id);

  resident_control &control_;
  image_backend &images_;
  context_backend &contexts_;
  std::size_t lifecycle_poll_limit_;
};

} // namespace qshell::os
