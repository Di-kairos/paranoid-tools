# Tests for verify-releases.sh --gui — the check that tells a user whether a release of the window
# app (Paranoid Tools, gui-vX.Y.Z) is authentic. Most cases are attacks that must end in MISMATCH or
# "could not verify", never in "verified", and must stop BEFORE the image is downloaded or mounted.
#
# Fixture release on disk (file:// through PT_VERIFY_BASE), signed with a throwaway Ed25519 key.
# curl is a logging wrapper on PATH that answers a missing file:// path like GitHub answers a
# missing asset (HTTP 404). Apple's tools come from PT_VERIFY_TOOLS: fake codesign/spctl/stapler
# model Apple's verdicts only — these tests prove what the script does with them, not what Apple's
# tools do. hdiutil is the real one behind a logging wrapper; uname is a stub, so the "not macOS"
# branch runs on a Mac too.
#
# The cases that mount an image need macOS (real hdiutil, plutil) and skip elsewhere; ci.yml runs
# them in its macOS job. The rest runs on Linux too (job `launcher`, `bats test/`).
# GUI_SRC=<file> runs the same tests against another copy of the script (used to show that
# removing a check makes its test fail).
# Every [[ ]] assertion ends in "|| false": bash 3.2 does not fail a test on a [[ ]] that is not
# its last line.

# The pin of the script under test, and a version that is certainly not it.
VER="$(sed -n 's/^GUI_VERSION="\(.*\)"$/\1/p' "${GUI_SRC:-$BATS_TEST_DIRNAME/../verify-releases.sh}")"
OTHER="${VER%.*}.$(( 10#${VER##*.} + 1 ))"   # 10#: a patch number like 08 is not octal
IMG="ParanoidTools-$VER.dmg"

on_mac() { [[ "$(uname)" == Darwin ]] && [[ -x /usr/bin/hdiutil ]]; }
need_mac() { on_mac || skip "needs macOS (hdiutil, plutil)"; }

plist() {
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>%s</string></dict></plist>\n' "$1"
}

mkdmg() { # name version [plistlink|applink]
  local st="$B/stage-$1"
  case "${3:-}" in
    plistlink) mkdir -p "$st/ParanoidTools.app/Contents"
               ln -s "$B/bait-Info.plist" "$st/ParanoidTools.app/Contents/Info.plist" ;;
    applink)   mkdir -p "$st" "$B/outside-$1/Contents"; plist "$2" > "$B/outside-$1/Contents/Info.plist"
               ln -s "$B/outside-$1" "$st/ParanoidTools.app" ;;
    *)         mkdir -p "$st/ParanoidTools.app/Contents"; plist "$2" > "$st/ParanoidTools.app/Contents/Info.plist" ;;
  esac
  ln -s /Applications "$st/Applications"
  hdiutil create -quiet -volname "Paranoid Tools" -srcfolder "$st" -fs HFS+ -format UDZO "$B/$1.dmg"
}

setup_file() {
  export B="$BATS_FILE_TMPDIR"
  ssh-keygen -q -t ed25519 -N '' -C releases@paranoid-tools -f "$B/k" </dev/null
  ssh-keygen -q -t ed25519 -N '' -C releases@paranoid-tools -f "$B/other" </dev/null
  if on_mac; then
    plist "$VER" > "$B/bait-Info.plist"
    mkdmg good "$VER"
    mkdmg wrongver "$OTHER"
    mkdmg plistlink "$VER" plistlink
    mkdmg applink "$VER" applink
  else
    printf 'not a real disk image\n' > "$B/good.dmg"
  fi
}

sum256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# Signs whatever SHA256SUMS holds. ssh-keygen -Y sign prompts before overwriting a .sig: remove it.
sign() { rm -f "$REL/SHA256SUMS.sig"; ssh-keygen -Y sign -f "$B/${1:-k}" -n file "$REL/SHA256SUMS" >/dev/null 2>&1 </dev/null; }

