#!/usr/bin/env bash
# Drag-n-drop .dmg for a macOS app bundle — shared by ParanoidBar (build.sh) and ParanoidTools
# (../macos-app/build.sh).
#
#   ./make-dmg.sh BUNDLE VOLNAME DMG [SIGN_ID [NOTARY_PROFILE]]
#
# BUNDLE  — path to the .app;  VOLNAME — volume name shown in Finder;  DMG — output path.
# The image holds the .app next to an /Applications symlink, on dmg-background.tiff, 128px icons,
# fixed window frame. With a real SIGN_ID the image is signed; with NOTARY_PROFILE it is notarized
# and stapled in a separate pass: Gatekeeper checks the dmg ITSELF on open, the embedded .app's
# ticket is not read at that stage yet.
# The layout is written by Finder via Automation — in a headless session (CI/ssh) that step bails
# with a warning, the image stays valid.
set -euo pipefail

BUNDLE="${1:?BUNDLE}"
APP="${2:?VOLNAME}"
DMG="${3:?DMG}"
SIGN_ID="${4:-}"
NOTARY_PROFILE="${5:-}"
BACKGROUND="$(cd "$(dirname "$0")" && pwd)/dmg-background.tiff"   # 640×400 @1x+@2x
ITEM="$(basename "$BUNDLE")"

STAGE="$(mktemp -d)"
# The volume is detached on abnormal exit too: otherwise an interrupted build (incl.
# Ctrl-C at the Automation prompt) would leave the mounted RW image hanging in /Volumes.
MOUNTED=""
cleanup() {
  [[ -n "$MOUNTED" ]] && hdiutil detach "$MOUNTED" -force -quiet 2>/dev/null
  rm -rf "$STAGE" "$STAGE.rw.dmg"
  return 0
}
trap cleanup EXIT

cp -R "$BUNDLE" "$STAGE/"
ln -s /Applications "$STAGE/Applications"   # drag-n-drop: drag the .app into the folder next to it
mkdir "$STAGE/.background"
cp "$BACKGROUND" "$STAGE/.background/"

# The window layout is stored in the volume's .DS_Store, and only Finder can write it —
# so the image is first built writable (UDRW), mounted, decorated, and only then
# compressed to UDZO. A finished UDZO is read-only; it cannot be decorated after the fact.
RW="$STAGE.rw.dmg"
MNT="/Volumes/$APP"
# Finder addresses the volume by NAME (disk "$APP"), so a second volume with the same
# name makes the layout ambiguous, and a blind detach could unmount someone else's image or a
# neighboring build. Fail-closed: ask to free the name, unmounting nothing ourselves.
if [[ -e "$MNT" ]]; then
  echo "ошибка: том $MNT уже смонтирован (чужой образ или прошлая сборка) — отмонтируй его" >&2
  exit 1
fi
rm -f "$RW"
hdiutil create -volname "$APP" -srcfolder "$STAGE" -ov -format UDRW -quiet "$RW"
hdiutil attach "$RW" -quiet
MOUNTED="$MNT"

# Finder learns about the volume via DiskArbitration, while hdiutil attach returns earlier: on
# a fast machine the layout step manages to ask Finder before the volume has appeared for it,
# and fails with -1728 ("Can't get disk") — the image comes out valid but undecorated. Wait for
# the volume to appear IN Finder specifically: /Volumes/... already exists by then and proves nothing.
for _ in $(seq 20); do
  [[ "$(osascript -e "tell application \"Finder\" to exists disk \"$APP\"" 2>/dev/null)" == "true" ]] && break
  sleep 0.5
done

# Finder is driven via Automation — on first run the system will ask for permission,
# and in a headless session (CI, ssh) it will refuse. The decoration is cosmetic: if it
# fails, the image is still valid — it just opens in the default list view.
if osascript >/dev/null <<APPLESCRIPT
  tell application "Finder"
    tell disk "$APP"
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set the bounds of container window to {200, 120, 840, 520}
      set opts to the icon view options of container window
      set arrangement of opts to not arranged
      set icon size of opts to 128
      set text size of opts to 12
      set background picture of opts to file ".background:$(basename "$BACKGROUND")"
      set position of item "$ITEM" of container window to {160, 190}
      set position of item "Applications" of container window to {480, 190}
      update without registering applications
      delay 1
      close
    end tell
  end tell
APPLESCRIPT
then
  echo "Окно образа оформлено (фон, иконки 128, drag-n-drop)."
else
  echo "⚠ Finder не дал оформить окно (нет Automation-доступа?) — образ собран без раскладки." >&2
fi

rm -rf "$MNT/.fseventsd"   # no reason to ship the volume's FS-events journal with the image
sync
# Finder still holds the volume right after writing .DS_Store — second attempt with -force
hdiutil detach "$MNT" -quiet || { sleep 2; hdiutil detach "$MNT" -force -quiet; }
MOUNTED=""
rm -f "$DMG"
hdiutil convert "$RW" -format UDZO -o "$DMG" -quiet
rm -f "$RW"
echo "Собран $DMG"

if [[ -z "$SIGN_ID" || "$SIGN_ID" == "-" ]]; then
  echo "dmg НЕ подписан (нет реального Developer ID) — Gatekeeper его отвергнет."
  exit 0
fi
codesign --force --timestamp --sign "$SIGN_ID" "$DMG"
codesign --verify --strict --verbose=2 "$DMG"
echo "dmg подписан: $SIGN_ID"

if [[ -z "$NOTARY_PROFILE" ]]; then
  echo "dmg не нотаризован. Добавь --notarize <profile> для выпуска."
  exit 0
fi
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
# for a dmg it is the image's own signature that is checked, not its contents' executability
spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG" || true
echo "Нотаризован и застейплен: $DMG — готово к раздаче."
