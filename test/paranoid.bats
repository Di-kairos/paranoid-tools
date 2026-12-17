# Tests for paranoid — the interactive ecosystem launcher (pure Bash).
# Technique: the five ecosystem CLIs + fdesetup are replaced by stubs in $STUBS on PATH;
# each stub appends "<name> $@" to $LOG. That is how a test verifies which tool was
# called and with which arguments. A missing tool = simply don't create its stub.
# The interactive loop is driven by feeding menu items into stdin (each action
# pauses in _pause — hence the extra empty line — before returning to the menu; the
# final '0' exits).

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../paranoid"
  TMP="$(mktemp -d)"
  STUBS="$TMP/bin"
  LOG="$TMP/calls.log"
  mkdir -p "$STUBS"
  : >"$LOG"

  # Base utilities (coreutils + bash itself) the script relies on.
  # PATH = stubs only + the system paths with those utilities, so that the REAL
  # securetrash/panic/… (if installed) cannot intercept the call.
  _ESSENTIAL_PATH="/usr/bin:/bin:/usr/sbin:/sbin"

  # The five ecosystem CLIs + fdesetup. All five are installed by default; individual
  # tests delete the relevant stub to model "not installed".
  for t in securetrash vaultwatch panic seedsplit ghostdraft fdesetup; do
    _make_stub "$t"
  done

  # The mount table is under test control: "vault open" = the volume appears in `mount`
  # output, not "the directory exists" (see _volume_mounted in the launcher).
  # The root entry is always there — empty `mount` output would mean "could not read it".
  MOUNTS="$TMP/mounts"
  printf '/dev/disk1s5 on / (apfs, local, read-only, journaled)\n' >"$MOUNTS"
  cat >"$STUBS/mount" <<EOF
#!/usr/bin/env bash
cat "$MOUNTS"
EOF
  chmod +x "$STUBS/mount"

  unset ST_LANG ST_LOCALE
  export ST_LOCALE=en   # deterministic chrome by default (en)
}

# Declare a volume as mounted for the `mount` stub.
_mark_mounted() {
  printf '/dev/disk9s1 on %s (apfs, local, nodev, nosuid, journaled, nobrowse)\n' "$1" >>"$MOUNTS"
}

# Break reading the mount table (mount returns a non-zero code).
_break_mount() {
  printf '#!/usr/bin/env bash\nexit 1\n' >"$STUBS/mount"
  chmod +x "$STUBS/mount"
}

teardown() { rm -rf "$TMP"; }

# Create an executable stub that appends "<name> $@" to $LOG.
# Special cases: vaultwatch status → idle (no "session:"), fdesetup status → On.
_make_stub() {
  local name="$1"
  cat >"$STUBS/$name" <<EOF
#!/usr/bin/env bash
printf '$name %s\n' "\$*" >>"$LOG"
case "\${1:-}" in version|--version|-v) echo "$name \${STUB_VER:-0.0.1}"; exit 0 ;; esac
case "$name:\${1:-}" in
  fdesetup:status) echo "FileVault is On." ;;
  vaultwatch:status) : ;;  # empty → _status_vaultwatch = idle
esac
exit 0
EOF
  chmod +x "$STUBS/$name"
}

# A UTF-8 locale that exists on this machine, or empty if there is none. `env -i` wipes the
# locale, so every test below runs in C unless it asks otherwise — which hid a crash that only
# happens in UTF-8 (bash 3.2 swallowing the byte after a variable) from the whole suite.
utf8_locale() {
  local l
  for l in C.UTF-8 en_US.UTF-8 en_US.utf8; do
    if locale -a 2>/dev/null | grep -qix "${l//-/}\|$l"; then printf '%s' "$l"; return; fi
  done
  # macOS lists en_US.UTF-8; bash also accepts C.UTF-8 there. Fall back rather than skip.
  printf '%s' "en_US.UTF-8"
}

# Run the launcher with the substituted PATH and the given stdin.
# Usage: run_paranoid "<stdin>" [extra env assignments...]
# LC_ALL is passed through when the caller sets it (default C, as before).
run_paranoid() {
  local input="$1"; shift
  # PARANOID_UPDATE_CHECK=0 by default: the first-run consent question would otherwise eat the
  # first line of every scripted menu run (and read the real ~/.cache answer). Tests of the
  # question pass PARANOID_UPDATE_CHECK= (empty) together with their own HOME.
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$HOME" \
    LC_ALL="${LC_ALL:-C}" ST_LOCALE="${ST_LOCALE:-en}" PARANOID_UPDATE_CHECK=0 "$@" \
    bash -c "printf '%s' \"\$0\" | bash '$SCRIPT'" "$input"
}

# --- subcommands (do not start the loop) ---

@test "version prints 'paranoid 0.1.0'" {
  run env PATH="$STUBS:$_ESSENTIAL_PATH" bash "$SCRIPT" version
  [ "$status" -eq 0 ]
  [[ "$output" == *"paranoid 0.1.0"* ]]
}

@test "help prints usage and exits zero" {
  run env PATH="$STUBS:$_ESSENTIAL_PATH" bash "$SCRIPT" help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
  [[ "$output" == *"interactive"* ]]
}

@test "unknown arg exits 1 with usage on stderr" {
  # Capture ONLY stderr (the usage + the error message go to stderr):
  # stdout is silenced, stderr → file.
  run env PATH="$STUBS:$_ESSENTIAL_PATH" bash -c "bash '$SCRIPT' bogus 2>'$TMP/err' >/dev/null"
  [ "$status" -eq 1 ]
  grep -q "Usage:" "$TMP/err"
  grep -q "Unknown command" "$TMP/err"
}

@test "sourcing the script does not launch the loop" {
  run env PATH="$STUBS:$_ESSENTIAL_PATH" bash -c "source '$SCRIPT'; echo SOURCED_OK"
  [ "$status" -eq 0 ]
  [[ "$output" == *"SOURCED_OK"* ]]
  [[ "$output" != *"Choose"* ]]
}

# --- status (item 1) ---

@test "status runs 'securetrash check' and 'vaultwatch status'" {
  run_paranoid $'1\n\n0\n'
  [ "$status" -eq 0 ]
  grep -qx "securetrash check" "$LOG"
  grep -qx "vaultwatch status" "$LOG"
}

# --- panic (item 2) ---

@test "panic dispatches 'panic now --hard' instantly (no confirm)" {
  run_paranoid $'2\n\n0\n'
  [ "$status" -eq 0 ]
  grep -qx "panic now --hard" "$LOG"
}

@test "panic asks for NO confirmation (speed is the point)" {
  run_paranoid $'2\n\n0\n'
  [ "$status" -eq 0 ]
  [[ "$output" != *"Run panic now"* ]]
  [[ "$output" != *"type yes"* ]]
  [[ "$output" != *"--hard)?"* ]]
}

