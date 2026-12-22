# ghostdraft.ps1 — ephemeral draft for sensitive text (Paranoid Tools),
# Windows port (BETA). Mirror of the macOS version (bash). Baseline: Windows PowerShell 5.1.
#
# Write/view a seed/password/key so that after closing, as few traces as possible
# remain in the usual places (editor backups, recent docs, clipboard).
#
# HONESTLY (easy to slide into snake oil — we do NOT promise "zero traces"):
#   - By DEFAULT the draft is typed into the console and never reaches disk at all: no file,
#     no editor, nothing to shred. An external editor needs a file, so it is opt-in via $EDITOR.
#   - Windows has NO built-in RAM disk (unlike macOS hdiutil ram://). So on the $EDITOR path the
#     fallback draft lands in a TEMPORARY FILE ON DISK (ACL for the current user only) +
#     best-effort overwrite-shred. On an SSD overwriting is NO guarantee (wear-leveling).
#     Real ephemerality exists only inside an open securetrash vault (BitLocker VHDX:
#     encrypted at rest; crypto-shred = securetrash vault destroy). Hence the priority: GHOSTDRAFT_DIR → open vault → on-disk fallback.
#   - Notepad (the old default) saves UNSAVED tabs into TabState on disk, where the copy outlives
#     the shred; ghostdraft warns and refuses to delete those files, since they hold the user's
#     unrelated notes too. That artifact is the reason the console is the default now.
#   - the OS may keep the pagefile (swap) and console scrollback — we list them honestly.
#   - --clipboard for a seed is dangerous (Win+V clipboard history + Cloud Clipboard sync into
#     the Microsoft account) — OFF by default, with a warning. There is NO background auto-clear
#     (on Windows it is unreliable: clipboard cmdlets need STA, a background job doesn't provide
#     it) — clear it manually.
#
# BETA: the logic is covered by Pester (external effects — editor/shred/clipboard — are mocked);
# behavior on real hardware with exotic editors/locales is not widely road-tested.

$VERSION = '0.1.27'

# --- configurable primitives (mirror of bash GHOSTDRAFT_*/ST_VAULT_VOLUME) ---
# Root of the open securetrash vault. securetrash.ps1 mounts the VHDX on the FIRST FREE
# letter (not a fixed V:) and writes it into the <vault>.mount sidecar — we read it the
# same way windows/paranoid.ps1 does. Otherwise a draft with a secret silently drifted into
# the on-disk fallback while a live vault was open (AUDIT_2026-08-03 P0-3). ST_VAULT_VOLUME
# overrides manually.
function Get-GdVaultVolume {
    if ($env:ST_VAULT_VOLUME) { return $env:ST_VAULT_VOLUME }
    $vaultPath = if ($env:ST_VAULT_PATH) { $env:ST_VAULT_PATH } else {
        $homeDir = if ($env:USERPROFILE) { $env:USERPROFILE } elseif ($env:HOME) { $env:HOME } else { $null }
        if ($homeDir) { Join-Path $homeDir 'SecureVault.vhdx' } else { $null }
    }
    if ($vaultPath) {
        $sidecar = "$vaultPath.mount"
        try {
            if (Test-Path -LiteralPath $sidecar) {
                $m = (Get-Content -LiteralPath $sidecar -Raw -ErrorAction Stop).Trim()
                # The sidecar is a hint, not proof: it could have survived a rough detach,
                # with the letter reused by an unrelated volume. Trust only with an attached VHDX.
                if ($m -and (Test-GdVaultAttached -VaultPath $vaultPath)) { return $m }
            }
        } catch { }   # unreadable sidecar = no hint; the normal fallback below
    }
    return 'V:\'   # legacy default: vaults created before the sidecar existed
}

# Is the VHDX attached right now — best-effort: without Get-DiskImage (non-Windows test run)
# or on error we cannot disprove it → trust the sidecar (no worse than the old V:\ heuristic).
function Test-GdVaultAttached {
    param([string]$VaultPath)
    if (-not $VaultPath -or -not (Test-Path -LiteralPath $VaultPath)) { return $false }
    if (-not (Get-Command Get-DiskImage -ErrorAction SilentlyContinue)) { return $true }
    try { return [bool](Get-DiskImage -ImagePath $VaultPath -ErrorAction Stop).Attached } catch { return $true }
}

