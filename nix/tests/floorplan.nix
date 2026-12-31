# V80 application floorplan resources.
q:
let
  inherit (q)
    coyoteRoot
    pkgs
    ;

  v80DfxResourceContractCheck =
    pkgs.runCommand "qshell-v80-dfx-resource-contract"
      {
        nativeBuildInputs = [ pkgs.python3 ];
        floorplan = ../../hw/floorplans/qshell_v80.xdc;
        linkTemplate = "${coyoteRoot}/scripts/dyn/flow_dyn_link_versal.tcl.in";
      }
      ''
        python3 - <<'PY'
        import os
        import re
        from pathlib import Path

        expected_slice = "SLICE_X204Y192:SLICE_X323Y767"
        expected_bufg = "BUFGCE_DIV_X6Y0:BUFGCE_DIV_X6Y3"

        def check_resource_contract(text: str) -> None:
            code = "\n".join(line.partition("#")[0] for line in text.splitlines())
            if code.count(expected_slice) != 1:
                raise ValueError(f"missing or duplicate V80 application extent: {expected_slice}")

            bufg_ranges = re.findall(
                r"BUFGCE_DIV_X\d+Y\d+:BUFGCE_DIV_X\d+Y\d+", code
            )
            if bufg_ranges != [expected_bufg]:
                raise ValueError(
                    "V80 application pblock must reserve exactly "
                    f"{expected_bufg}, found {bufg_ranges}"
                )

            for property_name, expected_value in (
                ("NOC_HIGH_ID_MIN", "6"),
                ("NOC_HIGH_ID_MAX", "63"),
            ):
                assignments = re.findall(
                    rf"(?m)^\s*set_property\s+{property_name}\s+(\S+)\s+(\S+)\s*$",
                    code,
                )
                expected_assignment = [(expected_value, "$application_pblock")]
                if assignments != expected_assignment:
                    raise ValueError(
                        f"{property_name} must be assigned exactly once as "
                        f"{expected_assignment[0]}, found {assignments}"
                    )

            for forbidden in (
                "SLICE_X176Y192:SLICE_X203Y383",
                "SLICE_X204Y96:SLICE_X323Y191",
                "SLICE_X324Y192:SLICE_X351Y383",
            ):
                if forbidden in code:
                    raise ValueError(
                        f"V80 application pblock captures occupied shell sites: {forbidden}"
                    )

        floorplan = Path(os.environ["floorplan"]).read_text()
        check_resource_contract(floorplan)

        mutations = {
            "missing X6 reservation": floorplan.replace(expected_bufg, ""),
            "wrong X6 reservation": floorplan.replace(
                expected_bufg, "BUFGCE_DIV_X5Y0:BUFGCE_DIV_X6Y3"
            ),
            "missing VNOC minimum": floorplan.replace(
                "set_property NOC_HIGH_ID_MIN 6 $application_pblock", ""
            ),
            "wrong VNOC minimum": floorplan.replace(
                "set_property NOC_HIGH_ID_MIN 6 $application_pblock",
                "set_property NOC_HIGH_ID_MIN 5 $application_pblock",
            ),
            "missing VNOC maximum": floorplan.replace(
                "set_property NOC_HIGH_ID_MAX 63 $application_pblock", ""
            ),
            "wrong VNOC maximum": floorplan.replace(
                "set_property NOC_HIGH_ID_MAX 63 $application_pblock",
                "set_property NOC_HIGH_ID_MAX 62 $application_pblock",
            ),
        }
        for label, mutation in mutations.items():
            try:
                check_resource_contract(mutation)
            except ValueError:
                pass
            else:
                raise SystemExit(f"resource contract accepted {label}")


        link_template = Path(os.environ["linkTemplate"]).read_text()
        floorplan_load = 'add_files -fileset [get_filesets constrs_1] "$cfg(fplan_path)"'
        processing_order = (
            'set_property PROCESSING_ORDER LATE '
            '[get_files [file tail $cfg(fplan_path)]]'
        )
        initial_link = "link_design -mode default -reconfig_partitions"
        positions = tuple(
            link_template.find(text)
            for text in (floorplan_load, processing_order, initial_link)
        )
        if any(position < 0 for position in positions) or positions != tuple(sorted(positions)):
            raise SystemExit("V80 floorplan is not loaded before the initial parent link")
        PY
        touch "$out"
      '';
in
{
  inherit
    v80DfxResourceContractCheck
    ;
}
