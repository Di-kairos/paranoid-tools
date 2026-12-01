#!/usr/bin/env bash
# The ParanoidBar gate: compilation + a selftest of the pure logic (--selftest, the analog of
# ST_NO_MAIN=1 for the Windows tray). The GUI surface (windows/menus) is checked by hand — see gui/README.md.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
# Both slices must be there, each must run, and each must carry minos 13.0: without -target
# swiftc stamps the build host's OS and the app will not launch below it. The Intel slice runs
# under Rosetta here — that proves launch and logic, not real Intel hardware.
[[ "$(lipo -archs ParanoidBar)" == "x86_64 arm64" ]] \
  || { echo "gui/macos: binary is not universal: $(lipo -archs ParanoidBar)" >&2; exit 1; }
for ARCH in arm64 x86_64; do
  arch "-$ARCH" ./ParanoidBar --selftest
  otool -arch "$ARCH" -l ParanoidBar | grep -A4 LC_BUILD_VERSION | grep -qE '^ *minos 13\.0$' \
    || { echo "gui/macos: $ARCH slice minos is not 13.0" >&2; exit 1; }
done
echo "gui/macos: build + selftest OK"
