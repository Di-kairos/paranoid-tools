# Tests for rubis-verify (verify-releases.sh --rubis) — the check that tells a user whether a
# Rubis Music release is authentic. Its verdict is only worth what its failure paths are worth,
# so most cases below are attacks that must end in "mismatch" or "could not verify", never in
# "verified", and must stop BEFORE the image is downloaded or mounted.
#
# setup_file compiles the helper twice: the production build (no test seams at all) and the
# test build (-D RUBIS_VERIFY_TESTING: throwaway key, file:// fixtures, fake Apple tools from
# RV_TEST_TOOLS_DIR). Keys are throwaway Ed25519 keys made here; disk images are synthetic
# (hdiutil create); no network beyond a loopback server on 127.0.0.1 that some tests start. The fake codesign/spctl/stapler only model Apple's
# verdicts — these tests prove what the helper does with them, not what Apple's tools do.
# hdiutil is the real one, behind a wrapper that logs every call.
#
# Run: bats test/verify-rubis.bats   (macOS with Xcode command line tools; ~1–2 min, mostly hdiutil)
# RV_SRC=<file> runs the same tests against another copy of the source (used to show that
# removing a check makes its test fail).
# Every [[ ]] assertion ends in "|| false": bash 3.2 (macOS /bin/bash) does not fail a test
# on a [[ ]] that is not its last line.