publish() { # dmg-file: the image, its one-line manifest, the signature
  cp "$1" "$REL/$IMG"
  ( cd "$REL" && sum256 "$IMG" > SHA256SUMS )
  sign
}

setup() {
  SCRIPT="${GUI_SRC:-$BATS_TEST_DIRNAME/../verify-releases.sh}"
  T="$BATS_TEST_TMPDIR"
  REL="$T/rel/gui-v$VER"
  export T LOG="$T/log"; : > "$LOG"
  mkdir -p "$REL" "$T/bin" "$T/tools"
  publish "$B/good.dmg"

  local realcurl; realcurl="$(command -v curl)"
  cat > "$T/bin/curl" <<EOF
#!/usr/bin/env bash
url="\${!#}"; printf 'curl %s\n' "\$url" >> "\$LOG"
# FAKE_CURL_NOMAX=1: like an older curl on a stream of unknown length, --max-filesize is not enforced.
if [[ -n "\${FAKE_CURL_NOMAX:-}" ]]; then
  a=(); skipnext=0
  for x in "\$@"; do
    if [[ \$skipnext -eq 1 ]]; then skipnext=0; elif [[ "\$x" == --max-filesize ]]; then skipnext=1; else a+=("\$x"); fi
  done
  set -- "\${a[@]}"
fi
# Like GitHub for a missing asset: HTTP 404 (curl -f exits 22).
if [[ "\$url" == file://* && ! -e "\${url#file://}" ]]; then
  printf 404; echo "curl: (22) The requested URL returned error: 404" >&2; exit 22
fi
exec "$realcurl" "\$@"
EOF
  cat > "$T/tools/uname" <<'EOF'
#!/usr/bin/env bash
echo "${FAKE_UNAME:-Darwin}"
EOF
  # Plays code signed by team TA24A89R8H as app com.dikairos.paranoidtools: passes only when the
  # -R requirement is exactly the Developer ID requirement of that team (plus the identifier for
  # the app). FAKE_CODESIGN=dmg|app refuses that target, usage exits 2 (bad arguments), hold
  # waits on the app (the image is mounted then) until $T/release exists.
  cat > "$T/tools/codesign" <<'EOF'
#!/usr/bin/env bash
printf 'codesign %s\n' "$*" >> "$LOG"
req=""; prev=""; for a in "$@"; do [[ "$prev" == "-R" ]] && req="$a"; prev="$a"; done
path="${!#}"
want='=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists'
want+=' and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "TA24A89R8H"'
[[ "$path" == *.app ]] && want+=' and identifier "com.dikairos.paranoidtools"'
[[ "$req" == "$want" ]] || { printf 'unexpected requirement: %s\n' "$req" >> "$LOG"; echo "$path: test-requirement failed"; exit 3; }
[[ "${FAKE_CODESIGN:-}" == usage ]] && { echo "codesign: bad option"; exit 2; }
[[ "${FAKE_CODESIGN:-}" == dmg && "$path" == *.dmg ]] && { echo "$path: invalid signature"; exit 1; }
[[ "${FAKE_CODESIGN:-}" == app && "$path" == *.app ]] && { echo "$path: invalid signature"; exit 1; }
if [[ "${FAKE_CODESIGN:-}" == hold && "$path" == *.app ]]; then
  : > "$T/held"; for _ in $(seq 100); do [[ -e "$T/release" ]] && break; sleep 0.1; done
fi
exit 0
EOF
  cat > "$T/tools/spctl" <<'EOF'
#!/usr/bin/env bash
printf 'spctl %s\n' "$*" >> "$LOG"
case "${FAKE_SPCTL:-}" in
  deny)   echo "${!#}: rejected"; exit 3 ;;
  fail)   echo "spctl: operation failed"; exit 1 ;;
  signal) kill -KILL $$ ;;
esac
printf '%s: accepted\nsource=Notarized Developer ID\n' "${!#}"
EOF
  cat > "$T/tools/stapler" <<'EOF'