@test "panic item greys out when panic is not installed" {
  rm -f "$STUBS/panic"
  run_paranoid $'0\n'
  [ "$status" -eq 0 ]
  [[ "$output" == *"PANIC NOW"*"(not installed)"* ]]
}

@test "panic absent: choosing it shows hint, runs nothing, no confirm" {
  rm -f "$STUBS/panic"
  run_paranoid $'2\n\n0\n'
  [ "$status" -eq 0 ]
  ! grep -q "^panic " "$LOG"
  [[ "$output" == *"github.com/Di-kairos/paranoid-tools"* ]]
}

# --- vault: submenu (item 3 → ...) ---

@test "vault submenu: no container -> dispatches 'securetrash vault create --open'" {
  # input after '1': empty size (default) + empty pause
  run_paranoid $'3\n1\n\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/nope" ST_VAULT_PATH="$TMP/no-container-$RANDOM"
  [ "$status" -eq 0 ]
  grep -qx "securetrash vault create --open" "$LOG"
  ! grep -q "vault open" "$LOG"
  ! grep -q "vault close" "$LOG"
}

@test "vault create passes a chosen size cap to securetrash" {
  run_paranoid $'3\n1\n5g\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/nope" ST_VAULT_PATH="$TMP/no-container-$RANDOM"
  [ "$status" -eq 0 ]
  grep -qx "securetrash vault create 5g --open" "$LOG"
}

@test "vault create with an invalid size cancels (no create dispatched)" {
  run_paranoid $'3\n1\nbig\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/nope" ST_VAULT_PATH="$TMP/no-container-$RANDOM"
  [ "$status" -eq 0 ]
  ! grep -q "vault create" "$LOG"
  [[ "$output" == *"Invalid size"* ]]
}

@test "vault submenu: closed -> dispatches 'securetrash vault open'" {
  touch "$TMP/container.sparsebundle"
  run_paranoid $'3\n1\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/nope" ST_VAULT_PATH="$TMP/container.sparsebundle"
  [ "$status" -eq 0 ]
  grep -qx "securetrash vault open" "$LOG"
  ! grep -q "vault close" "$LOG"
  ! grep -q "vault create" "$LOG"
}

@test "vault submenu: open -> dispatches 'securetrash vault close'" {
  mkdir -p "$TMP/vault"; _mark_mounted "$TMP/vault"
  run_paranoid $'3\n1\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/vault"
  [ "$status" -eq 0 ]
  grep -qx "securetrash vault close" "$LOG"
  ! grep -q "vault open" "$LOG"
  ! grep -q "vault create" "$LOG"
}

# --- vault: delete (submenu 3 → 2): 1 = new vault (reset), 2 = for good (destroy), else cancel ---

@test "vault delete '1' (a new vault) dispatches 'securetrash vault reset'" {
  touch "$TMP/container.sparsebundle"
  # after '2': pick 1 + empty size (default) + empty pause
  run_paranoid $'3\n2\n1\n\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/nope" ST_VAULT_PATH="$TMP/container.sparsebundle"
  [ "$status" -eq 0 ]
  grep -qx "securetrash vault reset" "$LOG"
  ! grep -q "vault destroy" "$LOG"
}

@test "vault delete '2' (for good) dispatches 'securetrash vault destroy'" {
  touch "$TMP/container.sparsebundle"
  run_paranoid $'3\n2\n2\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/nope" ST_VAULT_PATH="$TMP/container.sparsebundle"
  [ "$status" -eq 0 ]
  grep -qx "securetrash vault destroy" "$LOG"
  ! grep -q "vault reset" "$LOG"
}

# A live user read "n" on the old [Y/n] as "cancel" and it deleted for good: anything that is
# not an explicit 1 or 2 — Enter, 0, n — must delete nothing.
@test "vault delete cancels on Enter, 0 or n" {
  touch "$TMP/container.sparsebundle"
  for ans in '' 0 n; do
    run_paranoid "3"$'\n'"2"$'\n'"$ans"$'\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/nope" ST_VAULT_PATH="$TMP/container.sparsebundle"
    [ "$status" -eq 0 ] || return 1
  done
  ! grep -q "vault reset" "$LOG"
  ! grep -q "vault destroy" "$LOG"
}

@test "vault delete names all three outcomes" {
  touch "$TMP/container.sparsebundle"
  run_paranoid $'3\n2\n0\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/nope" ST_VAULT_PATH="$TMP/container.sparsebundle"
  [ "$status" -eq 0 ]
  [[ "$output" == *"1) A new empty vault"* ]] || return 1
  [[ "$output" == *"2) Nothing — delete the vault for good"* ]] || return 1
  [[ "$output" == *"0) Cancel — keep the vault"* ]] || return 1
  [[ "$output" == *'"y" cancels'* ]]
}

@test "vault delete warns before it acts (irreversible)" {
  touch "$TMP/container.sparsebundle"
  run_paranoid $'3\n2\n0\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/nope" ST_VAULT_PATH="$TMP/container.sparsebundle"
  [ "$status" -eq 0 ]
  [[ "$output" == *"destroys the vault with everything inside"* ]]
}

@test "vault delete is a no-op when there is no vault (no dead-end)" {
  run_paranoid $'3\n2\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/nope" ST_VAULT_PATH="$TMP/no-container-$RANDOM"
  [ "$status" -eq 0 ]
  ! grep -q "vault reset" "$LOG"
  ! grep -q "vault destroy" "$LOG"
}

# Reset and Destroy were two items leading to the same place (Destroy, then Create).
@test "vault submenu has one delete item, no separate reset/destroy" {
  touch "$TMP/container.sparsebundle"
  run_paranoid $'3\n0\n0\n' ST_VAULT_VOLUME="$TMP/nope" ST_VAULT_PATH="$TMP/container.sparsebundle"
  [ "$status" -eq 0 ]
  [[ "$output" == *"2) Delete the vault"* ]]
  [[ "$output" != *"Reset"* ]]
  [[ "$output" != *"Destroy the vault"* ]]
}

@test "'paranoid delete-vault' runs the same delete flow" {
  touch "$TMP/container.sparsebundle"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$HOME" LC_ALL=C ST_LOCALE=en PARANOID_UPDATE_CHECK=0 \
    ST_VAULT_VOLUME="$TMP/nope" ST_VAULT_PATH="$TMP/container.sparsebundle" \
    bash -c "printf '2\n\n' | bash '$SCRIPT' delete-vault"
  [ "$status" -eq 0 ]
  grep -qx "securetrash vault destroy" "$LOG"
}

# --- secrets: submenu (item 5 → ...) ---

@test "secrets submenu 1 dispatches 'seedsplit split'" {
  run_paranoid $'5\n1\n\n0\n0\n'
  [ "$status" -eq 0 ]
  grep -qx "seedsplit split" "$LOG"
}

