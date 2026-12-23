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
#
# Paranoid Tools, the window app — a separate, explicit mode:  bash verify-releases.sh --gui
# Checks the pinned release gui-v$GUI_VERSION, stopping at the first failure: Ed25519 signature
# of SHA256SUMS (the key above) → a one-line manifest naming exactly ParanoidTools-<pin>.dmg →
# the image (size-capped) matches it → on macOS only, before mounting: Developer ID of team
# TA24A89R8H, Gatekeeper, stapled ticket → mounted read-only in a private directory, the app
# (no symlinks) is com.dikairos.paranoidtools of the same team, Gatekeeper → its
# CFBundleShortVersionString == the pin. Same three results and exit codes as --rubis. Only the
# pinned release is checked; without its SHA256SUMS: "could not verify". Off macOS only Ed25519 + SHA-256 run,
# and the result says so. Any PT_VERIFY_* override prints a TEST RUN banner first — here and in the
# default mode (not in --rubis: they are read before it, but its result does not depend on them).
# Not defended, as for --rubis: a process that controls this script's environment (PATH decides
# which curl, ssh-keygen and shasum run; BASH_ENV, exported functions), and any process running
# as the same user, which can swap the image in the work directory between the checks.
# --gui-image FILE runs only the Apple and version checks on a local image: the pre-sign gate of
# .github/workflows/gui-sign.yml, not a user check (it proves nothing about what was published).
set +e   # every status below is tested by hand; "bash -e verify-releases.sh" must not cut a verdict short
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
    # --gui: the window app. Reasons are printed by the caller, so most keys print no newline.
    en:g_banner) printf '!!! TEST RUN: overrides are set (%s) — the key, source or tools are NOT the pinned ones; this result proves NOTHING about real releases !!!\n' "$2" ;;
    ru:g_banner) printf '!!! ТЕСТОВЫЙ ЗАПУСК: заданы подмены (%s) — ключ, источник или программы НЕ закреплённые; этот результат НИЧЕГО не доказывает о настоящих выпусках !!!\n' "$2" ;;
    en:g_head)   echo "Paranoid Tools (window app) — release check" ;;
    ru:g_head)   echo "Paranoid Tools (оконное приложение) — проверка выпуска" ;;
    en:g_head_local) echo "Paranoid Tools (window app) — pre-sign check of a local image (release workflow)" ;;
    ru:g_head_local) echo "Paranoid Tools (оконное приложение) — проверка локального образа перед подписью (релизный workflow)" ;;
    en:g_line)   printf '%s %s: %s — %s, version %s\n' "$2" "$3" "$4" "$5" "$6" ;;
    ru:g_line)   printf '%s %s: %s — %s, версия %s\n' "$2" "$3" "$4" "$5" "$6" ;;
    en:g_n_sig)  printf 'signature' ;;
    ru:g_n_sig)  printf 'подпись' ;;
    en:g_n_ver)  printf 'version' ;;
    ru:g_n_ver)  printf 'версия' ;;
    en:g_n_fresh) printf 'freshness' ;;
    ru:g_n_fresh) printf 'свежесть' ;;
    en:g_w_ok)   printf 'verified' ;;
    ru:g_w_ok)   printf 'проверено' ;;
    en:g_w_bad)  printf 'MISMATCH' ;;
    ru:g_w_bad)  printf 'НЕ СОВПАЛО' ;;
    en:g_w_cnv)  printf 'could not verify' ;;
    ru:g_w_cnv)  printf 'не удалось проверить' ;;
    en:g_s_bad)  printf 'Did NOT match: %s — do not trust this release.' "$2" ;;
    ru:g_s_bad)  printf 'Не совпало: %s — этому выпуску доверять нельзя.' "$2" ;;
    en:g_s_ok)   printf 'Established: %s.' "$2" ;;
    ru:g_s_ok)   printf 'Подтверждено: %s.' "$2" ;;
    en:g_s_open) printf 'Not established: %s.' "$2" ;;
    ru:g_s_open) printf 'Не подтверждено: %s.' "$2" ;;
    en:g_r_unchecked) printf 'not checked' ;;
    ru:g_r_unchecked) printf 'не проверялась' ;;
    en:g_r_nc_bad) printf 'not checked: the release did not pass the signature check' ;;
    ru:g_r_nc_bad) printf 'не проверялась: выпуск не прошёл проверку подписи' ;;
    en:g_r_nc_cnv) printf 'not checked: the signature check could not be completed' ;;
    ru:g_r_nc_cnv) printf 'не проверялась: проверку подписи не удалось довести до конца' ;;
    en:g_r_fresh) printf 'there is no trusted, time-limited statement of the latest release; a correctly signed old release can be served again, so "this is the newest release" cannot be established' ;;
    ru:g_r_fresh) printf 'нет доверенного источника актуальной версии с ограниченным сроком действия; старый подписанный выпуск можно подсовывать снова, поэтому «это последний выпуск» подтвердить нельзя' ;;
    en:g_r_nomanifest) printf 'the pinned release has no SHA256SUMS (not published yet, or published without one); the disk image was not downloaded' ;;
    ru:g_r_nomanifest) printf 'у закреплённого выпуска нет SHA256SUMS (ещё не опубликован или опубликован без него); образ не скачивался' ;;
    en:g_r_fetch) printf 'could not download %s: %s' "$2" "$3" ;;
    ru:g_r_fetch) printf 'не удалось скачать %s: %s' "$2" "$3" ;;
    en:g_r_local) printf 'cannot read the local image %s' "$2" ;;
    ru:g_r_local) printf 'не удалось прочитать локальный образ %s' "$2" ;;
    en:g_r_nosig) printf 'the release has a SHA256SUMS but no SHA256SUMS.sig — nothing in it can be trusted; the disk image was not downloaded' ;;
    ru:g_r_nosig) printf 'у выпуска есть SHA256SUMS, но нет SHA256SUMS.sig — ничему в нём верить нельзя; образ не скачивался' ;;
    en:g_r_sigbad) printf 'the manifest signature does NOT match the pinned release key; the disk image was not downloaded' ;;
    ru:g_r_sigbad) printf 'подпись манифеста НЕ совпала с закреплённым ключом релизов; образ не скачивался' ;;
    en:g_r_manifest) printf 'the signed manifest is not exactly one line "<SHA-256>  %s"; the disk image was not downloaded' "$2" ;;
    ru:g_r_manifest) printf 'подписанный манифест — не ровно одна строка «<SHA-256>  %s»; образ не скачивался' "$2" ;;
    en:g_r_toobig) printf 'the disk image is larger than the %s-byte limit; it was not checked' "$2" ;;
    ru:g_r_toobig) printf 'образ больше предела в %s байт; он не проверялся' "$2" ;;
    en:g_r_hash) printf 'the disk image does NOT match the SHA-256 in the signed manifest; it was not mounted' ;;
    ru:g_r_hash) printf 'образ НЕ совпал с SHA-256 из подписанного манифеста; он не подключался' ;;
    en:g_r_workdir) printf 'cannot create a private work directory in the per-user temporary directory (%s)' "$2" ;;
    ru:g_r_workdir) printf 'не удалось создать рабочий каталог в личном временном каталоге (%s)' "$2" ;;
    en:g_r_tool) printf 'could not run the system tool %s: %s' "$2" "$3" ;;
    ru:g_r_tool) printf 'не удалось запустить системную программу %s: %s' "$2" "$3" ;;
    en:g_r_dmgsign) printf "the disk image is not signed with team %s's Developer ID: %s" "$GUI_TEAM" "$2" ;;
    ru:g_r_dmgsign) printf 'образ не подписан Developer ID команды %s: %s' "$GUI_TEAM" "$2" ;;
    en:g_r_gatefail) printf 'Gatekeeper (spctl) could not assess, exit %s: %s' "$2" "$3" ;;
    ru:g_r_gatefail) printf 'Gatekeeper (spctl) не смог оценить, код %s: %s' "$2" "$3" ;;
    en:g_r_gate_dmg) printf 'Gatekeeper does not accept the disk image as notarized: %s' "$2" ;;
    ru:g_r_gate_dmg) printf 'Gatekeeper не принимает образ как нотаризованный: %s' "$2" ;;
    en:g_r_gate_app) printf 'Gatekeeper does not accept the app as notarized: %s' "$2" ;;
    ru:g_r_gate_app) printf 'Gatekeeper не принимает приложение как нотаризованное: %s' "$2" ;;
    en:g_r_staple) printf 'the stapled ticket could not be validated: %s' "$2" ;;
    ru:g_r_staple) printf 'приложенный билет нотаризации не удалось подтвердить: %s' "$2" ;;
    en:g_r_staple_bad) printf 'the stapled notarization ticket is invalid (stapler exit 65): %s' "$2" ;;
    ru:g_r_staple_bad) printf 'приложенный билет нотаризации недействителен (stapler, код 65): %s' "$2" ;;
    en:g_r_staple_revoked) printf 'the notarization ticket has been revoked by Apple (stapler exit 77): %s' "$2" ;;
    ru:g_r_staple_revoked) printf 'билет нотаризации отозван Apple (stapler, код 77): %s' "$2" ;;
    en:g_r_noos) printf 'cannot tell the operating system (uname failed or printed nothing)' ;;
    ru:g_r_noos) printf 'не удалось определить операционную систему (uname не сработал или ничего не вывел)' ;;
    en:g_r_need) printf 'the tool %s is not installed' "$2" ;;
    ru:g_r_need) printf 'не установлена программа %s' "$2" ;;
    en:g_r_read) printf 'could not measure %s (reading it or computing its SHA-256 failed)' "$2" ;;
    ru:g_r_read) printf 'не удалось измерить %s (не прочиталось или не вычислился SHA-256)' "$2" ;;
    en:g_r_signers) printf 'could not write the list of allowed signers' ;;
    ru:g_r_signers) printf 'не удалось записать список допустимых подписантов' ;;
    en:g_r_toobig_f) printf '%s is larger than the %s-byte limit; it was not checked' "$2" "$3" ;;
    ru:g_r_toobig_f) printf '%s больше предела в %s байт; он не проверялся' "$2" "$3" ;;
    en:g_r_ver_cnv) printf 'could not read the version of the app inside the image: %s' "$2" ;;
    ru:g_r_ver_cnv) printf 'не удалось прочитать версию приложения в образе: %s' "$2" ;;
    en:g_s_clean) printf ' Cleanup did not finish (see the note above), so the exit code is at least 2.' ;;
    ru:g_s_clean) printf ' Уборка не завершилась (см. внимание выше), поэтому код выхода не меньше 2.' ;;
    en:g_n_nostapler) printf '; the stapled ticket was not checked (stapler is part of the Xcode command line tools)' ;;
    ru:g_n_nostapler) printf '; приложенный билет нотаризации не проверялся (stapler входит в Xcode command line tools)' ;;
    en:g_r_mount) printf 'could not mount the disk image read-only: %s' "$2" ;;
    ru:g_r_mount) printf 'не удалось подключить образ только для чтения: %s' "$2" ;;
    en:g_r_noapp) printf 'the image has no plain %s/Contents/Info.plist (missing, or a symlink)' "$GUI_APP" ;;
    ru:g_r_noapp) printf 'в образе нет обычного файла %s/Contents/Info.plist (нет его, или это ссылка)' "$GUI_APP" ;;
    en:g_r_appsign) printf 'the app in the image is not %s signed by team %s: %s' "$GUI_BUNDLE" "$GUI_TEAM" "$2" ;;
    ru:g_r_appsign) printf 'приложение в образе — не %s с подписью команды %s: %s' "$GUI_BUNDLE" "$GUI_TEAM" "$2" ;;
    en:g_r_sig_mac) printf 'the manifest is signed by the pinned release key and the image matches it byte for byte; Apple accepts the image and the app as notarized Developer ID code of team %s; the app is %s%s' "$GUI_TEAM" "$GUI_BUNDLE" "$2" ;;
    ru:g_r_sig_mac) printf 'манифест подписан закреплённым ключом релизов, образ совпал с ним байт в байт; Apple принимает образ и приложение как нотаризованный код Developer ID команды %s; приложение — %s%s' "$GUI_TEAM" "$GUI_BUNDLE" "$2" ;;
    en:g_r_sig_local) printf 'Apple accepts the image and the app as notarized Developer ID code of team %s; the app is %s%s (a local image: no signed manifest is part of this check)' "$GUI_TEAM" "$GUI_BUNDLE" "$2" ;;
    ru:g_r_sig_local) printf 'Apple принимает образ и приложение как нотаризованный код Developer ID команды %s; приложение — %s%s (локальный образ: подписанный манифест в эту проверку не входит)' "$GUI_TEAM" "$GUI_BUNDLE" "$2" ;;
    en:g_r_sig_other) printf "the manifest is signed by the pinned release key and the image matches it byte for byte; Apple's checks (Developer ID, notarization, the app inside) were NOT run — they need macOS" ;;
    ru:g_r_sig_other) printf 'манифест подписан закреплённым ключом релизов, образ совпал с ним байт в байт; проверки Apple (Developer ID, нотаризация, приложение внутри) НЕ выполнялись — для них нужен macOS' ;;
    en:g_r_needmac) printf 'not checked: reading the app inside the image needs macOS' ;;
    ru:g_r_needmac) printf 'не проверялась: прочитать приложение внутри образа можно только на macOS' ;;
    en:g_r_ver_ok) printf 'the app inside the image is %s, the pinned version' "$GUI_VERSION" ;;
    ru:g_r_ver_ok) printf 'приложение в образе — %s, закреплённая версия' "$GUI_VERSION" ;;
    en:g_r_ver_bad) printf 'the pinned version is %s, the app inside the image is %s' "$GUI_VERSION" "$2" ;;
    ru:g_r_ver_bad) printf 'закреплённая версия — %s, а приложение в образе — %s' "$GUI_VERSION" "$2" ;;
    en:g_n_mounted) printf 'Note: the disk image is still mounted at %s; detach it with: hdiutil detach -force "%s"\n' "$2" "$2" ;;
    ru:g_n_mounted) printf 'Внимание: образ остался подключён в %s; отключите: hdiutil detach -force "%s"\n' "$2" "$2" ;;
    en:g_n_workdir) printf 'Note: the work directory was not removed: %s\n' "$2" ;;
    ru:g_n_workdir) printf 'Внимание: рабочий каталог не удалён: %s\n' "$2" ;;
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