#!/usr/bin/env bash
printf 'stapler %s\n' "$*" >> "$LOG"
# FAKE_STAPLER=<exit code>: fail validation with that code.
[[ -n "${FAKE_STAPLER:-}" ]] && { echo "stapler: validate failed"; exit "$FAKE_STAPLER"; }
exit 0
EOF
  # FAKE_DETACH=fail: detach does nothing and fails; hold: the first detach waits for $T/release2.
  cat > "$T/tools/hdiutil" <<'EOF'
#!/usr/bin/env bash
printf 'hdiutil %s\n' "$*" >> "$LOG"
if [[ "$1" == detach ]]; then
  [[ "${FAKE_DETACH:-}" == fail ]] && { echo "hdiutil: detach failed - Resource busy"; exit 16; }
  if [[ "${FAKE_DETACH:-}" == hold && ! -e "$T/held2" ]]; then
    : > "$T/held2"; for _ in $(seq 100); do [[ -e "$T/release2" ]] && break; sleep 0.1; done
  fi
fi
exec /usr/bin/hdiutil "$@"
EOF
  chmod +x "$T/bin/curl" "$T/tools/"*
  [[ -x /usr/bin/plutil ]] && ln -s /usr/bin/plutil "$T/tools/plutil"

  export PATH="$T/bin:$PATH"
  export PT_VERIFY_BASE="file://$T/rel"
  PT_VERIFY_PUBKEY="$(cut -d' ' -f1,2 "$B/k.pub")"; export PT_VERIFY_PUBKEY
  export PT_VERIFY_TOOLS="$T/tools"
  export LC_ALL=C PT_LANG=en
}

teardown() {
  # Nothing of ours may stay mounted, whatever the test did.
  if on_mac; then ! /usr/bin/hdiutil info | grep -q paranoid-verify || false; fi
}

image_requested() { grep -q "curl .*/$IMG\$" "$LOG"; }
mounted_ever() { grep -q '^hdiutil attach' "$LOG"; }

# ---------------------------------------------------------------- everywhere (Linux CI too)

@test "overrides in effect: the first line says this is a test run" {
  FAKE_UNAME=Linux run bash "$SCRIPT" --gui
  [[ "${lines[0]}" == "!!! TEST RUN: overrides are set ("*"PT_VERIFY_BASE"*"PT_VERIFY_PUBKEY"* ]] || false
  [[ "${lines[0]}" == *"proves NOTHING"* ]] || false
}

@test "not macOS: signature verified on Ed25519 + SHA-256 only, Apple's checks said to be NOT run; exit 2" {
  FAKE_UNAME=Linux run bash "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ signature: verified — "*" UTC, version $VER"* ]] || false
  [[ "$output" == *"Apple's checks (Developer ID, notarization, the app inside) were NOT run — they need macOS"* ]] || false
  [[ "$output" == *"? version: could not verify"* ]] || false
  [[ "$output" == *"needs macOS"* ]] || false
  [[ "$output" == *"? freshness: could not verify"* ]] || false
  [[ "$output" == *"Not established: version, freshness."* ]] || false
  ! grep -qE '^(codesign|spctl|hdiutil)' "$LOG" || false
}

@test "a release without a manifest (404): could not verify; image never requested" {
  rm "$REL/SHA256SUMS" "$REL/SHA256SUMS.sig"
  FAKE_UNAME=Linux run bash "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"* ]] || false
  [[ "$output" == *"the pinned release has no SHA256SUMS"* ]] || false
  ! image_requested || false
}

@test "a manifest without its signature is a MISMATCH; image never requested" {
  rm "$REL/SHA256SUMS.sig"
  FAKE_UNAME=Linux run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"* ]] || false
  ! image_requested || false
}

@test "a manifest signed by another key is a MISMATCH; image never requested" {
  sign other
  FAKE_UNAME=Linux run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"* ]] || false
  [[ "$output" == *"does NOT match the pinned release key"* ]] || false
  [[ "$output" == *"Did NOT match: signature"* ]] || false
  ! image_requested || false
}