@test "secrets submenu 2 dispatches 'seedsplit combine'" {
  run_paranoid $'5\n2\n\n0\n0\n'
  [ "$status" -eq 0 ]
  grep -qx "seedsplit combine" "$LOG"
}

# --- notepad: submenu (item 4 → ...) ---

@test "notepad submenu 1 (unified note) dispatches 'ghostdraft new --clipboard'" {
  # The note flow is collapsed: a single item writes/edits/copies (the copy auto-wipes in ~20s).
  run_paranoid $'4\n1\n\n0\n0\n'
  [ "$status" -eq 0 ]
  grep -qx "ghostdraft new --clipboard" "$LOG"
}

@test "notepad submenu 1 warns the clipboard auto-wipes" {
  run_paranoid $'4\n1\n\n0\n0\n'
  [ "$status" -eq 0 ]
  [[ "$output" == *"clipboard"* ]]
  [[ "$output" == *"20s"* ]]
}

@test "notepad submenu 2 dispatches 'ghostdraft pipe'" {
  run_paranoid $'4\n2\n\n0\n0\n'
  [ "$status" -eq 0 ]
  grep -qx "ghostdraft pipe" "$LOG"
}

@test "notepad submenu has no third item (collapsed to note + show-clipboard)" {
  # Item 3 (the old new+clipboard) was removed — '3' is now invalid and dispatches nothing.
  run_paranoid $'4\n3\n\n0\n0\n'
  [ "$status" -eq 0 ]
  ! grep -q "^ghostdraft" "$LOG"
}

# --- vault: vaultwatch start (submenu 3 → 3) ---

@test "watch with TTL dispatches 'vaultwatch start --ttl <X> <vault>'" {
  run_paranoid $'3\n3\n30m\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/vault"
  [ "$status" -eq 0 ]
  grep -qx "vaultwatch start --ttl 30m $TMP/vault" "$LOG"
}

@test "watch without TTL dispatches 'vaultwatch start <vault>'" {
  run_paranoid $'3\n3\n\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/vault"
  [ "$status" -eq 0 ]
  grep -qx "vaultwatch start $TMP/vault" "$LOG"
}

# Regression: an active session must show as "active", not "idle".
# The bug: `vaultwatch status | grep -q` under `set -o pipefail` — grep -q closes the pipe
# on the first line, vaultwatch catches SIGPIPE (141), pipefail turns the pipeline
# non-zero → a false "idle". A stub with session: on the first line + a tail bigger than the
# pipe buffer (~64KB) makes the SIGPIPE deterministic; a small output would fit in the buffer.
@test "active vaultwatch session shows 'active' under pipefail (no SIGPIPE false-idle)" {
  cat >"$STUBS/vaultwatch" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "status" ]; then
  echo "session: /tmp/vault (running 5m)"
  for i in $(seq 1 5000); do echo "  detail line $i padding padding padding padding"; done
fi
exit 0
STUB
  chmod +x "$STUBS/vaultwatch"
  run_paranoid $'0\n'
  [ "$status" -eq 0 ]
  [[ "$output" == *"active"* ]]
  [[ "$output" != *"idle"* ]]
}

# --- missing tool ---

@test "missing tool shows '(not installed)' inside its submenu" {
  rm -f "$STUBS/seedsplit"
  run_paranoid $'5\n0\n0\n'
  [ "$status" -eq 0 ]
  [[ "$output" == *"(not installed)"* ]]
}

@test "missing tool action invokes nothing (log stays empty for it)" {
  rm -f "$STUBS/seedsplit"
  run_paranoid $'5\n1\n\n0\n0\n'
  [ "$status" -eq 0 ]
  ! grep -q "^seedsplit" "$LOG"
  # And the install hint (the repo) is shown.
  [[ "$output" == *"github.com/Di-kairos/paranoid-tools"* ]]
}

# --- top-level: the three submenu groups ---

@test "top level shows the three submenu groups" {
  run_paranoid $'0\n'
  [ "$status" -eq 0 ]
  [[ "$output" == *"Vault ▸"* ]]
  [[ "$output" == *"Notepad ▸"* ]]
  [[ "$output" == *"Secrets ▸"* ]]
}

@test "submenu 0 returns to the top menu (back navigation)" {
  # Enter Vault, go back (0), then quit (0). The dashboard is drawn twice → we see Status.
  run_paranoid $'3\n0\n0\n'
  [ "$status" -eq 0 ]
  [[ "$output" == *"Vault — encrypted container"* ]]
  [[ "$output" == *"Status — full read-only check"* ]]
}

# --- i18n chrome ---

@test "en chrome shows 'Status — full read-only check'" {
  ST_LOCALE=en run_paranoid $'0\n' ST_LOCALE=en
  [ "$status" -eq 0 ]
  [[ "$output" == *"Status — full read-only check"* ]]
}

@test "ru chrome shows Russian menu string" {
  run_paranoid $'0\n' ST_LANG=ru ST_LOCALE=ru
  [ "$status" -eq 0 ]
  [[ "$output" == *"Статус — полная проверка"* ]]
}

@test "uk chrome shows Ukrainian menu string" {
  run_paranoid $'0\n' ST_LANG=uk ST_LOCALE=uk
  [ "$status" -eq 0 ]
  [[ "$output" == *"Стан — повна перевірка"* ]]
}

@test "uk is picked from the system locale (LANG=uk_UA)" {
  run_paranoid $'0\n' LC_ALL= ST_LOCALE= LANG=uk_UA.UTF-8
  [ "$status" -eq 0 ]
  [[ "$output" == *"Стан — повна перевірка"* ]]
}

@test "every en string has a ru and a uk twin (t and _exp_t)" {
  # A missing key prints its own name to the user ("m_status"), so parity is checked here.
  local fn lang missing=""
  for fn in t _exp_t; do
    local body en
    body="$(awk -v f="$fn() {" '$0==f{on=1;next} on&&$0=="}"{exit} on' "$SCRIPT" | grep -vE '^[[:space:]]*#' | sed 's/;;[[:space:]]*#.*$/;;/')"
    en="$(grep -oE '\ben:[a-z0-9_]+\)' <<<"$body" | sed 's/^en://' | sort -u)"
    [ -n "$en" ]
    for lang in ru uk; do
      missing+="$(comm -23 <(echo "$en") <(grep -oE "\\b$lang:[a-z0-9_]+\\)" <<<"$body" | sed "s/^$lang://" | sort -u) | sed "s/^/$fn $lang:/")"
    done
  done
  [ -z "$missing" ] || { echo "missing: $missing"; false; }
}

# --- quit ---

@test "quit via 0 exits cleanly" {
  run_paranoid $'0\n'
  [ "$status" -eq 0 ]
}

@test "quit via q exits cleanly" {
  run_paranoid $'q\n'
  [ "$status" -eq 0 ]
}

