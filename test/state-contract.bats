# The state contract itself: every adapter answers "is the vault open?" — bash
# (securetrash/lib/common.sh), the macOS menu-bar app and window app (Swift) and the Windows tray
# (PowerShell).
# Nothing in the build forces them to agree, and the one time they drifted the GUI painted a
# green OPEN over a closed vault (AUDIT_2026-08-03 P2-10). Audit 2026-09-07 §16.3 asks for the
# same scenarios checked in every adapter rather than for a rewrite of working interfaces.
#
# This suite does not test vault logic. It tests that the table in test/state-contract.json is
# actually honoured: every rule id appears in every adapter's suite, and the JSON does not quietly
# drop a rule from an adapter's coverage list. Add a rule to the table and the tests go red
# until every adapter covers it — which is the entire point.

setup() {
  ROOT="${BATS_TEST_DIRNAME}/.."
  CONTRACT="$ROOT/test/state-contract.json"
}

_rule_ids() { grep -o '"id": "[^"]*"' "$CONTRACT" | sed 's/.*: "//; s/"$//'; }

# Suite paths, with the parenthetical note stripped: Swift's suite is the binary's own --selftest,
# which lives in the same file as the implementation.
_suite_files() { grep -o '"suite": "[^"]*"' "$CONTRACT" | sed 's/.*: "//; s/"$//; s/ (.*//'; }
_adapter_count() { grep -c '"implementation":' "$CONTRACT"; }

@test "the contract lists rules and adapters at all" {
  [ -f "$CONTRACT" ]
  [ "$(_rule_ids | wc -l | tr -d ' ')" -ge 4 ]
  [ "$(_adapter_count)" -ge 4 ]
  [ "$(_suite_files | wc -l | tr -d ' ')" -eq "$(_adapter_count)" ]
}

@test "every adapter suite named by the contract exists" {
  while read -r suite; do
    [ -n "$suite" ] || continue
    [ -f "$ROOT/$suite" ] || { echo "missing suite: $suite"; false; }
  done < <(_suite_files)
}

@test "every state rule is exercised in every adapter's suite" {
  local bad=""
  while read -r id; do
    [ -n "$id" ] || continue
    while read -r suite; do
      [ -n "$suite" ] || continue
      grep -qF -- "$id" "$ROOT/$suite" || bad="$bad$suite does not cover $id"$'\n'
    done < <(_suite_files)
  done < <(_rule_ids)
  [ -z "$bad" ] || { echo "$bad"; false; }
}

@test "every adapter claims coverage of every rule in the table" {
  # The JSON is data a human edits; an adapter silently dropped from a rule's coverage would
  # make the check above pass while the rule went unchecked there. Checked per adapter: a rule
  # missing from one and listed twice in another must not even out in a total count.
  run python3 - "$CONTRACT" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
ids = [r["id"] for r in c["rules"]]
bad = []
for name, a in c["adapters"].items():
    cov = a.get("covers", [])
    if len(cov) != len(set(cov)):
        bad.append(f"{name}: a rule listed twice")
    for missing in sorted(set(ids) - set(cov)):
        bad.append(f"{name} does not claim {missing}")
    for extra in sorted(set(cov) - set(ids)):
        bad.append(f"{name} claims {extra}, which is not in the table")
print("\n".join(bad))
sys.exit(1 if bad else 0)
PY
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "the implementations named by the contract still exist" {
  # A rename that leaves the table pointing at a function nobody has is how a contract rots.
  while read -r impl; do
    [ -n "$impl" ] || continue
    file="${impl%%:*}"
    symbol="${impl#*:}"
    [ -f "$ROOT/$file" ] || { echo "missing implementation file: $file"; false; }
    if [ "$symbol" != "$impl" ]; then
      grep -qF -- "$symbol" "$ROOT/$file" || { echo "$file has no $symbol"; false; }
    fi
  done < <(grep -o '"implementation": "[^"]*"' "$CONTRACT" | sed 's/.*: "//; s/"$//')
}
