#!/usr/bin/env bash
# Release build of ParanoidTools.app — Developer ID, hardened runtime, notarized, stapled, in a .dmg.
# Same distribution path as ParanoidBar (../macos/build.sh); the dmg step is shared (../macos/make-dmg.sh).
#
#   ./build.sh                                   — Release build signed with the Developer ID found in the keychain
#   ./build.sh --notarize PROFILE                — + notarize/staple the .app, then a signed, notarized .dmg
#
# Output: build/ParanoidTools.app and build/ParanoidTools-<MARKETING_VERSION>.dmg (gitignored).
# Needs the Developer ID Application cert of team TA24A89R8H — it lives on one machine only.
set -euo pipefail
cd "$(dirname "$0")"

NOTARY_PROFILE=""
[[ "${1:-}" == "--notarize" ]] && NOTARY_PROFILE="${2:?--notarize требует имя keychain-профиля notarytool}"

SIGN_ID="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*(TA24A89R8H)\)".*/\1/p' | head -1)"
[[ -n "$SIGN_ID" ]] || { echo "ошибка: нет Developer ID Application (TA24A89R8H) в keychain" >&2; exit 1; }
VERSION="$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"/\1/p' project.yml)"
OUT="build"
APP="$OUT/ParanoidTools.app"

rm -rf "$OUT"
# --timestamp: notarization rejects a signature without a secure timestamp.
# INJECT_BASE_ENTITLEMENTS=NO: otherwise Xcode adds get-task-allow and the notary rejects the build (s71).
xcodebuild -project ParanoidTools.xcodeproj -scheme ParanoidTools -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$OUT/dd" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$SIGN_ID" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  OTHER_CODE_SIGN_FLAGS=--timestamp -quiet build
cp -R "$OUT/dd/Build/Products/Release/ParanoidTools.app" "$APP"
codesign --verify --strict --deep --verbose=2 "$APP"
echo "Подписано: $SIGN_ID (v$VERSION)"

if [[ -z "$NOTARY_PROFILE" ]]; then
  echo "Нотаризация пропущена. Для выпуска: ./build.sh --notarize <profile>"
  exit 0
fi
ZIP="$OUT/ParanoidTools-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=4 "$APP"
rm -f "$ZIP"

../macos/make-dmg.sh "$APP" "Paranoid Tools" "$OUT/ParanoidTools-$VERSION.dmg" "$SIGN_ID" "$NOTARY_PROFILE"