@test "quit via Q exits cleanly" {
  run_paranoid $'Q\n'
  [ "$status" -eq 0 ]
}

# --- UX: hints and dead-ends ---

@test "split leaves the input prompt to seedsplit itself" {
  # seedsplit prompts for the secret itself and reads it without echo; the launcher dropped
  # its own prompt, otherwise the user got two different instructions in a row (AUDIT_2026-08-03 P2-1).
  run_paranoid $'5\n1\n\n0\n0\n'
  [ "$status" -eq 0 ]
  [[ "$output" != *"Paste the secret"* ]]
}

@test "combine prints a one-per-line paste prompt" {
  run_paranoid $'5\n2\n\n0\n0\n'
  [ "$status" -eq 0 ]
  [[ "$output" == *"one per line"* ]]
}

@test "ghost new shows which editor opens and how to exit" {
  EDITOR=nano run_paranoid $'4\n1\n\n0\n0\n' EDITOR=nano
  [ "$status" -eq 0 ]
  [[ "$output" == *"nano"* ]]
  [[ "$output" == *"Ctrl-X"* ]]
}

@test "ghost new (vim) hint shows how to DISCARD, not just save" {
  # Live test: a novice got stuck in vim, saw only how to save (:wq), wanted to exit WITHOUT
  # saving. The hint must give both paths by keyboard (F-keys do not get through in Warp).
  EDITOR=vim run_paranoid $'4\n1\n\n0\n0\n' EDITOR=vim
  [ "$status" -eq 0 ]
  [[ "$output" == *"vim"* ]]
  [[ "$output" == *"ZQ"* ]] || [[ "$output" == *":q!"* ]]   # exit without saving
  [[ "$output" == *"ZZ"* ]] || [[ "$output" == *":wq"* ]]   # save and exit
  [[ "$output" == *"Esc"* ]]
}

@test "ghost pipe shows a hint (does not silently wait on stdin)" {
  run_paranoid $'4\n2\n\n0\n0\n'
  [ "$status" -eq 0 ]
  [[ "$output" == *"clipboard"* ]]
}

@test "invalid TTL is rejected and does not start vaultwatch" {
  run_paranoid $'3\n3\n30min\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/vault"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Invalid format"* ]]
  ! grep -q "vaultwatch start" "$LOG"
}

@test "vault submenu 3 stops the watch when a session is active" {
  cat >"$STUBS/vaultwatch" <<EOF
#!/usr/bin/env bash
printf 'vaultwatch %s\n' "\$*" >>"$LOG"
[ "\${1:-}" = "status" ] && echo "session: active"
exit 0
EOF
  chmod +x "$STUBS/vaultwatch"
  run_paranoid $'3\n3\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/vault"
  [ "$status" -eq 0 ]
  grep -qx "vaultwatch stop $TMP/vault" "$LOG"
}

# --- opt-in update check (PARANOID_UPDATE_CHECK) ---

@test "update check stays silent when PARANOID_UPDATE_CHECK is unset (privacy default)" {
  printf 'ghostdraft=v9.9.9\n' >"$TMP/feed"   # a newer release exists, but the check is off
  run_paranoid $'0\n' PARANOID_UPDATE_FEED="$TMP/feed" STUB_VER=0.1.0
  [ "$status" -eq 0 ]
  [[ "$output" != *"update available"* ]]
  [[ "$output" != *"→"* ]]
}

@test "first start asks once; a yes is saved and turns the check on" {
  printf 'ghostdraft=v0.1.9\n' >"$TMP/feed"
  run_paranoid $'y\n0\n' PARANOID_UPDATE_CHECK= HOME="$TMP" PARANOID_UPDATE_FEED="$TMP/feed" STUB_VER=0.1.7
  [ "$status" -eq 0 ]
  [[ "$output" == *"github.com"* ]]
  [ "$(cat "$TMP/.cache/paranoid-tools/update-consent")" = on ]
  [[ "$output" == *"update available"* ]]
  [[ "$output" == *"7) Update check   on"* ]]
  # Second start: no question, the saved answer holds.
  run_paranoid $'0\n' PARANOID_UPDATE_CHECK= HOME="$TMP" PARANOID_UPDATE_FEED="$TMP/feed" STUB_VER=0.1.7
  [[ "$output" != *"Check for updates?"* ]]
  [[ "$output" == *"update available"* ]]
}

@test "first start: Enter alone is a no, and the no is saved" {
  run_paranoid $'\n0\n' PARANOID_UPDATE_CHECK= HOME="$TMP"
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/.cache/paranoid-tools/update-consent")" = off ]
  [[ "$output" == *"7) Update check   off"* ]]
}

@test "first start: Russian да counts as yes" {
  ST_LOCALE=ru run_paranoid $'да\n0\n' PARANOID_UPDATE_CHECK= HOME="$TMP"
  [ "$(cat "$TMP/.cache/paranoid-tools/update-consent")" = on ]
}

@test "first start: Ukrainian tak (yes) counts as yes" {
  ST_LOCALE=uk run_paranoid $'так\n0\n' PARANOID_UPDATE_CHECK= HOME="$TMP" PARANOID_UPDATE_FEED="$TMP/none"
  [ "$(cat "$TMP/.cache/paranoid-tools/update-consent")" = on ]
}

@test "first start: Cyrillic te (the N key in the Ukrainian layout) is a no" {
  ST_LOCALE=uk run_paranoid $'т\n0\n' PARANOID_UPDATE_CHECK= HOME="$TMP" PARANOID_UPDATE_FEED="$TMP/none"
  [ "$(cat "$TMP/.cache/paranoid-tools/update-consent")" = off ]
}

@test "first start: EOF saves nothing, so the question comes back" {
  run_paranoid '' PARANOID_UPDATE_CHECK= HOME="$TMP"
  [ "$status" -eq 0 ]
  [ ! -f "$TMP/.cache/paranoid-tools/update-consent" ]
}

@test "item 7 flips the saved answer" {
  mkdir -p "$TMP/.cache/paranoid-tools"; printf off >"$TMP/.cache/paranoid-tools/update-consent"
  run_paranoid $'7\n0\n' PARANOID_UPDATE_CHECK= HOME="$TMP"
  [ "$(cat "$TMP/.cache/paranoid-tools/update-consent")" = on ]
  run_paranoid $'7\n0\n' PARANOID_UPDATE_CHECK= HOME="$TMP"
  [ "$(cat "$TMP/.cache/paranoid-tools/update-consent")" = off ]
}

@test "item 7 under an environment override changes nothing and says why" {
  run_paranoid $'7\n\n0\n' PARANOID_UPDATE_CHECK=1 HOME="$TMP" PARANOID_UPDATE_FEED="$TMP/none"
  [[ "$output" == *"PARANOID_UPDATE_CHECK=1"* ]]
  [ ! -f "$TMP/.cache/paranoid-tools/update-consent" ]
}

