#!/usr/bin/env bash
# The ParanoidBar gate: compilation + a selftest of the pure logic (--selftest, the analog of
# ST_NO_MAIN=1 for the Windows tray). The GUI surface (windows/menus) is checked by hand — see gui/README.md.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
./ParanoidBar --selftest
# The promised minimum OS (LSMinimumSystemVersion 13.0) must be the one the binary carries;
# without -target swiftc stamps the build host's OS and the app will not launch below it.
otool -l ParanoidBar | grep -A4 LC_BUILD_VERSION | grep -qE '^ *minos 13\.0$' \
  || { echo "gui/macos: binary minos is not 13.0" >&2; exit 1; }
echo "gui/macos: build + selftest OK"
