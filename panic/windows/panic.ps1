# panic.ps1 — one-step kill-switch (Paranoid Tools), Windows port (BETA).
# Mirror of the macOS (bash) version. Baseline: Windows PowerShell 5.1 (no PS7-only syntax).
#
# Scenario: border crossing / coercion / "someone is coming". A single `panic now` HIDES and
# LOCKS: locks unlocked BitLocker volumes, dismounts VeraCrypt volumes, clears the
# clipboard and locks the screen (P/Invoke `user32!LockWorkStation`). `--hard` also
# kills cloud daemons (OneDrive/Dropbox/Google Drive) and clears Recent items.
#
# HONESTLY (as in the bash version): panic HIDES and LOCKS, but does NOT destroy and does NOT wipe
# the pagefile (for destruction — securetrash). Forced locking/dismounting with open files
# may corrupt data — a deliberate panic-mode trade-off (hiding matters more). BitLocker lock
# requires admin and works only for data volumes with auto-unlock disabled (not the system drive);
# VeraCrypt dismount requires veracrypt.exe on PATH. A missing mechanism is not an error
# (best-effort, like pkill in bash). The full core comes in later packs; see README "Scope & limitations".
#
# BETA: logic is covered by Pester (system primitives are mocked); behavior on real hardware with
# exotic locales/BitLocker/VeraCrypt configurations is not widely field-tested.

$VERSION = '0.1.21'

# --- configurable primitives (mirror of bash PANIC_*; overridable for tests) ---
# VeraCrypt CLI process name (on PATH). Cloud daemons and the Recent items directory are below.
$script:PN_VERACRYPT = if ($env:PANIC_VERACRYPT) { $env:PANIC_VERACRYPT } else { 'VeraCrypt' }
# Cloud daemon process names for Stop-Process (Windows equivalents of bird/Dropbox/...).
$script:PN_CLOUD_DAEMONS = @('OneDrive', 'Dropbox', 'GoogleDriveFS')
# Global Recent items directory (jump-list shortcuts). Overridden for tests.
$script:PN_RECENT_DIR = if ($env:PANIC_RECENT_DIR) { $env:PANIC_RECENT_DIR } else {
    Join-Path $env:APPDATA 'Microsoft\Windows\Recent'
}

# --- locale: en by default; ru / uk — if ST_LANG or the system UI locale starts with it ---
function Get-PnLocale {
    $want = if ($env:ST_LANG) { $env:ST_LANG } else { $PSUICulture }
    if ($want -match '^(?i)ru') { return 'ru' }
    if ($want -match '^(?i)uk') { return 'uk' }
    return 'en'
}
$script:PN_LOCALE = if ($env:ST_LOCALE) { $env:ST_LOCALE } else { Get-PnLocale }

# --- output helpers: the report and its warnings — Write-Output (stdout); fatal errors — stderr ---
# Warnings used to go to stderr. The launcher runs panic as a child through a pipeline, and the
# child's stderr reaches the console straight away while its stdout arrives through the pipe
# later: the report came out interleaved, one warning glued to the next report line and a
# lone "." on its own (live Windows run, s46, debt D6). Panic is read in a hurry, in the order
# it happened - so a warning is a line of the report and travels with it.
function Write-PnInfo { param([string]$Msg) Write-Output "[+] $Msg" }
function Write-PnWarn { param([string]$Msg) Write-Output "[!] $Msg" }
function Write-PnErr  { param([string]$Msg) [Console]::Error.WriteLine("[x] $Msg") }

# --- exit via exception (Pester-safe: does not kill the host session) ---
class PnExit : System.Exception {
    [int]$Code
    PnExit([int]$code) : base("PnExit:$code") { $this.Code = $code }
}
function Stop-PnCommand { param([int]$Code = 1) throw [PnExit]::new($Code) }