setup_file() {
  # macOS only: CryptoKit, codesign, hdiutil. The Linux job of ci.yml runs `bats test/` too;
  # these tests run in its macOS job `rubis-verify`.
  [[ "$(uname)" == Darwin ]] || skip "the Rubis verifier is macOS only"
  ROOT="${BATS_TEST_DIRNAME}/.."
  export B="${BATS_FILE_TMPDIR}"
  local src="${RV_SRC:-$ROOT/rubis-verify/rubis-verify.swift}"
  # The production build exactly as documented; rv-prod-plain is the same binary before codesign.
  swiftc -O -o "$B/rv-prod-plain" "$src"
  cp "$B/rv-prod-plain" "$B/rv-prod"
  codesign -f -s - -o runtime "$B/rv-prod" 2>/dev/null
  swiftc -O -D RUBIS_VERIFY_TESTING -o "$B/rv-test" "$src"
  swiftc -O -o "$B/sign" "$ROOT/test/rubis-sign.swift"
  "$B/sign" keygen "$B/key" > "$B/key.pub"
  "$B/sign" keygen "$B/other" > "$B/other.pub"

  # Fake Apple tools. codesign plays code signed by team $FAKE_TEAM as app $FAKE_BUNDLE: it
  # passes only when the helper's -R requirement names exactly those.
  mkdir "$B/tools"
  cat > "$B/tools/codesign" <<'EOF'
#!/bin/bash
printf 'codesign %s\n' "$*" >> "$RV_TEST_LOG"
req=""; prev=""; for a in "$@"; do [[ "$prev" == "-R" ]] && req="$a"; prev="$a"; done
path="${!#}"
# Like the real one: a requirement not prefixed with "=" is read as a FILE path.
[[ "$req" == =* ]] || { echo "$req: No such file or directory"; echo "invalid requirement specification"; exit 1; }
[[ "$req" == *'certificate leaf[subject.OU] = "'"${FAKE_TEAM:-TA24A89R8H}"'"'* ]] || { echo "$path: test-requirement failed"; exit 3; }
if [[ "$path" == *.app ]]; then
  [[ "$req" == *'identifier "'"${FAKE_BUNDLE:-com.dikairos.escapement}"'"'* ]] || { echo "$path: test-requirement failed"; exit 3; }
fi
EOF
  cat > "$B/tools/spctl" <<'EOF'
#!/bin/bash
printf 'spctl %s\n' "$*" >> "$RV_TEST_LOG"
[[ "${FAKE_SPCTL:-}" == reject ]] && { echo "${!#}: rejected"; exit 3; }
[[ "${FAKE_SPCTL:-}" == broken ]] && { echo "spctl: operation failed"; exit 1; }
printf '%s: accepted\nsource=Notarized Developer ID\n' "${!#}"
EOF
  cat > "$B/tools/stapler" <<'EOF'
#!/bin/bash
printf 'stapler %s\n' "$*" >> "$RV_TEST_LOG"
EOF
  cat > "$B/tools/hdiutil" <<'EOF'
#!/bin/bash
printf 'hdiutil %s\n' "$*" >> "$RV_TEST_LOG"
# FAKE_DETACH=fail: refuse every detach (the image stays mounted).
# FAKE_DETACH=lockdir: detach, then make the work directory undeletable.
if [[ "$1" == detach && -n "${FAKE_DETACH:-}" ]]; then
  [[ "$FAKE_DETACH" == fail ]] && { echo "hdiutil: couldn't unmount - Resource busy"; exit 16; }
  /usr/bin/hdiutil "$@" || exit; chmod 500 "$(dirname "${!#}")"; exit 0
fi
exec /usr/bin/hdiutil "$@"
EOF
  chmod +x "$B/tools/"*

  # Loopback HTTP server for the tests of the real download code (test build only allows
  # http://127.0.0.1). Binds port 0, writes the port it got; routes by the first path part:
  #   /plain/<f>  <f> with its Content-Length       /nolen/<f>  <f> + 4096 bytes, no Content-Length
  #   /biglen/<f> Content-Length 1000 above the size /404/<f>    404
  #   /redir/<n>/<f> n redirects, then /plain/<f>    /tohost/<f> redirect to http://localhost:<port>/plain/<f>
  #   /toaddr/<f> redirect to http://127.0.0.2:<port>/plain/<f>   /toscheme/<f> redirect to file:///etc/hosts
  # Every request path is appended to <root>/server.log.
  cat > "$B/server.py" <<'EOF'
import http.server, os, socketserver, sys
root = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"
    def log_message(self, *a): pass
    def go(self, loc):
        self.send_response(302); self.send_header("Location", loc); self.end_headers()
    def do_GET(self):
        with open(os.path.join(root, "server.log"), "a") as f: f.write(self.path + "\n")
        mode, _, rest = self.path.lstrip("/").partition("/")
        if mode == "redir":
            n, _, f = rest.partition("/")
            return self.go("/redir/%d/%s" % (int(n) - 1, f) if int(n) > 1 else "/plain/" + f)
        if mode == "tohost": return self.go("http://localhost:%d/plain/%s" % (port, rest))
        if mode == "toaddr": return self.go("http://127.0.0.2:%d/plain/%s" % (port, rest))
        if mode == "toscheme": return self.go("file:///etc/hosts")
        path = os.path.join(root, rest)
        if mode == "404" or ".." in rest or not os.path.isfile(path):
            self.send_response(404); self.end_headers(); return
        data = open(path, "rb").read()
        self.send_response(200)
        if mode == "plain": self.send_header("Content-Length", str(len(data)))
        if mode == "biglen": self.send_header("Content-Length", str(len(data) + 1000))
        if mode == "nolen": data += b"x" * 4096
        self.end_headers()
        try: self.wfile.write(data)
        except OSError: pass
# Plain TCPServer: HTTPServer.server_bind() looks up the host name (getfqdn), which can hang.
s = socketserver.TCPServer(("127.0.0.1", 0), H)
port = s.server_address[1]
with open(os.path.join(root, "port.tmp"), "w") as f: f.write(str(port))
os.rename(os.path.join(root, "port.tmp"), os.path.join(root, "port"))
s.serve_forever()
EOF

  # A plist outside any image that already says the "right" version — the symlink trap's bait.
  plist 0.11.11 42 > "$B/bait-Info.plist"
  mkdmg good 0.11.11 42
  mkdmg wrongbuild 0.11.11 43
  mkdmg trap 0.11.11 42 symlink
  mkdmg garbled 0.11.11 42 garbage
}

plist() {
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>%s</string><key>CFBundleVersion</key><string>%s</string></dict></plist>\n' "$1" "$2"
}

mkdmg() { # name version build [symlink|garbage]
  local st="$B/stage-$1"
  mkdir -p "$st/Rubis Music.app/Contents"
  if [[ "${4:-}" == symlink ]]; then ln -s "$B/bait-Info.plist" "$st/Rubis Music.app/Contents/Info.plist"
  elif [[ "${4:-}" == garbage ]]; then printf 'not a property list <<<\n' > "$st/Rubis Music.app/Contents/Info.plist"
  else plist "$2" "$3" > "$st/Rubis Music.app/Contents/Info.plist"; fi
  ln -s /Applications "$st/Applications"
  hdiutil create -quiet -volname "Rubis Music $2" -srcfolder "$st" -fs HFS+ -format UDZO "$B/$1.dmg"
}

setup() {
  T="$BATS_TEST_TMPDIR"
  # The shipped default must be what is tested: an override inherited from the caller's
  # environment would hide a flip of feedSigningRequired.
  unset RV_TEST_FEED_SIGNING_REQUIRED
  mkdir -p "$T/dl/v0.11.11"
  cp "$B/good.dmg" "$T/dl/v0.11.11/RubisMusic-0.11.11.dmg"
  export RV_TEST_PUBKEY; RV_TEST_PUBKEY="$(cat "$B/key.pub")"
  export RV_TEST_FEED_URL="file://$T/appcast.xml" RV_TEST_DMG_BASE="file://$T/dl/"
  export RV_TEST_TOOLS_DIR="$B/tools" RV_TEST_LOG="$T/log" PT_LANG=en
  : > "$T/log"
}

teardown() {
  [[ -f "$T/server.pid" ]] || return 0
  local pid; pid="$(cat "$T/server.pid")"
  kill "$pid"; wait "$pid" 2>/dev/null || true   # wait reports the SIGTERM exit status
  ! kill -0 "$pid" 2>/dev/null || false          # the server is really gone
}

# Starts the loopback server over $T; sets PORT. Fails the test if it does not come up in 20 s.
serve() {
  python3 -I "$B/server.py" "$T" >/dev/null 2>"$T/server.err" 3>&- &
  echo $! > "$T/server.pid"
  local i; for i in $(seq 200); do [[ -f "$T/port" ]] && break; sleep 0.1; done
  [[ -f "$T/port" ]] || { echo "server did not start: $(cat "$T/server.err")"; return 1; }
  PORT="$(cat "$T/port")"
  : > "$T/server.log"
}

# The feed in the Rubis format; the top release signs the bytes of $1 (default: the good image).
write_feed() {
  local img="${1:-$B/good.dmg}" sig len
  sig="$("$B/sign" sign-file "$B/key" "$img")"; len="$(stat -f %z "$img")"
  cat > "$T/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Rubis Music</title>
    <item>
      <title>0.11.11</title>
      <pubDate>Sat, 19 Dec 2026 10:00:00 +0200</pubDate>
      <sparkle:version>42</sparkle:version>
      <sparkle:shortVersionString>0.11.11</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <description><![CDATA[<ul><li>Notes.</li></ul>]]></description>
      <enclosure
        url="https://github.com/Di-kairos/rubis-releases/releases/download/v0.11.11/RubisMusic-0.11.11.dmg"
        sparkle:edSignature="$sig"
        length="$len"
        type="application/octet-stream"/>
    </item>
    <item>
      <title>0.11.10</title>
      <sparkle:version>41</sparkle:version>
      <sparkle:shortVersionString>0.11.10</sparkle:shortVersionString>
      <enclosure url="https://github.com/Di-kairos/rubis-releases/releases/download/v0.11.10/RubisMusic-0.11.10.dmg" sparkle:edSignature="$sig" length="$len" type="application/octet-stream"/>
    </item>
  </channel>
</rss>
EOF
}
edit() { perl -0pi -e "$1" "$T/appcast.xml"; }   # one perl substitution: first match only
sign_feed() { "$B/sign" sign-feed "${1:-$B/key}" "$T/appcast.xml"; }
rv() { run "$B/rv-test"; }
image_untouched() { ! grep -q 'RubisMusic-0.11.11.dmg' "$T/log" && ! grep -q '^hdiutil' "$T/log"; }
never_mounted() { ! grep -q '^hdiutil' "$T/log"; }
no_mounts() { ! mount | grep -q 'rubis-verify\.[^/]*/mnt'; }

@test "signed feed and image: signature and version verified, freshness never — exit 2" {
  write_feed; sign_feed; rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  [[ "$output" == *"✓ version: verified"*"0.11.11 (42)"* ]] || false
  [[ "$output" == *"? freshness: could not verify"* ]] || false
  [[ "$output" == *"Established: signature, version. Not established: freshness."* ]] || false
  grep -q '^hdiutil attach -readonly -nobrowse -noautoopen -mountpoint ' "$T/log"
  grep -q '^hdiutil detach ' "$T/log"
  no_mounts
}

@test "the test build says so loudly on every run" {
  write_feed; rv
  [[ "${lines[0]}" == *"TEST BUILD"*"proves NOTHING"* ]] || false
}

@test "unsigned feed with the requirement off (the state before Rubis 0.11.11): could not verify, image not downloaded, exit 2" {
  write_feed; RV_TEST_FEED_SIGNING_REQUIRED=0 rv
  [ "$status" -eq 2 ]
  # A stripped signature looks exactly like this: the reason must not reassure.
  [[ "$output" == *"? signature: could not verify"*"carries no signature"*"not signed yet"*"removed on the way"*"not downloaded"* ]] || false
  [[ "$output" == *"? version: could not verify"*"carries no signature"*"not signed yet"*"removed on the way"*"not downloaded"* ]] || false
  [[ "$output" != *"✓"* ]] || false
  image_untouched
  PT_LANG=ru RV_TEST_FEED_SIGNING_REQUIRED=0 rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? подпись: не удалось проверить"*"нет подписи"*"удалили по дороге"* ]] || false
  [[ "$output" != *"НЕ СОВПАЛО"* ]] || false
}

@test "feedSigningRequired (true as shipped): an unsigned (stripped) feed is a signature mismatch, exit 1" {
  write_feed; sign_feed
  sed -i '' '/^<!-- sparkle-signatures:$/,$d' "$T/appcast.xml"   # strip the signature block
  ! grep -q sparkle-signatures "$T/appcast.xml" || false
  rv                                                             # no override: the shipped default
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"carries no signature"*"must be signed"* ]] || false
  [[ "$output" != *"✓"* ]] || false
  image_untouched
  RV_TEST_FEED_SIGNING_REQUIRED=1 rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"carries no signature"*"must be signed"*"why it is missing is not known"* ]] || false
  [[ "$output" != *"the signature was removed on the way"* ]] || false   # no proven cause is claimed
  image_untouched
  PT_LANG=ru RV_TEST_FEED_SIGNING_REQUIRED=1 rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"должны быть подписаны"*"почему её нет — неизвестно"* ]] || false
  RV_TEST_FEED_SIGNING_REQUIRED=0 rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"carries no signature"* ]] || false
  [[ "$output" != *"MISMATCH"* ]] || false
  image_untouched
}