@test "a manifest changed after signing is a MISMATCH; image never requested" {
  printf 'x' >> "$REL/SHA256SUMS"
  FAKE_UNAME=Linux run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"does NOT match the pinned release key"* ]] || false
  ! image_requested || false
}

manifest_case() { # content written as is, then signed with the right key
  printf '%s' "$1" > "$REL/SHA256SUMS"; sign
  FAKE_UNAME=Linux run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"* ]] || false
  [[ "$output" == *"is not exactly one line"* ]] || false
  ! image_requested || false
}

@test "a signed manifest with two lines (the image twice) is a MISMATCH" {
  local l; l="$(cd "$REL" && sum256 "$IMG")"
  manifest_case "$l"$'\n'"$l"$'\n'
}

@test "a signed manifest with an extra file is a MISMATCH" {
  local l; l="$(cd "$REL" && sum256 "$IMG")"
  manifest_case "$l"$'\n'"$(printf '%064d' 0)  other.dmg"$'\n'
}

@test "a signed manifest for another file name is a MISMATCH" {
  manifest_case "$(cd "$REL" && sum256 "$IMG" | awk '{print $1}')  ParanoidTools-$OTHER.dmg"$'\n'
}

@test "a signed manifest with a short hash is a MISMATCH" {
  manifest_case "$(cd "$REL" && sum256 "$IMG" | cut -c1-63)  $IMG"$'\n'
}

@test "a signed manifest with bytes after its line is a MISMATCH" {
  manifest_case "$(cd "$REL" && sum256 "$IMG")"$'\n'"#"
}

@test "an image that differs from the signed manifest is a MISMATCH" {
  printf 'tampered' >> "$REL/$IMG"
  FAKE_UNAME=Linux run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"does NOT match the SHA-256 in the signed manifest"* ]] || false
  image_requested || false
}

@test "an image over the size cap is not checked: could not verify" {
  PT_VERIFY_GUI_MAX=10 FAKE_UNAME=Linux run bash "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"* ]] || false
  [[ "$output" == *"larger than the 10-byte limit"* ]] || false
  [[ "$output" != *"✓"* ]] || false
}

@test "--gui-image (the release workflow gate) refuses to run off macOS" {
  FAKE_UNAME=Linux run bash "$SCRIPT" --gui-image "$REL/$IMG"
  [ "$status" -eq 2 ]
  [[ "$output" == *"needs macOS"* ]] || false
}

@test "speaks Russian when asked" {
  PT_LANG=ru FAKE_UNAME=Linux run bash "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  [[ "$output" == *"ТЕСТОВЫЙ ЗАПУСК"* ]] || false
  [[ "$output" == *"✓ подпись: проверено"* ]] || false
  [[ "$output" == *"Не подтверждено: версия, свежесть."* ]] || false
}

@test "uname fails or prints nothing: could not verify, not the non-macOS branch; exit 2" {
  local u
  for u in fail empty; do
    if [[ "$u" == fail ]]; then printf '#!/bin/sh\nexit 1\n' > "$T/tools/uname"; else printf '#!/bin/sh\n' > "$T/tools/uname"; fi
    : > "$LOG"
    run bash "$SCRIPT" --gui
    [ "$status" -eq 2 ]
    [[ "$output" == *"cannot tell the operating system"* ]] || false
    [[ "$output" != *"✓"* ]] || false
    ! grep -q '^curl' "$LOG" || false
  done
}

# A PATH directory holding the script's other dependencies, without the tools named.
minpath() {
  local d="$T/min" x; rm -rf "$d"; mkdir -p "$d"
  for x in bash env curl ssh-keygen shasum sha256sum tr mktemp date wc head tail rm cp chmod mkdir ls cat grep sed awk seq sleep; do
    case " $* " in *" $x "*) continue ;; esac
    command -v "$x" >/dev/null 2>&1 && ln -s "$(command -v "$x")" "$d/$x"
  done
  printf '%s' "$d"
}

