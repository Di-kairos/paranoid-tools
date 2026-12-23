# Tests for install.sh — the ecosystem installer.
# Network/releases are left aside: only the localization and its invariants are checked.
# The point: security-critical installer errors (signature failure, missing
# verifier) must be readable by whoever installs. install.sh used to speak
# Russian only, i.e. for an EN user the refusal came with no explanation.

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../install.sh"
  TMP="$(mktemp -d)"
  BINS="$(_make_fakebin)"
}

# A minimal fakebin with a fake `uname=Darwin`: install.sh rejects non-macOS on its very
# first line, and CI runs the tests on ubuntu — without the fake every run would die with exit 1.
_make_fakebin() {
  local bins="${TMP}/fakebin" b p
  mkdir -p "$bins"
  # uname is deliberately NOT in the list: a symlink to the system binary would make
  # writing the fake follow the link into /usr/bin/uname (permission denied on CI).
  for b in bash sh env curl shasum mktemp dirname install chmod rm mkdir cat sed grep awk head; do
    p="$(command -v "$b" 2>/dev/null)" || continue
    ln -sf "$p" "${bins}/${b}" 2>/dev/null || true
  done
  printf '#!/usr/bin/env bash\necho Darwin\n' > "${bins}/uname"
  chmod +x "${bins}/uname"
  printf '%s' "$bins"
}

teardown() { rm -rf "$TMP"; }

@test "the installer speaks English by default" {
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bin" \
    bash "$SCRIPT" --uninstall
  [ "$status" -eq 0 ]
  [[ "$output" == *"Removing Paranoid Tools"* ]]
  [[ "$output" != *"Удаляю"* ]]
}

@test "PT_LANG=ru switches to Russian" {
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bin" PT_LANG=ru \
    bash "$SCRIPT" --uninstall
  [ "$status" -eq 0 ]
  [[ "$output" == *"Удаляю Paranoid Tools"* ]]
}

@test "ST_LANG=ru works too (shared across the ecosystem)" {
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bin" ST_LANG=ru \
    bash "$SCRIPT" --uninstall
  [ "$status" -eq 0 ]
  [[ "$output" == *"Удаляю Paranoid Tools"* ]]
}

@test "PT_LANG=uk switches to Ukrainian" {
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bin" PT_LANG=uk \
    bash "$SCRIPT" --uninstall
  [ "$status" -eq 0 ]
  [[ "$output" == *"Видаляю Paranoid Tools"* ]] || false
  [[ "$output" != *"Удаляю"* ]] || false
}

@test "a Ukrainian system locale selects Ukrainian without PT_LANG or ST_LANG" {
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bin" LANG=uk_UA.UTF-8 \
    bash "$SCRIPT" --uninstall
  [ "$status" -eq 0 ]
  [[ "$output" == *"Видаляю Paranoid Tools"* ]] || false
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bin" ST_LANG=uk LANG=en_US.UTF-8 \
    bash "$SCRIPT" --uninstall
  [ "$status" -eq 0 ]
  [[ "$output" == *"Видаляю Paranoid Tools"* ]] || false
}

@test "PT_LANG wins over ST_LANG" {
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bin" ST_LANG=ru PT_LANG=en \
    bash "$SCRIPT" --uninstall
  [ "$status" -eq 0 ]
  [[ "$output" == *"Removing Paranoid Tools"* ]]
}

@test "an unrecognised system locale falls back to English" {
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bin" LANG=de_DE.UTF-8 \
    bash "$SCRIPT" --uninstall
  [ "$status" -eq 0 ]
  [[ "$output" == *"Removing Paranoid Tools"* ]]
}

@test "every key exists in both locales" {
  en="$(grep -oE '^\s+en:[a-z_]+\)' "$SCRIPT" | sed 's/.*en://; s/)//' | sort)"
  ru="$(grep -oE '^\s+ru:[a-z_]+\)' "$SCRIPT" | sed 's/.*ru://; s/)//' | sort)"
  [ -n "$en" ]
  [ "$en" == "$ru" ]
}