@test "one flipped byte in the signed feed is a mismatch; image not downloaded" {
  write_feed; sign_feed
  edit 's#<title>Rubis Music</title>#<title>Rubis Musik</title>#'
  rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"does NOT match the pinned Rubis key"* ]] || false
  image_untouched
}

@test "feed signed by another key is a mismatch" {
  write_feed; sign_feed "$B/other"; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"does NOT match the pinned Rubis key"* ]] || false
  image_untouched
}

@test "a revoked key is a mismatch even when the signature is right" {
  write_feed; sign_feed
  RV_TEST_REVOKED="$(base64 --decode <<< "$RV_TEST_PUBKEY" | shasum -a 256 | cut -d' ' -f1)" rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"revoked"* ]] || false
  image_untouched
}

@test "release notes may mention sparkle-signatures, even quote a whole block: still verified" {
  write_feed; edit 's#<li>Notes.</li>#<li>Notes about sparkle-signatures.</li>#'; sign_feed; rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  [[ "$output" == *"✓ version: verified"* ]] || false
  local fake; fake="$(printf 'A%.0s' {1..86})=="
  write_feed; edit "s#<li>Notes.</li>#<li><!-- sparkle-signatures:\nedSignature: $fake\nlength: 5\n-->\n</li>#"
  grep -q '^edSignature: A' "$T/appcast.xml"
  sign_feed; rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  [[ "$output" == *"✓ version: verified"* ]] || false
}

@test "a second real block that signs only the original content is a mismatch" {
  write_feed; cp "$T/appcast.xml" "$T/orig.xml"; sign_feed
  "$B/sign" sign-feed "$B/key" "$T/orig.xml"
  tail -n 4 "$T/orig.xml" >> "$T/appcast.xml"   # the 4-line block over the original bytes only
  [ "$(grep -c '^<!-- sparkle-signatures:$' "$T/appcast.xml")" -eq 2 ]
  rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"* ]] || false
  image_untouched
}