@test "--gui without curl, ssh-keygen or a SHA-256 tool: banner first, three results, could not verify; exit 2" {
  local miss d
  for miss in curl ssh-keygen "shasum sha256sum"; do
    d="$(minpath $miss)"
    PATH="$d" FAKE_UNAME=Linux run "$BASH" "$SCRIPT" --gui
    [ "$status" -eq 2 ]
    [[ "${lines[0]}" == "!!! TEST RUN"* ]] || false
    [[ "$output" == *"? signature: could not verify"*"the tool "*" is not installed"* ]] || false
    [[ "$output" == *"? version: could not verify"* && "$output" == *"? freshness: could not verify"* ]] || false
  done
}

@test "a measurement that fails (wc, or the SHA-256 tool) is could not verify, not a MISMATCH" {
  mkdir -p "$T/fake"
  printf '#!/bin/sh\nexit 1\n' > "$T/fake/wc"; chmod +x "$T/fake/wc"
  PATH="$T/fake:$PATH" FAKE_UNAME=Linux run bash "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not measure SHA256SUMS"* ]] || false
  rm "$T/fake/wc"
  local out
  for out in 'exit 1' 'echo not-a-hash'; do
    printf '#!/bin/sh\n%s\n' "$out" > "$T/fake/shasum"; cp "$T/fake/shasum" "$T/fake/sha256sum"; chmod +x "$T/fake/"*
    PATH="$T/fake:$PATH" FAKE_UNAME=Linux run bash "$SCRIPT" --gui
    [ "$status" -eq 2 ]
    [[ "$output" == *"? signature: could not verify"* ]] || false
    [[ "$output" == *"could not measure $IMG"* ]] || false
  done
}

@test "SHA256SUMS and SHA256SUMS.sig over 64 KiB on disk are not checked, even when curl let them through" {
  local f
  for f in SHA256SUMS SHA256SUMS.sig; do
    publish "$B/good.dmg"
    head -c 65537 /dev/zero >> "$REL/$f"
    FAKE_CURL_NOMAX=1 FAKE_UNAME=Linux run bash "$SCRIPT" --gui
    [ "$status" -eq 2 ]
    [[ "$output" == *"$f is larger than the 65536-byte limit"* ]] || false
  done
}

@test "allowed_signers cannot be written: could not verify, not a signature MISMATCH" {
  mkdir -p "$T/fake"
  local realmktemp; realmktemp="$(command -v mktemp)"
  # The work directory comes with a directory where allowed_signers would go.
  printf '#!/bin/sh\nd="$(%s "$@")" || exit 1\nmkdir "$d/allowed_signers"; echo "$d"\n' "$realmktemp" > "$T/fake/mktemp"
  chmod +x "$T/fake/mktemp"
  PATH="$T/fake:$PATH" FAKE_UNAME=Linux run bash "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not write the list of allowed signers"* ]] || false
}

@test "ssh-keygen killed by a signal or unable to run: could not verify, not a signature MISMATCH" {
  mkdir -p "$T/fake"
  local how
  for how in 'kill -KILL $$' 'exit 126'; do
    printf '#!/bin/sh\n%s\n' "$how" > "$T/fake/ssh-keygen"; chmod +x "$T/fake/ssh-keygen"
    PATH="$T/fake:$PATH" FAKE_UNAME=Linux run bash "$SCRIPT" --gui
    [ "$status" -eq 2 ]
    [[ "$output" == *"could not run the system tool ssh-keygen"* ]] || false
    ! image_requested || false
  done
}

