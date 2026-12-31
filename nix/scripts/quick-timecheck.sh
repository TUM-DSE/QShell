# Builds the predictive synthesis outputs $QSHELL_TIMECHECK_OUTPUTS of flake
# $QSHELL_FLAKE and keeps them as GC roots under $QSHELL_TIMECHECK_ROOT.
name=$QSHELL_TIMECHECK_NAME
root_dir="${QSHELL_TIMECHECK_ROOT:-$PWD/.quick-timecheck/$name}"
mkdir -p "$root_dir"
read -r -a outputs <<<"$QSHELL_TIMECHECK_OUTPUTS"
for output in "${outputs[@]}"; do
  printf '\n==> %s\n' "$output"
  nix build -L --no-write-lock-file --out-link "$root_dir/$output" "$QSHELL_FLAKE#$output"
done
printf '\nPASS: %s\nEvidence roots: %s\n' "$name" "$root_dir"
printf 'Full build: nix build -L .#%s\n' "$QSHELL_TIMECHECK_FINAL"