@test "bytes after the signature block are a mismatch" {
  write_feed; sign_feed; printf '<!-- x -->\n' >> "$T/appcast.xml"; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"at the very end"* ]] || false
  image_untouched
}

@test "a wrong length field (same width) is a mismatch" {
  write_feed; local len; len=$(stat -f %z "$T/appcast.xml"); sign_feed
  edit "s/^length: $len\$/length: $(( len / 10 * 10 + (len % 10 + 1) % 10 ))/m"
  rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"length field"* ]] || false
  image_untouched
}

@test "non-canonical Base64 of the feed signature is a mismatch" {
  write_feed; sign_feed
  # The last data character of a 64-byte value carries 4 unused bits; setting one keeps the bytes.
  edit 's/^(edSignature: .{85})([AQgw])==$/$1.{A=>"B",Q=>"R",g=>"h",w=>"x"}->{$2}."=="/me'
  rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"not canonical Base64"* ]] || false
  image_untouched
}

@test "CRLF line endings, in the whole file or only in the signed content, are a mismatch" {
  write_feed; sign_feed; perl -pi -e 's/\n/\r\n/' "$T/appcast.xml"; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"exact Sparkle marker"* ]] || false
  # CRLF only in the signed content: the length field no longer fits…
  write_feed; sign_feed
  perl -0pi -e 's/<\/rss>\n/<\/rss>\r\n/' "$T/appcast.xml"; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"length field"* ]] || false
  # …and with the length field adjusted too, the Ed25519 signature fails.
  perl -0pi -e 's/^length: (\d+)$/"length: ".($1+1)/me' "$T/appcast.xml"; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"does NOT match the pinned Rubis key"* ]] || false
  image_untouched
}

@test "DOCTYPE / XXE in a correctly signed feed: version mismatch, image not downloaded" {
  write_feed
  edit 's#\?>\n#?>\n<!DOCTYPE rss [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>\n#'
  edit 's#<title>Rubis Music</title>#<title>&xxe;</title>#'
  sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"? signature: could not verify"*"feed signature verified"* ]] || false
  [[ "$output" == *"✗ version: MISMATCH"*"DOCTYPE"* ]] || false
  image_untouched
}

@test "duplicate version or enclosure in the top release is a mismatch" {
  write_feed; edit 's#(<sparkle:version>42</sparkle:version>)#$1<sparkle:version>99</sparkle:version>#'; sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ version: MISMATCH"*"exactly one version"* ]] || false
  write_feed; edit 's#<enclosure#<enclosure url="x"/><enclosure#'; sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ version: MISMATCH"*"exactly one enclosure"* ]] || false
  image_untouched
}

@test "the Sparkle prefix bound to a different namespace URI is a mismatch" {
  write_feed; edit 's#xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"#xmlns:sparkle="http://example.com/sparkle"#'
  sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ version: MISMATCH"*"outside the pinned format"* ]] || false
  image_untouched
}

@test "a non-numeric or overflowing build is a mismatch" {
  write_feed; edit 's#<sparkle:version>42<#<sparkle:version>42a<#'; sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ version: MISMATCH"*"not a plain number"* ]] || false
  write_feed; edit 's#<sparkle:version>42<#<sparkle:version>99999999999999999999<#'; sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ version: MISMATCH"*"not a plain number"* ]] || false
  image_untouched
}

@test "whitespace or a newline around the version text is a version mismatch (Sparkle trims, we do not)" {
  write_feed; edit 's#<sparkle:version>42<#<sparkle:version>\n  42\n<#'; sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ version: MISMATCH"*"not a plain number"* ]] || false
  write_feed; edit 's#<sparkle:shortVersionString>0.11.11<#<sparkle:shortVersionString>0.11.11\n<#'; sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ version: MISMATCH"*"not a plain version number"* ]] || false
  image_untouched
}

@test "a top release that is not the highest build is a mismatch" {
  write_feed; edit 's#<sparkle:version>42<#<sparkle:version>40<#'; sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ version: MISMATCH"*"not the highest build"* ]] || false
  image_untouched
}

@test "an image URL outside the exact pattern, or over http, is a mismatch" {
  write_feed; edit 's#Di-kairos/rubis-releases#Di-kairos/evil-releases#'; sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ version: MISMATCH"*"image URL is not exactly"* ]] || false
  write_feed; edit 's#https://github#http://github#'; sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ version: MISMATCH"*"image URL is not exactly"* ]] || false
  image_untouched
}

@test "image length different from the signed length: mismatch, never mounted" {
  write_feed; edit 's#length="([0-9]+)"#length="1$1"#'; sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"the signed feed says"* ]] || false
  never_mounted
}

@test "image served longer than signed, by 1 byte or by many: length mismatch, never mounted" {
  write_feed; sign_feed
  local img="$T/dl/v0.11.11/RubisMusic-0.11.11.dmg"
  printf 'x' >> "$img"; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"the signed feed says"* ]] || false
  head -c 4096 /dev/zero >> "$img"; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"the signed feed says"* ]] || false
  never_mounted
}

@test "one flipped byte in the image: mismatch, hdiutil never invoked" {
  write_feed; sign_feed
  local img="$T/dl/v0.11.11/RubisMusic-0.11.11.dmg" off byte
  off=$(( $(stat -f %z "$img") / 2 ))
  byte=$(dd if="$img" bs=1 skip="$off" count=1 2>/dev/null | od -An -tu1 | tr -d ' ')
  printf "$(printf '\\%03o' $(( byte ^ 1 )))" | dd of="$img" bs=1 seek="$off" conv=notrunc 2>/dev/null
  ! cmp -s "$img" "$B/good.dmg" || false
  rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"do NOT match their signature"* ]] || false
  never_mounted
}