# --- i18n (panic string table; mirror of bash t()) ---
function T {
    # $B is the second substitution slot — only now_timing needs two (volumes, screen lock).
    param([string]$Key, [string]$A, [string]$B)
    $loc = $script:PN_LOCALE
    switch ("${loc}:${Key}") {
        'en:unknown_cmd'      { return "Unknown command: $A" }
        'ru:unknown_cmd'      { return "Неизвестная команда: $A" }
        'uk:unknown_cmd'      { return "Невідома команда: $A" }
        'en:hotkey_no_win'    { return "hotkey is macOS-only: it is bound through skhd, which has no Windows counterpart, and panic will not leave a background process resident just to watch the keyboard. Windows binds hotkeys on the shortcut itself: create a shortcut to panic.cmd (Start menu or Desktop), open Properties, put the cursor in 'Shortcut key' and press Ctrl+Alt+P. Windows then runs it from anywhere. Nothing here is installed or removed on your behalf." }
        'ru:hotkey_no_win'    { return "hotkey — только для macOS: там он вешается через skhd, аналога которому в Windows нет, а держать фоновый процесс ради слежения за клавиатурой panic не станет. В Windows горячая клавиша живёт на самом ярлыке: сделай ярлык на panic.cmd (меню «Пуск» или рабочий стол), открой «Свойства», поставь курсор в поле «Быстрый вызов» и нажми Ctrl+Alt+P. Дальше Windows запускает его откуда угодно. Ничего за тебя тут не ставится и не удаляется." }
        'uk:hotkey_no_win'    { return "hotkey — лише для macOS: там він налаштовується через skhd, аналога якому у Windows немає, а тримати фоновий процес заради стеження за клавіатурою panic не стане. У Windows гаряча клавіша живе на самому ярлику: зроби ярлик на panic.cmd (меню «Пуск» або робочий стіл), відкрий «Властивості», постав курсор у поле «Сполучення клавіш» і натисни Ctrl+Alt+P. Далі Windows запускає його звідусіль. Нічого за тебе тут не встановлюється і не видаляється." }
        'en:clip_history'     { return 'clipboard history cleared (Win+V). NOT covered: items you pinned there, and anything Cloud Clipboard already synced to your Microsoft account or another device - those are gone from this machine only.' }
        'ru:clip_history'     { return 'история буфера очищена (Win+V). НЕ покрыто: закреплённые в ней элементы и то, что Cloud Clipboard уже синхронизировал в аккаунт Microsoft или на другое устройство — это ушло только с ЭТОЙ машины.' }
        'uk:clip_history'     { return 'історію буфера очищено (Win+V). НЕ охоплено: закріплені в ній елементи — вони лишаються на цій машині; і все, що Cloud Clipboard уже синхронізував в обліковий запис Microsoft або на інший пристрій, — там копії лишаються.' }
        'en:clip_history_fail'{ return 'could NOT clear the clipboard history (Win+V) - previous copies of your secret may still be there. Clear it by hand: Win+V -> the three dots -> Clear all.' }
        'ru:clip_history_fail'{ return 'НЕ удалось очистить историю буфера (Win+V) — прежние копии секрета могут остаться там. Очисти вручную: Win+V → три точки → «Очистить всё».' }
        'uk:clip_history_fail'{ return 'НЕ вдалося очистити історію буфера (Win+V) — попередні копії секрету можуть лишитися там. Очисти вручну: Win+V → три крапки → «Очистити все».' }
        'en:hard_jumplists'   { return 'jump lists cleared (the per-app "recent files" shown on taskbar icons).' }
        'ru:hard_jumplists'   { return 'jump-списки очищены («последние файлы» на значках панели задач).' }
        'uk:hard_jumplists'   { return 'jump-списки очищено («останні файли» на значках панелі завдань).' }
        'en:status_tabstate'  { return "  Notepad: $A unsaved tab(s) held ON DISK (TabState) - panic does NOT delete them. They are your notes, not traces, and panic hides rather than destroys. Close them in Notepad, or turn off Settings -> 'Opening files' -> 'Open content from the previous session'." }
        'ru:status_tabstate'  { return "  «Блокнот»: несохранённых вкладок НА ДИСКЕ (TabState): $A — panic их НЕ удаляет. Это твои заметки, а не следы, а panic прячет, но не уничтожает. Закрой их в «Блокноте» или выключи «Параметры» → «Открытие файлов» → «Открывать содержимое предыдущего сеанса»." }
        'uk:status_tabstate'  { return "  «Блокнот»: незбережених вкладок НА ДИСКУ (TabState): $A — panic їх НЕ видаляє. Це твої нотатки, а не сліди, а panic ховає, але не знищує. Закрий їх у «Блокноті» або в «Параметрах» → «Відкриття файлів» вимкни «Відкривати вміст попереднього сеансу»." }
        'en:no_admin_lock'    { return 'NOT an administrator console: encrypted volumes canNOT be locked from here (BitLocker is administrator-only), so an open vault stays OPEN. The clipboard and the screen lock still work. For the full kill-switch run panic from an administrator PowerShell.' }
        'ru:no_admin_lock'    { return 'Консоль БЕЗ прав администратора: запереть шифр-тома отсюда НЕЛЬЗЯ (BitLocker доступен только администратору) — открытый сейф останется ОТКРЫТ. Буфер и блокировка экрана работают. Для полного kill-switch запусти panic из PowerShell от имени администратора.' }
        'uk:no_admin_lock'    { return 'Консоль БЕЗ прав адміністратора: замкнути шифр-томи звідси НЕ можна (BitLocker доступний лише адміністраторові) — відкритий сейф лишиться ВІДКРИТИМ. Буфер і блокування екрана працюють. Для повного kill-switch запусти panic з PowerShell від імені адміністратора.' }
        'en:status_admin_no'  { return '  administrator: NO — `panic now` will not be able to lock encrypted volumes' }
        'ru:status_admin_no'  { return '  администратор: НЕТ — `panic now` не сможет запереть шифр-тома' }
        'uk:status_admin_no'  { return '  адміністратор: НІ — `panic now` не зможе замкнути шифр-томи' }
        'en:status_admin_yes' { return '  administrator: yes — volume locking is available' }
        'ru:status_admin_yes' { return '  администратор: да — запирание томов доступно' }
        'uk:status_admin_yes' { return '  адміністратор: так — замикання томів доступне' }
        'en:status_header'    { return 'panic status — read-only preflight (no changes made)' }
        'ru:status_header'    { return 'panic status — только чтение, предпросмотр (изменений нет)' }
        'uk:status_header'    { return 'panic status — лише читання, попередній перегляд (нічого не змінюю)' }
        'en:status_vols'      { return "  encrypted volumes unlocked: $A — would be locked/dismounted by ``panic now``" }
        'ru:status_vols'      { return "  разблокированных шифр-томов: $A — будут заперты/размонтированы ``panic now``" }
        'uk:status_vols'      { return "  розблокованих шифр-томів: $A — ``panic now`` їх замкне/розмонтує" }
        'en:status_no_vols'   { return '  encrypted volumes: none unlocked (or no BitLocker/VeraCrypt access)' }
        'ru:status_no_vols'   { return '  шифр-томов: ни одного разблокированного (или нет доступа к BitLocker/VeraCrypt)' }
        'uk:status_no_vols'   { return '  шифр-томів: жодного розблокованого (або немає доступу до BitLocker/VeraCrypt)' }
        'en:status_clip_has'  { return '  clipboard: non-empty — would be cleared' }
        'ru:status_clip_has'  { return '  буфер обмена: не пуст — будет очищен' }
        'uk:status_clip_has'  { return '  буфер обміну: не порожній — буде очищено' }
        'en:status_clip_empty'{ return '  clipboard: empty' }
        'ru:status_clip_empty'{ return '  буфер обмена: пуст' }
        'uk:status_clip_empty'{ return '  буфер обміну: порожній' }
        'en:status_bl_on'     { return '  BitLocker (system drive): ON — data at rest is encrypted' }
        'ru:status_bl_on'     { return '  BitLocker (системный диск): ВКЛ — данные на диске зашифрованы' }
        'uk:status_bl_on'     { return '  BitLocker (системний диск): УВІМК — дані на диску зашифровано' }
        'en:status_bl_off'    { return '  BitLocker (system drive): OFF — disk not encrypted (data at risk if drive seized)' }
        'ru:status_bl_off'    { return '  BitLocker (системный диск): ВЫКЛ — диск не зашифрован (данные под угрозой при изъятии)' }
        'uk:status_bl_off'    { return '  BitLocker (системний диск): ВИМК — диск не зашифровано (дані під загрозою, якщо диск вилучать)' }
        'en:status_cloud'     { return "  cloud daemon running: $A — would be killed by ``panic now --hard``" }
        'ru:status_cloud'     { return "  cloud-демон запущен: $A — будет убит ``panic now --hard``" }
        'uk:status_cloud'     { return "  cloud-демон запущено: $A — ``panic now --hard`` його вбʼє" }
        'en:dismount_fail'    { return "could not lock/dismount $A (may have open files, or needs admin)." }
        'ru:dismount_fail'    { return "не удалось запереть/размонтировать $A (открыты файлы или нужен admin)." }
        'uk:dismount_fail'    { return "не вдалося замкнути/розмонтувати $A (можливо, відкриті файли або потрібен admin)." }
        'en:detach_fail'      { return "could not detach $A (may have open files, or needs admin)." }
        'ru:detach_fail'      { return "не удалось отсоединить $A (открыты файлы или нужен admin)." }
        'uk:detach_fail'      { return "не вдалося відʼєднати $A (можливо, відкриті файли або потрібен admin)." }
        'en:now_detached'     { return "panic: detached $A disk image(s) (VHD/VHDX)." }
        'ru:now_detached'     { return "panic: отсоединено образов дисков (VHD/VHDX): $A." }
        'uk:now_detached'     { return "panic: відʼєднано образів дисків (VHD/VHDX): $A." }
        'en:status_images'    { return "  disk images attached (VHD/VHDX): $A — would be detached by ``panic now``" }
        'ru:status_images'    { return "  присоединённых образов дисков (VHD/VHDX): $A — будут отсоединены ``panic now``" }
        'uk:status_images'    { return "  приєднаних образів дисків (VHD/VHDX): $A — ``panic now`` їх відʼєднає" }
        'en:status_no_images' { return '  disk images (VHD/VHDX): none attached (or no administrator rights to look)' }
        'ru:status_no_images' { return '  образов дисков (VHD/VHDX): не присоединено (или нет прав администратора, чтобы посмотреть)' }
        'uk:status_no_images' { return '  образів дисків (VHD/VHDX): жодного не приєднано (або немає прав адміністратора, щоб подивитись)' }
        'en:now_hard'         { return 'panic --hard: cloud daemons killed, recent items cleared.' }
        'ru:now_hard'         { return 'panic --hard: cloud-демоны убиты, recent items очищены.' }
        'uk:now_hard'         { return 'panic --hard: cloud-демони вбито, recent items очищено.' }
        'en:now_report'       { return "panic: locked/dismounted $A encrypted volume(s), cleared clipboard." }
        'ru:now_report'       { return "panic: заперто/размонтировано шифр-томов: $A, буфер очищен." }
        'uk:now_report'       { return "panic: замкнено/розмонтовано шифр-томів: $A, буфер очищено." }
        'en:now_report_noclip' { return "panic: locked/dismounted $A encrypted volume(s). The clipboard could NOT be cleared - what you copied can still be pasted." }
        'ru:now_report_noclip' { return "panic: заперто/размонтировано шифр-томов: $A. Буфер обмена НЕ очищен - скопированное всё ещё можно вставить." }
        'uk:now_report_noclip' { return "panic: замкнено/розмонтовано шифр-томів: $A. Буфер обміну НЕ очищено - скопійоване досі можна вставити." }
        'en:now_timing'       { return "timing (inside this run): volumes closed after $A s, lock requested after $B s. Getting here is NOT in these numbers - see the lines below." }
        'ru:now_timing'       { return "время (внутри этого запуска): тома закрыты за $A с, блокировка запрошена через $B с. Путь ДО этого сюда не входит — см. строки ниже." }
        'uk:now_timing'       { return "час (всередині цього запуску): томи закрито за $A с, запит на блокування надіслано через $B с. Шлях ДО цього сюди не входить — дивись рядки нижче." }
        'en:now_startup'      { return "process start to first action: $A s - PowerShell loading and parsing this script, before anything could be closed." }
        'ru:now_startup'      { return "от старта процесса до первого действия: $A с — PowerShell грузился и разбирал этот скрипт, до того как что-то можно было закрыть." }
        'uk:now_startup'      { return "від старту процесу до першої дії: $A с — PowerShell завантажувався і розбирав цей скрипт, перш ніж щось можна було закрити." }
        'en:now_trigger'      { return "from the trigger to the lock request: $A s - the whole path the person waited through, including the launcher and any rights prompt they had to confirm." }
        'ru:now_trigger'      { return "от нажатия до запроса блокировки: $A с — весь путь, который ждал человек, включая лаунчер и запрос прав, который пришлось подтвердить." }
        'uk:now_trigger'      { return "від натискання до запиту блокування: $A с — увесь час, який людина чекала, разом із лаунчером і запитом прав, який довелося підтвердити." }
        'en:now_before'       { return "of which BEFORE this process existed: $A s - the rights prompt, the wait for someone to confirm it, and the relaunch through it. Only the last part is ours." }
        'ru:now_before'       { return "из них ДО появления этого процесса: $A с — запрос прав, ожидание подтверждения и перезапуск через него. Наша здесь только последняя часть." }
        'uk:now_before'       { return "з них ДО появи цього процесу: $A с — запит прав, очікування підтвердження і перезапуск через нього. Наша тут лише остання частина." }
        'en:lock_ok'          { return 'screen lock REQUESTED and accepted by Windows. LockWorkStation returns as soon as the request is taken - Windows draws the lock screen a moment later, so this is not a measurement of the screen going dark. Glance at it.' }
        'ru:lock_ok'          { return 'блокировка экрана ЗАПРОШЕНА и принята Windows. LockWorkStation возвращается сразу, как запрос принят, — сам экран Windows рисует чуть позже, так что это не замер момента, когда экран погас. Взгляни на него.' }
        'uk:lock_ok'          { return 'запит на блокування екрана НАДІСЛАНО, і Windows його прийняла. LockWorkStation повертається, щойно запит прийнято, — сам екран Windows малює трохи згодом, тож це не замір миті, коли екран згас. Глянь на нього.' }
        'en:lock_fail'        { return 'could NOT lock the screen — lock it now (Win+L).' }
        'ru:lock_fail'        { return 'НЕ удалось заблокировать экран — заблокируйте вручную (Win+L).' }
        'uk:lock_fail'        { return 'НЕ вдалося заблокувати екран — заблокуй сам (Win+L).' }
        default               { return $Key }
    }
}

