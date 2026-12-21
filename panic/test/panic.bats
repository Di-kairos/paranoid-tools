# Tests for panic (pack 1: scaffold — vendoring + skeleton + dispatcher).
setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../panic"
}

@test "version prints semver" {
  run bash "$SCRIPT" version
  [ "$status" -eq 0 ]
  [[ "$output" == *"panic"* ]]
  [[ "$output" =~ [0-9]+\.[0-9]+\.[0-9]+ ]]
}

@test "no args prints usage and exits non-zero" {
  run bash "$SCRIPT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Usage:"* ]]
}

@test "help prints usage and exits zero" {
  run bash "$SCRIPT" help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
}

@test "unknown command exits non-zero" {
  run bash "$SCRIPT" bogus
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unknown command"* ]]
}

@test "--version flag prints version" {
  run bash "$SCRIPT" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"panic"* ]]
}

@test "-v flag prints version" {
  run bash "$SCRIPT" -v
  [ "$status" -eq 0 ]
  [[ "$output" == *"panic"* ]]
}

@test "--help flag prints usage" {
  run bash "$SCRIPT" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
}

@test "-h flag prints usage" {
  run bash "$SCRIPT" -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
}

@test "vendored common is present and provides primitives" {
  run bash -c "source '$SCRIPT' 2>/dev/null; type info >/dev/null && type confirm >/dev/null && type require_macos >/dev/null && echo OK"
  [[ "$output" == *"OK"* ]]
}

@test "sourcing the script does not run the dispatcher" {
  run bash -c "source '$SCRIPT'; echo SOURCED_OK"
  [ "$status" -eq 0 ]
  [[ "$output" == *"SOURCED_OK"* ]]
  [[ "$output" != *"Usage:"* ]]
}

@test "vendor --check passes (no drift)" {
  run bash "${BATS_TEST_DIRNAME}/../tools/vendor-common.sh" --check
  [ "$status" -eq 0 ]
  [[ "$output" == *"синхронен"* ]] || [[ "$output" == *"sync"* ]]
}

# The `now` core is tested in now.bats WITH STUBS — without them `panic now` would run
# a real panic (detach images + lock) on the host. Here only scaffold/dispatcher.

@test "vendor --check detects drift in the vendored block" {
  work="$(mktemp -d)"; mkdir -p "$work/tools"
  cp "${BATS_TEST_DIRNAME}/../panic" "$work/panic"
  cp "${BATS_TEST_DIRNAME}/../tools/vendor-common.sh" "$work/tools/"
  # Mutate a line INSIDE the vendored block → --check must catch the drift (exit 1).
  # Portable (no sed -i: BSD/GNU diverge): sed into a file → mv.
  sed 's/_ST_COMMON_LOADED=1/_ST_COMMON_LOADED=999/' "$work/panic" > "$work/panic.mut"
  mv "$work/panic.mut" "$work/panic"
  run bash "$work/tools/vendor-common.sh" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"ДРЕЙФ"* ]] || [[ "$output" == *"drift"* ]]
  rm -rf "$work"
}

@test "a locale without its own strings falls back to en, not to key names" {
  # zz has no strings in any tool, so only the en fallback can produce the usage text.
  run env ST_LOCALE=zz bash "$SCRIPT" --help
  [[ "$output" == *"Usage"* ]]
  [[ "$output" != "usage" ]]
}

@test "every en string has a ru and a uk twin" {
  local body en lang missing=""
  body="$(awk '/^t\(\) \{/{on=1;next} on&&/^}/{exit} on' "$SCRIPT" | grep -vE '^[[:space:]]*#' | sed 's/;;[[:space:]]*#.*$/;;/')"
  en="$(grep -oE '\ben:[a-z0-9_]+\)' <<<"$body" | sed 's/^en://' | sort -u)"
  [ -n "$en" ]
  for lang in ru uk; do
    missing+="$(comm -23 <(echo "$en") <(grep -oE "\\b$lang:[a-z0-9_]+\\)" <<<"$body" | sed "s/^$lang://" | sort -u) | sed "s/^/$lang:/")"
  done
  [ -z "$missing" ] || { echo "missing: $missing"; false; }
}

@test "usage and messages in Ukrainian: ST_LANG=uk and system LANG=uk_UA" {
  run env -u ST_LOCALE ST_LANG=uk bash "$SCRIPT" --help
  [[ "$output" == *"Сховати й заблокувати"* ]] || false
  run env -u ST_LANG -u ST_LOCALE -u LC_ALL LANG=uk_UA.UTF-8 bash "$SCRIPT" bogus
  [ "$status" -ne 0 ]
  [[ "$output" == *"Невідома команда: bogus"* ]] || false
}