@test "correctly signed image whose app has another CFBundleVersion: signature verified, version mismatch" {
  cp "$B/wrongbuild.dmg" "$T/dl/v0.11.11/RubisMusic-0.11.11.dmg"
  write_feed "$B/wrongbuild.dmg"; sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  [[ "$output" == *"✗ version: MISMATCH"*"announces 0.11.11 (42)"*"0.11.11 (43)"* ]] || false
  no_mounts
}

@test "wrong Team ID or wrong Bundle ID is a signature mismatch" {
  write_feed; sign_feed
  FAKE_TEAM=XXXXXXXXXX rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"not signed with team TA24A89R8H"* ]] || false
  never_mounted
  FAKE_BUNDLE=com.example.evil rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"is not com.dikairos.escapement"* ]] || false
  [[ "$output" != *"✓ version"* ]] || false
  no_mounts
}

@test "Gatekeeper rejecting the image is a mismatch, never mounted" {
  write_feed; sign_feed
  FAKE_SPCTL=reject rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"Gatekeeper"* ]] || false
  never_mounted
}

@test "Gatekeeper failing to assess (not a denial) is could not verify, never mounted" {
  # spctl(8): only exit 3 is a denial; 1, 2 and 4 mean the assessment did not happen.
  write_feed; sign_feed
  FAKE_SPCTL=broken rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"could not assess"* ]] || false
  [[ "$output" != *"MISMATCH"* ]] || false
  never_mounted
}

@test "a system tool that is missing or cannot be launched: could not verify, naming the tool" {
  write_feed; sign_feed
  mkdir "$T/tools"; cp "$B/tools/"* "$T/tools/"
  rm "$T/tools/codesign"
  RV_TEST_TOOLS_DIR="$T/tools" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"could not run the system tool codesign"* ]] || false
  [[ "$output" != *"MISMATCH"* ]] || false
  cp "$B/tools/codesign" "$T/tools/"; chmod -x "$T/tools/spctl"
  RV_TEST_TOOLS_DIR="$T/tools" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"could not run the system tool spctl"* ]] || false
  [[ "$output" != *"MISMATCH"* ]] || false
  chmod +x "$T/tools/spctl"; rm "$T/tools/hdiutil"
  RV_TEST_TOOLS_DIR="$T/tools" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"could not run the system tool hdiutil"* ]] || false
  [[ "$output" != *"still mounted"* ]] || false
  no_mounts
}

@test "a system tool killed by a signal gave no verdict: could not verify, naming the tool and the signal" {
  # SIGQUIT = 3: as an exit status that would read as spctl's "denied", or codesign's "failed".
  write_feed; sign_feed
  mkdir "$T/tools"; cp "$B/tools/"* "$T/tools/"
  printf '#!/bin/bash\nprintf "spctl %%s\\n" "$*" >> "$RV_TEST_LOG"\nkill -QUIT $$\n' > "$T/tools/spctl"
  RV_TEST_TOOLS_DIR="$T/tools" rv
  [ "$status" -eq 2 ]
  grep -q '^spctl ' "$T/log"
  [[ "$output" == *"? signature: could not verify"*"spctl was killed by signal 3"* ]] || false
  [[ "$output" != *"MISMATCH"* ]] || false
  never_mounted
  cp "$B/tools/spctl" "$T/tools/"; : > "$T/log"
  printf '#!/bin/bash\nprintf "codesign %%s\\n" "$*" >> "$RV_TEST_LOG"\nkill -QUIT $$\n' > "$T/tools/codesign"
  RV_TEST_TOOLS_DIR="$T/tools" rv
  [ "$status" -eq 2 ]
  grep -q '^codesign ' "$T/log"
  [[ "$output" == *"? signature: could not verify"*"codesign was killed by signal 3"* ]] || false
  [[ "$output" != *"MISMATCH"* ]] || false
  never_mounted
}

@test "an image that cannot be detached, or a work directory left behind, is said in one line" {
  write_feed; sign_feed
  FAKE_DETACH=fail rv
  local mnt; mnt="$(sed -n 's/^hdiutil attach .* -mountpoint \(.*\/mnt\) .*\.dmg$/\1/p' "$T/log")"
  [[ "$mnt" == /*/rubis-verify.*/mnt ]] || false
  /usr/bin/hdiutil detach -force "$mnt" >/dev/null; rm -rf "$(dirname "$mnt")"   # undo before asserting
  [ "$status" -eq 2 ]
  [[ "$output" == *"Note: the disk image is still mounted at $mnt"* ]] || false
  [[ "$output" != *"work directory"* ]] || false
  : > "$T/log"
  FAKE_DETACH=lockdir rv
  mnt="$(sed -n 's/^hdiutil attach .* -mountpoint \(.*\/mnt\) .*\.dmg$/\1/p' "$T/log")"
  [[ "$mnt" == /*/rubis-verify.*/mnt ]] || false
  chmod 700 "$(dirname "$mnt")"; rm -rf "$(dirname "$mnt")"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Note: the work directory was not removed: $(dirname "$mnt")"* ]] || false
  no_mounts
}

@test "symlink trap: Info.plist pointing outside the image is a mismatch; image detached" {
  cp "$B/trap.dmg" "$T/dl/v0.11.11/RubisMusic-0.11.11.dmg"
  write_feed "$B/trap.dmg"; sign_feed; rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"a symlink"* ]] || false
  [[ "$output" != *"✓ version"* ]] || false
  grep -q '^hdiutil detach ' "$T/log"
  no_mounts
}

# stapler(1) DIAGNOSTICS: 65 (ticket data invalid) and 77 (ticket revoked) are verdicts; 68
# (EX_NOHOST, the ticketing service) and the rest are not. Same rule as verify-releases.sh --gui.
fake_stapler() { # exit code
  mkdir -p "$T/tools"; cp "$B/tools/"* "$T/tools/"
  printf '#!/bin/bash\nprintf "stapler %%s\\n" "$*" >> "$RV_TEST_LOG"\necho "stapler: validate failed"\nexit %s\n' "$1" > "$T/tools/stapler"
}