function Get-PnUsage {
    if ($script:PN_LOCALE -eq 'uk') {
        return @'
Usage: panic <command> [args]

Commands:
  status              Лише читання: що зачепить `panic now` (безпечно, попередній перегляд).
  now [--hard]        Сховати й заблокувати зараз: замкнути BitLocker-томи, відʼєднати
                      образи VHD/VHDX, розмонтувати томи VeraCrypt, очистити буфер І його
                      історію (Win+V), заблокувати екран. --hard також убиває
                      cloud-демони й чистить Recent items та jump-списки.
  hotkey              Немає в Windows-порту — друкує, як повісити Ctrl+Alt+P засобами ОС.
  version             Показати версію

panic ХОВАЄ і БЛОКУЄ — НЕ знищує і НЕ чистить pagefile (для знищення —
securetrash). Примусове замикання може пошкодити відкриті файли — свідомий trade-off.
'@
    }
    if ($script:PN_LOCALE -eq 'ru') {
        return @'
Usage: panic <command> [args]

Commands:
  status              Только чтение: что затронет `panic now` (безопасно, предпросмотр).
  now [--hard]        Спрятать и запереть сейчас: запереть BitLocker-тома, отсоединить
                      образы VHD/VHDX, размонтировать тома VeraCrypt, очистить буфер И его
                      историю (Win+V), заблокировать экран. --hard также прибивает cloud-демоны и чистит Recent items
                      и jump-списки.
  hotkey              Нет в Windows-порте — печатает, как повесить Ctrl+Alt+P средствами ОС.
  version             Показать версию

panic ПРЯЧЕТ и ЗАПИРАЕТ — НЕ уничтожает и НЕ чистит pagefile (для уничтожения —
securetrash). Принудительное запирание может повредить открытые файлы — осознанный trade-off.
'@
    }
    return @'
Usage: panic <command> [args]

Commands:
  status              Read-only preflight: show what `panic now` would affect.
  now [--hard]        Hide & lock now: lock BitLocker volumes, detach VHD/VHDX images,
                      dismount VeraCrypt volumes, clear the clipboard AND its history
                      (Win+V), lock the screen. --hard also kills cloud daemons and clears recent items
                      and jump lists.
  hotkey              Not in the Windows port - prints how to bind Ctrl+Alt+P with the OS itself.
  version             Show the version

panic HIDES and LOCKS — it does NOT destroy or wipe the pagefile (use securetrash to
destroy). Forced locking may corrupt open files — a deliberate panic trade-off.
'@
}