@test "every en string has a ru and a uk twin" {
  local body en lang missing=""
  body="$(awk '/^t\(\) \{/{on=1;next} on&&/^}/{exit} on' "$SCRIPT" | grep -vE '^[[:space:]]*#')"
  en="$(grep -oE '\ben:[a-z0-9_]+\)' <<<"$body" | sed 's/^en://' | sort -u)"
  [ -n "$en" ]
  for lang in ru uk; do
    missing+="$(comm -23 <(echo "$en") <(grep -oE "\\b$lang:[a-z0-9_]+\\)" <<<"$body" | sed "s/^$lang://" | sort -u) | sed "s/^/$lang:/")"
  done
  [ -z "$missing" ] || { echo "missing: $missing"; false; }
}

@test "no t() branch calls itself" {
  ! grep -qE '^\s+(en|ru|uk):([a-z_]+)\)\s+t \2\b' "$SCRIPT"
}

@test "no Russian literals left outside the t() table" {
  # Everything printed to the user must go through t(); the body of t() is skipped.
  # Catch both double and single quotes: otherwise a single-quoted Russian printf would slip through.
  # [А-Яа-я] depends on the locale: under LC_ALL=C it turns into a byte range that also
  # matches bytes of "—" or "…" (a false failure). Cyrillic in UTF-8 always starts with
  # byte D0 or D1 — match those bytes in the C locale, the same on every machine.
  body="$(awk '/^t\(\) \{/,/^\}/ {next} {print}' "$SCRIPT")"
  ! printf '%s' "$body" | LC_ALL=C grep -qE "(echo|printf) [\"'][^\"']*"$'(\xd0|\xd1)'
}

@test "every t() branch ends its line (a missing newline glues the next output on)" {
  # printf without \n would glue the message to the following output — that is how the
  # English diagnostics about a failing child installer already lost their formatting once.
  ! grep -E "^\s+(en|ru|uk):[a-z_]+\)\s+printf" "$SCRIPT" | grep -vq '\\n'
}

@test "security-critical messages are non-empty in both locales" {
  # Take ONLY the t() function — sourcing would run the whole install.
  fn="$(sed -n '/^t() {/,/^}/p' "$SCRIPT")"
  for loc in en ru uk; do
    for key in sig_bad sig_missing no_verifier no_verifier_warn sum_mismatch tool_fail dl_fail; do
      out="$(LOCALE="$loc" bash -c "$fn"$'\n'"LOCALE=$loc; t $key seedsplit https://example/x")"
      [ -n "$out" ]
      # the key must not leak into the output instead of the text (fallback branch)
      [ "$out" != "$key" ]
    done
  done
}

@test "security-critical failures still go to stderr" {
  for key in sig_bad sig_missing no_verifier no_verifier_warn sum_mismatch tool_fail dl_fail; do
    grep -qE "^\s*t $key .*>&2" "$SCRIPT"
  done
}

@test "PT_DEV=1 prints the unverified-worktree banner and copies the local file" {
  # Fake tool source in the layout install.sh expects: $ROOT/<tool>/<tool>.
  root="$TMP/repo"; mkdir -p "$root/securetrash"
  cp "$SCRIPT" "$root/install.sh"
  printf '#!/usr/bin/env bash\necho launcher\n' > "$root/paranoid"
  printf '#!/usr/bin/env bash\necho fake\n' > "$root/securetrash/securetrash"
  # curl stub that always fails: the other four tools must fail fast offline.
  # (rm first: the fakebin entry is a symlink to the system curl — writing
  # through it would chase the link into /usr/bin.)
  rm -f "$BINS/curl"
  printf '#!/usr/bin/env bash\nexit 22\n' > "$BINS/curl"; chmod +x "$BINS/curl"
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bin" \
    PT_DEV=1 PT_ALLOW_PARTIAL=1 bash "$root/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"UNVERIFIED WORKTREE INSTALL"* ]]
  [[ "$output" == *"from the working copy"* ]]
  [ -x "$TMP/bin/securetrash" ]
}