@test "_update-check without consent never touches the network" {
  printf '#!/usr/bin/env bash\necho hit >>"%s/hits"\n' "$TMP" >"$STUBS/curl"; chmod +x "$STUBS/curl"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$TMP" bash "$SCRIPT" _update-check
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -f "$TMP/hits" ]
  [ ! -f "$TMP/.cache/paranoid-tools/update-check" ]
}

@test "_update-check with consent writes the cache ParanoidBar reads" {
  mkdir -p "$TMP/.cache/paranoid-tools"; printf on >"$TMP/.cache/paranoid-tools/update-consent"
  cat >"$STUBS/curl" <<'EOF'
#!/usr/bin/env bash
echo "<title>panic-v9.9.9</title>"
EOF
  chmod +x "$STUBS/curl"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$TMP" STUB_VER=0.1.7 bash "$SCRIPT" _update-check
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  grep -q 'panic 0.1.7' "$TMP/.cache/paranoid-tools/update-check"
}

@test "update check shows a newer release when enabled and one is available" {
  printf 'ghostdraft=v0.1.9\n' >"$TMP/feed"
  run_paranoid $'0\n' PARANOID_UPDATE_CHECK=1 PARANOID_UPDATE_FEED="$TMP/feed" STUB_VER=0.1.7
  [ "$status" -eq 0 ]
  [[ "$output" == *"update available"* ]]
  [[ "$output" == *"ghostdraft 0.1.7→0.1.9"* ]]
}

# The same banner, in a UTF-8 locale. Under bash 3.2 (the macOS system bash) an unbraced
# `$inst→$latest` takes the arrow's first byte as part of the name and dies on set -u — a crash
# only real users saw, because `env -i` in the harness runs every other test in C.
@test "update banner survives a UTF-8 locale (bash 3.2 eats the byte after \$var)" {
  printf 'ghostdraft=v0.1.9\n' >"$TMP/feed"
  LC_ALL="$(utf8_locale)" run_paranoid $'0\n' PARANOID_UPDATE_CHECK=1 \
    PARANOID_UPDATE_FEED="$TMP/feed" STUB_VER=0.1.7
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghostdraft 0.1.7→0.1.9"* ]]
  [[ "$output" != *"unbound variable"* ]]
}

# The docs promise ONE request to GitHub per check, not one per tool. The count is asserted
# through a curl stub, because the defect is invisible from the output: five fetches produce
# exactly the same banner as one. XDG_CACHE_HOME is redirected — without a feed file the
# summary is cached for 24h, and the developer's real cache would decide the verdict.
@test "one feed fetch serves all five tools (no per-tool network request)" {
  local hits="$TMP/curl-hits"
  : >"$hits"
  cat >"$STUBS/curl" <<EOF
#!/usr/bin/env bash
echo hit >>"$hits"
for t in securetrash vaultwatch panic seedsplit ghostdraft; do
  echo "<title>\$t-v9.9.9</title>"
done
EOF
  chmod +x "$STUBS/curl"

  run_paranoid $'0\n' PARANOID_UPDATE_CHECK=1 XDG_CACHE_HOME="$TMP/cache" STUB_VER=0.1.7
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$hits" | tr -d ' ')" -eq 1 ]
  [[ "$output" == *"securetrash 0.1.7→9.9.9"* ]]
  [[ "$output" == *"ghostdraft 0.1.7→9.9.9"* ]]
}

@test "update check is silent when the installed version is already latest" {
  printf 'ghostdraft=v0.1.9\n' >"$TMP/feed"
  run_paranoid $'0\n' PARANOID_UPDATE_CHECK=1 PARANOID_UPDATE_FEED="$TMP/feed" STUB_VER=0.1.9
  [ "$status" -eq 0 ]
  [[ "$output" != *"update available"* ]]
}

@test "update check does not flag when installed is newer than the feed (no false positive)" {
  printf 'ghostdraft=v0.1.9\n' >"$TMP/feed"
  run_paranoid $'0\n' PARANOID_UPDATE_CHECK=1 PARANOID_UPDATE_FEED="$TMP/feed" STUB_VER=0.2.0
  [ "$status" -eq 0 ]
  [[ "$output" != *"update available"* ]]
}

# --- the Update menu item: re-running the installer from the clone ---
# The launcher deliberately has no download logic of its own: update = install.sh from the clone.
# The tests go through run_paranoid (env -i): otherwise XDG_DATA_HOME/PARANOID_SRC from the
# developer's environment would leak in, the launcher would pick the REAL clone and the test
# would run the live installer while still staying "green".

# A directory that looks like our clone: install.sh + paranoid next to it.
_make_fake_clone() {
  local dir="$1" marker="$2"
  mkdir -p "$dir"
  printf '#!/usr/bin/env bash\necho "%s" >> "%s"\nexit %s\n' "$marker" "$LOG" "${3:-0}" > "$dir/install.sh"
  chmod +x "$dir/install.sh"
  : > "$dir/paranoid"
}

@test "menu shows the Update item" {
  run_paranoid $'0\n' HOME="$TMP"
  [ "$status" -eq 0 ]
  [[ "$output" == *"6)"* ]]
  [[ "$output" == *"Update"* ]]
}

@test "update runs install.sh from the recorded source dir and shows which one" {
  _make_fake_clone "$TMP/clone" "INSTALLER RAN"
  mkdir -p "$TMP/.local/share/paranoid-tools"
  printf '%s\n' "$TMP/clone" > "$TMP/.local/share/paranoid-tools/source"
  run_paranoid $'6\nyes\n\n0\n' HOME="$TMP"
  [ "$status" -eq 0 ]
  grep -q "INSTALLER RAN" "$LOG"
  # the user must SEE which directory's code is about to run
  [[ "$output" == *"$TMP/clone"* ]]
}

@test "update does nothing without an explicit yes" {
  _make_fake_clone "$TMP/clone" "INSTALLER RAN"
  mkdir -p "$TMP/.local/share/paranoid-tools"
  printf '%s\n' "$TMP/clone" > "$TMP/.local/share/paranoid-tools/source"
  run_paranoid $'6\nn\n\n0\n' HOME="$TMP"
  [ "$status" -eq 0 ]
  ! grep -q "INSTALLER RAN" "$LOG"
  [[ "$output" == *"Cancelled"* ]]
}

@test "update says plainly when no installer can be found" {
  cp "$SCRIPT" "$TMP/paranoid-standalone"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$TMP" ST_LOCALE=en PARANOID_UPDATE_CHECK=0 \
    bash -c "printf '%s' \"\$0\" | bash '$TMP/paranoid-standalone'" $'6\n\n0\n'
  [ "$status" -eq 0 ]
  [[ "$output" == *"Cannot find your copy of the repository"* ]]
}

