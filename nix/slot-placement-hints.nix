# Keep soft placement experiments outside the hardware source fileset.
# This corridor lies between the unchanged RP1 and RP2 hard Pblocks.
# Native pre-place admission must confirm every site and hierarchy selector.
let
  columns = builtins.genList (index: 164 + index) 40;
  rows = builtins.genList (index: 332 + index) 288;
in
{
  groups = [
    {
      name = "queue1-locality";
      cells = [
        "inst_shell/inst_dynamic/inst_external_dynamic_service/inst_record_scheduler/output_queues[1].inst_output_queue"
      ];
      sites = builtins.concatLists (map (x: map (y: "SLICE_X${toString x}Y${toString y}") rows) columns);
    }
  ];
}