# === system primitives (wrappers — mocked in Pester; best-effort on hardware) ===

# Unlocked BitLocker data volumes that can be locked (not the system drive,
# protection on, status Unlocked). Empty if the module/access is missing (best-effort).
function Get-PnBitLockerUnlocked {
    # Without rights the answer is known before the call: Lock-BitLocker is administrator-only,
    # so nothing here could be locked anyway. Asking regardless costs the kill-switch five
    # seconds — Get-BitLockerVolume goes through the BitLocker WMI namespace, which spends
    # ~5.2 s on a cold session before answering Access denied (measured on the live Windows
    # run, s46: `panic now` reported "volumes closed after 5.29 s" over zero volumes, and the
    # whole path came to 8.84 s against an acceptance ceiling of 5 s).
    if (-not (Test-PnElevated)) { return @() }
    try {
        $vols = Get-BitLockerVolume -ErrorAction Stop
    } catch { return @() }
    return @($vols | Where-Object {
        $_.VolumeType -ne 'OperatingSystem' -and
        $_.ProtectionStatus -eq 'On' -and
        $_.LockStatus -eq 'Unlocked'
    } | ForEach-Object { $_.MountPoint })
}

# Lock a BitLocker volume (force-dismount closes open handles). Throws on failure.
function Invoke-PnLockBitLocker {
    param([string]$MountPoint)
    Lock-BitLocker -MountPoint $MountPoint -ForceDismount -ErrorAction Stop | Out-Null
}