# --- locale: en by default; ru / uk — if ST_LANG (or, when it is unset, the system UI locale) starts with 'ru' / 'uk' ---
function Get-GdLocale {
    $want = if ($env:ST_LANG) { $env:ST_LANG } else { $PSUICulture }
    if ($want -match '^(?i)ru') { return 'ru' }
    if ($want -match '^(?i)uk') { return 'uk' }
    return 'en'
}
$script:GD_LOCALE = if ($env:ST_LOCALE) { $env:ST_LOCALE } else { Get-GdLocale }

# --- output helpers: data — stdout (Write-Output); warnings/errors — stderr ---
function Write-GdInfo { param([string]$Msg) Write-Output "[+] $Msg" }
function Write-GdWarn { param([string]$Msg) [Console]::Error.WriteLine("[!] $Msg") }
function Write-GdErr  { param([string]$Msg) [Console]::Error.WriteLine("[x] $Msg") }

# --- exit via an exception (Pester-safe: does not kill the host session) ---
class GdExit : System.Exception {
    [int]$Code
    GdExit([int]$code) : base("GdExit:$code") { $this.Code = $code }
}
function Stop-GdCommand { param([int]$Code = 1) throw [GdExit]::new($Code) }

# --- confirm: true only on an exact 'yes'; ST_ASSUME_YES=1 bypasses (tests/scripts) ---
function Confirm-Gd {
    param([string]$Prompt)
    if ($env:ST_ASSUME_YES -eq '1') { return $true }
    $suffix = if ($script:GD_LOCALE -in 'ru', 'uk') { '[введи yes]' } else { '[type yes]' }
    $ans = Read-Host "$Prompt $suffix"
    return ($ans -eq 'yes')
}

