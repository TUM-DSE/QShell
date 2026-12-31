# The decoder catalog qshelld serves from: one index of the decoders built
# for one shell, with a partial image per slot each decoder was built for.
{ pkgs, lib }:
let
  zeros = lib.concatStrings (lib.genList (_: "0") 64);

  # A decoder contract (contracts/decoder-contract.schema.json) for a
  # stateless decoder behind QShell. The catalog fills in the artifact ID,
  # the slot classes and the shell identity. Correction records have a fixed
  # size: `correctionBytes` is the payload a client receives per record.
  decoderContract =
    {
      serviceName,
      family,
      codeFamily,
      problemSizes,
      decoderClass,
      syndromeSchema,
      syndromeSchemaName,
      syndromeBytes,
      correctionSchema,
      correctionSchemaName,
      correctionBytes,
      # Routes that may share one loaded decoder; 1: never shared.
      maxStreams ? 2,
      latencyBoundNs,
      serviceRate,
      clockHz ? 250000000,
      qualityClass ? "exact",
      boundKind ? "admitted_percentile",
      sourceRevision,
    }:
    {
      contract_version = 1;
      service = {
        name = serviceName;
        inherit family;
        quality_class = qualityClass;
      };
      qec = {
        code_family = codeFamily;
        problem_sizes = problemSizes;
        decoder_class = decoderClass;
      };
      placement = {
        targets = [ "v80" ];
        slot_classes = [ "unset" ];
        bitstream_id = zeros;
      };
      resources = {
        luts = 0;
        registers = 0;
        bram36 = 0;
        uram = 0;
        dsps = 0;
      };
      auxiliary = {
        kind = "none";
        exclusive = false;
        runtime = null;
        time_sharing_model = "none";
      };
      syndrome_interface = {
        schema_id = syndromeSchema;
        schema_name = syndromeSchemaName;
        record_classes = [ "syndrome" ];
        max_payload_bytes = syndromeBytes;
        requires_end_of_round = true;
      };
      correction_interface = {
        schema_id = correctionSchema;
        schema_name = correctionSchemaName;
        record_classes = [ "correction" ];
        max_payload_bytes = correctionBytes;
        requires_end_of_round = true;
      };
      context_model = {
        kind = "stateless";
        max_contexts = maxStreams;
        reset_between_tenants = true;
      };
      queue_model =
        if maxStreams == 1 then
          {
            kind = "exclusive";
            max_streams = 1;
            max_records_per_stream = 1;
            arbitration = "none";
            bound_formula = null;
          }
        else
          {
            kind = "bounded";
            max_streams = maxStreams;
            max_records_per_stream = 1;
            arbitration = "record_round_robin";
            bound_formula = "streams * records_per_stream * record_beats * service_interval";
          };
      timing = {
        clock_hz = clockHz;
        latency_bound_ns = latencyBoundNs;
        service_rate_records_per_second = serviceRate;
        output_window_rounds = 0;
        bound_kind = boundKind;
      };
      lifecycle = {
        commands = [
          "identify"
          "quiesce"
          "reset"
          "health"
        ];
        quiesce_requires_empty = true;
        reset_clears_context = true;
      };
      provenance = {
        record_abi = 2;
        control_abi = 1;
        shell_compatibility_id = zeros;
        source_revision = sourceRevision;
      };
    };

  # `shell` is a QShell shell with an identity (mkIdentifiedShellPackage);
  # `decoders` = [ { name; contract; images = [ { region; package; } ]; } ],
  # where `package` is an application package built against `shell` whose
  # bitstreams/config_0/vfpga_c0_<region>.pdi is the decoder's image.
  mkDecoderCatalog =
    {
      name,
      shell,
      regions,
      decoders,
      identity ? shell.qshellShellIdentity,
      target ? "v80",
      slotClass ? region: "${name}-region-${toString region}",
      # QShell resident service timing (cycles of `clockHz`).
      clockHz ? 250000000,
      dispatchCycles ? 32,
      returnCycles ? 32,
      routeCapacity ? 4,
      queueRecords ? 8,
      recordBeats ? 65,
      # The host endpoint that sends syndromes and receives corrections, and
      # the transport bound admission assumes for it.
      hostEndpoint ? 100,
      hostTransportBoundNs ? 100000,
    }:
    let
      spec = {
        shell = {
          package = "${shell}";
          inherit
            identity
            target
            clockHz
            dispatchCycles
            returnCycles
            routeCapacity
            queueRecords
            recordBeats
            hostEndpoint
            hostTransportBoundNs
            ;
          slots = lib.genList (region: {
            inherit region;
            slot_class = slotClass region;
          }) regions;
        };
        decoders = map (d: {
          inherit (d) name contract;
          images = map (i: {
            inherit (i) region;
            package = "${i.package}";
          }) d.images;
        }) decoders;
      };
    in
    pkgs.runCommand "qshell-decoder-catalog-${name}"
      {
        nativeBuildInputs = [ pkgs.python3 ];
        passthru = { inherit spec identity; };
      }
      ''
        python3 -I ${../tools/decoder-catalog/build_catalog.py} \
          ${pkgs.writeText "${name}-catalog-spec.json" (builtins.toJSON spec)} "$out" \
          ${../tools/hardware-test/timing_verdict.py}
      '';
in
{
  inherit decoderContract mkDecoderCatalog;
}