# Default mode and --rubis: their own output, never a line of --gui. The default mode prints the
# TEST RUN banner too (its PT_VERIFY_* overrides are in effect), once, first.
@test "default mode: its usual lines and exit codes, no GUI line, the banner once" {
  local d="$T/cli/demo-v1.0.0"; mkdir -p "$d"
  ( cd "$d" && printf 'a\n' > demo && printf 'b\n' > install.sh && printf 'c\n' > demo.ps1 \
      && printf 'd\n' > install.ps1 && sum256 demo install.sh demo.ps1 install.ps1 > SHA256SUMS )
  ssh-keygen -Y sign -f "$B/k" -n file "$d/SHA256SUMS" >/dev/null 2>&1 </dev/null
  PT_VERIFY_BASE="file://$T/cli" PT_VERIFY_SPECS="demo:1.0.0" run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "!!! TEST RUN: overrides are set ("* ]] || false
  [ "$(grep -c 'TEST RUN' <<<"$output")" -eq 1 ]
  [[ "${lines[1]}" == "demo         demo-v1.0.0          "*"✓ signature + 4/4 files match"* ]] || false
  [[ "$output" == *"Every release is correctly signed and every file matches its manifest."* ]] || false
  [[ "$output" != *"Paranoid Tools"* && "$output" != *"signature:"* ]] || false
  PT_VERIFY_BASE="file://$T/cli" PT_VERIFY_SPECS="demo:1.0.0 gone:9.9.9" run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "${lines[0]}" == "!!! TEST RUN"* ]] || false
  [[ "$output" == *"✗ download failed: SHA256SUMS — curl "* ]] || false
  [[ "$output" == *"There are problems — see ✗."* ]] || false
  [[ "$output" != *"signature:"* ]] || false
}

@test "--rubis: still its own branch (no helper next to the script: its own message, exit 2)" {
  cp "$SCRIPT" "$T/verify-releases.sh"
  run bash "$T/verify-releases.sh" --rubis
  [ "$status" -eq 2 ]
  [[ "$output" == *"Rubis Music: could not verify: helper missing ($(cd "$T" && pwd -P)/rubis-verify/rubis-verify)"* ]] || false
  [[ "$output" != *"TEST RUN"* && "$output" != *"signature:"* ]] || false
}

# ---------------------------------------------------------------- macOS only

order() { grep -oE '^(curl .*|codesign --verify --strict |codesign --verify --deep|spctl --assess --type open|spctl --assess --type execute|stapler validate|hdiutil attach|hdiutil detach)' "$LOG" | sed 's/^curl .*\//curl /' | tr '\n' '|'; }

@test "macOS: a good signed release: signature and version verified, freshness could not; exit 2; detached" {
  need_mac
  run bash "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  [[ "$output" == *"Apple accepts the image and the app as notarized Developer ID code of team TA24A89R8H; the app is com.dikairos.paranoidtools"* ]] || false
  [[ "$output" == *"✓ version: verified"* ]] || false
  [[ "$output" == *"the app inside the image is $VER"* ]] || false
  [[ "$output" == *"? freshness: could not verify"* ]] || false
  [[ "$output" == *"Established: signature, version. Not established: freshness."* ]] || false
  # Order: signed manifest, image, Apple on the image, mount, Apple on the app, detach.
  [[ "$(order)" == "curl SHA256SUMS|curl SHA256SUMS.sig|curl $IMG|codesign --verify --strict |spctl --assess --type open|stapler validate|hdiutil attach|codesign --verify --deep|spctl --assess --type execute|hdiutil detach|" ]] || false
  grep -q '^hdiutil attach -readonly -nobrowse -noautoopen -mountpoint .*/paranoid-verify\.[^/]*/mnt ' "$LOG" || false
}

@test "macOS: the image's Developer ID refused: MISMATCH, never mounted" {
  need_mac
  FAKE_CODESIGN=dmg run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"not signed with team TA24A89R8H's Developer ID"* ]] || false
  ! mounted_ever || false
}

@test "macOS: Gatekeeper denies the image (spctl 3): MISMATCH, never mounted" {
  need_mac
  FAKE_SPCTL=deny run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"* ]] || false
  [[ "$output" == *"does not accept the disk image as notarized"* ]] || false
  ! mounted_ever || false
}

@test "macOS: spctl fails (exit 1): could not verify, not a verdict" {
  need_mac
  FAKE_SPCTL=fail run bash "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"* ]] || false
  [[ "$output" == *"could not assess, exit 1"* ]] || false
  ! mounted_ever || false
}