# --- i18n (ghostdraft string table; mirror of bash t(), trace locations adapted for Windows) ---
function T {
    param([string]$Key, [string]$A)
    $loc = $script:GD_LOCALE
    switch ("${loc}:${Key}") {
        'en:unknown_cmd'    { return "Unknown command: $A" }
        'ru:unknown_cmd'    { return "Неизвестная команда: $A" }
        'uk:unknown_cmd'    { return "Невідома команда: $A" }
        'en:pipe_scrollback'{ return 'Shown above. Nothing written to disk — but the console buffer still holds it; clear it (close the window / Clear-Host) when done.' }
        'ru:pipe_scrollback'{ return 'Показано выше. На диск ничего не записано — но в буфере консоли текст остаётся; очисти его (закрой окно / Clear-Host), когда закончишь.' }
        'uk:pipe_scrollback'{ return 'Показано вище. На диск нічого не записано — але в буфері консолі текст лишається; очисти його (закрий вікно / Clear-Host), коли закінчиш.' }
        'en:new_loc_vault'  { return "Draft inside the open securetrash vault ($A) — encrypted; once the vault is closed only ciphertext remains, and securetrash vault destroy crypto-shreds it." }
        'ru:new_loc_vault'  { return "Черновик внутри открытого vault securetrash ($A) — зашифрован; после закрытия vault на диске только шифротекст, а securetrash vault destroy делает crypto-shred." }
        'uk:new_loc_vault'  { return "Чернетка всередині відкритого vault securetrash ($A) — зашифрована; після закриття vault на диску лише шифротекст, а securetrash vault destroy робить crypto-shred." }
        'en:new_loc_override'{ return "Draft in GHOSTDRAFT_DIR ($A) — you chose this path; its on-disk safety is on you." }
        'ru:new_loc_override'{ return "Черновик в GHOSTDRAFT_DIR ($A) — путь выбран тобой; безопасность на диске на твоей совести." }
        'uk:new_loc_override'{ return "Чернетка в GHOSTDRAFT_DIR ($A) — шлях обрав ти; безпека на диску на твоєму сумлінні." }
        'en:new_loc_fallback'{ return "No open vault — falling back to an ON-DISK temp file ($A), ACL-locked to you. Windows has no built-in RAM disk, so this is NOT real ephemeral memory: shred is best-effort overwrite (no guarantee on SSD). For a real guarantee, open a securetrash vault first." }
        'ru:new_loc_fallback'{ return "Vault не открыт — fallback во ВРЕМЕННЫЙ ФАЙЛ НА ДИСКЕ ($A), ACL только для тебя. На Windows нет встроенного RAM-диска, так что это НЕ настоящая эфемерная память: shred — best-effort overwrite (на SSD без гарантии). Для реальной гарантии сначала открой vault securetrash." }
        'uk:new_loc_fallback'{ return "Vault не відкрито — fallback у ТИМЧАСОВИЙ ФАЙЛ НА ДИСКУ ($A), ACL лише для тебе. У Windows немає вбудованого RAM-диска, тож це НЕ справжня ефемерна памʼять: shred — best-effort overwrite (на SSD без гарантії). Для реальної гарантії спершу відкрий vault securetrash." }
        'en:new_residue'    { return 'Draft shredded and editor backups cleaned. CANNOT scrub: console scrollback, the OS pagefile (swap), and a vim ~/.viminfo if you used vim — handle those yourself.' }
        'ru:new_residue'    { return 'Черновик удалён, editor-бэкапы вычищены. НЕ могу вычистить: scrollback консоли, pagefile (swap) ОС и ~/.viminfo от vim (если использовал vim) — это на тебе.' }
        'uk:new_residue'    { return 'Чернетку видалено, editor-бекапи вичищено. НЕ можу вичистити: scrollback консолі, pagefile (swap) ОС і ~/.viminfo від vim (якщо ти ним користувався) — це на тобі.' }
        'en:console_prompt' { return 'Type the draft below. It is held in this process only - NOTHING is written to disk. To finish: a single dot . on its own line, then Enter (Ctrl-Z then Enter also works).' }
        'ru:console_prompt' { return 'Пиши черновик ниже. Он живёт только в этом процессе — на диск НЕ пишется НИЧЕГО. Закончить: точка . одна на строке, затем Enter (Ctrl-Z и Enter тоже работают).' }
        'uk:console_prompt' { return 'Пиши чернетку нижче. Вона живе тільки в цьому процесі — на диск НЕ пишеться НІЧОГО. Закінчити: крапка . сама в рядку, потім Enter (Ctrl-Z і Enter теж працюють).' }
        'en:console_done'   { return 'Draft gone: the console was cleared and the text died with this process. Nothing was written to disk, so there is nothing to shred. Still outside our reach: the OS pagefile, and the console scrollback if your terminal keeps its own copy.' }
        'ru:console_done'   { return 'Черновика больше нет: консоль очищена, текст умер вместе с процессом. На диск ничего не писалось — и стирать нечего. Вне досягаемости по-прежнему: pagefile ОС и scrollback консоли, если терминал хранит собственную копию.' }
        'uk:console_done'   { return 'Чернетки більше немає: консоль очищено, текст зник разом із процесом. На диск нічого не писалося — тож і стирати нічого. Поза досяжністю, як і раніше: pagefile ОС і scrollback консолі, якщо термінал тримає власну копію.' }
        'en:editor_optin'   { return "EDITOR is set ($A) - the draft goes into a FILE on disk for it to open. That is the older, weaker path; unset EDITOR to type the draft straight into this console instead, where it never touches disk." }
        'ru:editor_optin'   { return "Задан EDITOR ($A) — черновик уйдёт в ФАЙЛ на диске, чтобы редактор его открыл. Это старый, более слабый путь; убери EDITOR, и черновик будет набираться прямо в консоли, вообще не касаясь диска." }
        'uk:editor_optin'   { return "Задано EDITOR ($A) — чернетка піде у ФАЙЛ на диску, щоб редактор її відкрив. Це старий, слабший шлях; прибери EDITOR, і чернетка набиратиметься просто в консолі, взагалі не торкаючись диска." }
        'en:editor_notepad' { return 'DANGER: Notepad on Windows 11 saves the contents of UNSAVED tabs to disk (%LOCALAPPDATA%\Packages\Microsoft.WindowsNotepad_*\LocalState\TabState). That copy survives the shred below, and forensic tooling reads it. ghostdraft will NOT delete those files - they also hold your other, unrelated notes. Use a different EDITOR, or leave EDITOR unset and type into the console.' }
        'ru:editor_notepad' { return 'ОПАСНО: «Блокнот» в Windows 11 сохраняет содержимое НЕСОХРАНЁННЫХ вкладок на диск (%LOCALAPPDATA%\Packages\Microsoft.WindowsNotepad_*\LocalState\TabState). Эта копия переживёт shred ниже, и её читают форензик-инструменты. Удалять эти файлы ghostdraft НЕ будет — там же лежат твои другие, посторонние заметки. Возьми другой EDITOR или убери EDITOR совсем и набирай в консоли.' }
        'uk:editor_notepad' { return 'НЕБЕЗПЕЧНО: «Блокнот» у Windows 11 зберігає вміст НЕЗБЕРЕЖЕНИХ вкладок на диск (%LOCALAPPDATA%\Packages\Microsoft.WindowsNotepad_*\LocalState\TabState). Ця копія переживе shred нижче, і її читають форензик-інструменти. Видаляти ці файли ghostdraft НЕ буде — там лежать і твої інші, сторонні нотатки. Візьми інший EDITOR або прибери EDITOR зовсім і набирай у консолі.' }
        'en:editor_wait'    { return 'Press Enter HERE once the editor is closed - the draft is shredded then. (Some editors, Notepad among them, hand control back immediately; without this the draft would be shredded while you were still typing.)' }
        'ru:editor_wait'    { return 'Нажми Enter ЗДЕСЬ, когда закроешь редактор — тогда черновик будет уничтожен. (Часть редакторов, и «Блокнот» в их числе, отдаёт управление сразу; без этой паузы черновик стёрся бы, пока ты ещё печатаешь.)' }
        'uk:editor_wait'    { return 'Натисни Enter ТУТ, коли закриєш редактор — тоді чернетку буде знищено. (Частина редакторів, і «Блокнот» серед них, повертає керування одразу; без цієї паузи чернетка стерлася б, поки ти ще друкуєш.)' }
        'en:clip_danger'    { return 'DANGER: --clipboard copies the secret to the system clipboard. Clipboard history (Win+V) keeps copies, and Cloud Clipboard syncs it to your Microsoft account / other devices. There is NO background auto-clear on Windows — clear it yourself.' }
        'ru:clip_danger'    { return 'ОПАСНО: --clipboard кладёт секрет в системный буфер. История буфера (Win+V) хранит копии, а Cloud Clipboard синкает его в твой аккаунт Microsoft / на другие устройства. Фоновой авто-очистки на Windows НЕТ — чисти сам.' }
        'uk:clip_danger'    { return 'НЕБЕЗПЕЧНО: --clipboard кладе секрет у системний буфер обміну. Історія буфера (Win+V) зберігає копії, а Cloud Clipboard синхронізує його з твоїм обліковим записом Microsoft / іншими пристроями. Фонового автоочищення у Windows НЕМАЄ — очисти сам.' }
        'en:clip_confirm'   { return 'Copy to clipboard anyway?' }
        'ru:clip_confirm'   { return 'Всё равно скопировать в буфер?' }
        'uk:clip_confirm'   { return 'Усе одно скопіювати в буфер?' }
        'en:clip_set'       { return 'Copied to clipboard. Clear it yourself when done (Win+V history is NOT auto-purged).' }
        'ru:clip_set'       { return 'Скопировано в буфер. Очисти сам, когда закончишь (история Win+V НЕ чистится автоматически).' }
        'uk:clip_set'       { return 'Скопійовано в буфер. Очисти сам, коли закінчиш (історія Win+V НЕ чиститься автоматично).' }
        'en:clip_cancelled' { return 'Clipboard skipped.' }
        'ru:clip_cancelled' { return 'Буфер пропущен.' }
        'uk:clip_cancelled' { return 'У буфер не скопійовано.' }
        default             { return $Key }
    }
}