# Paranoid Tools, the window app (--gui; --gui-image FILE is the pre-sign gate of gui-sign.yml).
# Pinned; .github/workflows/gui-sign.yml refuses to sign a tag that differs from it.
GUI_VERSION="0.2.2"
GUI_TEAM="TA24A89R8H"
GUI_BUNDLE="com.dikairos.paranoidtools"
GUI_APP="ParanoidTools.app"   # what gui/macos-app/build.sh builds and make-dmg.sh puts in the image

# Any PT_VERIFY_* replaces a trust anchor, the source or the tools — in --gui, --gui-image and the
# default mode alike: say so before anything else. (--rubis has returned above: PT_VERIFY_PUBKEY and
# PT_VERIFY_BASE are assigned before it, but its result does not depend on them.)
# compgen returns 1 when nothing matches: "|| true" so that "bash -e" does not stop here.
overrides="$(compgen -v PT_VERIFY_ || true)"   # no external tool: the banner must not depend on PATH
[[ -n "$overrides" ]] && t g_banner "${overrides//$'\n'/ }"

if [[ "${1:-}" == "--gui" || "${1:-}" == "--gui-image" ]]; then
  GUI_MAX="${PT_VERIFY_GUI_MAX:-536870912}"   # 512 MiB; the 0.2.1 image is a few MB
  IMG_NAME="ParanoidTools-$GUI_VERSION.dmg"
  LOCAL=0; [[ "$1" == "--gui-image" ]] && LOCAL=1
  # Apple's tools by absolute path, never via PATH; PT_VERIFY_TOOLS (tests) replaces all of them.
  # stapler only from the selected developer dir: /usr/bin/stapler is an xcrun shim that pops an
  # installer dialog on a Mac without developer tools.
  gtool() {
    if [[ -n "${PT_VERIFY_TOOLS:-}" ]]; then printf '%s/%s\n' "$PT_VERIFY_TOOLS" "$1"; return; fi
    case "$1" in
      spctl) echo /usr/sbin/spctl ;;
      stapler) local d; d="$(/usr/bin/env -u DEVELOPER_DIR /usr/bin/xcode-select -p 2>/dev/null)" && [[ -n "$d" ]] \
                 && echo "$d/usr/bin/stapler" || echo /nonexistent/stapler ;;
      *) echo "/usr/bin/$1" ;;
    esac
  }
  # Runs a tool: RC = exit status (126/127 cannot run, >128 killed by a signal), ALL = output, OUT = its last line.
  gx() { ALL="$("$(gtool "$1")" "${@:2}" 2>&1 </dev/null)"; RC=$?; OUT="${ALL##*$'\n'}"; }
  gc() { if [[ -t 1 ]]; then printf '\033[%sm%s\033[0m' "$1" "$2"; else printf '%s' "$2"; fi; }

  SIG=cnv; SIG_WHY="$(t g_r_unchecked)"; VER=cnv; VER_WHY="$(t g_r_unchecked)"
  W=""; MNT=""; GDIRTY=0; GSIG=0
  # GDIRTY=1: the image could not be detached or the work directory removed — never exit 0 then.
  gcleanup() {
    trap 'GSIG=1' INT TERM HUP   # a signal must not cut the cleanup short, and is not forgotten
    if [[ -n "$MNT" ]]; then
      local m="$MNT" mounts; MNT=""
      gx hdiutil detach "$m"; [[ "$RC" -eq 0 ]] || gx hdiutil detach -force "$m"
      # Gone only when the mount table could be read and no longer lists it; otherwise keep the
      # work directory too (it holds the mount point).
      if [[ "$RC" -ne 0 ]] && { ! mounts="$(/sbin/mount)" || [[ "$mounts" == *" on $m ("* ]]; }; then
        t g_n_mounted "$m"; W=""; GDIRTY=1
      fi
    fi
    if [[ -n "$W" ]]; then rm -rf "$W" 2>/dev/null || { t g_n_workdir "$W"; GDIRTY=1; }; W=""; fi
  }
  trap gcleanup EXIT
  trap 'exit 2' INT TERM HUP
  gfinish() {
    gcleanup
    local now i n=3 mark word ok="" bad="" open="" sum=""
    now="$(date -u '+%Y-%m-%d %H:%M UTC')"
    local -a st=("$SIG" "$VER" cnv) why=("$SIG_WHY" "$VER_WHY" "$(t g_r_fresh)")
    local -a nm=("$(t g_n_sig)" "$(t g_n_ver)" "$(t g_n_fresh)")
    if [[ "$LOCAL" -eq 1 ]]; then t g_head_local; n=2; else t g_head; fi
    for ((i = 0; i < n; i++)); do
      case "${st[i]}" in
        ok)  mark="$(gc 32 "✓")"; word="$(t g_w_ok)"; ok="${ok:+$ok, }${nm[i]}" ;;
        bad) mark="$(gc 31 "✗")"; word="$(t g_w_bad)"; bad="${bad:+$bad, }${nm[i]}" ;;
        *)   mark="$(gc 33 "?")"; word="$(t g_w_cnv)"; open="${open:+$open, }${nm[i]}" ;;
      esac
      t g_line "$mark" "${nm[i]}" "$word" "$now" "$GUI_VERSION"
      printf '    %s\n' "${why[i]}"
    done
    [[ -n "$bad" ]] && sum="$(t g_s_bad "$bad")"
    [[ -n "$ok" ]] && sum="${sum:+$sum }$(t g_s_ok "$ok")"
    [[ -n "$open" ]] && sum="${sum:+$sum }$(t g_s_open "$open")"
    [[ "$GDIRTY" -eq 1 && -z "$bad" ]] && sum="$sum$(t g_s_clean)"
    printf '%s\n' "$sum"
    if [[ -n "$bad" ]]; then exit 1; elif [[ -n "$open" || "$GDIRTY" -eq 1 || "$GSIG" -eq 1 ]]; then exit 2; else exit 0; fi
  }
  # The check ends at the first failure: $1 = bad (MISMATCH) or cnv (could not verify).
  gstop() { SIG="$1"; SIG_WHY="$2"; VER=cnv; VER_WHY="$(t "g_r_nc_$1")"; gfinish; }
  # curl into $2 with a size cap $3: 0 ok, 4 HTTP 404, 63 over the cap, 1 anything else; GERR says why.
  gfetch() {
    local code rc
    code="$(curl -fsSLS --proto-redir =https --retry 2 --retry-delay 1 --max-filesize "$3" \
              -w '%{http_code}' -o "$2" "$BASE/gui-v$GUI_VERSION/$1" 2>"$W/curl.err")"
    rc=$?
    GERR="curl $rc: $(tail -n 1 "$W/curl.err")"
    [[ "$rc" -eq 0 ]] && return 0
    [[ "$code" == 404 ]] && return 4
    [[ "$rc" -eq 63 ]] && return 63
    return 1
  }

  # Every measurement is checked on its own: one that failed is "could not verify", never a verdict.
  num='^[0-9]+$'; hex64='^[0-9a-f]{64}$'
  gsize() { # file: SIZE = its byte count on disk
    SIZE="$(wc -c < "$1")" && SIZE="${SIZE//[[:space:]]/}" && [[ "$SIZE" =~ $num ]] \
      || gstop cnv "$(t g_r_read "${1##*/}")"
  }

  if ! OS="$("$(gtool uname)" 2>/dev/null)" || [[ -z "$OS" ]]; then gstop cnv "$(t g_r_noos)"; fi
  if [[ "$OS" == Darwin ]]; then
    # Private work directory (mktemp: 0700) in the per-user temporary directory from getconf —
    # never TMPDIR, which whoever starts this script can point anywhere. Ours, not writable by others.
    p="$(/usr/bin/getconf DARWIN_USER_TEMP_DIR 2>/dev/null)" && p="$(cd -- "$p" 2>/dev/null && pwd -P)"
    perms="$(ls -ld "${p:-/nonexistent}" 2>/dev/null)"
    if [[ -z "$p" || ! -d "$p" || ! -O "$p" || "${perms:5:1}" == w || "${perms:8:1}" == w ]] \
       || ! W="$(mktemp -d "$p/paranoid-verify.XXXXXX")"; then
      W=""; gstop cnv "$(t g_r_workdir "${p:-?}")"
    fi
  else
    [[ "$LOCAL" -eq 1 ]] && gstop cnv "$(t g_r_needmac)"
    W="$(mktemp -d)" || gstop cnv "$(t g_r_workdir "mktemp")"
  fi
  IMG="$W/$IMG_NAME"

  if [[ "$LOCAL" -eq 1 ]]; then
    if [[ ! -f "${2:-}" ]] || ! cp -- "$2" "$IMG"; then gstop cnv "$(t g_r_local "${2:-}")"; fi
  else
    # Only this mode downloads and verifies: its tools are checked here, not for --gui-image.
    for tool in curl ssh-keygen; do
      command -v "$tool" >/dev/null 2>&1 || gstop cnv "$(t g_r_need "$tool")"
    done
    if command -v shasum >/dev/null 2>&1; then SHA() { shasum -a 256 "$@"; }
    elif command -v sha256sum >/dev/null 2>&1; then SHA() { sha256sum "$@"; }
    else gstop cnv "$(t g_r_need "shasum / sha256sum")"; fi
    # a. The signed manifest of the pinned tag. No manifest = the pinned release is not signed (yet).
    #    The 64 KiB caps hold on the bytes on disk too: older curl ignores --max-filesize on a stream.
    gfetch SHA256SUMS "$W/SHA256SUMS" 65536
    case $? in 0) ;; 4) gstop cnv "$(t g_r_nomanifest)" ;; *) gstop cnv "$(t g_r_fetch SHA256SUMS "$GERR")" ;; esac
    gsize "$W/SHA256SUMS"; (( SIZE <= 65536 )) || gstop cnv "$(t g_r_toobig_f SHA256SUMS 65536)"
    msize="$SIZE"
    gfetch SHA256SUMS.sig "$W/SHA256SUMS.sig" 65536
    case $? in 0) ;; 4) gstop bad "$(t g_r_nosig)" ;; *) gstop cnv "$(t g_r_fetch SHA256SUMS.sig "$GERR")" ;; esac
    gsize "$W/SHA256SUMS.sig"; (( SIZE <= 65536 )) || gstop cnv "$(t g_r_toobig_f SHA256SUMS.sig 65536)"
    # b. Ed25519 over the manifest, against the pinned key, namespace "file" (as release.yml signs).
    #    126/127 (cannot run) and 129-254 (killed by a signal) are no verdict on the signature.
    #    Known limit: ssh-keygen answers 255 both for a bad signature and for a file it could not
    #    read; both are reported as a mismatch (exit 1) — the safe side, never a pass.
    printf '%s namespaces="file" %s\n' "$PRINCIPAL" "$PUB" 2>/dev/null > "$W/allowed_signers" \
      || gstop cnv "$(t g_r_signers)"
    ssh-keygen -Y verify -f "$W/allowed_signers" -I "$PRINCIPAL" -n file \
      -s "$W/SHA256SUMS.sig" < "$W/SHA256SUMS" >/dev/null 2>&1
    rc=$?
    if (( rc == 126 || rc == 127 || (rc >= 129 && rc <= 254) )); then
      gstop cnv "$(t g_r_tool ssh-keygen "exit $rc")"
    fi
    (( rc == 0 )) || gstop bad "$(t g_r_sigbad)"
    # c. Exactly one line, for exactly this image, nothing before or after it.
    line="$(head -n 1 < "$W/SHA256SUMS")" || gstop cnv "$(t g_r_read SHA256SUMS)"
    re='^([0-9a-f]{64})  (.+)$'
    if [[ "$line" =~ $re ]]; then want="${BASH_REMATCH[1]}"; name="${BASH_REMATCH[2]}"; else want=""; name=""; fi
    if [[ -z "$want" || "$name" != "$IMG_NAME" ]] || (( msize != ${#line} + 1 )); then
      gstop bad "$(t g_r_manifest "$IMG_NAME")"
    fi
    # d. The image, size-capped (curl, then the bytes on disk), and its SHA-256.
    gfetch "$IMG_NAME" "$IMG" "$GUI_MAX"
    case $? in 0) ;; 63) gstop cnv "$(t g_r_toobig "$GUI_MAX")" ;; *) gstop cnv "$(t g_r_fetch "$IMG_NAME" "$GERR")" ;; esac
    gsize "$IMG"; (( SIZE <= GUI_MAX )) || gstop cnv "$(t g_r_toobig "$GUI_MAX")"
    got="$(SHA "$IMG")" || gstop cnv "$(t g_r_read "$IMG_NAME")"
    got="${got%% *}"
    [[ "$got" =~ $hex64 ]] || gstop cnv "$(t g_r_read "$IMG_NAME")"
    [[ "$got" == "$want" ]] || gstop bad "$(t g_r_hash)"
    # g. Not macOS: Ed25519 + SHA-256 only, and the result says so.
    if [[ "$OS" != Darwin ]]; then
      SIG=ok; SIG_WHY="$(t g_r_sig_other)"; VER=cnv; VER_WHY="$(t g_r_needmac)"; gfinish
    fi
  fi
  chmod 400 "$IMG"

  # e. Apple's checks of the image itself, before it is mounted. "-R =<text>": the leading "="
  #    makes codesign read the requirement as text, not as a file path.
  DEVID='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists'
  DEVID+=' and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
  DEVID+=" and certificate leaf[subject.OU] = \"$GUI_TEAM\""
  # codesign(1): 0 valid, 1 verification failed, 3 requirement not satisfied; 2 (bad arguments)
  # and anything else (cannot run, killed by a signal) gave no verdict.
  gsign() { # what-for-the-reason, codesign args…
    local key="$1"; shift
    gx codesign "$@"
    [[ "$RC" -eq 0 || "$RC" -eq 1 || "$RC" -eq 3 ]] || gstop cnv "$(t g_r_tool codesign "exit $RC: $OUT")"
    (( RC == 0 )) || gstop bad "$(t "$key" "$OUT")"
  }
  # spctl(8): 0 accepted, 3 denied; anything else (or killed by a signal) gave no verdict.
  ggate() { # reason-key, spctl args…
    local key="$1"; shift
    gx spctl --assess "$@"
    [[ "$RC" -eq 0 || "$RC" -eq 3 ]] || gstop cnv "$(t g_r_gatefail "$RC" "$OUT")"
    [[ "$RC" -eq 0 && "$ALL" == *"source=Notarized Developer ID"* ]] || gstop bad "$(t "$key" "$OUT")"
  }
  gsign g_r_dmgsign --verify --strict -R "=$DEVID" "$IMG"
  ggate g_r_gate_dmg --type open --context context:primary-signature -vv "$IMG"
  note=""
  if [[ -x "$(gtool stapler)" ]]; then
    # stapler(1) DIAGNOSTICS: 65 EX_DATAERR "the ticket data is invalid" and 77 EX_NOPERM "the ticket
    # has been revoked" are verdicts; anything else (66 EX_NOINPUT is ambiguous, 68 EX_NOHOST is the
    # ticketing service, a signal) gave none.
    gx stapler validate "$IMG"
    (( RC != 65 )) || gstop bad "$(t g_r_staple_bad "$OUT")"
    (( RC != 77 )) || gstop bad "$(t g_r_staple_revoked "$OUT")"
    (( RC == 0 )) || gstop cnv "$(t g_r_staple "exit $RC: $OUT")"
  else
    note="$(t g_n_nostapler)"
  fi

  # f. Read-only, not browsable, no auto-open, at a mount point inside the private work directory.
  mkdir -m 700 "$W/mnt" || gstop cnv "$(t g_r_mount "mkdir")"
  MNT="$W/mnt"   # set before attaching: gcleanup detaches whatever got mounted, even on a signal
  gx hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$W/mnt" "$IMG"
  [[ "$RC" -eq 0 ]] || gstop cnv "$(t g_r_mount "$OUT")"
  APPP="$W/mnt/$GUI_APP"; PL="$APPP/Contents/Info.plist"
  # No symlink on the way to Info.plist: one could point outside the image.
  if [[ -L "$APPP" || ! -d "$APPP" || -L "$APPP/Contents" || ! -d "$APPP/Contents" || -L "$PL" || ! -f "$PL" ]]; then
    gstop bad "$(t g_r_noapp)"
  fi
  gsign g_r_appsign --verify --deep --strict -R "=$DEVID and identifier \"$GUI_BUNDLE\"" "$APPP"
  ggate g_r_gate_app --type execute -vv "$APPP"
  SIG=ok
  if [[ "$LOCAL" -eq 1 ]]; then SIG_WHY="$(t g_r_sig_local "$note")"; else SIG_WHY="$(t g_r_sig_mac "$note")"; fi
  gx plutil -extract CFBundleShortVersionString raw -o - "$PL"
  # Only a version that was read and differs is a MISMATCH; a failed extraction is no verdict.
  if (( RC != 0 )); then VER=cnv; VER_WHY="$(t g_r_ver_cnv "exit $RC: $OUT")"
  elif [[ "$ALL" == "$GUI_VERSION" ]]; then VER=ok; VER_WHY="$(t g_r_ver_ok)"
  else VER=bad; VER_WHY="$(t g_r_ver_bad "$ALL")"; fi
  gfinish
fi

for tool in curl ssh-keygen; do
  command -v "$tool" >/dev/null 2>&1 || { t need "$tool"; exit 1; }
done
# Cross-platform sha256: shasum (macOS) or sha256sum (Linux).
if command -v shasum >/dev/null 2>&1; then SHA() { shasum -a 256 "$@"; }
elif command -v sha256sum >/dev/null 2>&1; then SHA() { sha256sum "$@"; }
else t need "shasum / sha256sum"; exit 1; fi

W="$(mktemp -d)" && [[ -n "$W" ]] || { t need "mktemp -d"; exit 1; }   # never write under an empty $W
trap 'rm -rf "$W"' EXIT
printf '%s namespaces="file" %s\n' "$PRINCIPAL" "$PUB" > "$W/allowed_signers"

PASS=0; FAIL=0
# Pins of the current release tags (kept in sync with docs/RELEASE-STATE.md).
for spec in ${PT_VERIFY_SPECS-securetrash:0.5.19 vaultwatch:0.1.24 panic:0.1.22 ghostdraft:0.1.27 seedsplit:0.5.13}; do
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