@test "macOS: spctl killed by a signal: could not verify" {
  need_mac
  FAKE_SPCTL=signal run bash "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"* ]] || false
  [[ "$output" == *"could not assess, exit 137"* ]] || false
  ! mounted_ever || false
}

# stapler(1) DIAGNOSTICS: 65 (ticket data invalid) and 77 (ticket revoked) are verdicts; 68
# (EX_NOHOST, the ticketing service) and the rest are not.
@test "macOS: stapler 65 (ticket invalid): MISMATCH, never mounted" {
  need_mac
  FAKE_STAPLER=65 run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"* ]] || false
  [[ "$output" == *"the stapled notarization ticket is invalid (stapler exit 65)"* ]] || false
  ! mounted_ever || false
}

@test "macOS: stapler 77 (ticket revoked): MISMATCH, never mounted" {
  need_mac
  FAKE_STAPLER=77 run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"* ]] || false
  [[ "$output" == *"the notarization ticket has been revoked by Apple (stapler exit 77)"* ]] || false
  ! mounted_ever || false
}

@test "macOS: stapler 68 (ticketing service): could not verify (no verdict), never mounted" {
  need_mac
  FAKE_STAPLER=68 run bash "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"* ]] || false
  [[ "$output" == *"the stapled ticket could not be validated: exit 68"* ]] || false
  [[ "$output" != *"MISMATCH"* ]] || false
  ! mounted_ever || false
  # "bash -e" must not cut the verdict short and leak stapler's own exit code (the script sets +e).
  FAKE_STAPLER=68 run bash -e "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  FAKE_STAPLER=65 run bash -e "$SCRIPT" --gui
  [ "$status" -eq 1 ]
}

@test "macOS: codesign exit 2 (bad arguments) is could not verify, not a MISMATCH" {
  need_mac
  FAKE_CODESIGN=usage run bash "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not run the system tool codesign: exit 2"* ]] || false
  ! mounted_ever || false
}

@test "macOS: no stapler: verified, and the result says the ticket was not checked" {
  need_mac
  rm "$T/tools/stapler"
  run bash "$SCRIPT" --gui
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  [[ "$output" == *"the stapled ticket was not checked"* ]] || false
}

@test "macOS: the version inside differs from the pin: version MISMATCH; detached" {
  need_mac
  publish "$B/wrongver.dmg"
  run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  [[ "$output" == *"✗ version: MISMATCH"* ]] || false
  [[ "$output" == *"the pinned version is $VER, the app inside the image is $OTHER"* ]] || false
  grep -q '^hdiutil detach' "$LOG" || false
}

@test "macOS: Info.plist as a symlink is refused (it already points at the right version); detached" {
  need_mac
  publish "$B/plistlink.dmg"
  run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"no plain ParanoidTools.app/Contents/Info.plist"* ]] || false
  [[ "$output" != *"✓ version"* ]] || false
  grep -q '^hdiutil detach' "$LOG" || false
}

@test "macOS: the app bundle as a symlink is refused; detached" {
  need_mac
  publish "$B/applink.dmg"
  run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"no plain ParanoidTools.app/Contents/Info.plist"* ]] || false
  grep -q '^hdiutil detach' "$LOG" || false
}

@test "macOS: the app's signature refused after mounting: MISMATCH, and the image is still detached" {
  need_mac
  FAKE_CODESIGN=app run bash "$SCRIPT" --gui
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not com.dikairos.paranoidtools signed by team TA24A89R8H"* ]] || false
  [[ "$(order)" == *"hdiutil attach|codesign --verify --deep|hdiutil detach|" ]] || false
}

@test "macOS: --gui-image (pre-sign gate): Apple checks + version only, exit 0 when they pass" {
  need_mac
  run bash "$SCRIPT" --gui-image "$B/good.dmg"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pre-sign check of a local image"* ]] || false
  [[ "$output" == *"✓ signature: verified"* ]] || false
  [[ "$output" == *"✓ version: verified"* ]] || false
  [[ "$output" != *"freshness"* ]] || false
  ! grep -q '^curl' "$LOG" || false
}