@test "without PT_DEV a local tool file is ignored in favor of the signed path" {
  root="$TMP/repo2"; mkdir -p "$root/securetrash"
  cp "$SCRIPT" "$root/install.sh"
  printf '#!/usr/bin/env bash\necho launcher\n' > "$root/paranoid"
  printf '#!/usr/bin/env bash\necho fake\n' > "$root/securetrash/securetrash"
  rm -f "$BINS/curl"
  printf '#!/usr/bin/env bash\nexit 22\n' > "$BINS/curl"; chmod +x "$BINS/curl"
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bin2" \
    PT_ALLOW_PARTIAL=1 bash "$root/install.sh"
  # The local copy must NOT be installed; the network path fails (stub curl),
  # so securetrash is simply absent — that is the honest outcome.
  [[ "$output" != *"from the working copy"* ]]
  [[ "$output" != *"UNVERIFIED WORKTREE INSTALL"* ]]
  [ ! -e "$TMP/bin2/securetrash" ]
}

@test "a source that is not a git clone is called out at install time" {
  # s55 in the VM: a plain copy records as the update source just as a clone does, and then
  # every Update reinstalls the same files while reporting success. Said once, here.
  root="$TMP/copy"; mkdir -p "$root/securetrash"
  cp "$SCRIPT" "$root/install.sh"
  printf '#!/usr/bin/env bash\necho launcher\n' > "$root/paranoid"
  rm -f "$BINS/curl"
  printf '#!/usr/bin/env bash\nexit 22\n' > "$BINS/curl"; chmod +x "$BINS/curl"
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bin3" \
    PT_ALLOW_PARTIAL=1 bash "$root/install.sh"
  [[ "$output" == *"is not a git clone"* ]]
  [[ "$output" == *"$root"* ]]
  # The path was still recorded: the notice is about what Update can bring, not a refusal.
  # Matched by suffix: install.sh records the resolved path (/private/var/... on macOS).
  [[ "$(cat "$TMP/.local/share/paranoid-tools/source")" == */copy ]]
}

@test "a real clone gets no such notice" {
  root="$TMP/clone"; mkdir -p "$root/securetrash"
  cp "$SCRIPT" "$root/install.sh"
  printf '#!/usr/bin/env bash\necho launcher\n' > "$root/paranoid"
  git -C "$root" init -q
  rm -f "$BINS/curl"
  printf '#!/usr/bin/env bash\nexit 22\n' > "$BINS/curl"; chmod +x "$BINS/curl"
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bin4" \
    PT_ALLOW_PARTIAL=1 bash "$root/install.sh"
  [[ "$output" != *"is not a git clone"* ]]
}

@test "a missing PATH entry is added to the shell profile once, not just printed" {
  # s62: README says "open a new terminal and run paranoid", but on a clean Mac ~/.local/bin
  # is not on PATH and the installer only printed the export line: command not found.
  root="$TMP/pathrepo"; mkdir -p "$root/securetrash"
  cp "$SCRIPT" "$root/install.sh"
  printf '#!/usr/bin/env bash\necho launcher\n' > "$root/paranoid"
  rm -f "$BINS/curl"
  printf '#!/usr/bin/env bash\nexit 22\n' > "$BINS/curl"; chmod +x "$BINS/curl"
  for i in 1 2; do
    run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" SHELL=/bin/zsh PT_DEST="$TMP/binp" \
      PT_ALLOW_PARTIAL=1 bash "$root/install.sh"
  done
  [ "$(grep -c "$TMP/binp" "$TMP/.zshrc")" -eq 1 ]
  [[ "$output" == *".zshrc"* ]] || false
}