# Mounted VeraCrypt volumes (drive letters). Empty if veracrypt.exe is not on PATH.
# We parse `VeraCrypt /l`: lines like "1: \Device\... F: ...". We take the drive letter (3rd field).
function Get-PnVeraCryptMounted {
    $exe = Get-Command $script:PN_VERACRYPT -ErrorAction SilentlyContinue
    if (-not $exe) { return @() }
    $out = & $script:PN_VERACRYPT '/l' 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $out) { return @() }
    return @($out | ForEach-Object {
        if ($_ -match '\b([A-Za-z]):') { $matches[1] + ':' }
    } | Where-Object { $_ })
}

# Dismount ALL VeraCrypt volumes (force, quiet). Throws on failure.
function Invoke-PnDismountVeraCrypt {
    & $script:PN_VERACRYPT '/q' '/d' '/f' 2>$null
    if ($LASTEXITCODE -ne 0) { throw "VeraCrypt dismount exit $LASTEXITCODE" }
}

# Attached file-backed virtual disks (VHD/VHDX) by container path - the vault's container among
# them (mirror of _mounted_images: hdiutil lists every mounted image, not just the vault).
# Empty without rights, for the same reason as Get-PnBitLockerUnlocked: Dismount-DiskImage is
# administrator-only, so nothing here could be detached anyway.
function Get-PnVirtualDisks {
    if (-not (Test-PnElevated)) { return @() }
    try {
        return @(Get-Disk -ErrorAction Stop |
            Where-Object { $_.BusType -eq 'File Backed Virtual' -and $_.Location } |
            ForEach-Object { $_.Location })
    } catch { return @() }
}

# Detach a virtual disk by its container path (mirror of `hdiutil detach -force`). Throws on failure.
function Invoke-PnDetachDisk {
    param([string]$Path)
    Dismount-DiskImage -ImagePath $Path -ErrorAction Stop | Out-Null
}

# Clear the clipboard (mirror of `pbcopy </dev/null`).
function Invoke-PnClearClipboard {
    try { Set-Clipboard -Value '' -ErrorAction Stop; return $true } catch { return $false }
}

