# Library output for applications built on QShell.
q:
let
  inherit (q)
    decoderCatalog
    hardwareTest
    mkIdentifiedShellPackage
    mkQshellAppPackage
    mkQshellShellPackage
    mkQshellSimulationPackage
    mkQshellV80PeerPackages
    qshellAbiSource
    qshellBoards
    qshellContractSource
    qshellLoopbackAppHwSource
    qshellProviderShellHwSource
    qshellShellHwSource
    qshellShells
    qshellV80A72
    qshellV80A72RegionConfiguration
    qshellV80PackedShell
    qshellV80RegionConfiguration
    qshellV80RegionPackedA72Shell
    qshellV80RegionPackedShell
    qshellV80RegionPackedTraceFifoShell
    qshellV80RegionShell
    qshellV80ResidualForwardingShell
    shellIdentity
    ;

in
{
  inherit (hardwareTest) mkExample mkHardwareTest;
  # The decoder catalog qshelld serves (nix/decoder-catalog.nix).
  inherit (decoderCatalog) mkDecoderCatalog decoderContract;
  # Record classes, schemas and error codes of the QShell ABI.
  abi = builtins.fromJSON (builtins.readFile ../abi/qshell-abi.json);
  inherit
    mkQshellShellPackage
    shellIdentity
    mkIdentifiedShellPackage
    mkQshellAppPackage
    mkQshellSimulationPackage
    mkQshellV80PeerPackages
    qshellAbiSource
    qshellContractSource
    qshellLoopbackAppHwSource
    qshellProviderShellHwSource
    qshellShellHwSource
    ;
  boards = qshellBoards;
  applicationContract = {
    serviceName = "qshell";
    serviceAbi = "2";
    recordAbi = 2;
    controlPayloadAbi = 2;
    coyoteExternalServiceInterface = 1;
    coyoteResidentControlInterface = 1;
    controlAbi = "qshell-control";
    hostStreams = 1;
    peerStreams = false;
    serviceMmio = true;
  };
  shellPackages = qshellShells // {
    v80-regions = qshellV80RegionShell;
    v80-packed = qshellV80PackedShell;
    v80-residual-forwarding = qshellV80ResidualForwardingShell;
    v80-regions-packed = qshellV80RegionPackedShell;
    v80-regions-packed-a72 = qshellV80RegionPackedA72Shell;
    v80-regions-packed-trace-fifo = qshellV80RegionPackedTraceFifoShell;
  };
  regionConfigurations.v80 = qshellV80RegionConfiguration;
  regionConfigurations.v80-a72 = qshellV80A72RegionConfiguration;
  a72.v80 = qshellV80A72;
}