@test "stapler 65 (ticket invalid) or 77 (ticket revoked) is a signature MISMATCH; never mounted" {
  write_feed; sign_feed
  fake_stapler 65
  RV_TEST_TOOLS_DIR="$T/tools" rv
  [ "$status" -eq 1 ]
  grep -q '^stapler validate ' "$T/log"
  [[ "$output" == *"✗ signature: MISMATCH"*"the stapled notarization ticket is invalid (stapler exit 65): stapler: validate failed"* ]] || false
  never_mounted
  fake_stapler 77
  RV_TEST_TOOLS_DIR="$T/tools" rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"the notarization ticket has been revoked by Apple (stapler exit 77)"* ]] || false
  never_mounted
}

@test "stapler 68 (ticketing service) is could not verify (no verdict), not a MISMATCH; never mounted" {
  write_feed; sign_feed
  fake_stapler 68
  RV_TEST_TOOLS_DIR="$T/tools" rv
  [ "$status" -eq 2 ]
  grep -q '^stapler validate ' "$T/log"
  [[ "$output" == *"? signature: could not verify"*"stapled ticket could not be validated: exit 68: stapler: validate failed"* ]] || false
  [[ "$output" != *"MISMATCH"* && "$output" != *"✓ signature"* ]] || false
  never_mounted
}

@test "codesign exit 2 (bad arguments) or another non-verdict status is could not verify, not a MISMATCH" {
  # codesign(1): only 1 (failed) and 3 (requirement not satisfied) are verdicts. Image, then app.
  write_feed; sign_feed
  mkdir "$T/tools"; cp "$B/tools/"* "$T/tools/"
  printf '#!/bin/bash\nprintf "codesign %%s\\n" "$*" >> "$RV_TEST_LOG"\necho "codesign: bad option"\nexit 2\n' > "$T/tools/codesign"
  RV_TEST_TOOLS_DIR="$T/tools" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"codesign could not check, exit 2: codesign: bad option"* ]] || false
  [[ "$output" != *"MISMATCH"* ]] || false
  never_mounted
  : > "$T/log"
  printf '#!/bin/bash\nprintf "codesign %%s\\n" "$*" >> "$RV_TEST_LOG"\n[[ "${!#}" == *.app ]] && { echo "internal error"; exit 4; }\nexit 0\n' > "$T/tools/codesign"
  RV_TEST_TOOLS_DIR="$T/tools" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"codesign could not check, exit 4: internal error"* ]] || false
  [[ "$output" != *"MISMATCH"* && "$output" != *"✓"* ]] || false
  grep -q '^hdiutil detach ' "$T/log"
  no_mounts
}

@test "an Info.plist that cannot be parsed: signature verified, version could not verify (not a MISMATCH)" {
  cp "$B/garbled.dmg" "$T/dl/v0.11.11/RubisMusic-0.11.11.dmg"
  write_feed "$B/garbled.dmg"; sign_feed; rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  [[ "$output" == *"? version: could not verify"*"could not read the Info.plist"* ]] || false
  [[ "$output" != *"MISMATCH"* && "$output" != *"✓ version"* ]] || false
  grep -q '^hdiutil detach ' "$T/log"
  no_mounts
}

@test "no network: could not verify, exit 2" {
  RV_TEST_FEED_URL="https://127.0.0.1:9/appcast.xml" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"could not download the update feed"* ]] || false
  [[ "$output" != *"✓"* ]] || false
}

@test "production build: RV_TEST_* overrides are ignored and not even compiled in" {
  write_feed; sign_feed
  # Every seam points at a fixture that would verify in the test build. The production build
  # must ignore them and go to the pinned feed URL — which the sandbox denies (no network).
  run sandbox-exec -p '(version 1)(allow default)(deny network*)' "$B/rv-prod"
  [ "$status" -eq 2 ]
  [[ "$output" != *"TEST BUILD"* ]] || false
  [[ "$output" != *"✓"* ]] || false
  [[ "$output" == *"could not download the update feed from raw.githubusercontent.com"* ]] || false
  ! strings "$B/rv-prod" | grep -q 'RV_TEST_' || false
  # Nor the test build's plain-http loopback allowance (both literals are over Swift's 15-byte
  # small-string limit, so they sit in the binary's strings when compiled in).
  strings "$B/rv-test" | grep -q 'http://127\.0\.0\.1:'
  strings "$B/rv-test" | grep -q 'http://localhost:'
  ! strings "$B/rv-prod" | grep -q '127\.0\.0\.1' || false
  ! strings "$B/rv-prod" | grep -q 'localhost' || false
}