# Clear the clipboard HISTORY (Win+V), not just the current slot. Set-Clipboard replaces what
# is on the clipboard now; every earlier copy of the secret stays in the history panel, and
# Cloud Clipboard may have pushed them to the account already. The WinRT call is the documented
# way; PowerShell 7 cannot project WinRT types directly, so it goes through Windows PowerShell,
# which is present on every Windows. Returns $true only if the API said it cleared.
# HONEST: pinned items are not removed by this API, and anything already synced off this
# machine is out of reach entirely.
function Invoke-PnClearClipboardHistory {
    try {
        $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        if (-not (Test-Path -LiteralPath $ps)) { return $false }
        $out = & $ps -NoProfile -NonInteractive -Command `
            '[Windows.ApplicationModel.DataTransfer.Clipboard,Windows,ContentType=WindowsRuntime]::ClearHistory()' 2>$null
        return ([string]$out -match '(?i)true')
    } catch { return $false }
}

# --hard: clear jump lists - the per-app "recent files" behind taskbar icons. Pure trace
# metadata (paths and titles), not content: nothing of the user's is destroyed by removing them.
function Invoke-PnClearJumpLists {
    foreach ($leaf in @('Microsoft\Windows\Recent\AutomaticDestinations',
                        'Microsoft\Windows\Recent\CustomDestinations')) {
        $dir = Join-Path $env:APPDATA $leaf
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        Get-ChildItem -LiteralPath $dir -File -Force -ErrorAction SilentlyContinue |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }
}

# How many unsaved Notepad tabs Windows 11 is holding on disk. panic REPORTS this and never
# deletes it: TabState holds the text of the user's own unsaved notes, and panic's whole
# doctrine is that it hides and locks but does not destroy (that is securetrash's job).
# 0 when the feature is off or the folder is absent; -1 when it could not be read.
function Get-PnNotepadTabStateCount {
    try {
        if (-not $env:LOCALAPPDATA) { return 0 }
        $pkg = Join-Path $env:LOCALAPPDATA 'Packages'
        if (-not (Test-Path -LiteralPath $pkg)) { return 0 }
        $dirs = @(Get-ChildItem -LiteralPath $pkg -Directory -Force -ErrorAction Stop |
                  Where-Object { $_.Name -like 'Microsoft.WindowsNotepad_*' })
        $n = 0
        foreach ($d in $dirs) {
            $ts = Join-Path $d.FullName 'LocalState\TabState'
            if (-not (Test-Path -LiteralPath $ts)) { continue }
            $n += @(Get-ChildItem -LiteralPath $ts -File -Force -Filter '*.bin' -ErrorAction SilentlyContinue).Count
        }
        return $n
    } catch { return -1 }
}

# Is the clipboard non-empty? (for the status preflight).
function Test-PnClipboardNonEmpty {
    try {
        $c = Get-Clipboard -Raw -ErrorAction Stop
        return [bool]($c -and $c.Length -gt 0)
    } catch { return $false }
}

# Lock the screen down to the sign-in screen (mirror of _lock_screen). Honestly returns its status.
# P/Invoke user32!LockWorkStation instead of `rundll32 ...,LockWorkStation`: rundll32's exit code
# is the helper process's status, NOT the lock's result (it could return 0 even with the lock not accepted).
# LockWorkStation returns the API's own bool → an honest "lock request accepted" signal.
function Invoke-PnLockScreen {
    try {
        if (-not ('PnNative.User32' -as [type])) {
            Add-Type -Namespace PnNative -Name User32 -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true)]
public static extern bool LockWorkStation();
'@
        }
        return [bool][PnNative.User32]::LockWorkStation()
    } catch { return $false }
}

# Seconds from this process starting to now: PowerShell startup plus parsing this script, all of
# it spent before a single volume could be closed. Wrapper for Mock; $null when the OS will not
# say (a process object is not guaranteed to expose StartTime), and a missing number is better
# than an invented one.
function Get-PnSecondsSinceProcessStart {
    try {
        $started = [System.Diagnostics.Process]::GetCurrentProcess().StartTime
        $sec = ([DateTime]::Now - $started).TotalSeconds
        if ($sec -lt 0 -or $sec -gt 3600) { return $null }
        return $sec
    } catch { return $null }
}

# Seconds since PANIC_TRIGGER_MS - wall-clock milliseconds of the moment the PERSON asked, set
# by whoever launched us (tray hotkey, launcher). This is the only number that contains the UAC
# prompt, and the prompt is the part with no upper bound: it waits for a human. $null when the
# variable is absent or the value cannot be trusted.
function Get-PnSecondsSinceTrigger {
    param([string]$TriggerMs)
    $raw = if ($TriggerMs) { $TriggerMs } else { $env:PANIC_TRIGGER_MS }
    if (-not $raw) { return $null }
    [double]$ms = 0
    if (-not [double]::TryParse($raw, [ref]$ms)) { return $null }
    try {
        $trigger = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$ms).LocalDateTime
        $sec = ([DateTime]::Now - $trigger).TotalSeconds
        if ($sec -lt 0 -or $sec -gt 3600) { return $null }
        return $sec
    } catch { return $null }
}

# Administrator rights in THIS session (wrapper for Mock). Lock-BitLocker is administrator-only,
# and without rights Get-BitLockerVolume throws — which the enumeration catches and reports as
# "no unlocked volumes". So an unelevated `panic now` printed "locked 0 volumes" over a vault
# that was standing wide open. The rights have to be named, not inferred from an empty list.
function Test-PnElevated {
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        return (New-Object System.Security.Principal.WindowsPrincipal($id)).IsInRole(
            [System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

# Is BitLocker on for the system drive? (mirror of filevault_on).
function Test-PnBitLockerOn {
    try {
        $sys = Get-BitLockerVolume -ErrorAction Stop | Where-Object { $_.VolumeType -eq 'OperatingSystem' }
        return [bool]($sys -and $sys.ProtectionStatus -eq 'On')
    } catch { return $false }
}

# --hard: kill cloud daemons (best-effort, a missing process is not an error).
function Invoke-PnKillCloudDaemons {
    foreach ($name in $script:PN_CLOUD_DAEMONS) {
        try { Stop-Process -Name $name -Force -ErrorAction Stop } catch { }
    }
}

# Running cloud daemons (for the status preflight).
function Get-PnRunningCloudDaemons {
    @($script:PN_CLOUD_DAEMONS | Where-Object {
        Get-Process -Name $_ -ErrorAction SilentlyContinue
    })
}

# --hard: clear global Recent items (jump-list shortcuts). HONESTLY: covers the
# global Recent directory; per-app "recents" inside applications are not erased by this.
function Invoke-PnClearRecentItems {
    if (Test-Path $script:PN_RECENT_DIR) {
        Get-ChildItem -Path $script:PN_RECENT_DIR -File -Force -ErrorAction SilentlyContinue |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }
}

# === commands ===

# Kill-switch: hide and lock. NO confirm — this is panic mode (speed matters more);
# the guard against accidental runs is the explicit `now` verb. Force with open files may
# corrupt data: a deliberate trade-off (see README "Scope & limitations").
function Invoke-PnNow {
    param([string[]]$ArgList)
    $hard = $false
    # --trigger-ms <epoch_ms>: the moment the person asked, handed over by whoever launched us.
    # A flag rather than only an environment variable, because the elevated re-launch that a
    # tray hotkey goes through is exactly the case where the number matters most - it is the one
    # that contains the UAC prompt - and an inherited environment across that boundary is not
    # something to bet an honest measurement on.
    $trigArg = $null
    for ($i = 0; $i -lt $ArgList.Count; $i++) {
        if ($ArgList[$i] -eq '--hard') { $hard = $true }
        elseif ($ArgList[$i] -eq '--trigger-ms' -and $i + 1 -lt $ArgList.Count) { $trigArg = $ArgList[$i + 1] }
    }

    $n = 0
    # "Instantly" is a claim about time, and a claim about time is measured or dropped
    # (audit 2026-09-07, F09). Volumes are closed BEFORE the screen is locked, deliberately:
    # a locked screen over a mounted vault protects nothing from someone who takes the machine,
    # while a closed vault survives the lock being bypassed. The price is the seconds the screen
    # stays visible — so that duration is reported instead of promised away.
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    # This stopwatch starts INSIDE the command - after pwsh started, after the script was
    # parsed, and after any UAC prompt the caller had to raise. On its own it measures our own
    # tail of the path and flatters us (audit 2026-09-07, §16.4). Two more numbers fix that:
    # how long this process took to reach here, and - when the caller passes it - how long ago
    # the person actually pressed the key.
    $tStartup = Get-PnSecondsSinceProcessStart
    $tTrigger = $null

    # Said BEFORE the attempt, not after: panic is read in a hurry, and the one thing the user
    # must not carry away is "0 volumes locked" read as "there was nothing to lock".
    $elevated = Test-PnElevated
    if (-not $elevated) { Write-PnWarn (T 'no_admin_lock') }

    # 1. Lock unlocked BitLocker data volumes.
    foreach ($mp in (Get-PnBitLockerUnlocked)) {
        try { Invoke-PnLockBitLocker -MountPoint $mp; $n++ }
        catch { Write-PnWarn (T 'dismount_fail' $mp) }
    }

    # 2. Dismount VeraCrypt volumes (counted by mounted volumes — one single force-dismount).
    $vc = @(Get-PnVeraCryptMounted)
    if ($vc.Count -gt 0) {
        try { Invoke-PnDismountVeraCrypt; $n += $vc.Count }
        catch { Write-PnWarn (T 'dismount_fail' ($vc -join ',')) }
    }

    # 3. Detach file-backed virtual disks. Locking alone leaves the container attached: Explorer
    # keeps drawing "SecretVault (E:)" over a locked volume, and the person reads that as "panic
    # did not work" (live Windows run, s46). macOS detaches every mounted image; this is the mirror.
    $nImg = 0
    foreach ($vd in (Get-PnVirtualDisks)) {
        try { Invoke-PnDetachDisk -Path $vd; $nImg++ }
        catch { Write-PnWarn (T 'detach_fail' $vd) }
    }

    $tVols = $sw.Elapsed.TotalSeconds

    # 4. Clear the clipboard AND its history. Not a --hard extra: the current slot was never the
    # whole story - Win+V keeps every earlier copy, which is where a secret actually sits.
    $clipCleared = Invoke-PnClearClipboard
    $histCleared = Invoke-PnClearClipboardHistory
    $locked = Invoke-PnLockScreen
    $tLock = $sw.Elapsed.TotalSeconds
    # Wall clock, necessarily: the trigger comes from another process, which has no access to
    # our stopwatch origin. A clock jump would make it nonsense, and nonsense is dropped.
    $tTrigger = Get-PnSecondsSinceTrigger -TriggerMs $trigArg

    # 5. --hard: kill cloud daemons + clear Recent items and jump lists.
    if ($hard) {
        Invoke-PnKillCloudDaemons
        Invoke-PnClearRecentItems
        Invoke-PnClearJumpLists
    }

    if ($clipCleared) { Write-PnInfo (T 'now_report' "$n") }
    else { Write-PnWarn (T 'now_report_noclip' "$n") }
    if ($nImg -gt 0) { Write-PnInfo (T 'now_detached' "$nImg") }
    Write-PnInfo (T 'now_timing' ('{0:0.00}' -f $tVols) ('{0:0.00}' -f $tLock))
    if ($null -ne $tStartup) { Write-PnInfo (T 'now_startup' ('{0:0.00}' -f $tStartup)) }
    if ($null -ne $tTrigger) {
        Write-PnInfo (T 'now_trigger' ('{0:0.00}' -f $tTrigger))
        # The acceptance criteria are about OUR latency, and the trigger figure buries it under
        # the UAC prompt and however long the person took to click it (audit 2026-09-07, §16.4
        # asks for the prompt on a line of its own). Everything from this process's start to the
        # lock request is $tStartup + $tLock; what is left over happened before we existed.
        # Dropped when the arithmetic goes negative - a clock artifact is not a measurement.
        if ($null -ne $tStartup) {
            $tBefore = $tTrigger - ($tStartup + $tLock)
            if ($tBefore -ge 0) { Write-PnInfo (T 'now_before' ('{0:0.00}' -f $tBefore)) }
        }
    }
    # The report says how many volumes were locked; unelevated that number is zero for a reason
    # the user has to see next to it, not twenty lines above.
    if (-not $elevated) { Write-PnWarn (T 'no_admin_lock') }
    # Said either way: "cleared the clipboard" would otherwise be read as covering the history.
    if ($histCleared) { Write-PnInfo (T 'clip_history') } else { Write-PnWarn (T 'clip_history_fail') }
    if ($locked) { Write-PnInfo (T 'lock_ok') } else { Write-PnWarn (T 'lock_fail') }
    if ($hard) { Write-PnInfo (T 'now_hard'); Write-PnInfo (T 'hard_jumplists') }
}

function Invoke-PnStatus {
    Write-PnInfo (T 'status_header')

    # Unlocked encrypted volumes (BitLocker + VeraCrypt) — `panic now` would lock/dismount them.
    $vols = @(Get-PnBitLockerUnlocked) + @(Get-PnVeraCryptMounted)
    if ($vols.Count -gt 0) {
        Write-PnInfo (T 'status_vols' "$($vols.Count)")
        foreach ($v in $vols) { Write-Output "    $v" }
    } else {
        Write-PnInfo (T 'status_no_vols')
    }

    # Attached disk images (VHD/VHDX) — `panic now` would detach them.
    $imgs = @(Get-PnVirtualDisks)
    if ($imgs.Count -gt 0) {
        Write-PnInfo (T 'status_images' "$($imgs.Count)")
        foreach ($i in $imgs) { Write-Output "    $i" }
    } else {
        Write-PnInfo (T 'status_no_images')
    }

    # Clipboard.
    if (Test-PnClipboardNonEmpty) {
        Write-PnInfo (T 'status_clip_has')
    } else {
        Write-PnInfo (T 'status_clip_empty')
    }

    # System-drive BitLocker — honest context.
    if (Test-PnBitLockerOn) {
        Write-PnInfo (T 'status_bl_on')
    } else {
        Write-PnWarn (T 'status_bl_off')
    }

    # Notepad's unsaved tabs: reported, never deleted (see Get-PnNotepadTabStateCount).
    $tabs = Get-PnNotepadTabStateCount
    if ($tabs -gt 0) { Write-PnWarn (T 'status_tabstate' "$tabs") }

    # Rights: the preflight exists to answer "what would `panic now` do", and without
    # administrator rights the answer for every encrypted volume is "nothing".
    if (Test-PnElevated) { Write-PnInfo (T 'status_admin_yes') }
    else { Write-PnWarn (T 'status_admin_no') }

    # Cloud daemons (--hard would kill them).
    foreach ($d in (Get-PnRunningCloudDaemons)) {
        Write-PnInfo (T 'status_cloud' $d)
    }
}

function Invoke-PnVersion { Write-Output "panic $VERSION (Windows, beta)" }

function Invoke-PnMain {
    param([string[]]$Argv)
    try {
        $cmd = if ($Argv -and $Argv.Count -ge 1) { $Argv[0] } else { '' }
        if (-not $cmd) { Write-Output (Get-PnUsage); exit 1 }
        $rest = @(if ($Argv.Count -ge 2) { $Argv[1..($Argv.Count - 1)] } else { @() })
        switch ($cmd) {
            { $_ -in 'version', '-v', '--version' } { Invoke-PnVersion }
            { $_ -in 'help', '--help', '-h' }       { Write-Output (Get-PnUsage) }
            'status' { Invoke-PnStatus }
            'now'    { Invoke-PnNow -ArgList $rest }
            # The README documents `panic hotkey` — Windows does not have it. A silent
            # "Unknown command" would read as a broken install, not as an honest boundary of
            # the port: we name the reason and a working path using the OS itself.
            'hotkey' { Write-PnErr (T 'hotkey_no_win'); exit 1 }
            default  { Write-PnErr (T 'unknown_cmd' $cmd); [Console]::Error.WriteLine((Get-PnUsage)); exit 1 }
        }
    } catch [PnExit] {
        exit $_.Exception.Code
    }
}

# Dot-source guard: under `. panic.ps1` (Pester) main does NOT run; ST_NO_MAIN=1 mutes it too.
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
    try { Invoke-PnMain -Argv $args }
    finally { if ($enc0) { try { [Console]::OutputEncoding = $enc0 } catch { } } }
}