function Get-GdUsage {
    if ($script:GD_LOCALE -eq 'uk') {
        return @'
Usage: ghostdraft <command> [args]

Commands:
  new [--clipboard]   Набрати ефемерну чернетку просто в консолі — на диск не пишеться
                      нічого. Якщо задано $EDITOR, чернетка йде у файл (у відкритому
                      vault / on-disk fallback), а на виході — shred + чищення editor-історії.
  pipe                Читати stdin, друкувати в термінал, на диск НЕ писати нічого
                      (напр. Get-Clipboard | ghostdraft pipe).
  version             Показати версію

Прапорці:
  --yes               Не питати підтверджень (те саме, що ST_ASSUME_YES=1)

ghostdraft НЕ обіцяє «нуль слідів» там, де ОС може лишити копію (pagefile,
scrollback консолі) — перелічуємо чесно. --clipboard типово ВИМК.
'@
    }
    if ($script:GD_LOCALE -eq 'ru') {
        return @'
Usage: ghostdraft <command> [args]

Commands:
  new [--clipboard]   Набрать эфемерный черновик прямо в консоли — на диск не пишется
                      ничего. Если задан $EDITOR, черновик уходит в файл (в открытом
                      vault / on-disk fallback), а по выходу — shred + чистка editor-истории.
  pipe                Читать stdin, печатать в терминал, на диск НЕ писать ничего
                      (напр. Get-Clipboard | ghostdraft pipe).
  version             Показать версию

ghostdraft НЕ обещает «ноль следов» там, где ОС может оставить копию (pagefile,
scrollback консоли) — перечисляем честно. --clipboard по умолчанию ВЫКЛ.
'@
    }
    return @'
Usage: ghostdraft <command> [args]

Commands:
  new [--clipboard]   Type an ephemeral draft straight into this console - nothing is
                      written to disk. With $EDITOR set the draft goes into a file
                      instead (open vault / on-disk fallback), shredded on exit.
  pipe                Read stdin, print to the terminal, write NOTHING to disk
                      (e.g. Get-Clipboard | ghostdraft pipe).
  version             Show the version

Flags:
  --yes               Skip confirmation prompts (same as ST_ASSUME_YES=1)

ghostdraft does NOT promise "zero traces" where the OS may keep a copy (pagefile,
console scrollback) — those are listed honestly. --clipboard is OFF by default.
'@
}

