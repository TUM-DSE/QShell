#!/usr/bin/env bash
set -euo pipefail

root=${QSHELL_ROOT:-$(git rev-parse --show-toplevel)}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

python3 "$root/tools/generate_abi.py" \
  --spec "$root/abi/qshell-abi-v2.json" \
  --fixtures "$root/abi/golden-fixtures.json" \
  --out "$tmp"

declare -A outputs=(
  [qshell_abi_generated.hpp]="$root/include/qshell/qshell_abi_generated.hpp"
  [qshell_abi_generated.svh]="$root/hw/src/abi/hdl/qshell_abi_generated.svh"
  [qshell_golden_fixtures.hpp]="$root/tests/generated/qshell_golden_fixtures.hpp"
  [qshell_golden_fixtures.svh]="$root/hw/tests/qshell_golden_fixtures.svh"
)

for name in "${!outputs[@]}"; do
  destination=${outputs[$name]}
  if [[ ${1:-} == --check ]]; then
    diff -u "$destination" "$tmp/$name"
  else
    mkdir -p "$(dirname "$destination")"
    install -m 0644 "$tmp/$name" "$destination"
  fi
done
