# Usage: install-qshell-host.sh <out> <rpath>
# Moves the QShell programs to <out>/libexec, installs the Coyote shared
# libraries of the build tree into <out>/lib and points every RPATH at <rpath>.
set -euo pipefail
out=$1 rpath=$2
mkdir -p "$out/lib" "$out/libexec"
mv "$out/bin/qshell" "$out/bin/qshelld" "$out/bin/qshell-evaluate" "$out/libexec/"
find . \( -type f -o -type l \) -path '*/coyote/*.so*' -exec cp -d {} "$out/lib/" \;
if [ -z "$(find "$out/lib" -name '*.so*' -print -quit)" ]; then
  echo "ERROR: no Coyote shared libraries were found under the build tree." >&2
  exit 1
fi
patchelf --set-rpath "$rpath" "$out/libexec/qshell" "$out/libexec/qshelld" "$out/libexec/qshell-evaluate"
for so in "$out"/lib/*.so*; do
  if [ -f "$so" ] && [ ! -L "$so" ]; then
    patchelf --set-rpath "$rpath" "$so" || true
  fi
done