@test "PARANOID_SRC overrides the recorded source dir" {
  _make_fake_clone "$TMP/other" "OTHER RAN"
  _make_fake_clone "$TMP/clone" "RECORDED RAN"
  mkdir -p "$TMP/.local/share/paranoid-tools"
  printf '%s\n' "$TMP/clone" > "$TMP/.local/share/paranoid-tools/source"
  run_paranoid $'6\nyes\n\n0\n' HOME="$TMP" PARANOID_SRC="$TMP/other"
  [ "$status" -eq 0 ]
  grep -q "OTHER RAN" "$LOG"
  ! grep -q "RECORDED RAN" "$LOG"
}

@test "a CRLF state file still resolves to the recorded dir" {
  _make_fake_clone "$TMP/clone" "INSTALLER RAN"
  mkdir -p "$TMP/.local/share/paranoid-tools"
  printf '%s\r\n' "$TMP/clone" > "$TMP/.local/share/paranoid-tools/source"
  run_paranoid $'6\nyes\n\n0\n' HOME="$TMP"
  [ "$status" -eq 0 ]
  grep -q "INSTALLER RAN" "$LOG"
}

@test "a directory that is not our clone is not executed" {
  # install.sh alone, no paranoid next to it — a foreign directory must not be run
  mkdir -p "$TMP/notclone"
  printf '#!/usr/bin/env bash\necho "STRANGER RAN" >> "%s"\n' "$LOG" > "$TMP/notclone/install.sh"
  chmod +x "$TMP/notclone/install.sh"
  cp "$SCRIPT" "$TMP/paranoid-standalone"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$TMP" ST_LOCALE=en PARANOID_UPDATE_CHECK=0 PARANOID_SRC="$TMP/notclone" \
    bash -c "printf '%s' \"\$0\" | bash '$TMP/paranoid-standalone'" $'6\n\n0\n'
  [ "$status" -eq 0 ]
  ! grep -q "STRANGER RAN" "$LOG"
  [[ "$output" == *"Cannot find your copy of the repository"* ]]
}

@test "update pulls first when the source really is a git clone" {
  _make_fake_clone "$TMP/clone" "INSTALLER RAN"
  # the git stub writes to the log so we can see pull was called at all
  printf '#!/usr/bin/env bash\necho "git $*" >> "%s"\nexit 0\n' "$LOG" > "$STUBS/git"
  chmod +x "$STUBS/git"
  mkdir -p "$TMP/.local/share/paranoid-tools"
  printf '%s\n' "$TMP/clone" > "$TMP/.local/share/paranoid-tools/source"
  run_paranoid $'6\nyes\n\n0\n' HOME="$TMP"
  [ "$status" -eq 0 ]
  grep -q "pull --ff-only" "$LOG"
  grep -q "INSTALLER RAN" "$LOG"
}

@test "a failed pull does not stop the reinstall and is reported" {
  _make_fake_clone "$TMP/clone" "INSTALLER RAN"
  printf '#!/usr/bin/env bash\ncase "$*" in *rev-parse*) exit 0;; *pull*) exit 1;; esac\nexit 0\n' > "$STUBS/git"
  chmod +x "$STUBS/git"
  mkdir -p "$TMP/.local/share/paranoid-tools"
  printf '%s\n' "$TMP/clone" > "$TMP/.local/share/paranoid-tools/source"
  run_paranoid $'6\nyes\n\n0\n' HOME="$TMP"
  [ "$status" -eq 0 ]
  [[ "$output" == *"did not succeed"* ]]
  grep -q "INSTALLER RAN" "$LOG"
}

@test "update clears the cached update-available banner after a successful install" {
  _make_fake_clone "$TMP/clone" "INSTALLER RAN"
  mkdir -p "$TMP/.local/share/paranoid-tools" "$TMP/.cache/paranoid-tools"
  printf '%s\n' "$TMP/clone" > "$TMP/.local/share/paranoid-tools/source"
  echo "securetrash 0.1.0->9.9.9" > "$TMP/.cache/paranoid-tools/update-check"
  run_paranoid $'6\nyes\n\n0\n' HOME="$TMP"
  [ "$status" -eq 0 ]
  [ ! -f "$TMP/.cache/paranoid-tools/update-check" ]
}

@test "a failing installer is reported and the stale banner is kept" {
  _make_fake_clone "$TMP/clone" "INSTALLER RAN" 1
  mkdir -p "$TMP/.local/share/paranoid-tools" "$TMP/.cache/paranoid-tools"
  printf '%s\n' "$TMP/clone" > "$TMP/.local/share/paranoid-tools/source"
  echo "securetrash 0.1.0->9.9.9" > "$TMP/.cache/paranoid-tools/update-check"
  run_paranoid $'6\nyes\n\n0\n' HOME="$TMP"
  [ "$status" -eq 0 ]
  [[ "$output" == *"exited with an error"* ]]
  # a failed install must not hide the "update available" banner
  [ -f "$TMP/.cache/paranoid-tools/update-check" ]
}

@test "a symlinked install.sh is not executed" {
  # -f follows the link: a swapped target would pass the check while the user kept seeing
  # the old trusted path. Symlinks are not accepted.
  _make_fake_clone "$TMP/evil" "EVIL RAN"
  mkdir -p "$TMP/clone"
  ln -s "$TMP/evil/install.sh" "$TMP/clone/install.sh"
  : > "$TMP/clone/paranoid"
  cp "$SCRIPT" "$TMP/paranoid-standalone"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$TMP" ST_LOCALE=en PARANOID_UPDATE_CHECK=0 PARANOID_SRC="$TMP/clone" \
    bash -c "printf '%s' \"\$0\" | bash '$TMP/paranoid-standalone'" $'6\n\n0\n'
  [ "$status" -eq 0 ]
  ! grep -q "EVIL RAN" "$LOG"
  [[ "$output" == *"Cannot find your copy of the repository"* ]]
}

@test "a trailing space in the state file is not silently trimmed into another dir" {
  # /tmp/x and '/tmp/x ' are different directories; a blanket trim would swap one for the other.
  _make_fake_clone "$TMP/other" "OTHER RAN"
  mkdir -p "$TMP/.local/share/paranoid-tools"
  printf '%s \n' "$TMP/other" > "$TMP/.local/share/paranoid-tools/source"
  cp "$SCRIPT" "$TMP/paranoid-standalone"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$TMP" ST_LOCALE=en PARANOID_UPDATE_CHECK=0 \
    bash -c "printf '%s' \"\$0\" | bash '$TMP/paranoid-standalone'" $'6\n\n0\n'
  [ "$status" -eq 0 ]
  ! grep -q "OTHER RAN" "$LOG"
}

