# Flake checks, by topic.
q:
let
  inherit (q) recordSchedulerSynthesisCheck;
in
import ./host.nix q
// import ./contracts.nix q
// import ./configuration.nix q
// import ./rtl.nix q
// import ./resident-stream.nix q
// import ./module-timing.nix q
// import ./coyote.nix q
// import ./resident-service-simulation.nix q
// import ./examples.nix q
// {
  # Out-of-context synthesis of the record scheduler within its resource
  # envelope (Vivado; the U280 placement analysis builds on it).
  qshell-record-scheduler-synthesis = recordSchedulerSynthesisCheck;
}
