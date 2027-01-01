# Hardware tests on exactly the example images:
# nix run .#hardwareTests.<name> -- --host HOST [--partner-host HOST] ...
q:
let
  inherit (q) examples hardwareTest;
in
{
  # The V80 Aurora peer link between two hosts with QShell's loopback
  # decoder: a link soak, then the device round trip T_peer for 64-byte and
  # 4160-byte records (48-byte header), one record in flight and loaded (four
  # contexts, window two). The partner holds each record on the FPGA and
  # timestamps the start of its send, so its host's DMA is not in T_peer;
  # QShell's store-and-forward receive is. Latency is reported, not gated.
  v80-peer = hardwareTest.mkHardwareTest {
    name = "v80-peer";
    board = "v80";
    images = {
      qshell = {
        example = examples.v80-aurora-peer;
        image = "qshell";
      };
      partner = {
        example = examples.v80-aurora-peer;
        image = "partner";
        role = "partner";
        control = false;
      };
    };
    applications = { };
    partials = [ ];
    steps =
      let
        pair = {
          board = "qshell";
          partner = "partner";
        };
        loopback = name: recordBytes: load: {
          inherit name;
          loopback = pair // load // { inherit recordBytes; };
        };
        idle = {
          records = 50000;
        };
        loaded = {
          records = 50000;
          contexts = 4;
          window = 2;
        };
      in
      [
        {
          name = "link-soak";
          link = pair // {
            soakSeconds = 120;
          };
        }
        (loopback "t-peer-64b" 64 idle)
        (loopback "t-peer-4160b" 4160 idle)
        (loopback "t-peer-64b-loaded" 64 loaded)
        (loopback "t-peer-4160b-loaded" 4160 loaded)
      ];
  };
}
