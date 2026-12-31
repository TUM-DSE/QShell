# The loopback application in XSim behind the resident service, per board.
q:
let
  inherit (q) simLoopback;
in
{
  sim-loopback-u280 = simLoopback.u280.check;
  sim-loopback-v80 = simLoopback.v80.check;
}
