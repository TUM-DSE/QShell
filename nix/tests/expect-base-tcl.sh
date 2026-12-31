#!/usr/bin/env bash
# Usage: expect-base-tcl.sh <source> <setting> <value> [cmake flags...]
# Configures the hardware source against $COYOTE_ROOT and checks that the
# rendered base.tcl sets cfg(<setting>) to <value>. The value "refused"
# expects the configuration to fail instead.
set -euo pipefail
source=$1 setting=$2 value=$3
shift 3
build=$(mktemp -d)
configure() { cmake -S "$source" -B "$build" -DCYT_DIR:PATH="$COYOTE_ROOT" "$@" >/dev/null 2>&1; }
if [ "$value" = refused ]; then
  if configure "$@"; then
    echo "$source $*: configuration was accepted" >&2
    exit 1
  fi
  exit 0
fi
configure "$@"
if ! grep -Eq "^set cfg\($setting\)[[:space:]]+$value\$" "$build/base.tcl"; then
  echo "$source $*: expected cfg($setting) $value" >&2
  exit 1
fi
