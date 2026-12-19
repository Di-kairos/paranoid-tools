#!/usr/bin/env bash
# verify-releases.sh — signature + integrity check of the published releases of all 5 tools.
#
# The repository is public: assets are fetched with plain `curl`, no `gh`, no token —
# "don't trust, verify" is available to anyone, not just the owner. For every tool:
#   1) curl SHA256SUMS + SHA256SUMS.sig + every signed file of the release;
#   2) ssh-keygen -Y verify — the Ed25519 signature of the manifest against the
#      embedded pubkey (authenticity);
#   3) sha256 -c — each file matches the signed manifest byte for byte (integrity).
# Prints ✓/✗ per tool. Run:  bash verify-releases.sh
#
# A release ships FOUR signed files (see .github/workflows/release.yml): the tool
# itself, its PowerShell twin, and both installers. All four are checked: an
# installer nobody verifies is the same supply-chain hole as an unverified tool.
# Anything short of "signature verified AND every file matched" is a ✗ — a file
# that did not download is an INCOMPLETE check, never a pass. Reporting it as one
# is what this script existed to prevent (audit 2026-09-07, F04).
#
# Rubis Music — a separate, explicit mode:  bash verify-releases.sh --rubis
# It runs the helper rubis-verify/rubis-verify that sits next to this script (never one
# found via PATH) and passes on its output and exit code: three results — signature,
# version, freshness — each verified / mismatch / could not verify; exit 0 all verified,
# 1 a mismatch, 2 incomplete (always 2 or 1 today: freshness cannot be verified yet).
# Rubis is signed with raw Ed25519 (Sparkle), which neither ssh-keygen nor the system
# LibreSSL can check, hence the helper. Build it from source, from the repository root
# (needs only the Xcode command line tools; Foundation + CryptoKit, no packages), then sign
# it with the hardened runtime so dyld ignores DYLD_INSERT_LIBRARIES — a helper without it
# is refused:
#   swiftc -O -o rubis-verify/rubis-verify rubis-verify/rubis-verify.swift
#   codesign -f -s - -o runtime rubis-verify/rubis-verify
# Not defended: a process that controls this script's own environment (BASH_ENV, exported
# functions) — run rubis-verify/rubis-verify directly when the environment is not trusted;
# and any process running as the same user, which can replace the helper or swap the image
# in its work directory.
# The default mode below (the five tools) does not use the helper and is unchanged.
set -uo pipefail

# The three PT_VERIFY_* overrides exist so the regression test can point the script
# at a local fixture release signed with a throwaway key. Unset in normal use.
PUB="${PT_VERIFY_PUBKEY:-ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH9DVd0vNOwa5hyr9gShaCWoNOVnUsrdHVO/WE0wCZkT}"
PRINCIPAL="releases@paranoid-tools"
# All releases live in the monorepo under per-tool prefixed tags.
BASE="${PT_VERIFY_BASE:-https://github.com/Di-kairos/paranoid-tools/releases/download}"

# English by default, Russian when asked: PT_LANG → ST_LANG → $LC_ALL/$LANG (as install.sh).
case "${PT_LANG:-${ST_LANG:-${LC_ALL:-${LANG:-}}}}" in ru*) L=ru ;; *) L=en ;; esac
t() {
  case "$L:$1" in
    en:need)     printf 'needs %s\n' "$2" ;;
    ru:need)     printf 'нужен %s\n' "$2" ;;
    en:fetch)    printf '\033[31m✗ download failed: %s\033[0m\n' "$2" ;;
    ru:fetch)    printf '\033[31m✗ не скачалось: %s\033[0m\n' "$2" ;;
    en:sig_bad)  printf '\033[31m✗ signature did NOT verify\033[0m\n' ;;
    ru:sig_bad)  printf '\033[31m✗ подпись НЕ прошла\033[0m\n' ;;
    en:ok)       printf '\033[32m✓ signature + %d/%d files match\033[0m\n' "$2" "$3" ;;
    ru:ok)       printf '\033[32m✓ подпись + %d/%d файла верны\033[0m\n' "$2" "$3" ;;
    en:mismatch) printf '\033[31m✗ does NOT match the manifest: %s\033[0m\n' "$2" ;;
    ru:mismatch) printf '\033[31m✗ НЕ совпало с манифестом: %s\033[0m\n' "$2" ;;
    en:total)    printf '\nTotal: \033[32m%d ✓\033[0m  \033[31m%d ✗\033[0m\n' "$2" "$3" ;;
    ru:total)    printf '\nИтог: \033[32m%d ✓\033[0m  \033[31m%d ✗\033[0m\n' "$2" "$3" ;;
    en:all_ok)   echo "Every release is correctly signed and every file matches its manifest." ;;
    ru:all_ok)   echo "Все релизы подписаны корректно, и все файлы соответствуют манифесту." ;;
    en:nothing)  echo "Nothing to verify — not a single release was checked." ;;
    ru:nothing)  echo "Проверять было нечего — ни один релиз не проверен." ;;
    en:problems) echo "There are problems — see ✗." ;;
    ru:problems) echo "Есть проблемы — см. ✗." ;;
    en:no_helper) printf '\033[33m? Rubis Music: could not verify: helper missing (%s)\033[0m\nBuild it:\n%s\n' "$2" "$RV_BUILD" ;;
    ru:no_helper) printf '\033[33m? Rubis Music: не удалось проверить: нет помощника (%s)\033[0m\nСоберите его:\n%s\n' "$2" "$RV_BUILD" ;;
    en:no_runtime) printf '\033[33m? Rubis Music: could not verify: the helper was not built with the hardened runtime (%s)\033[0m\nBuild it:\n%s\n' "$2" "$RV_BUILD" ;;
    ru:no_runtime) printf '\033[33m? Rubis Music: не удалось проверить: помощник собран без hardened runtime (%s)\033[0m\nСоберите его:\n%s\n' "$2" "$RV_BUILD" ;;
  esac
}