# === pipe — read stdin, print to the terminal, write NOTHING to disk ===
# The safest mode: nothing is created on disk. We honestly warn that the console scrollback
# still holds the text. We print raw (no extra newline) — pipe fidelity.
function Invoke-GdPipe {
    param([string]$Text)
    if ($null -ne $Text -and $Text.Length -gt 0) { [Console]::Out.Write($Text) }
    Write-GdWarn (T 'pipe_scrollback')
}

# === new: ephemeral draft + shred + editor-residue cleanup ===

# End of the draft: a lone dot, or real end-of-input (Ctrl-Z + Enter).
# Ctrl-Z alone was the contract until a live user could not get out of it: the console echoed
# ^Z as text and the draft never ended, and he typed a lone dot on its own line trying to escape
# (live Windows run, s47). A dot is what he reached for, so a dot is what ends it - the same
# lesson as the vim exit on macOS: a wedged user is fixed by a mechanism, not by better wording.
# ponytail: a draft whose own last line is a single dot cannot be typed here; the prompt says so.
function Test-GdDraftEnd {
    param($Line)
    if ($null -eq $Line) { return $true }        # real EOF - Ctrl-Z + Enter, or a redirected stdin
    return ([string]$Line).Trim() -eq '.'
}
# Read the draft from the console, to end-of-input. Wrapper for Mock.
# This is the whole point of the console path: the text exists as a string in this process and
# nowhere else - no temp file, no editor, and so no editor residue to chase afterwards.
function Read-GdConsoleDraft {
    $sb = New-Object System.Text.StringBuilder
    while ($true) {
        # Input marker: without it the cursor sat on a blank line and the user could not tell
        # he was already typing the draft (s54). stderr, like every other prompt - stdout stays clean.
        [Console]::Error.Write('> ')
        $line = [Console]::In.ReadLine()
        if (Test-GdDraftEnd -Line $line) { break }
        [void]$sb.AppendLine($line)
    }
    return $sb.ToString()
}