# A release served from disk by a curl stub; the copied installer trusts a throwaway key.
# $1 = signed|unsigned (unsigned: no SHA256SUMS.sig, the ALLOW_UNSIGNED_LEGACY=1 path).
_release_repo() {
  root="$TMP/rel-$1"; rel="$TMP/assets-$1"; mkdir -p "$root" "$rel"
  printf '#!/usr/bin/env bash\necho launcher\n' > "$root/paranoid"
  printf '#!/usr/bin/env bash\ntouch "%s"\nexit 0\n' "$TMP/nested-ran-$1" > "$rel/install.sh"
  rm -f "$TMP/nested-ran-$1"
  ( cd "$rel" && shasum -a 256 install.sh > SHA256SUMS )
  ssh-keygen -q -t ed25519 -N '' -C releases@paranoid-tools -f "$TMP/k-$1" </dev/null
  [[ "$1" == signed ]] && ssh-keygen -Y sign -f "$TMP/k-$1" -n file "$rel/SHA256SUMS" >/dev/null 2>&1 </dev/null
  sed "s|^RELEASE_SIGNING_PUBKEY=.*|RELEASE_SIGNING_PUBKEY=\"$(cut -d' ' -f1,2 "$TMP/k-$1.pub")\"|" "$SCRIPT" > "$root/install.sh"
  rm -f "$BINS/curl"
  cat > "$BINS/curl" <<STUB
#!/usr/bin/env bash
out=""; url=""; prev=""
for a in "\$@"; do [[ "\$prev" == -o ]] && out="\$a"; [[ "\$a" == https://* ]] && url="\$a"; prev="\$a"; done
f="$rel/\${url##*/}"; [[ -f "\$f" ]] || exit 22
cp "\$f" "\$out"
STUB
  chmod +x "$BINS/curl"
}

@test "without ALLOW_UNSIGNED_LEGACY a signed release says 'from the signed release'" {
  _release_repo signed
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bins" bash "$root/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"securetrash → $TMP/bins/securetrash (from the signed release)"* ]] || false
  [[ "$output" != *"ALLOW_UNSIGNED_LEGACY=1:"* ]] || false
  [ -e "$TMP/nested-ran-signed" ]
}

# Under the override the nested tool installer may skip the signature on its own (its warning
# goes to an error log), so the umbrella never says "signed" then — even when it checked the
# manifest itself (external audit and its review, 2026-12-23).
@test "ALLOW_UNSIGNED_LEGACY=1 never claims 'from the signed release', signed release or not" {
  _release_repo signed
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/bins" ALLOW_UNSIGNED_LEGACY=1 \
    bash "$root/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"securetrash → $TMP/bins/securetrash (ALLOW_UNSIGNED_LEGACY=1: signature not enforced — only the checksum is guaranteed)"* ]] || false
  [[ "$output" != *"signed release"* ]] || false
  _release_repo unsigned
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/binu" ALLOW_UNSIGNED_LEGACY=1 \
    bash "$root/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"securetrash → $TMP/binu/securetrash (ALLOW_UNSIGNED_LEGACY=1: signature not enforced — only the checksum is guaranteed)"* ]] || false
  [[ "$output" != *"signed release"* ]] || false
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/binu" ALLOW_UNSIGNED_LEGACY=1 \
    PT_LANG=ru bash "$root/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"(ALLOW_UNSIGNED_LEGACY=1: подпись не обязательна — гарантирована только контрольная сумма)"* ]] || false
  [[ "$output" != *"подписанного релиза"* ]] || false
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/binu" ALLOW_UNSIGNED_LEGACY=1 \
    PT_LANG=uk bash "$root/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"(ALLOW_UNSIGNED_LEGACY=1: підпис не обов'язковий — гарантовано лише контрольну суму)"* ]] || false
  [[ "$output" != *"підписаного релізу"* ]] || false
}

@test "without ALLOW_UNSIGNED_LEGACY an unsigned release is refused, as before" {
  _release_repo unsigned
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/binr" PT_ALLOW_PARTIAL=1 \
    bash "$root/install.sh"
  [[ "$output" == *"no release signature available"* ]] || false
  [[ "$output" != *"ALLOW_UNSIGNED_LEGACY=1:"* && "$output" != *"from the signed release"* ]] || false
  [ ! -e "$TMP/nested-ran-unsigned" ]   # refused before the tool's own installer ran
  run env -i PATH="$BINS:/usr/bin:/bin" HOME="$TMP" PT_DEST="$TMP/binr" bash "$root/install.sh"
  [ "$status" -ne 0 ]
  [ ! -e "$TMP/nested-ran-unsigned" ]
}