@test "macOS: --gui-image with the wrong version inside fails the gate" {
  need_mac
  run bash "$SCRIPT" --gui-image "$B/wrongver.dmg"
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ version: MISMATCH"* ]] || false
}

@test "macOS: plutil fails to extract the version: version could not verify, not a MISMATCH" {
  need_mac
  rm "$T/tools/plutil"; printf '#!/bin/sh\necho "Could not extract value"; exit 1\n' > "$T/tools/plutil"; chmod +x "$T/tools/plutil"
  run bash "$SCRIPT" --gui-image "$B/good.dmg"
  [ "$status" -eq 2 ]
  [[ "$output" == *"? version: could not verify"* ]] || false
  [[ "$output" == *"could not read the version of the app inside the image: exit 1"* ]] || false
}

@test "macOS: --gui-image needs no curl, ssh-keygen or SHA-256 tool" {
  need_mac
  local d; d="$(minpath curl ssh-keygen shasum sha256sum)"
  PATH="$d" run "$BASH" "$SCRIPT" --gui-image "$B/good.dmg"
  [ "$status" -eq 0 ]
  [[ "$output" == *"✓ version: verified"* ]] || false
}

mountpoint_of_run() { sed -n 's/^hdiutil attach .* -mountpoint \(.*\/mnt\) .*/\1/p' "$LOG" | head -n 1; }

@test "macOS: detach fails: the mount is reported, the work directory kept, and the gate does not exit 0" {
  need_mac
  FAKE_DETACH=fail run bash "$SCRIPT" --gui-image "$B/good.dmg"
  local m; m="$(mountpoint_of_run)"
  /usr/bin/hdiutil detach -force "$m" >/dev/null 2>&1; local still=$?
  [ -d "${m%/mnt}" ]; local kept=$?
  rm -rf "${m%/mnt}"
  [ "$still" -eq 0 ]
  [ "$kept" -eq 0 ]
  [ "$status" -eq 2 ]
  [[ "$output" == *"the disk image is still mounted at $m"* ]] || false
  [[ "$output" == *"Cleanup did not finish"* ]] || false
}

@test "macOS: the work directory cannot be removed: said so, and the gate does not exit 0" {
  need_mac
  mkdir -p "$T/fake"; local realrm; realrm="$(command -v rm)"
  printf '#!/bin/sh\ncase "$*" in *paranoid-verify.*) exit 1 ;; esac\nexec %s "$@"\n' "$realrm" > "$T/fake/rm"
  chmod +x "$T/fake/rm"
  PATH="$T/fake:$PATH" run bash "$SCRIPT" --gui-image "$B/good.dmg"
  local m; m="$(mountpoint_of_run)"; rm -rf "${m%/mnt}"
  [ "$status" -eq 2 ]
  [[ "$output" == *"the work directory was not removed"* ]] || false
  grep -q '^hdiutil detach' "$LOG" || false
}

@test "macOS: a signal while the image is mounted, and another during cleanup: detached, work directory gone, exit 2" {
  need_mac
  FAKE_CODESIGN=hold FAKE_DETACH=hold bash "$SCRIPT" --gui-image "$B/good.dmg" > "$T/out" 2>&1 &
  local pid=$! i rc
  for i in $(seq 100); do [[ -e "$T/held" ]] && break; sleep 0.1; done
  kill -TERM "$pid"; : > "$T/release"
  for i in $(seq 100); do [[ -e "$T/held2" ]] && break; sleep 0.1; done
  kill -TERM "$pid"; : > "$T/release2"
  rc=0; wait "$pid" || rc=$?
  local m; m="$(mountpoint_of_run)"
  [ -e "$T/held2" ]
  [ "$rc" -eq 2 ]
  grep -q '^hdiutil detach' "$LOG" || false
  [ ! -e "${m%/mnt}" ] || { rm -rf "${m%/mnt}"; false; }
}