# Wipe what the user just typed off the screen. Wrapper for Mock.
function Clear-GdConsole { try { Clear-Host } catch { } }

# Wait for the human, not for the process. Notepad on Windows 11 is single-instance: when one is
# already open, the process we start exits at once and -Wait returns immediately - the draft was
# being shredded while the user was still typing into it. No process-tree forensics can settle
# this for every editor; one Enter can. Wrapper for Mock.
function Confirm-GdEditorClosed {
    Write-GdWarn (T 'editor_wait')
    try { [void][Console]::In.ReadLine() } catch { }
}


# Is the volume mounted and writable? (directory + writable). Crude but honest:
# we do not write to a path that merely looks like a vault.
function Test-GdWritableDir {
    param([string]$Path)
    if (-not $Path) { return $false }
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return $false }
    # Write probe: create and delete a zero-byte file.
    $probe = Join-Path $Path (".gd-probe-" + [Guid]::NewGuid().ToString('N'))
    try {
        New-Item -ItemType File -Path $probe -Force -ErrorAction Stop | Out-Null
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        return $true
    } catch { return $false }
}

# Pick a directory for the draft. Returns @{ Dir; Kind } (kind: override|vault|fallback).
# Priority: GHOSTDRAFT_DIR → open vault (ST_VAULT_VOLUME) → on-disk secure-temp fallback.
function Get-GdDraftLocation {
    $ov = $env:GHOSTDRAFT_DIR
    if ($ov) {
        New-Item -ItemType Directory -Path $ov -Force -ErrorAction SilentlyContinue | Out-Null
        if (Test-GdWritableDir $ov) { return @{ Dir = $ov; Kind = 'override' } }
    }
    $vaultVol = Get-GdVaultVolume
    if (Test-GdWritableDir $vaultVol) {
        return @{ Dir = $vaultVol; Kind = 'vault' }
    }
    $tmp = New-GdSecureTempDir
    return @{ Dir = $tmp; Kind = 'fallback' }
}

# Create a temp directory with an ACL for the current user only (inheritance disabled).
# Best-effort: if the ACL could not be set — the directory is still created (with a warning).
function New-GdSecureTempDir {
    $dir = Join-Path $env:TEMP ("ghostdraft-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    try {
        $acl = Get-Acl -LiteralPath $dir
        $acl.SetAccessRuleProtection($true, $false)   # disable inheritance, drop inherited rules
        # By SID, not by name: a name has to be resolved against the domain/machine, which can
        # fail or resolve to something else entirely (renamed account, unreachable DC) — and a
        # failed ACL here means the draft sits in %TEMP% with inherited permissions.
        # securetrash's Set-StPrivateAcl has always used the SID; this matches it.
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
            $me, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
        Set-Acl -LiteralPath $dir -AclObject $acl
    } catch {
        Write-GdWarn "ACL on the temp dir could not be tightened (continuing): $dir"
    }
    return $dir
}

