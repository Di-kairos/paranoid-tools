# One source of versions. The audit of 2026-09-07 (F08) found user-facing install docs pinned to
# versions two releases behind the code — a reader who follows them installs something other than
# what the page describes. release.yml already keeps install.sh, the umbrella version map and
# verify-releases.sh in lockstep with the tag; prose was the part nobody checked.
#
# Only install instructions are checked — a release-download URL and a `<TOOL>_VERSION=` pin.
# Historical mentions ("since v0.3.0", changelogs) are none of this test's business.

setup() { ROOT="${BATS_TEST_DIRNAME}/.."; }

_tool_version() { grep -m1 -E '^VERSION=' "$ROOT/$1/$1" | sed 's/.*=//;s/"//g'; }

_docs_of() {
  local t="$1" f
  for f in "$t/README.md" "$t/README.ru.md" "$t/SECURITY.md" "$t/windows/README.md"; do
    [ -f "$ROOT/$f" ] && printf '%s\n' "$ROOT/$f"
  done
}

@test "release-download URLs in the tool docs point at the current version" {
  local t v bad=""
  for t in securetrash vaultwatch panic ghostdraft seedsplit; do
    v="$(_tool_version "$t")"
    while read -r f; do
      while read -r hit; do
        [ -z "$hit" ] && continue
        [[ "$hit" == "$t-v$v" ]] || bad="${bad}${f#$ROOT/}: $hit (code says $v)"$'\n'
      done < <(grep -ohE "$t-v[0-9]+\.[0-9]+\.[0-9]+" "$f" || true)
    done < <(_docs_of "$t")
  done
  [ -z "$bad" ] || { printf '%s' "$bad"; false; }
}

@test "the <TOOL>_VERSION pin examples match the current version" {
  local spec t var v bad=""
  for spec in securetrash:ST_VERSION vaultwatch:VW_VERSION panic:PANIC_VERSION \
              ghostdraft:GHOSTDRAFT_VERSION seedsplit:SEEDSPLIT_VERSION; do
    t="${spec%%:*}"; var="${spec##*:}"; v="$(_tool_version "$t")"
    while read -r f; do
      while read -r hit; do
        [ -z "$hit" ] && continue
        [[ "$hit" == "$var=$v" ]] || bad="${bad}${f#$ROOT/}: $hit (code says $v)"$'\n'
      done < <(grep -ohE "$var=[0-9]+\.[0-9]+\.[0-9]+" "$f" || true)
    done < <(_docs_of "$t")
  done
  [ -z "$bad" ] || { printf '%s' "$bad"; false; }
}

@test "the Windows port reports the same version as the bash tool" {
  # The ports keep their OWN $VERSION, and `<tool> version` is what the launcher reads to decide
  # whether an update is available (Get-PnToolVersion -> Get-PnUpdateSummary). A port left on the
  # previous number makes the banner claim an update forever, on a machine that is already current
  # — and that is exactly what shipped in the fourth cut: four releases whose Windows half
  # answered the old version. The release gate watches five places; this is the sixth.
  local t v pv bad=""
  for t in securetrash vaultwatch panic ghostdraft seedsplit; do
    v="$(_tool_version "$t")"
    pv="$(grep -m1 -E '^\$VERSION = ' "$ROOT/$t/windows/$t.ps1" | sed "s/.*= *'//;s/'.*//")"
    [[ "$pv" == "$v" ]] || bad="${bad}$t/windows/$t.ps1: \$VERSION = '$pv' (code says $v)"$'\n'
  done
  [ -z "$bad" ] || { printf '%s' "$bad"; false; }
}

@test "a page that shows a pipe-install also shows the verify-then-run path" {
  # `curl … | bash` / `irm … | iex` execute the installer before the reader sees a byte of it.
  # The tool READMEs may show it as the quick form, because they put the verify-then-run block
  # (pinned key, ssh-keygen -Y verify, read it, then run) right next to it and say plainly what
  # piping costs. A page that shows only the pipe — as securetrash's landing page did until the
  # 2026-09-07 audit (F08) — teaches the weaker path as if it were the path.
  local f bad=""
  while read -r f; do
    [ -z "$f" ] && continue
    grep -q 'ssh-keygen -Y verify' "$f" || bad="${bad}${f#$ROOT/}"$'\n'
  done < <(grep -rlE 'curl [^|]*\| *(bash|sh)|irm [^|]*\| *iex' \
             "$ROOT"/README.md "$ROOT"/README.ru.md "$ROOT"/GUIDE.md "$ROOT"/ИНСТРУКЦИЯ.md \
             "$ROOT"/*/README.md "$ROOT"/*/README.ru.md "$ROOT"/*/windows/README.md \
             "$ROOT"/*/docs/index.html 2>/dev/null || true)
  [ -z "$bad" ] || { printf 'pipe-install without the verify-then-run path:\n%s' "$bad"; false; }
}

