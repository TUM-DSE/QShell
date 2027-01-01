# The pinned Coyote's source checks for the interfaces QShell builds on:
# routing validation, resident control, the QDMA wrappers, the peer transport
# and the R5 provider.
q:
let
  inherit (q)
    coyoteRoot
    coyoteSourceChecks
    pkgs
    ;
in
{
  coyote-route-validation = coyoteSourceChecks.routeValidationContract;
  coyote-resident-control-render = coyoteSourceChecks.renderContract;
  coyote-resident-control-splitter = coyoteSourceChecks.splitterSimulation;
  coyote-resident-control-host-api = coyoteSourceChecks.hostApiCompile;
  coyote-qdma-wr-wrapper = coyoteSourceChecks.qdmaWriteWrapperSimulation;
  coyote-qdma-rd-wrapper = coyoteSourceChecks.qdmaReadWrapperSimulation;
  coyote-r5-provider-simulation = coyoteSourceChecks.r5ProviderSimulation;
  coyote-r5-provider-stack-lint = coyoteSourceChecks.r5ProviderStackLint;
  coyote-peer-transport = coyoteSourceChecks.peerTransportSimulation;
}