# Create the draft file in the directory (zero-byte, ACL inherited from the protected directory).
function New-GdDraftFile {
    param([string]$Dir)
    $f = Join-Path $Dir (".ghostdraft." + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType File -Path $f -Force | Out-Null
    return $f
}

# Launch the editor on the file, wait for it to close (mocked in tests).
function Invoke-GdEditor {
    param([string]$Path)
    $editor = if ($env:EDITOR) { $env:EDITOR } else { 'notepad' }
    Start-Process -FilePath $editor -ArgumentList $Path -Wait -NoNewWindow
}

# Overwrite and delete a file. We prefer securetrash shred (its honest logic);
# otherwise fallback: overwrite with random bytes + delete (best-effort on SSD, no guarantee).
function Invoke-GdShred {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return }
    $st = Get-Command 'securetrash' -ErrorAction SilentlyContinue
    if ($st) {
        # Save and restore the user's value: previously finally removed the variable
        # entirely, so ST_ASSUME_YES=1 set by the caller vanished after the shred.
        $prevAssumeYes = $env:ST_ASSUME_YES
        try {
            $env:ST_ASSUME_YES = '1'
            & securetrash shred $Path 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) { return }
        } catch { } finally {
            if ($null -eq $prevAssumeYes) { Remove-Item Env:\ST_ASSUME_YES -ErrorAction SilentlyContinue }
            else { $env:ST_ASSUME_YES = $prevAssumeYes }
        }
    }
    try {
        $len = (Get-Item -LiteralPath $Path).Length
        if ($len -gt 0) {
            $buf = New-Object byte[] $len
            (New-Object System.Security.Cryptography.RNGCryptoServiceProvider).GetBytes($buf)
            [System.IO.File]::WriteAllBytes($Path, $buf)
        }
    } catch { }
    Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
}

# Remove editor residue next to the draft: vim swap/undo, nano backup. HONESTLY: ~/.viminfo,
# the pagefile and the scrollback we CANNOT selectively scrub (see new_residue).
function Clear-GdEditorResidue {
    param([string]$Path)
    if (-not $Path) { return }
    $dir = Split-Path -Parent $Path
    $base = Split-Path -Leaf $Path
    $cands = @(".$base.swp", ".$base.swo", ".$base.swn", ".$base.un~", "$base~")
    foreach ($c in $cands) {
        Remove-Item -LiteralPath (Join-Path $dir $c) -Force -ErrorAction SilentlyContinue
    }
}

# Put the draft into the system clipboard with an explicit confirmation (dangerous). $false —
# clipboard untouched (the caller proceeds with the shred). On Windows there is NO background auto-clear.
function Set-GdClipboardText {
    param([string]$Text)
    Write-GdWarn (T 'clip_danger')
    if (-not (Confirm-Gd (T 'clip_confirm'))) { Write-GdWarn (T 'clip_cancelled'); return $false }
    Set-Clipboard -Value $Text
    Write-GdInfo (T 'clip_set')
    return $true
}

function Set-GdClipboardDraft {
    param([string]$Path)
    return (Set-GdClipboardText -Text (Get-Content -LiteralPath $Path -Raw))
}