@test "hardened runtime: an injected DYLD_INSERT_LIBRARIES constructor has no effect; a helper without it is refused" {
  command -v cc >/dev/null || skip "no C compiler"
  # The constructor would end the helper with exit 0 before it checks anything.
  printf '#include <fcntl.h>\n#include <unistd.h>\n__attribute__((constructor)) static void c(void) { close(open("%s", O_CREAT|O_WRONLY, 0600)); _exit(0); }\n' \
    "$T/injected" > "$T/inject.c"
  cc -dynamiclib -o "$T/inject.dylib" "$T/inject.c"
  /usr/bin/codesign -d --verbose=4 "$B/rv-prod" 2>&1 | grep -q 'flags=0x[0-9a-f]*([a-z,-]*runtime'
  # verify-releases.sh --rubis refuses the build without the hardened runtime, without running it.
  mkdir -p "$T/s/rubis-verify"
  cp "${BATS_TEST_DIRNAME}/../verify-releases.sh" "$T/s/"
  cp "$B/rv-prod-plain" "$T/s/rubis-verify/rubis-verify"
  run bash "$T/s/verify-releases.sh" --rubis
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not verify: the helper was not built with the hardened runtime"* ]] || false
  [[ "$output" == *"codesign -f -s - -o runtime rubis-verify/rubis-verify"* ]] || false
  [[ "$output" != *"release check"* ]] || false
  # dyld ignores DYLD_* for a hardened-runtime binary only while System Integrity Protection is
  # on (CI runners have it off): without it the rest proves nothing about a user's Mac.
  [[ "$(csrutil status 2>&1)" == *enabled* ]] || skip "System Integrity Protection is off: dyld injection is not restricted on this machine"
  # sandbox-exec (SIP-protected) drops DYLD_* from its own environment: /usr/bin/env sets it again.
  # Control: the very same build before codesign -o runtime runs the constructor.
  run sandbox-exec -p '(version 1)(allow default)(deny network*)' /usr/bin/env DYLD_INSERT_LIBRARIES="$T/inject.dylib" "$B/rv-prod-plain"
  [ "$status" -eq 0 ]
  [ -f "$T/injected" ]
  rm "$T/injected"
  run sandbox-exec -p '(version 1)(allow default)(deny network*)' /usr/bin/env DYLD_INSERT_LIBRARIES="$T/inject.dylib" "$B/rv-prod"
  echo "hardened helper under DYLD_INSERT_LIBRARIES: status=$status"
  [ "$status" -eq 2 ]
  [ ! -f "$T/injected" ]
  [[ "$output" == *"could not download the update feed from raw.githubusercontent.com"* ]] || false
}

@test "real downloader over loopback http: a normal 200 verifies" {
  write_feed; sign_feed; serve
  RV_TEST_FEED_URL="http://127.0.0.1:$PORT/plain/appcast.xml" RV_TEST_DMG_BASE="http://127.0.0.1:$PORT/plain/dl/" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  [[ "$output" == *"✓ version: verified"* ]] || false
  grep -qx '/plain/appcast.xml' "$T/server.log"
  grep -qx '/plain/dl/v0.11.11/RubisMusic-0.11.11.dmg' "$T/server.log"
  no_mounts
}

@test "real downloader: a redirect to a host not on the allow-list is refused (host rule alone)" {
  write_feed; sign_feed; serve
  # http://localhost:<port> is inside the test build's plain-http loopback allowance, so only
  # the allow-list can refuse it: refused without RV_TEST_EXTRA_HOST, followed with it.
  RV_TEST_FEED_URL="http://127.0.0.1:$PORT/tohost/appcast.xml" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"could not download the update feed"*"redirect to localhost refused"* ]] || false
  ! grep -q '^/plain/' "$T/server.log" || false
  # The same for the image: a redirect off the allow-list is never followed.
  RV_TEST_FEED_URL="http://127.0.0.1:$PORT/plain/appcast.xml" RV_TEST_DMG_BASE="http://127.0.0.1:$PORT/tohost/dl/" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"could not download the disk image"*"redirect to localhost refused"* ]] || false
  ! grep -q '^/plain/dl/' "$T/server.log" || false
  never_mounted
  : > "$T/server.log"
  RV_TEST_EXTRA_HOST=localhost RV_TEST_FEED_URL="http://127.0.0.1:$PORT/tohost/appcast.xml" \
    RV_TEST_DMG_BASE="http://127.0.0.1:$PORT/tohost/dl/" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  [[ "$output" == *"✓ version: verified"* ]] || false
  grep -qx '/plain/appcast.xml' "$T/server.log"
  grep -qx '/plain/dl/v0.11.11/RubisMusic-0.11.11.dmg' "$T/server.log"
  no_mounts
}

@test "real downloader: a redirect to an allowed host over plain http, or to another scheme, is refused (scheme rule alone)" {
  write_feed; sign_feed; serve
  # 127.0.0.2 is on the list but outside the loopback allowance: refused by the scheme rule
  # before any connection (nothing listens there, so following it would be a connection error).
  RV_TEST_EXTRA_HOST=127.0.0.2 RV_TEST_FEED_URL="http://127.0.0.1:$PORT/toaddr/appcast.xml" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"redirect to 127.0.0.2 refused (only HTTPS to 127.0.0.1, 127.0.0.2)"* ]] || false
  RV_TEST_EXTRA_HOST=127.0.0.2 RV_TEST_FEED_URL="http://127.0.0.1:$PORT/plain/appcast.xml" \
    RV_TEST_DMG_BASE="http://127.0.0.1:$PORT/toaddr/dl/" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"could not download the disk image: redirect to 127.0.0.2 refused"* ]] || false
  never_mounted
  # A redirect to another scheme (file:) is refused too.
  RV_TEST_FEED_URL="http://127.0.0.1:$PORT/toscheme/appcast.xml" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"could not download the update feed"* ]] || false
  [[ "$output" != *"✓"* ]] || false
}

@test "real downloader: more than 5 redirects is could not verify; 5 are followed" {
  write_feed; sign_feed; serve
  RV_TEST_FEED_URL="http://127.0.0.1:$PORT/redir/6/appcast.xml" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"could not download the update feed"*"refused"* ]] || false
  ! grep -q '^/plain/' "$T/server.log" || false
  RV_TEST_FEED_URL="http://127.0.0.1:$PORT/redir/5/appcast.xml" RV_TEST_DMG_BASE="http://127.0.0.1:$PORT/plain/dl/" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  no_mounts
}

