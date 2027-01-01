# Device-free check of the decoder catalog: images are indexed only when their
# application package records the catalog shell's identity and passes the
# 333 MHz verdict, and qshelld accepts the index it writes.
{
  pkgs,
  lib,
  decoderCatalog,
  qshellHost,
}:
let
  identity = lib.concatStrings (lib.genList (_: "ab") 32);
  other = lib.concatStrings (lib.genList (_: "cd") 32);
  report = ../../tests/fixtures/hardware-test/timing-summary.rpt.in;

  # A Coyote package: images for regions 0..2, a timing report, and the
  # parent shell's metadata.
  package =
    name: parent: wns:
    let
      shell = builtins.toJSON { provenance.caller.shellIdentity = parent; };
    in
    pkgs.runCommand "decoder-catalog-fixture-${name}" { } ''
      mkdir -p "$out/bitstreams/config_0" "$out/reports" "$out/metadata"
      for region in 0 1 2; do
        echo "${name} $region" > "$out/bitstreams/config_0/vfpga_c0_$region.pdi"
      done
      sed 's/@WNS@/${wns}/' ${report} > "$out/reports/shell_timing_summary.rpt"
      echo '${shell}' > "$out/metadata/shell.json"
    '';
  shell = package "shell" identity " 0.004" // {
    qshellShellIdentity = identity;
  };
  passing = package "passing" identity " 0.004";
  slow = package "slow" identity "-0.100";
  foreign = package "foreign" other " 0.004";

  contract =
    distance:
    decoderCatalog.decoderContract {
      serviceName = "fixture-d${toString distance}";
      family = "fixture";
      codeFamily = "surface_code";
      problemSizes = [ distance ];
      decoderClass = "fixture";
      syndromeSchema = 7;
      syndromeSchemaName = "fixture-syndrome";
      syndromeBytes = 5;
      correctionSchema = 8;
      correctionSchemaName = "fixture-correction";
      correctionBytes = 9;
      latencyBoundNs = 1000;
      serviceRate = 1000000;
      sourceRevision = "0000000";
    };
  catalog = decoderCatalog.mkDecoderCatalog {
    name = "fixture";
    inherit shell;
    regions = 3;
    decoders = [
      {
        name = "d3";
        contract = contract 3;
        images = [
          {
            region = 0;
            package = passing;
          }
          {
            region = 1;
            package = slow;
          }
          {
            region = 2;
            package = foreign;
          }
        ];
      }
      {
        name = "d5";
        contract = contract 5;
        images = [
          {
            region = 1;
            package = slow;
          }
        ];
      }
    ];
  };
in
pkgs.runCommand "qshell-decoder-catalog-check"
  {
    nativeBuildInputs = [
      pkgs.jq
      qshellHost
    ];
  }
  ''
    set -euo pipefail
    index=${catalog}/index.json
    jq -e '.shell.identity == "${identity}" and (.decoders | length) == 1' $index > /dev/null
    jq -e '.decoders[0] | .name == "d3" and (.images | map(.region)) == [0]
      and .contract.placement.slot_classes == ["fixture-region-0"]
      and .contract.provenance.shell_compatibility_id == "${identity}"' $index > /dev/null
    jq -e '[.excluded[] | .reason]
      | (map(test("333 MHz")) | any) and (map(test("another shell")) | any)
      and (map(test("no image")) | any)' $index > /dev/null
    [ "$(jq -r '.decoders[0].images[0].sha256' $index)" = \
      "$(sha256sum ${passing}/bitstreams/config_0/vfpga_c0_0.pdi | cut -d' ' -f1)" ]
    qshelld --catalog $index --check-catalog > summary.json
    jq -e '.slots == 3 and .decoders == [{"name":"d3","family":"surface_code","distances":[3],
      "decoder_class":"fixture","regions":[0]}]' summary.json > /dev/null
    touch "$out"
  ''