if [[ "${1:-}" == "--rubis" ]]; then
  helper="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/rubis-verify/rubis-verify"
  RV_BUILD='  swiftc -O -o rubis-verify/rubis-verify rubis-verify/rubis-verify.swift
  codesign -f -s - -o runtime rubis-verify/rubis-verify'
  [[ -f "$helper" && -x "$helper" ]] || { t no_helper "$helper"; exit 2; }
  # Without the hardened runtime dyld loads DYLD_INSERT_LIBRARIES into the helper.
  # codesign must describe the helper; only the CodeDirectory line counts, and only its
  # numeric flags: the runtime bit is 0x10000 (the names in parentheses are not read).
  if sig="$(/usr/bin/codesign -d --verbose=4 "$helper" 2>&1)"; then
    while IFS= read -r line; do
      [[ "$line" == "CodeDirectory "* ]] || continue
      if [[ "$line" =~ \ flags=0x([0-9a-f]{1,8})([^0-9a-f]|$) ]] && (( 16#${BASH_REMATCH[1]} & 0x10000 )); then
        exec "$helper"
      fi
      break
    done <<< "$sig"
  fi
  t no_runtime "$helper"; exit 2
fi

for tool in curl ssh-keygen; do
  command -v "$tool" >/dev/null 2>&1 || { t need "$tool"; exit 1; }
done
# Cross-platform sha256: shasum (macOS) or sha256sum (Linux).
if command -v shasum >/dev/null 2>&1; then SHA() { shasum -a 256 "$@"; }
elif command -v sha256sum >/dev/null 2>&1; then SHA() { sha256sum "$@"; }
else t need "shasum / sha256sum"; exit 1; fi

W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
printf '%s namespaces="file" %s\n' "$PRINCIPAL" "$PUB" > "$W/allowed_signers"

PASS=0; FAIL=0
# Pins of the current release tags (kept in sync with docs/RELEASE-STATE.md).
for spec in ${PT_VERIFY_SPECS-securetrash:0.5.18 vaultwatch:0.1.22 panic:0.1.20 ghostdraft:0.1.26 seedsplit:0.5.11}; do
  t="${spec%%:*}"; ver="${spec##*:}"; tag="${t}-v${ver}"; d="$W/$t"; mkdir -p "$d"
  rel="$BASE/$tag"
  printf '%-12s %-20s ' "$t" "$tag"

  # Every asset is fetched separately, so a failure names exactly WHAT did not
  # download and why (curl exit code + last stderr line) instead of a vague
  # "network?". `-S` surfaces the curl error (`-s` alone would swallow it);
  # `--retry` covers transient DNS/timeout/429/5xx.
  files=("$t" "install.sh" "$t.ps1" "install.ps1")
  fetch_fail=""
  for asset in SHA256SUMS SHA256SUMS.sig "${files[@]}"; do
    cerr="$(curl -fsSLS --retry 2 --retry-delay 1 "$rel/$asset" -o "$d/$asset" 2>&1)" && continue
    fetch_fail="$asset — curl $?: ${cerr##*$'\n'}"; break
  done
  if [[ -n "$fetch_fail" ]]; then
    t fetch "$fetch_fail"; FAIL=$((FAIL+1)); continue
  fi

  # (1) authenticity: the signature of the sums manifest.
  if ! ssh-keygen -Y verify -f "$W/allowed_signers" -I "$PRINCIPAL" -n file \
         -s "$d/SHA256SUMS.sig" < "$d/SHA256SUMS" >/dev/null 2>&1; then
    t sig_bad; FAIL=$((FAIL+1)); continue
  fi

  # (2) integrity: every file matches the signed manifest. A file the manifest
  # does not mention counts as a miss too — an unlisted file is unsigned.
  bad=""; ok=0
  for f in "${files[@]}"; do
    want="$(grep -E "  ${f//./\\.}\$" "$d/SHA256SUMS" | awk '{print $1}')"
    got="$(cd "$d" && SHA "$f" | awk '{print $1}')"
    if [[ -n "$want" && "$want" == "$got" ]]; then ok=$((ok+1)); else bad="${bad:+$bad, }$f"; fi
  done
  if [[ -z "$bad" ]]; then
    t ok "$ok" "${#files[@]}"; PASS=$((PASS+1))
  else
    t mismatch "$bad"; FAIL=$((FAIL+1))
  fi
done

t total "$PASS" "$FAIL"
if [[ "$FAIL" -eq 0 && "$PASS" -gt 0 ]]; then
  t all_ok
elif [[ "$PASS" -eq 0 && "$FAIL" -eq 0 ]]; then
  t nothing; exit 1
else
  t problems; exit 1
fi