@test "a failed pull is still called out after a successful install" {
  _make_fake_clone "$TMP/clone" "INSTALLER RAN"
  printf '#!/usr/bin/env bash\ncase "$*" in *rev-parse*) exit 0;; *pull*) exit 1;; esac\nexit 0\n' > "$STUBS/git"
  chmod +x "$STUBS/git"
  mkdir -p "$TMP/.local/share/paranoid-tools"
  printf '%s\n' "$TMP/clone" > "$TMP/.local/share/paranoid-tools/source"
  run_paranoid $'6\nyes\n\n0\n' HOME="$TMP"
  [ "$status" -eq 0 ]
  grep -q "INSTALLER RAN" "$LOG"
  # Installer success must not be passed off as a finished update: the last line is the one
  # that gets read, so it says what actually happened instead of carrying a footnote above it.
  [[ "$output" == *"nothing new arrived"* ]]
  [[ "$output" != *"Update finished"* ]]
}

# Structural P3: a leftover /Volumes/… directory is NOT an open vault. The launcher used to
# treat "directory exists" = "mounted" and showed "OPEN · at risk", while ghostdraft and the
# GUI honestly answered "closed" for the very same path: three detection implementations,
# three different answers. Now there is one answer — the mount table.
@test "a leftover volume directory is not reported as an open vault" {
  mkdir -p "$TMP/vault"; touch "$TMP/container.sparsebundle"   # the directory exists, mount does not list it
  run_paranoid $'0\n' ST_VAULT_VOLUME="$TMP/vault" ST_VAULT_PATH="$TMP/container.sparsebundle"
  [ "$status" -eq 0 ]
  [[ "$output" != *"OPEN"* ]]
  [[ "$output" == *"closed"* ]]
}

# And the converse: a volume in the mount table is an open vault, even if the container is
# not in its usual place (the vault could have been opened with a custom path).
@test "a mounted volume is reported as an open vault" {
  mkdir -p "$TMP/vault"; _mark_mounted "$TMP/vault"
  run_paranoid $'0\n' ST_VAULT_VOLUME="$TMP/vault" ST_VAULT_PATH="$TMP/container.sparsebundle"
  [ "$status" -eq 0 ]
  [[ "$output" == *"OPEN"* ]]
}

# An unreadable mount table is not "closed". A green "closed" over an actually open vault
# is more dangerous than an honest "could not determine": the user would assume the data
# is already encrypted.
@test "an unreadable mount table is reported as unknown, not as closed" {
  _break_mount   # mount fails → _volume_mounted returns code 2
  mkdir -p "$TMP/vault"; touch "$TMP/container.sparsebundle"
  run_paranoid $'0\n' ST_VAULT_VOLUME="$TMP/vault" ST_VAULT_PATH="$TMP/container.sparsebundle"
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not be determined"* ]]
  [[ "$output" != *"OPEN"* ]]
}

# And the launcher does not guess with an action: submenu item 1 dispatches neither open nor close.
@test "the vault submenu refuses to guess while the state is unknown" {
  _break_mount
  mkdir -p "$TMP/vault"; touch "$TMP/container.sparsebundle"
  run_paranoid $'3\n1\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/vault" ST_VAULT_PATH="$TMP/container.sparsebundle"
  [ "$status" -eq 0 ]
  ! grep -q "vault open" "$LOG"
  ! grep -q "vault close" "$LOG"
  [[ "$output" == *"Refusing to guess"* ]]
}

# Codex review: unknown must not leak into the IRREVERSIBLE submenu actions.
@test "delete refuses to run while the vault state is unknown" {
  _break_mount
  mkdir -p "$TMP/vault"; touch "$TMP/container.sparsebundle"
  run_paranoid $'3\n2\n2\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/vault" ST_VAULT_PATH="$TMP/container.sparsebundle"
  [ "$status" -eq 0 ]
  ! grep -q "vault reset" "$LOG"
  ! grep -q "vault destroy" "$LOG"
}

# Watching a volume whose mount state is unknown is a session around empty space.
@test "watch refuses to start while the vault state is unknown" {
  _break_mount
  mkdir -p "$TMP/vault"; touch "$TMP/container.sparsebundle"
  run_paranoid $'3\n3\n\n0\n0\n' ST_VAULT_VOLUME="$TMP/vault" ST_VAULT_PATH="$TMP/container.sparsebundle"
  [ "$status" -eq 0 ]
  ! grep -q "vaultwatch start" "$LOG"
}

# --- exposure: the read-only report (paranoid exposure) ---
# The system probes are stubbed the same way the ecosystem CLIs are: a stub in $STUBS shadows
# the real /usr/bin tool. HOME points into $TMP so the filesystem probes (history, iCloud)
# see a machine under the test's control rather than the developer's.

_exp_home() {
  EXP_HOME="$TMP/home"
  mkdir -p "$EXP_HOME"
  printf '%s' "$EXP_HOME"
}

# Overwrite a stub with a fixed body (no argument logging — these are probes, not tools).
_stub_as() {
  local name="$1" body="$2"
  printf '#!/usr/bin/env bash\n%s\n' "$body" >"$STUBS/$name"
  chmod +x "$STUBS/$name"
}

# Default probe answers: a clean machine (FileVault on, encrypted swap, no snapshots,
# no Time Machine, indexing on, SSD). Individual tests override one of them.
_exp_stubs() {
  _stub_as tmutil 'case "${1:-}" in
  listlocalsnapshots) echo "Snapshots for disk /:" ;;
  destinationinfo)    echo "tmutil: No destinations configured."; exit 1 ;;
esac
exit 0'
  _stub_as mdutil 'echo "/:"; echo "	Indexing enabled."'
  _stub_as sysctl 'echo "vm.swapusage: total = 0.00M  used = 0.00M  free = 0.00M  (encrypted)"'
  _stub_as diskutil 'echo "   Solid State:              Yes"'
}

# Run `paranoid exposure` with the stubbed probes and a controlled HOME.
run_exposure() {
  _exp_stubs
  local home; home="$(_exp_home)"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$home" \
    LC_ALL="${LC_ALL:-C}" ST_LOCALE="${ST_LOCALE:-en}" "$@" \
    bash "$SCRIPT" exposure
}

@test "exposure prints the report and every channel it promises" {
  run_exposure
  [ "$status" -eq 0 ]
  [[ "$output" == *"PARANOID EXPOSURE"* ]]
  [[ "$output" == *"FileVault"* ]]
  [[ "$output" == *"Swap"* ]]
  [[ "$output" == *"APFS local snapshots"* ]]
  [[ "$output" == *"Time Machine"* ]]
  [[ "$output" == *"Spotlight index"* ]]
  [[ "$output" == *"iCloud Drive"* ]]
  [[ "$output" == *"Shell history"* ]]
  [[ "$output" == *"Clipboard"* ]]
  [[ "$output" == *"Vault"* ]]
}

