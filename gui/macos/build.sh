#!/usr/bin/env bash
# Build and distribution of ParanoidBar — the native menu-bar agent (Phase B).
# Command Line Tools suffice for COMPILING, SIGNING (codesign) and NOTARIZATION (notarytool/stapler).
# Real distribution requires an Apple Developer account (Developer ID Application cert) — see ../README.md.
#
#   ./build.sh                          — build the executable ./ParanoidBar
#   ./build.sh --bundle                 — + build ParanoidBar.app (LSUIElement → agent with no Dock icon)
#   ./build.sh --bundle --sign ID       — + sign the .app. ID = "Developer ID Application: Name (TEAMID)"
#                                         or "-" for an ad-hoc signature (local mechanics test, NOT distribution)
#   ./build.sh --bundle --sign ID --notarize PROFILE
#                                       — + notarize via notarytool and staple (needs a real ID + a notarytool
#                                         keychain profile: `xcrun notarytool store-credentials PROFILE …`)
#   --dmg                               — + build ParanoidBar-X.Y.Z.dmg (.app + a symlink to /Applications,
#                                         background with an arrow, 128px icons, fixed window frame).
#                                         The image is signed with the same ID and notarized in a separate
#                                         pass: Gatekeeper checks the dmg ITSELF on open; the embedded
#                                         .app's ticket is not enough for that.
#                                         The layout is written by Finder via Automation — in a headless
#                                         session (CI/ssh) that step bails with a warning, the image stays valid.
#   --version X.Y.Z                     — bundle version (otherwise taken from $VERSION or the default below)
#
# Distribution ORDER: --bundle → --sign "Developer ID Application: …" → --notarize <profile>.
# Ad-hoc (--sign -) passes codesign but does NOT pass Gatekeeper or notarytool (no TeamIdentifier) —
# it is a pipeline smoke test, not a release.
set -euo pipefail
cd "$(dirname "$0")"

APP="ParanoidBar"
BUNDLE="$APP.app"
VERSION="${VERSION:-0.1.4}"
ICON="ParanoidBar.icns"            # mark from assets/logo.svg, 16…1024 (@1x+@2x)

# --- argument parsing ---
DO_BUNDLE=0
DO_DMG=0
SIGN_ID=""
NOTARY_PROFILE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --bundle)   DO_BUNDLE=1; shift ;;
    --dmg)      DO_DMG=1; shift ;;
    --sign)     SIGN_ID="${2:?--sign требует identity (\"Developer ID Application: …\" или \"-\")}"; shift 2 ;;
    --notarize) NOTARY_PROFILE="${2:?--notarize требует имя keychain-профиля notarytool}"; shift 2 ;;
    --version)  VERSION="${2:?--version требует X.Y.Z}"; shift 2 ;;
    *) echo "неизвестный аргумент: $1" >&2; exit 2 ;;
  esac
done

# --sign/--notarize/--dmg imply the bundle
[[ -n "$SIGN_ID" || -n "$NOTARY_PROFILE" || "$DO_DMG" == "1" ]] && DO_BUNDLE=1
# notarization without signing is meaningless
if [[ -n "$NOTARY_PROFILE" && -z "$SIGN_ID" ]]; then
  echo "ошибка: --notarize требует --sign с реальным Developer ID (ad-hoc не нотаризуется)" >&2
  exit 2
fi

# --- 1. compilation ---
# Explicit deployment target: without it swiftc stamps the build host's OS as the minimum
# (0.1.0 and 0.1.1 shipped with minos 26.0 / 27.0 while promising macOS 13+).
# Universal: one slice per CPU, glued by lipo — Intel Macs run macOS 13 too.
for ARCH in arm64 x86_64; do
  swiftc -O -target "$ARCH-apple-macos13.0" -o "$APP.$ARCH" "$APP.swift"
done
lipo -create -output "$APP" "$APP.arm64" "$APP.x86_64"
rm -f "$APP.arm64" "$APP.x86_64"
echo "Built ./$APP"
[[ "$DO_BUNDLE" == "0" ]] && exit 0

# --- 2. bundle ---
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp "$APP" "$BUNDLE/Contents/MacOS/$APP"
cp "$ICON" "$BUNDLE/Contents/Resources/$ICON"
cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>ParanoidBar</string>
  <key>CFBundleIdentifier</key><string>com.di-kairos.paranoidbar</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleExecutable</key><string>ParanoidBar</string>
  <key>CFBundleIconFile</key><string>${ICON}</string>
  <key>NSHumanReadableCopyright</key><string>Di-kairos · MIT</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PLIST
echo "Bundled ./$BUNDLE (v$VERSION)"

# --- 3. signing (opt.) ---
if [[ -z "$SIGN_ID" ]]; then
  echo
  echo "Не подписано. Для дистрибуции:"
  echo "  ./build.sh --bundle --sign \"Developer ID Application: Имя (TEAMID)\" --notarize <profile>"
  echo "  (нужен Apple Developer аккаунт — см. ../README.md)"
else
  # hardened runtime (--options runtime) is mandatory for notarization
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_ID" "$BUNDLE"
  codesign --verify --strict --verbose=2 "$BUNDLE"
  if [[ "$SIGN_ID" == "-" ]]; then
    echo "Подписано ad-hoc (дымовой тест механики; НЕ пройдёт Gatekeeper/notarytool)."
  else
    echo "Подписано: $SIGN_ID"

    # --- 4. notarization + staple (opt.) ---
    if [[ -z "$NOTARY_PROFILE" ]]; then
      echo "Нотаризация пропущена. Добавь --notarize <profile> для выпуска."
    else
      ZIP="$APP-$VERSION.zip"
      ditto -c -k --keepParent "$BUNDLE" "$ZIP"
      xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
      xcrun stapler staple "$BUNDLE"
      xcrun stapler validate "$BUNDLE"
      spctl --assess --type execute --verbose=4 "$BUNDLE" || true
      rm -f "$ZIP"
      echo "Нотаризовано и застейплено: ./$BUNDLE — готово к дистрибуции."
    fi
  fi
fi

[[ "$DO_DMG" == "0" ]] && exit 0

# --- 5. dmg (opt.) --- shared with the window app: see make-dmg.sh
./make-dmg.sh "$BUNDLE" "$APP" "$APP-$VERSION.dmg" "$SIGN_ID" "$NOTARY_PROFILE"