# Remove the fallback temp directory entirely (after the file shred).
function Remove-GdTempDir {
    param([string]$Dir)
    if ($Dir -and (Test-Path -LiteralPath $Dir)) {
        Remove-Item -LiteralPath $Dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# The draft never reaches disk: typed into this console, optionally copied to the clipboard,
# then the screen is cleared and the string dies with the process. Nothing is created, so
# nothing has to be shredded - and on Windows a shred is best-effort anyway.
function Invoke-GdNewInConsole {
    param([bool]$UseClipboard)
    Write-GdWarn (T 'console_prompt')
    $text = Read-GdConsoleDraft
    try {
        if ($UseClipboard -and $text) { Set-GdClipboardText -Text $text | Out-Null }
    } finally {
        $text = $null
        Clear-GdConsole
    }
    Write-GdWarn (T 'console_done')
}

function Invoke-GdNew {
    param([string[]]$ArgList)
    $useClip = $false
    foreach ($a in $ArgList) {
        switch ($a) {
            '--clipboard' { $useClip = $true }
            default { Write-GdErr (T 'unknown_cmd' $a); Stop-GdCommand 1 }
        }
    }

    # No EDITOR is the DEFAULT, and it is the safe one. The old default was Notepad, which on
    # Windows 11 writes the contents of unsaved tabs into TabState on disk - a documented
    # forensic artifact that outlives the shred, i.e. exactly what this tool promises not to
    # leave behind. An external editor is now something you ask for by name.
    if (-not $env:EDITOR) {
        Invoke-GdNewInConsole -UseClipboard $useClip
        return
    }
    Write-GdWarn (T 'editor_optin' $env:EDITOR)
    if ($env:EDITOR -match '(?i)notepad') { Write-GdWarn (T 'editor_notepad') }

    $loc = Get-GdDraftLocation
    $dir = $loc.Dir
    $kind = $loc.Kind
    $tempDirToRemove = if ($kind -eq 'fallback') { $dir } else { $null }
    $f = New-GdDraftFile -Dir $dir

    switch ($kind) {
        'vault'    { Write-GdInfo (T 'new_loc_vault' $dir) }
        'override' { Write-GdWarn (T 'new_loc_override' $dir) }
        'fallback' { Write-GdWarn (T 'new_loc_fallback' $dir) }
    }

    try {
        Invoke-GdEditor -Path $f
        # Only after the human says the editor is gone: -Wait cannot be trusted (see the function).
        Confirm-GdEditorClosed
        if ($useClip) { Set-GdClipboardDraft -Path $f | Out-Null }
        Write-GdWarn (T 'new_residue')
    } finally {
        Invoke-GdShred -Path $f
        Clear-GdEditorResidue -Path $f
        Remove-GdTempDir -Dir $tempDirToRemove
    }
}

function Invoke-GdVersion { Write-Output "ghostdraft $VERSION (Windows, beta)" }

function Invoke-GdMain {
    param([string[]]$Argv)
    try {
        # --yes anywhere in the arguments == ST_ASSUME_YES=1 (the securetrash contract).
        # After `--` arguments are literal (mirror of bash).
        if ($Argv -and ($Argv -contains '--yes')) {
            $kept = @(); $literal = $false
            foreach ($a in $Argv) {
                if (-not $literal -and $a -eq '--yes') { $env:ST_ASSUME_YES = '1'; continue }
                if ($a -eq '--') { $literal = $true }
                $kept += $a
            }
            $Argv = $kept
        }
        $cmd = if ($Argv -and $Argv.Count -ge 1) { $Argv[0] } else { '' }
        if (-not $cmd) { Write-Output (Get-GdUsage); exit 1 }
        $rest = @(if ($Argv.Count -ge 2) { $Argv[1..($Argv.Count - 1)] } else { @() })
        switch ($cmd) {
            { $_ -in 'version', '-v', '--version' } { Invoke-GdVersion }
            { $_ -in 'help', '--help', '-h' }       { Write-Output (Get-GdUsage) }
            'pipe' {
                # Read the whole of stdin from the console (redirect-safe); empty → warn only.
                Invoke-GdPipe -Text ([Console]::In.ReadToEnd())
            }
            'new'  { Invoke-GdNew -ArgList $rest }
            default { Write-GdErr (T 'unknown_cmd' $cmd); [Console]::Error.WriteLine((Get-GdUsage)); exit 1 }
        }
    } catch [GdExit] {
        exit $_.Exception.Code
    }
}

# Dot-source guard: under `. ghostdraft.ps1` (Pester) main does NOT run; ST_NO_MAIN=1 silences it too.
if ($MyInvocation.InvocationName -ne '.' -and -not $env:ST_NO_MAIN) {
    # A console prints in its OEM codepage, and none of them holds the whole Ukrainian alphabet:
    # on cp866 (what a Ukrainian or Russian Windows gives a console) every "і" came out as "?",
    # and on cp437 all of the Cyrillic did (live Windows run, s76). So UTF-8 while we talk to
    # the screen. Not when stdout or stderr is redirected: whoever reads the pipe decodes it in
    # the codepage the console had, and switching under them would garble what used to arrive
    # intact. Put back on the way out - the console outlives us and belongs to the user.
    $enc0 = $null
    try {
        if (-not [Console]::IsOutputRedirected -and -not [Console]::IsErrorRedirected) {
            $enc0 = [Console]::OutputEncoding
            [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        }
    } catch { $enc0 = $null }
    try { Invoke-GdMain -Argv $args }
    finally { if ($enc0) { try { [Console]::OutputEncoding = $enc0 } catch { } } }
}