# The whole point of running it first: it is safe. No ecosystem tool is invoked, so nothing
# can be created, mounted, cleared or destroyed by asking for the report.
@test "exposure runs no ecosystem tool (read-only)" {
  run_exposure
  [ "$status" -eq 0 ]
  # fdesetup shows up in the log (it is how FileVault is read) — the five CLIs must not:
  # none of them is read-only, so calling one from a report would break the promise.
  ! grep -qE '^(securetrash|vaultwatch|panic|seedsplit|ghostdraft) ' "$LOG"
}

@test "exposure --json carries ten rows and a summary that adds up" {
  _exp_stubs
  local home; home="$(_exp_home)"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$home" LC_ALL=C ST_LOCALE=en \
    bash "$SCRIPT" exposure --json
  [ "$status" -eq 0 ]
  [[ "$output" == *'"report":"exposure"'* ]]
  [[ "$output" == *'"platform":"macos"'* ]]
  [ "$(grep -o '"id":"' <<<"$output" | wc -l | tr -d ' ')" -eq 10 ]
  [[ "$output" == *'"summary":{"clear":'* ]]
}

@test "exposure rejects an unknown option" {
  _exp_stubs
  local home; home="$(_exp_home)"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$home" LC_ALL=C ST_LOCALE=en \
    bash "$SCRIPT" exposure --nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown option"* ]]
}

@test "FileVault off is reported as something you can still fix" {
  _make_stub fdesetup
  _stub_as fdesetup 'echo "FileVault is Off."'
  run_exposure
  [ "$status" -eq 0 ]
  [[ "$output" == *"off — the whole disk is plaintext"* ]]
}

# A probe that cannot read its state must never print as "clear" — silence is not safety.
@test "a failing probe reads as 'could not', not as clear" {
  _exp_stubs
  _stub_as tmutil 'exit 1'
  local home; home="$(_exp_home)"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$home" LC_ALL=C ST_LOCALE=en \
    bash "$SCRIPT" exposure
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not read the snapshot list"* ]]
  [[ "$output" != *"none on this disk right now"* ]]
}

@test "snapshots are counted and named as unreachable" {
  _exp_stubs
  _stub_as tmutil 'case "${1:-}" in
  listlocalsnapshots) echo "Snapshots for disk /:"; echo "com.apple.TimeMachine.2026-09-19-080000.local"; echo "com.apple.TimeMachine.2026-09-18-080000.local" ;;
  destinationinfo)    echo "tmutil: No destinations configured."; exit 1 ;;
esac
exit 0'
  local home; home="$(_exp_home)"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$home" LC_ALL=C ST_LOCALE=en \
    bash "$SCRIPT" exposure
  [ "$status" -eq 0 ]
  [[ "$output" == *"2 on this disk"* ]]
  [[ "$output" == *"cannot be taken out of a snapshot"* ]]
}

@test "shell history is counted when it exists and clear when it does not" {
  _exp_stubs
  local home; home="$(_exp_home)"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$home" LC_ALL=C ST_LOCALE=en \
    bash "$SCRIPT" exposure
  [ "$status" -eq 0 ]
  [[ "$output" == *"no shell history file found"* ]]

  printf 'echo one\necho two\necho three\n' >"$home/.zsh_history"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$home" LC_ALL=C ST_LOCALE=en \
    bash "$SCRIPT" exposure
  [ "$status" -eq 0 ]
  [[ "$output" == *"3 commands kept in plaintext"* ]]
}

@test "iCloud with Desktop & Documents synced says the file left within the minute" {
  _exp_stubs
  local home; home="$(_exp_home)"
  mkdir -p "$home/Library/Mobile Documents/com~apple~CloudDocs/Desktop"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$home" LC_ALL=C ST_LOCALE=en \
    bash "$SCRIPT" exposure
  [ "$status" -eq 0 ]
  [[ "$output" == *"Desktop & Documents are synced"* ]]
}

@test "an installed clipboard manager is reported by name" {
  _exp_stubs
  local home; home="$(_exp_home)"
  mkdir -p "$home/Applications/Maccy.app"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$home" LC_ALL=C ST_LOCALE=en \
    bash "$SCRIPT" exposure
  [ "$status" -eq 0 ]
  [[ "$output" == *"clipboard manager is present (Maccy)"* ]]
}

@test "the report renders in Russian under ST_LOCALE=ru" {
  LC_ALL="$(utf8_locale)" ST_LOCALE=ru run_exposure
  [ "$status" -eq 0 ]
  [[ "$output" == *"где на этом Mac уже может лежать копия секрета"* ]]
  [[ "$output" == *"Локальные снапшоты APFS"* ]]
}

# Live run, s53: after Update the menu kept drawing the old version — a running bash keeps the
# functions it parsed. The loop now notices its own file was replaced and execs it afresh.
@test "the launcher restarts itself when its own file is replaced" {
  cp "$SCRIPT" "$TMP/paranoid"
  # The status item's tool replaces the launcher the way install does (a new file, new inode).
  cat >"$STUBS/securetrash" <<STUB
#!/usr/bin/env bash
printf 'securetrash %s\n' "\$*" >>"$LOG"
cp "$TMP/paranoid" "$TMP/paranoid.new" && mv "$TMP/paranoid.new" "$TMP/paranoid"
exit 0
STUB
  chmod +x "$STUBS/securetrash"
  run env -i PATH="$STUBS:$_ESSENTIAL_PATH" HOME="$HOME" LC_ALL=C ST_LOCALE=en PARANOID_UPDATE_CHECK=0 \
    bash -c "printf '1\n\n0\n' | bash '$TMP/paranoid'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"restarting it with the new version"* ]]
}

@test "the launcher does not restart while its file is unchanged" {
  run_paranoid $'1\n\n0\n'
  [ "$status" -eq 0 ]
  [[ "$output" != *"restarting"* ]]
}

@test "update from a copy that is not a git clone does not call itself an update" {
  # The VM spent weeks "updating" from a static copy of the repository: git pull was skipped,
  # the installer reinstalled the same files, and the run ended green (live Windows run, s55).
  # Nothing can arrive through a plain copy, so the closing line must not read like success.
  _make_fake_clone "$TMP/copy" "INSTALLER RAN"
  # rev-parse fails => the directory is not a clone, whatever the test machine looks like.
  printf '#!/usr/bin/env bash\nexit 1\n' > "$STUBS/git"
  chmod +x "$STUBS/git"
  mkdir -p "$TMP/.local/share/paranoid-tools"
  printf '%s\n' "$TMP/copy" > "$TMP/.local/share/paranoid-tools/source"
  run_paranoid $'6\nyes\n\n0\n' HOME="$TMP"
  [ "$status" -eq 0 ]
  grep -q "INSTALLER RAN" "$LOG"
  [[ "$output" == *"not a git clone"* ]]
  [[ "$output" == *"nothing new arrived"* ]]
  [[ "$output" != *"Update finished"* ]]
}