# The share format in the docs is an example a reader copies expectations from, and it drifted:
# GUIDE and ИНСТРУКЦИЯ still printed an SSS2 template long after the code moved to SSS3 with a
# parity field (audit 2026-09-07, §16.7). Version pins were already guarded; the wire format was
# not. Only example TEMPLATES are checked — they are the lines carrying the literal `<setid>`,
# so prose about reading legacy SSS2 shares stays untouched.
@test "share-format examples in the docs use the current wire format" {
  local current bad=""
  current="$(grep -o 'SSS[0-9]\+-\${setid_hex}' "$ROOT/seedsplit/seedsplit" | head -1 | sed 's/-.*//')"
  [ -n "$current" ]
  while read -r hit; do
    case "$hit" in *"$current-<setid>"*) ;; *) bad="$bad$hit"$'\n' ;; esac
  done < <(grep -rn 'SSS[0-9]\+-<setid>' \
             "$ROOT"/README.md "$ROOT"/README.ru.md "$ROOT"/GUIDE.md "$ROOT"/ИНСТРУКЦИЯ.md \
             "$ROOT"/seedsplit/README.md "$ROOT"/seedsplit/README.ru.md 2>/dev/null || true)
  [ -z "$bad" ] || { echo "superseded share format in docs (current is $current):"; echo "$bad"; false; }
}

# The window app's image checksum is copied by hand into three pages, and it drifted: after
# gui-v0.2.2 both top-level READMEs still printed the 0.2.1 image's SHA-256 under the 0.2.2
# download command (external audit, 2026-12-23) — a reader who compares gets a false alarm, or
# learns to ignore one. The pair "image version + checksum" in the READMEs must be one, and must be
# the one docs/RELEASE-STATE.md records for that release (written there from the built image).
@test "the window app image version and checksum in the READMEs match the release record" {
  local f n vers="" sums="" bad="" nosum="" v sum rec
  for f in README.md README.ru.md gui/README.md; do
    n="$(grep -oE 'ParanoidTools-[0-9]+\.[0-9]+\.[0-9]+\.dmg' "$ROOT/$f" | sort -u)"
    [ -n "$n" ] || bad="${bad}$f: no ParanoidTools-X.Y.Z.dmg"$'\n'
    vers="${vers}${n}"$'\n'
    n="$(grep -A2 -E 'ParanoidTools-[0-9]+\.[0-9]+\.[0-9]+\.dmg' "$ROOT/$f" | grep -oE '\b[0-9a-f]{64}\b' | sort -u)"
    [ -n "$n" ] || nosum="${nosum}$f "
    sums="${sums}${n}"$'\n'
  done
  vers="$(printf '%s' "$vers" | grep -v '^$' | sort -u)"
  sums="$(printf '%s' "$sums" | grep -v '^$' | sort -u)"
  [ "$(printf '%s\n' "$vers" | wc -l | tr -d ' ')" -eq 1 ] || bad="${bad}different image versions: $(printf '%s' "$vers" | tr '\n' ' ')"$'\n'
  # The release commit bumps the version before the image exists: then NO page may show a
  # checksum (an old one next to the new version is the defect above). All or none.
  if [ -z "$sums" ]; then
    [ -z "$bad" ] || { printf '%s' "$bad"; false; }
    return 0
  fi
  [ -z "$nosum" ] || bad="${bad}checksum missing in: $nosum(the others show one)"$'\n'
  [ "$(printf '%s\n' "$sums" | wc -l | tr -d ' ')" -eq 1 ] || bad="${bad}different checksums: $(printf '%s' "$sums" | tr '\n' ' ')"$'\n'
  [ -z "$bad" ] || { printf '%s' "$bad"; false; }
  v="${vers#ParanoidTools-}"; v="${v%.dmg}"; sum="$sums"
  # The record: `ParanoidTools-X.Y.Z.dmg`, sha256 `<hex>` — on the same line or the next.
  rec="$(grep -A1 -F "\`ParanoidTools-$v.dmg\`" "$ROOT/docs/RELEASE-STATE.md" | grep -oE '\b[0-9a-f]{64}\b' | head -1)"
  [ -n "$rec" ] || { echo "docs/RELEASE-STATE.md: no record of ParanoidTools-$v.dmg with its sha256"; false; }
  [ "$rec" = "$sum" ] || { echo "READMEs show $sum for $v, the release record says $rec"; false; }
}