@test "real downloader: HTTP 404 is could not verify" {
  write_feed; sign_feed; serve
  RV_TEST_FEED_URL="http://127.0.0.1:$PORT/404/appcast.xml" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"could not download the update feed"*"HTTP 404"* ]] || false
  RV_TEST_FEED_URL="http://127.0.0.1:$PORT/plain/appcast.xml" RV_TEST_DMG_BASE="http://127.0.0.1:$PORT/404/dl/" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"could not download the disk image: HTTP 404"* ]] || false
  [[ "$output" != *"MISMATCH"* ]] || false
  never_mounted
}

@test "real downloader: Content-Length above the signed length, or a longer body without one, is a length mismatch" {
  write_feed; sign_feed; serve
  export RV_TEST_FEED_URL="http://127.0.0.1:$PORT/plain/appcast.xml"
  RV_TEST_DMG_BASE="http://127.0.0.1:$PORT/biglen/dl/" rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"sends or announces more than"*"the signed feed says"* ]] || false
  RV_TEST_DMG_BASE="http://127.0.0.1:$PORT/nolen/dl/" rv
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ signature: MISMATCH"*"sends or announces more than"*"the signed feed says"* ]] || false
  never_mounted
}

@test "the work directory ignores TMPDIR and must be private to this user" {
  write_feed; sign_feed
  mkdir -m 777 "$T/hostile"
  TMPDIR="$T/hostile/" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  local mnt; mnt="$(sed -n 's/^hdiutil attach .* -mountpoint \(.*\/mnt\) .*\.dmg$/\1/p' "$T/log")"
  [[ "$mnt" == "$(getconf DARWIN_USER_TEMP_DIR)"rubis-verify.*/mnt ]] || false
  [[ "$mnt" != "$T/hostile"* ]] || false
  no_mounts
  # A parent directory others can write to is refused (test-only override of the confstr path).
  : > "$T/log"
  RV_TEST_WORK_PARENT="$T/hostile" rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"? signature: could not verify"*"not a directory owned by this user and not writable by others"* ]] || false
  never_mounted
  [ -z "$(ls -A "$T/hostile")" ]
}

@test "verify-releases.sh --rubis: helper at the fixed path only; missing helper is 'could not verify'" {
  mkdir -p "$T/s" "$T/path"
  cp "${BATS_TEST_DIRNAME}/../verify-releases.sh" "$T/s/"
  printf '#!/bin/sh\necho FAKE-FROM-PATH; exit 0\n' > "$T/path/rubis-verify"; chmod +x "$T/path/rubis-verify"
  PATH="$T/path:$PATH" run bash "$T/s/verify-releases.sh" --rubis
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not verify: helper missing"* ]] || false
  [[ "$output" != *"FAKE-FROM-PATH"* ]] || false
  mkdir "$T/s/rubis-verify"; cp "$B/rv-test" "$T/s/rubis-verify/rubis-verify"
  codesign -f -s - -o runtime "$T/s/rubis-verify/rubis-verify" 2>/dev/null
  write_feed; sign_feed
  run bash "$T/s/verify-releases.sh" --rubis
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ version: verified"* ]] || false
}

@test "verify-releases.sh --rubis: a helper codesign cannot describe is refused, even if its path looks like runtime flags" {
  # The old check ignored codesign's exit status and matched flags=…(runtime) anywhere in its
  # output — including the path that codesign echoes in its error message.
  local d="$T/flags=0x10000(runtime)"
  mkdir -p "$d/rubis-verify"
  cp "${BATS_TEST_DIRNAME}/../verify-releases.sh" "$d/"
  printf '#!/bin/sh\necho UNSIGNED-HELPER-RAN; exit 0\n' > "$d/rubis-verify/rubis-verify"; chmod +x "$d/rubis-verify/rubis-verify"
  ! /usr/bin/codesign -d --verbose=4 "$d/rubis-verify/rubis-verify" 2>/dev/null || false
  run bash "$d/verify-releases.sh" --rubis
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not verify: the helper was not built with the hardened runtime"* ]] || false
  [[ "$output" != *"UNSIGNED-HELPER-RAN"* ]] || false
}

@test "speaks Russian when asked (PT_LANG=ru)" {
  write_feed; sign_feed
  PT_LANG=ru rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ подпись: проверено"* ]] || false
  [[ "$output" == *"? свежесть: не удалось проверить"* ]] || false
  [[ "$output" == *"Подтверждено: подпись, версия. Не подтверждено: свежесть."* ]] || false
}

@test "cross-check with the real Sparkle 2.9.6 sign_update (throwaway key file only)" {
  local su="" found="" f
  # The DerivedData folder name differs per machine and per checkout: glob, take the pinned binary.
  for f in "$HOME"/Library/Developer/Xcode/DerivedData/Escapement-*/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update; do
    [[ -x "$f" ]] || continue
    found=1
    [[ "$(shasum -a 256 "$f" | cut -d' ' -f1)" == bfb52400c3da18bb4c251ac4818c2c2e1e31c2e649a45b31c11109b6e57b34ad ]] && { su="$f"; break; }
  done
  [[ -n "$found" ]] || skip "Sparkle sign_update not on this machine"
  [[ -n "$su" ]] || skip "sign_update is not the pinned Sparkle 2.9.6 binary"
  # Always -f <throwaway key file>: sign_update then never touches the keychain.
  write_feed; "$su" -f "$B/key" "$T/appcast.xml"
  grep -q 'sparkle-sign-warning' "$T/appcast.xml"
  rv
  [ "$status" -eq 2 ]
  [[ "$output" == *"✓ signature: verified"* ]] || false
  [[ "$output" == *"✓ version: verified"* ]] || false
  # And the other way round: Sparkle accepts what the fixture signer produced.
  write_feed; sign_feed
  "$su" --verify -f "$B/key" "$T/appcast.xml"
  run "$su" --verify -f "$B/other" "$T/appcast.xml"
  [ "$status" -ne 0 ]
}
