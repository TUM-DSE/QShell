# A board tool stand-in, named by its link: records its arguments in $TOOL_LOG;
# claim answers with a token like the real tool.
tool=$(basename "$0")
echo "$tool $*" >>"$TOOL_LOG"
# program-cli needs the Xilinx environment instead of a flake dev shell.
if [ "${COYOTE_NIX_IN_XILINX_DEVSHELL:-}" != 1 ]; then
  echo "$tool: no Xilinx environment" >&2
  exit 1
fi
if [ "$tool" = claim ] && [ "${1:-}" != release ]; then
  echo fixture-token
fi
