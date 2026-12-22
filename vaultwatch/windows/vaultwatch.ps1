# vaultwatch.ps1 — an honest guard for an open vault (Paranoid Tools), Windows port (BETA).
# Mirror of the macOS version (bash). Requires PowerShell 7+ (pwsh): the TTL task and hooks
# call pwsh.exe and do not work under Windows PowerShell 5.1 — startup is fail-closed (see Assert-VwPs7).
#
# Active ONLY while the vault is mounted: narrows the leak channels for open plaintext and
# restores everything on close. Started/stopped by the securetrash vault open/close hooks.
#
# macOS → Windows mapping (see README "What maps to what"):
#   - Spotlight off (mdutil)      → exclusion from Windows Search: a crawl-scope rule for the volume
#                                    plus the directory attribute NotContentIndexed (both reversible;
#                                    removed on stop if we set them).
#   - --ttl auto-detach (launchd) → a one-shot Task Scheduler task (Register-ScheduledTask),
#                                    on expiry it calls `vaultwatch _ttl_fire <mount>`.
#   - cloud check (pgrep+folders) → Get-Process (OneDrive/Dropbox/GoogleDriveFS) + folder heuristic.
#   - Time Machine / snapshots    → HONEST: Windows offers no clean CLI way to exclude a backup. So
#                                    we make NO active exclusion — we REPORT existing
#                                    VSS shadow copies (vssadmin) that may have captured plaintext.
#   - FileVault                   → BitLocker (Get-BitLockerVolume).
#
# HONEST: vaultwatch does NOT wipe the pagefile (swap) and does NOT teleport data out of clouds —
# it makes reversible exclusions for the duration of the session and honestly reports its limits.
# BETA: the logic is covered by Pester (system effects are mocked); behavior on real hardware has
# not been widely field-tested.

$VERSION = '0.1.23'

# --- configurable paths (mirror of bash VW_*/ST_HOOK_DIR; overridable in tests) ---
$script:VW_STATE_DIR = if ($env:VW_STATE_DIR) { $env:VW_STATE_DIR } else {
    Join-Path $env:USERPROFILE '.vaultwatch\sessions'
}
$script:ST_HOOK_DIR = if ($env:ST_HOOK_DIR) { $env:ST_HOOK_DIR } else {
    Join-Path $env:USERPROFILE '.securetrash\hooks'
}
$script:VW_HOOK_SIGNATURE = '# managed-by: vaultwatch'

# Known cloud daemons: process name | label | folders (';'-separated).
$script:VW_CLOUD_TABLE = @(
    @{ Proc = 'OneDrive';      Label = 'OneDrive';      Folders = @($env:OneDrive, (Join-Path $env:USERPROFILE 'OneDrive')) }
    @{ Proc = 'Dropbox';       Label = 'Dropbox';       Folders = @((Join-Path $env:USERPROFILE 'Dropbox')) }
    @{ Proc = 'GoogleDriveFS'; Label = 'Google Drive';  Folders = @((Join-Path $env:USERPROFILE 'Google Drive')) }
)

# --- locale ---
function Get-VwLocale {
    $want = if ($env:ST_LANG) { $env:ST_LANG } else { $PSUICulture }
    if ($want -match '^(?i)ru') { return 'ru' }
    if ($want -match '^(?i)uk') { return 'uk' }
    return 'en'
}
$script:VW_LOCALE = if ($env:ST_LOCALE) { $env:ST_LOCALE } else { Get-VwLocale }

# --- output helpers ---
function Write-VwInfo { param([string]$Msg) Write-Output "[+] $Msg" }
function Write-VwWarn { param([string]$Msg) [Console]::Error.WriteLine("[!] $Msg") }
function Write-VwErr  { param([string]$Msg) [Console]::Error.WriteLine("[x] $Msg") }

# --- exit via an exception (Pester-safe) ---
class VwExit : System.Exception {
    [int]$Code
    VwExit([int]$code) : base("VwExit:$code") { $this.Code = $code }
}
function Stop-VwCommand { param([int]$Code = 1) throw [VwExit]::new($Code) }

# --- confirm ---
function Confirm-Vw {
    param([string]$Prompt)
    if ($env:ST_ASSUME_YES -eq '1') { return $true }
    $suffix = if ($script:VW_LOCALE -in 'ru', 'uk') { '[введи yes]' } else { '[type yes]' }
    return ((Read-Host "$Prompt $suffix") -eq 'yes')
}

# --- i18n (mirror of bash t(), Windows adaptation) ---
function T {
    param([string]$Key, [string]$A, [string]$B)
    switch ("$($script:VW_LOCALE):$Key") {
        'en:unknown_cmd'   { return "Unknown command: $A" }
        'ru:unknown_cmd'   { return "Неизвестная команда: $A" }
        'uk:unknown_cmd'   { return "Невідома команда: $A" }
        'en:need_ps7'      { return "vaultwatch requires PowerShell 7+ (pwsh); running under $A. TTL auto-dismount and hooks call pwsh.exe and will not fire on Windows PowerShell 5.1. Install PowerShell 7: https://aka.ms/powershell" }
        'ru:need_ps7'      { return "vaultwatch требует PowerShell 7+ (pwsh); запущен под $A. TTL-авторазмонтирование и хуки зовут pwsh.exe и НЕ сработают на Windows PowerShell 5.1. Установи PowerShell 7: https://aka.ms/powershell" }
        'uk:need_ps7'      { return "vaultwatch потребує PowerShell 7+ (pwsh); запущено під $A. TTL-авторозмонтування і хуки викликають pwsh.exe і НЕ спрацюють на Windows PowerShell 5.1. Встанови PowerShell 7: https://aka.ms/powershell" }
        'en:need_admin'    { return 'vaultwatch start needs an administrator console. The TTL auto-dismount calls Lock-BitLocker and the scheduled tasks register at the highest run level - both are administrator-only, and without rights the guard would register and then silently never fire. Nothing was started. Open PowerShell as administrator and try again.' }
        'ru:need_admin'    { return 'vaultwatch start требует консоли администратора. TTL-авторазмонтирование зовёт Lock-BitLocker, а задачи регистрируются с наивысшими правами — и то и другое доступно только администратору, а без прав сторож зарегистрировался бы и молча никогда не сработал. Ничего не запущено. Открой PowerShell от имени администратора и повтори.' }
        'uk:need_admin'    { return 'vaultwatch start потребує консолі адміністратора. TTL-авторозмонтування викликає Lock-BitLocker, а завдання реєструються з найвищими правами — і те, і те доступне лише адміністраторові, а без прав сторож зареєструвався б і мовчки ніколи не спрацював. Нічого не запущено. Відкрий PowerShell від імені адміністратора і повтори.' }
        'en:elev_ask'      { return 'vaultwatch start needs administrator rights - Windows will ask now. Confirm, and the session is started in its own window.' }
        'ru:elev_ask'      { return 'vaultwatch start требует прав администратора — Windows сейчас спросит. Подтверди, и сессия заведётся в отдельном окне.' }
        'uk:elev_ask'      { return 'vaultwatch start потребує прав адміністратора — Windows зараз запитає. Підтвердь, і сесія запуститься в окремому вікні.' }
        'en:elev_declined' { return 'The rights prompt was declined - nothing was started.' }
        'ru:elev_declined' { return 'Запрос прав отклонён — ничего не запущено.' }
        'uk:elev_declined' { return 'Запит прав відхилено — нічого не запущено.' }
        'en:elev_close'    { return 'Press Enter to close this window' }
        'ru:elev_close'    { return 'Нажми Enter, чтобы закрыть это окно' }
        'uk:elev_close'    { return 'Натисни Enter, щоб закрити це вікно' }
        'en:need_mount'    { return 'this command needs a mountpoint argument.' }
        'ru:need_mount'    { return 'команде нужен аргумент — точка монтирования.' }
        'uk:need_mount'    { return 'команді потрібен аргумент — точка монтування.' }
        'en:mount_missing' { return "mountpoint not found: $A" }
        'ru:mount_missing' { return "точка монтирования не найдена: $A" }
        'uk:mount_missing' { return "точку монтування не знайдено: $A" }
        'en:watching'      { return "watching $A (Windows Search excluded; backup snapshots reported, not removed)." }
        'ru:watching'      { return "слежу за $A (исключён из Windows Search; backup-снапшоты репортятся, не удаляются)." }
        'uk:watching'      { return "стежу за $A (виключено з Windows Search; про backup-снапшоти звітую, не видаляю)." }
        'en:watching_plain' { return "watching $A." }
        'ru:watching_plain' { return "слежу за $A." }
        'uk:watching_plain' { return "стежу за $A." }
        'en:search_fail'   { return "could not exclude $A from Windows Search - it may still index the vault." }
        'ru:search_fail'   { return "не удалось исключить $A из Windows Search - он может продолжать индексировать сейф." }
        'uk:search_fail'   { return "не вдалося виключити $A з Windows Search — він може й далі індексувати сейф." }
        'en:already_watching' { return "already watching $A — run vaultwatch stop first (a repeat start would lose the saved pre-session state)." }
        'en:restore_finished' { return "indexing restored for $A — the previous session could not do it (the volume was already gone) and kept the debt until now." }
        'ru:restore_finished' { return "индексация восстановлена для $A — прошлая сессия не смогла (том уже был отмонтирован) и держала долг до сих пор." }
        'uk:restore_finished' { return "індексацію відновлено для $A — минула сесія не змогла (том уже було відмонтовано) і тримала борг досі." }
        'ru:already_watching' { return "уже слежу за $A — сначала vaultwatch stop (повторный start потерял бы сохранённое до-сессионное состояние)." }
        'uk:already_watching' { return "уже стежу за $A — спершу vaultwatch stop (повторний start втратив би збережений досесійний стан)." }
        'en:cloud_outside' { return "$A active — vault is OUTSIDE its sync folder" }
        'ru:cloud_outside' { return "$A активен — vault ВНЕ его синк-папки" }
        'uk:cloud_outside' { return "$A активний — vault ПОЗА його синк-текою" }
        'en:cloud_inside'  { return "$A active — vault is INSIDE its sync folder (!)" }
        'ru:cloud_inside'  { return "$A активен — vault ВНУТРИ его синк-папки (!)" }
        'uk:cloud_inside'  { return "$A активний — vault УСЕРЕДИНІ його синк-теки (!)" }
        'en:no_session'    { return "no active vaultwatch session for $A (nothing to restore)." }
        'ru:no_session'    { return "нет активной сессии vaultwatch для $A (нечего восстанавливать)." }
        'uk:no_session'    { return "немає активної сесії vaultwatch для $A (нічого відновлювати)." }
        'en:ttl_bad'       { return "bad --ttl duration: $A (use 30m, 2h, 45s, 1d or bare seconds)." }
        'ru:ttl_bad'       { return "неверная длительность --ttl: $A (формат: 30m, 2h, 45s, 1d или секунды)." }
        'uk:ttl_bad'       { return "хибна тривалість --ttl: $A (формат: 30m, 2h, 45s, 1d або секунди)." }
        'en:ttl_scheduled' { return "auto-exit scheduled in $A." }
        'ru:ttl_scheduled' { return "авто-выход запланирован через $A." }
        'uk:ttl_scheduled' { return "автовихід заплановано через $A." }
        'en:ttl_sched_fail'{ return 'TTL: scheduled task registration failed — auto-exit will NOT fire.' }
        'ru:ttl_sched_fail'{ return 'TTL: не удалось зарегистрировать задачу — авто-выход НЕ сработает.' }
        'uk:ttl_sched_fail'{ return 'TTL: не вдалося зареєструвати завдання — автовихід НЕ спрацює.' }
        'en:guard_sched_fail'{ return 'unmount-guard: scheduled task registration failed — eject past stop will NOT auto-restore.' }
        'ru:guard_sched_fail'{ return 'unmount-guard: не удалось зарегистрировать задачу — eject мимо stop НЕ восстановит исключение.' }
        'uk:guard_sched_fail'{ return 'unmount-guard: не вдалося зареєструвати завдання — якщо відʼєднати том без vaultwatch stop, індексація НЕ відновиться сама.' }
        'en:ttl_busy'      { return "TTL expired but $A has open files — NOT dismounted (use --force to override)." }
        'ru:ttl_busy'      { return "TTL истёк, но в $A открыты файлы — НЕ размонтирую (--force чтобы форсировать)." }
        'uk:ttl_busy'      { return "TTL сплив, але в $A відкриті файли — НЕ розмонтовую (--force, щоб форсувати)." }
        'en:ttl_forcing'   { return "TTL expired and $A has open files - force-dismounting, because the session was started with --force. Files open at this moment may be corrupted." }
        'ru:ttl_forcing'   { return "TTL истёк, в $A открыты файлы — форсирую dismount, потому что сессия была запущена с --force. Файлы, открытые в этот момент, могут быть повреждены." }
        'uk:ttl_forcing'   { return "TTL сплив, у $A відкриті файли — форсую dismount, бо сесію запущено з --force. Файли, відкриті в цю мить, можуть бути пошкоджені." }
        'en:ttl_detach_fail' { return "TTL: dismount $A failed — vault may still be open. Session state kept." }
        'ru:ttl_detach_fail' { return "TTL: dismount $A не удался — vault может быть открыт. Состояние сохранено." }
        'uk:ttl_detach_fail' { return "TTL: dismount $A не вдався — vault може бути відкритий. Стан збережено." }
        'en:status_debt' { return "no session: indexing on the vault last mounted at $A is still owed (the volume was gone at stop) - it comes back when that vault is opened again.$B" }
        'ru:status_debt' { return "сессии нет: индексацию сейфа, смонтированного в последний раз в $A, ещё нужно вернуть (при stop тома уже не было) — она вернётся, когда этот сейф откроют снова.$B" }
        'uk:status_debt' { return "сесії немає: індексацію сейфа, востаннє змонтованого в $A, ще треба повернути (під час stop тома вже не було) — вона повернеться, коли цей сейф відкриють знову.$B" }
        'en:task_remove_fail' { return "could not remove the scheduled task(s) $A - they were registered with administrator rights. Without a session they do nothing; run vaultwatch stop again from an administrator console to remove them." }
        'ru:task_remove_fail' { return "не удалось снять задачи планировщика $A — они заведены с правами администратора. Без сессии они ничего не делают; чтобы убрать их, повтори vaultwatch stop из консоли администратора." }
        'uk:task_remove_fail' { return "не вдалося зняти завдання планувальника $A — їх заведено з правами адміністратора. Без сесії вони нічого не роблять; щоб прибрати їх, повтори vaultwatch stop з консолі адміністратора." }
        'en:debt_remove_fail' { return "indexing restored for $A, but the debt record could not be deleted - remove it by hand: $B" }
        'ru:debt_remove_fail' { return "индексация для $A возвращена, но запись о долге удалить не удалось — убери её вручную: $B" }
        'uk:debt_remove_fail' { return "індексацію для $A повернуто, але запис про борг видалити не вдалося — прибери його вручну: $B" }
        'en:restore_incomplete' { return "Session state kept for $A — restore incomplete. Re-mount vault and run vaultwatch stop." }
        'en:restore_search_fail' { return "could not bring indexing back for $A — the debt is carried into this session and will be settled when it stops." }
        'ru:restore_search_fail' { return "не удалось вернуть индексацию для $A — долг перенесён в эту сессию и будет погашен при её остановке." }
        'uk:restore_search_fail' { return "не вдалося повернути індексацію для $A — борг перенесено в цю сесію, його буде погашено, коли вона зупиниться." }
        'ru:restore_incomplete' { return "Состояние сохранено для $A — восстановление неполное. Перемонтируй vault и запусти vaultwatch stop." }
        'uk:restore_incomplete' { return "Стан збережено для $A — відновлення неповне. Змонтуй vault знову і запусти vaultwatch stop." }
        'en:rep_header'    { return 'vaultwatch — session report' }
        'ru:rep_header'    { return 'vaultwatch — session report' }
        'uk:rep_header'    { return 'vaultwatch — session report' }
        'en:rep_duration'  { return "  duration:        $A" }
        'ru:rep_duration'  { return "  длительность:    $A" }
        'uk:rep_duration'  { return "  тривалість:      $A" }
        'en:rep_search_on' { return "  Windows Search:  indexing re-enabled for $A" }
        'ru:rep_search_on' { return "  Windows Search:  индексация снова включена для $A" }
        'uk:rep_search_on' { return "  Windows Search:  індексацію знову ввімкнено для $A" }
        'en:rep_search_keep' { return '  Windows Search:  was already excluded before session — left as-is' }
        'ru:rep_search_keep' { return '  Windows Search:  было исключено до сессии — оставлено как есть' }
        'uk:rep_search_keep' { return '  Windows Search:  було виключено до сесії — лишилось як є' }
        'en:rep_search_na' { return '  Windows Search:  NOT re-enabled yet — the volume is not mounted. NotContentIndexed lives on the volume itself, so the session is kept: open the vault again (or mount it and run "vaultwatch stop") and indexing comes back.' }
        'ru:rep_search_na' { return '  Windows Search:  ПОКА не включена обратно — том не смонтирован. NotContentIndexed живёт на самом томе, поэтому сессия сохранена: открой сейф снова (или смонтируй том и выполни "vaultwatch stop") — индексация вернётся.' }
        'uk:rep_search_na' { return '  Windows Search:  ПОКИ не ввімкнена назад — том не змонтовано. NotContentIndexed живе на самому томі, тому сесію збережено: відкрий сейф знову (або змонтуй том і виконай "vaultwatch stop") — індексація повернеться.' }
        'en:rep_scope_kept' { return "  Search scope:    exclusion rule for $A kept on purpose - this vault volume stays out of the index (the rule follows the volume, not the letter)" }
        'ru:rep_scope_kept' { return "  Search scope:    правило исключения для $A оставлено намеренно — этот том сейфа не попадёт в индекс (правило привязано к тому, а не к букве)" }
        'uk:rep_scope_kept' { return "  Search scope:    правило виключення для $A лишили навмисно — цей том сейфа не потрапить в індекс (правило привʼязане до тому, а не до літери)" }
        'en:rep_cloud_none' { return '  cloud daemons:   none active' }
        'ru:rep_cloud_none' { return '  cloud daemons:   активных нет' }
        'uk:rep_cloud_none' { return '  cloud daemons:   активних немає' }
        'en:rep_snap_none' { return '  VSS shadows:     none observed (vssadmin list shadows)' }
        'ru:rep_snap_none' { return '  VSS shadows:     не обнаружено (vssadmin list shadows)' }
        'uk:rep_snap_none' { return '  VSS shadows:     не виявлено (vssadmin list shadows)' }
        'en:rep_snap_some' { return "  VSS shadows:     $A present — vaultwatch does NOT delete them (see limitations)" }
        'ru:rep_snap_some' { return "  VSS shadows:     есть ($A) — vaultwatch их НЕ удаляет (см. limitations)" }
        'uk:rep_snap_some' { return "  VSS shadows:     є ($A) — vaultwatch їх НЕ видаляє (див. limitations)" }
        'en:rep_snap_na'   { return '  VSS shadows:     UNKNOWN - vssadmin could not be read (it needs an administrator console). Assume a shadow copy may hold a full copy of anything that was outside the vault.' }
        'ru:rep_snap_na'   { return '  VSS shadows:     НЕИЗВЕСТНО — vssadmin прочитать не удалось (нужна консоль администратора). Считай, что теневая копия может хранить полную копию всего, что лежало вне сейфа.' }
        'uk:rep_snap_na'   { return '  VSS shadows:     НЕВІДОМО — vssadmin прочитати не вдалося (потрібна консоль адміністратора). Вважай, що тіньова копія може зберігати повну копію всього, що лежало поза сейфом.' }
        'en:rep_swap'      { return '  pagefile (swap): NOT addressed (see limitations)' }
        'ru:rep_swap'      { return '  pagefile (swap): не затрагивается (см. limitations)' }
        'uk:rep_swap'      { return '  pagefile (swap): не зачіпається (див. limitations)' }
        'en:status_no_sessions' { return 'vaultwatch: no active sessions.' }
        'ru:status_no_sessions' { return 'vaultwatch: нет активных сессий.' }
        'uk:status_no_sessions' { return 'vaultwatch: немає активних сесій.' }
        'en:status_session' { return "session: $A" }
        'ru:status_session' { return "сессия: $A" }
        'uk:status_session' { return "сесія: $A" }
        'en:status_search' { return "  Windows Search: was $A before session — currently EXCLUDED" }
        'ru:status_search' { return "  Windows Search: был $A до сессии — сейчас ИСКЛЮЧЁН" }
        'uk:status_search' { return "  Windows Search: був $A до сесії — зараз ВИКЛЮЧЕНО" }
        'en:status_ttl'    { return "  TTL:            auto-exit in $A" }
        'ru:status_ttl'    { return "  TTL:            авто-выход через $A" }
        'uk:status_ttl'    { return "  TTL:            автовихід через $A" }
        'en:hooks_installed' { return "Hooks installed in $A (post-open, post-close)." }
        'ru:hooks_installed' { return "Хуки установлены в $A (post-open, post-close)." }
        'uk:hooks_installed' { return "Хуки встановлено в $A (post-open, post-close)." }
        'en:hook_skip_foreign' { return "Skipped ${A}: exists and is not managed by vaultwatch (left untouched)." }
        'ru:hook_skip_foreign' { return "Пропуск ${A}: существует и не управляется vaultwatch (не трогаю)." }
        'uk:hook_skip_foreign' { return "Пропускаю ${A}: файл існує і vaultwatch ним не керує (не чіпаю)." }
        'en:hooks_removed' { return "Removed managed hooks from $A." }
        'ru:hooks_removed' { return "Удалены managed-хуки из $A." }
        'uk:hooks_removed' { return "Managed-хуки видалено з $A." }
        'en:hook_skip_rm'  { return "Skipped ${A}: not managed by vaultwatch." }
        'ru:hook_skip_rm'  { return "Пропуск ${A}: не управляется vaultwatch." }
        'uk:hook_skip_rm'  { return "Пропускаю ${A}: vaultwatch ним не керує." }
        default            { return $Key }
    }
}

function Get-VwUsage {
    if ($script:VW_LOCALE -eq 'uk') {
        return @'
Usage: vaultwatch <command> [args]

Commands:
  start [--ttl D] [--force] <mount>
                      Стерегти відкритий vault (Windows Search off, cloud-перевірка, VSS-звіт).
                      --ttl D  авто-dismount через D (напр. 30m, 2h, 45s); --force
                      форсує dismount при відкритих файлах (ризик втрати даних).
  status              Показати активні сесії (лише читання)
  stop <mount>        Відновити все і показати session report
  install-hooks       Підключити vaultwatch до securetrash vault open/close
  uninstall-hooks     Видалити хуки vaultwatch (лише свої, managed)
  version             Показати версію

Прапорці:
  --yes               Не питати підтверджень (те саме, що ST_ASSUME_YES=1)

start/stop зазвичай викликають хуки securetrash vault open/close.
'@
    }
    if ($script:VW_LOCALE -eq 'ru') {
        return @'
Usage: vaultwatch <command> [args]

Commands:
  start [--ttl D] [--force] <mount>
                      Сторожить открытый vault (Windows Search off, cloud-чек, VSS-репорт).
                      --ttl D  авто-dismount через D (напр. 30m, 2h, 45s); --force
                      форсирует dismount при открытых файлах (риск потери данных).
  status              Показать активные сессии (только чтение)
  stop <mount>        Восстановить всё и показать session report
  install-hooks       Подключить vaultwatch к securetrash vault open/close
  uninstall-hooks     Удалить хуки vaultwatch (только свои, managed)
  version             Показать версию

start/stop обычно вызываются хуками securetrash vault open/close.
'@
    }
    return @'
Usage: vaultwatch <command> [args]

Commands:
  start [--ttl D] [--force] <mount>
                      Guard an open vault (Windows Search off, cloud check, VSS report).
                      --ttl D  auto-dismount after D (e.g. 30m, 2h, 45s); --force
                      allows dismount even with open files (risk of data loss).
  status              Show active sessions (read-only)
  stop <mount>        Restore everything and print a session report
  install-hooks       Wire vaultwatch into securetrash vault open/close
  uninstall-hooks     Remove vaultwatch hooks (only those it manages)
  version             Show the version

Flags:
  --yes               Skip confirmation prompts (same as ST_ASSUME_YES=1)

start/stop are normally invoked by the securetrash vault open/close hooks.
'@
}

# === system primitives (wrappers — mocked in Pester) ===

# Directory indexing state: 'enabled' (indexed) | 'disabled' (NotContentIndexed) | 'unknown'.
function Get-VwSearchState {
    param([string]$Path)
    try {
        $attrs = (Get-Item -LiteralPath $Path -Force -ErrorAction Stop).Attributes
        if ($attrs -band [System.IO.FileAttributes]::NotContentIndexed) { return 'disabled' }
        return 'enabled'
    } catch { return 'unknown' }
}

# Exclude a directory from Windows Search (set NotContentIndexed). Returns $true on success.
function Disable-VwSearchIndex {
    param([string]$Path)
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        $item.Attributes = $item.Attributes -bor [System.IO.FileAttributes]::NotContentIndexed
        return $true
    } catch { return $false }
}

# Bring back directory indexing (clear NotContentIndexed). Returns $true on success.
function Enable-VwSearchIndex {
    param([string]$Path)
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        $item.Attributes = $item.Attributes -band (-bnot [System.IO.FileAttributes]::NotContentIndexed)
        return $true
    } catch { return $false }
}

# Crawl-scope exclusion rule: the real fix, where NotContentIndexed is only a content hint.
# A user scope rule keeps the whole volume (names too) out of the index in Enhanced mode.
# Exclusion URLs must end in '\*' (MS Learn, "Managing Scope Rules"). The indexer stores the rule
# against the volume (file:///F:\[<volume id>]\), not the letter, and once the volume is gone
# the rule can no longer be removed (ERROR_INVALID_DRIVE, live run s67). securetrash always
# unmounts before its post-close hook, so the rule is left in place on purpose: the vault volume
# stays out of the index for good, and another volume that later gets the same letter is not
# affected (checked live, s67).
function Get-VwScopeUrl { param([string]$Path) return 'file:///' + $Path.TrimEnd('\', '/') + '\*' }

# Windows Search Crawl Scope Manager via COM, no Microsoft.Search.Interop.dll. Vtable order is
# from SearchAPI.h (Windows SDK 10.0.16299): placeholders keep the slots, never call them.
# Adding a rule works without elevation (live run s67); restarting WSearch (below) does not.
function Initialize-VwCsm {
    if ('VwSearch.Csm' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace VwSearch {
    [ComImport, Guid("AB310581-AC80-11D1-8DF3-00C04FB6EF69"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISearchManager {
        void _s3(); void _s4(); void _s5(); void _s6(); void _s7(); void _s8(); void _s9();
        ISearchCatalogManager GetCatalog([MarshalAs(UnmanagedType.LPWStr)] string catalog);
    }
    [ComImport, Guid("AB310581-AC80-11D1-8DF3-00C04FB6EF50"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISearchCatalogManager {
        void _s3(); void _s4(); void _s5(); void _s6(); void _s7(); void _s8(); void _s9(); void _s10();
        void _s11(); void _s12(); void _s13(); void _s14(); void _s15(); void _s16(); void _s17(); void _s18();
        void _s19(); void _s20(); void _s21(); void _s22(); void _s23(); void _s24(); void _s25(); void _s26();
        void _s27();
        ISearchCrawlScopeManager GetCrawlScopeManager();
    }
    [ComImport, Guid("AB310581-AC80-11D1-8DF3-00C04FB6EF55"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISearchCrawlScopeManager {
        void _s3(); void _s4(); void _s5(); void _s6(); void _s7();
        void AddUserScopeRule([MarshalAs(UnmanagedType.LPWStr)] string url, [MarshalAs(UnmanagedType.Bool)] bool include,
                              [MarshalAs(UnmanagedType.Bool)] bool overrideChildren, uint followFlags);
        void _s9(); void _s10(); void _s11(); void _s12(); void _s13();
        void IncludedInCrawlScopeEx([MarshalAs(UnmanagedType.LPWStr)] string url,
                                    [MarshalAs(UnmanagedType.Bool)] out bool included, out int reason);
        void _s15();
        void SaveAll();
    }
    public static class Csm {
        const int CLUSIONREASON_USER = 2;
        static ISearchCrawlScopeManager Open() {
            Type t = Type.GetTypeFromCLSID(new Guid("7D096C5F-AC08-4F1F-BEB7-5C22C517CE39"));
            return ((ISearchManager)Activator.CreateInstance(t)).GetCatalog("SystemIndex").GetCrawlScopeManager();
        }
        // 0 = a user rule already excludes the path (ours from an earlier session, or the user's);
        // 1 = added, path excluded; 2 = added, yet the path is still in scope (a Group Policy
        // include wins over user rules). overrideChildren=false: true would wipe the user's own
        // rules under the path.
        public static int Exclude(string dirUrl, string rule) {
            ISearchCrawlScopeManager m = Open();
            bool included; int reason;
            m.IncludedInCrawlScopeEx(dirUrl, out included, out reason);
            if (!included && reason == CLUSIONREASON_USER) return 0;
            m.AddUserScopeRule(rule, false, false, 0);
            m.SaveAll();
            m.IncludedInCrawlScopeEx(dirUrl, out included, out reason);
            return included ? 2 : 1;
        }
    }
}
'@
}

# One COM call, kept apart so tests can stand in for the indexer.
function Invoke-VwCsmExclude {
    param([string]$Path)
    Initialize-VwCsm
    return [VwSearch.Csm]::Exclude(('file:///' + $Path.TrimEnd('\', '/') + '\'), (Get-VwScopeUrl $Path))
}

function Restart-VwSearchService { Restart-Service -Name WSearch -Force -ErrorAction Stop }

# Make sure the exclusion rule is in place. 'added' | 'present' (a rule already excludes the
# path: ours from an earlier session of this vault, or the user's) | 'partial' (added, but
# something still keeps the path in scope) | 'off' (the indexer is not running: nothing
# indexes) | 'failed'.
# The indexer maps a letter to a volume only when the volume arrives. securetrash attaches the
# vault locked and without a letter and assigns one after unlock, so until WSearch restarts the
# indexer answers ERROR_INVALID_DRIVE for the vault on every open (live run s67; waiting did not
# help). One restart, then short retries while it settles.
function Add-VwSearchScope {
    param([string]$Path)
    # Only a stopped service is 'off'. StartPending is another vault's start restarting it right
    # now: the COM calls below fail or retry, and a failure is reported, not hidden as 'off'.
    try {
        if ((Get-Service -Name WSearch -ErrorAction Stop).Status -eq 'Stopped') { return 'off' }
    } catch { return 'off' }
    $restarted = $false
    for ($i = 0; $i -lt 10; $i++) {
        try {
            switch (Invoke-VwCsmExclude -Path $Path) {
                1 { return 'added' }
                2 { return 'partial' }
                default { return 'present' }
            }
        } catch {
            $e = $_.Exception
            while ($e.InnerException) { $e = $e.InnerException }
            if ($e.HResult -ne -2147024881) { return 'failed' }   # 0x8007000F ERROR_INVALID_DRIVE
            if (-not $restarted) {
                try { Restart-VwSearchService } catch { return 'failed' }
                $restarted = $true
            } else { Start-Sleep -Seconds 1 }
        }
    }
    return 'failed'
}

# Existing VSS shadow copies (honest analog of tmutil listlocalsnapshots): a count, or the
# string 'unknown'. Tri-state on purpose. vssadmin needs an administrator console, and it also
# fails when the service is off - both used to be reported as 0, i.e. "no shadow copies", which
# is a lie in the reassuring direction about the one channel that can hold a full plaintext
# copy of a file that was outside the vault. securetrash's snapshot note is tri-state for
# exactly this reason; this is the same rule applied here.
function Get-VwShadowCount {
    try {
        $out = & vssadmin list shadows 2>$null
        if ($LASTEXITCODE -ne 0) { return 'unknown' }
        if (-not $out) { return 'unknown' }
        return @($out | Where-Object { $_ -match 'Shadow Copy ID' }).Count
    } catch { return 'unknown' }
}

# Cloud detection: return an array of @{ Sev='ok'|'warn'; Text=... } for active daemons.
function Get-VwCloudLines {
    param([string]$Mount)
    $lines = @()
    foreach ($d in $script:VW_CLOUD_TABLE) {
        if (-not (Get-Process -Name $d.Proc -ErrorAction SilentlyContinue)) { continue }
        $inside = $false
        foreach ($f in $d.Folders) {
            if (-not $f) { continue }
            try { $cf = (Resolve-Path -LiteralPath $f -ErrorAction Stop).Path } catch { continue }
            $m = $Mount.TrimEnd('\')
            $c = $cf.TrimEnd('\')
            if ($m -eq $c -or $m.StartsWith($c + '\')) { $inside = $true; break }
        }
        if ($inside) { $lines += @{ Sev = 'warn'; Text = (T 'cloud_inside' $d.Label) } }
        else         { $lines += @{ Sev = 'ok';   Text = (T 'cloud_outside' $d.Label) } }
    }
    return $lines
}

# Argument for a Windows command line: trailing backslashes before the closing quote escape
# it (CommandLineToArgvW), so a volume path like 'V:\' turned into 'V:"' and the task got a
# broken argument. Only trailing backslashes are doubled — inside the path they escape nothing.
function ConvertTo-VwArgvSafe {
    param([string]$Value)
    return ($Value -replace '(\\+)$', '$1$1')
}

# Every entry point we create for something OTHER than the current console — a Task Scheduler
# action, a securetrash hook — must carry -ExecutionPolicy Bypass. The installed shim starts
# `pwsh -ExecutionPolicy Bypass` for its own process only; that is a per-process setting and does
# not become the policy of a task registered from it. On a machine whose effective policy is
# Restricted (a default, and common under corporate policy), `pwsh -File script.ps1` refuses to
# load the file: the task registers as Ready and then does nothing at fire time — the TTL passes
# with the vault still open and the guard never restores the Search exclusion (audit 2026-09-07,
# F03). Machine policy is not touched: -ExecutionPolicy applies to the started process only.
function Get-VwPwshArgs {
    param([string]$Self, [string]$Verb, [string]$Mount, [switch]$Hidden)
    $hide = if ($Hidden) { '-WindowStyle Hidden ' } else { '' }
    return "-NoProfile -ExecutionPolicy Bypass ${hide}-File `"$(ConvertTo-VwArgvSafe $Self)`" $Verb `"$(ConvertTo-VwArgvSafe $Mount)`""
}

# Both tasks run as THIS user, elevated. Without -RunLevel Highest the task registers happily
# and then fails at fire time: Lock-BitLocker is administrator-only, so the TTL would expire
# with the vault still open and nothing to show for it. Interactive logon (not S4U) because the
# task acts on a volume the logged-on user has mounted, and it needs that session to exist.
function New-VwTaskPrincipal {
    $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    return (New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Highest)
}

# Register the one-shot auto-exit task. Returns the label (or '' on failure).
function Register-VwTtlTask {
    param([string]$Mount, [int]$Seconds, [string]$Self)
    $label = 'vaultwatch-ttl-' + (($Mount -replace '[^a-zA-Z0-9]', '_'))
    try {
        $arg = Get-VwPwshArgs -Self $Self -Verb '_ttl_fire' -Mount $Mount -Hidden
        $action = New-ScheduledTaskAction -Execute 'pwsh.exe' -Argument $arg
        $trigger = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddSeconds($Seconds))
        Register-ScheduledTask -TaskName $label -Action $action -Trigger $trigger `
            -Principal (New-VwTaskPrincipal) -Force -ErrorAction Stop | Out-Null
        return $label
    } catch {
        Write-VwWarn (T 'ttl_sched_fail')
        return ''
    }
}

# Remove a task. $true when it is gone (removed, or never there), $false when it stays.
# Both tasks run elevated, and a plain console cannot remove them ("Access is denied", live
# run s67) - that used to be swallowed, so stop reported a clean exit with the tasks still there.
# Only a confirmed absence counts as gone: a scheduler query that fails is not "no task".
function Remove-VwTask {
    param([string]$Name)
    try { Unregister-ScheduledTask -TaskName $Name -Confirm:$false -ErrorAction Stop; return $true }
    catch { return ($_.CategoryInfo.Category -eq 'ObjectNotFound') }
}

# Remove the TTL and guard tasks of a mount; returns the names that stay registered. The TTL
# label is derived when the state does not name one, so a session-less stop removes it too.
function Remove-VwSessionTasks {
    param([string]$Mount, [string]$TtlLabel)
    if (-not $TtlLabel) { $TtlLabel = 'vaultwatch-ttl-' + ($Mount -replace '[^a-zA-Z0-9]', '_') }
    $left = @()
    if (-not (Unregister-VwTtlTask -Label $TtlLabel)) { $left += $TtlLabel }
    if (-not (Unregister-VwGuardTask -Mount $Mount)) { $left += (Get-VwGuardLabel -Mount $Mount) }
    return $left
}

# Remove the auto-exit task (idempotent).
function Unregister-VwTtlTask {
    param([string]$Label)
    if (-not $Label) { return $true }
    return (Remove-VwTask -Name $Label)
}

# --- unmount-guard: auto-restore of the Search exclusion when the volume vanishes bypassing `vaultwatch stop` ---
# Why: ejecting a VHDX via Explorer (or a detach bypassing the securetrash post-close hook) leaves
# NotContentIndexed hanging indefinitely. macOS catches this with an event (launchd WatchPaths). On
# Windows there is no reliable, verifiable removal event for a VHDX, so the guard is POLLING: a
# repeating Task Scheduler task calls `vaultwatch _guard_fire <mount>` once a minute. That one
# restores ONLY if the volume is really gone (otherwise no-op). Difference from macOS: latency of
# up to ~1 minute (honestly documented in the README). Requires PS7 (like the whole tool, see Assert-VwPs7).
function Get-VwGuardLabel {
    param([string]$Mount)
    return 'vaultwatch-guard-' + (($Mount -replace '[^a-zA-Z0-9]', '_'))
}

# Register the polling guard. Returns the label (or '' on failure). System adapter
# (New-ScheduledTask*/Register-ScheduledTask) — like Register-VwTtlTask, logic is covered via _guard_fire.
function Register-VwGuardTask {
    param([string]$Mount, [string]$Self)
    $label = Get-VwGuardLabel -Mount $Mount
    try {
        $arg = Get-VwPwshArgs -Self $Self -Verb '_guard_fire' -Mount $Mount -Hidden
        $action  = New-ScheduledTaskAction -Execute 'pwsh.exe' -Argument $arg
        # -RepetitionDuration is MANDATORY: without it -RepetitionInterval registers as a one-shot
        # (fires once immediately, while the volume is still mounted → no-op — and never repeats
        # again, the guard is silently dead). 10 years = practically indefinite polling;
        # stop/_guard_fire remove it sooner.
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) `
                     -RepetitionInterval (New-TimeSpan -Minutes 1) `
                     -RepetitionDuration (New-TimeSpan -Days 3650)
        Register-ScheduledTask -TaskName $label -Action $action -Trigger $trigger `
            -Principal (New-VwTaskPrincipal) -Force -ErrorAction Stop | Out-Null
        return $label
    } catch {
        Write-VwWarn (T 'guard_sched_fail')
        return ''
    }
}

# Remove the guard task by mount (idempotent, race-safe: the label is derived from the mount, not from state).
function Unregister-VwGuardTask {
    param([string]$Mount)
    if (-not $Mount) { return $true }
    return (Remove-VwTask -Name (Get-VwGuardLabel -Mount $Mount))
}

# Is the volume busy with open files? Best-effort: Get-SmbOpenFile only catches NETWORK (SMB)
# file opens on this host; Windows local handles cannot be enumerated cheaply. Hence the detection
# is positive-only: $true only if we definitely found an open file on the volume's drive, else
# $false. The hard fail-closed for local handles comes from Invoke-VwDismount itself (without
# -Force BitLocker will refuse to lock a busy volume).
# Parity with bash `lsof` is partial and honestly limited (manifesto > features).
function Test-VwMountBusy {
    param([string]$Mount)
    if ($Mount.Length -lt 2) { return $false }
    $drive = $Mount.Substring(0, 2)   # "V:" out of "V:\"
    try {
        $open = @(Get-SmbOpenFile -ErrorAction Stop | Where-Object {
            $_.Path -and $_.Path.StartsWith($drive, [System.StringComparison]::OrdinalIgnoreCase)
        })
        return ($open.Count -gt 0)
    } catch {
        return $false   # detection unavailable — safety is held by Invoke-VwDismount
    }
}

# Dismount/lock the vault. With -Force → BitLocker -ForceDismount (tears open handles,
# data-loss risk — only via an explicit --force + confirmation). Without -Force → plain
# Lock-BitLocker: BitLocker itself REFUSES to lock a busy volume (fail-closed, parity with
# bash `hdiutil detach` without -force). Returns $true on success.
function Invoke-VwDismount {
    param([string]$Mount, [bool]$Force)
    try {
        if ($Force) {
            Lock-BitLocker -MountPoint $Mount -ForceDismount -ErrorAction Stop | Out-Null
        } else {
            Lock-BitLocker -MountPoint $Mount -ErrorAction Stop | Out-Null
        }
        return $true
    } catch { return $false }
}

# Mountpoints of all volumes — drive letters AND folder mount points (`C:\Vault\`).
# A wrapper for Mock. $null means "could not read the table": no CIM cmdlets
# (non-Windows test run), WMI refusal, or missing privileges — that is NOT "nothing is mounted".
function Get-VwMountPoints {
    try {
        $vols = Get-CimInstance -ClassName Win32_Volume -ErrorAction Stop
        if ($null -eq $vols) { return $null }
        return @($vols | ForEach-Object { $_.Name } | Where-Object { $_ })
    } catch { return $null }
}

# Is the volume DEFINITELY gone? We ask the volume table, not for directory existence: a vault
# mounted into a folder (`C:\Vault`) leaves the folder itself in place after an eject, and
# `Test-Path` treated such a vault as open. The cost of a mistake is maximal: the guard stayed
# silent, NotContentIndexed was NEVER cleared, and the session hung around, blocking the next
# start (mirror of bash `_vault_gone`).
#
# "Could not read" is treated as "might be open": removing protection from a volume we
# know nothing about is not allowed.
function Test-VwVaultGone {
    param([string]$Mount)
    if (-not $Mount) { return $false }
    $points = Get-VwMountPoints
    if ($null -eq $points) { return $false }
    $needle = $Mount.TrimEnd('\', '/')
    foreach ($p in $points) {
        if ($p.TrimEnd('\', '/') -ieq $needle) { return $false }
    }
    return $true
}

# === state helpers ===

function Get-VwStateFile {
    param([string]$Mount)
    $safe = ($Mount -replace '[^a-zA-Z0-9]', '_')
    return (Join-Path $script:VW_STATE_DIR $safe)
}

# The volume behind a mount point: Win32_Volume.DeviceID (\\?\Volume{...}\). $null when it
# cannot be read (non-Windows test run, WMI refusal): callers then fall back to the mount path.
function Get-VwVolumeId {
    param([string]$Mount)
    try {
        $name = $Mount.TrimEnd('\', '/') + '\'
        $v = Get-CimInstance -ClassName Win32_Volume -ErrorAction Stop |
            Where-Object { $_.Name -ieq $name } | Select-Object -First 1
        if ($v) { return [string]$v.DeviceID }
    } catch { }
    return $null
}

# A restore debt left by a stop after eject, filed under the volume it belongs to, not under
# the mount path: another vault that later gets the same letter must not settle it (clearing
# the attribute on the wrong volume and losing the real debt), and the vault settles it under
# whatever letter it gets next (Codex review s67).
function Get-VwDebtFile {
    param([string]$VolumeId)
    return (Join-Path $script:VW_STATE_DIR ('debt_' + ($VolumeId -replace '[^a-zA-Z0-9]', '_')))
}

# Read the state file into a hashtable (key=value per line).
function Read-VwState {
    param([string]$Path)
    $h = @{}
    if (-not (Test-Path -LiteralPath $Path)) { return $h }
    foreach ($line in Get-Content -LiteralPath $Path) {
        $kv = $line -split '=', 2
        if ($kv.Count -eq 2) { $h[$kv[0]] = $kv[1] }
    }
    return $h
}

# Duration ("30m"/"2h"/"45s"/"1d"/seconds) → seconds; $null on garbage.
function ConvertFrom-VwDuration {
    param([string]$S)
    if ($S -notmatch '^([0-9]+)([smhd]?)$') { return $null }
    $n = [int]$matches[1]; $u = $matches[2]
    switch ($u) {
        's'      { return $n }
        ''       { return $n }
        'm'      { return $n * 60 }
        'h'      { return $n * 3600 }
        'd'      { return $n * 86400 }
    }
}

# Seconds → "Hh Mm Ss" / "Mm Ss".
function Format-VwDuration {
    param([int]$S)
    $h = [math]::Floor($S / 3600); $m = [math]::Floor(($S % 3600) / 60); $sec = $S % 60
    if ($h -gt 0) { return "${h}h ${m}m ${sec}s" } else { return "${m}m ${sec}s" }
}

function Get-VwNow { return [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }

# Validate/canonicalize the mountpoint argument (for start: it must exist).
function Resolve-VwMount {
    param([string]$Raw, [bool]$MustExist = $true)
    if (-not $Raw) { Write-VwErr (T 'need_mount'); Stop-VwCommand 1 }
    if ($MustExist -and -not (Test-Path -LiteralPath $Raw -PathType Container)) {
        Write-VwErr (T 'mount_missing' $Raw); Stop-VwCommand 1
    }
    try { return (Resolve-Path -LiteralPath $Raw -ErrorAction Stop).Path } catch { return $Raw }
}

# === hooks ===

function Write-VwHook {
    param([string]$Name, [string]$Action, [string]$Self)
    $path = Join-Path $script:ST_HOOK_DIR $Name
    if ((Test-Path -LiteralPath $path) -and -not (Select-String -LiteralPath $path -SimpleMatch $script:VW_HOOK_SIGNATURE -Quiet)) {
        Write-VwWarn (T 'hook_skip_foreign' $path)
        return
    }
    $body = @"
@echo off
$script:VW_HOOK_SIGNATURE
pwsh -NoProfile -ExecutionPolicy Bypass -File "$Self" $Action %*
"@
    Set-Content -LiteralPath $path -Value $body -Encoding ASCII
}

function Invoke-VwInstallHooks {
    param([string]$Self)
    New-Item -ItemType Directory -Path $script:ST_HOOK_DIR -Force | Out-Null
    Write-VwHook -Name 'post-open.cmd'  -Action 'start' -Self $Self
    Write-VwHook -Name 'post-close.cmd' -Action 'stop'  -Self $Self
    Write-VwInfo (T 'hooks_installed' $script:ST_HOOK_DIR)
}

function Invoke-VwUninstallHooks {
    $removed = $false
    foreach ($name in @('post-open.cmd', 'post-close.cmd')) {
        $path = Join-Path $script:ST_HOOK_DIR $name
        if (-not (Test-Path -LiteralPath $path)) { continue }
        if (Select-String -LiteralPath $path -SimpleMatch $script:VW_HOOK_SIGNATURE -Quiet) {
            Remove-Item -LiteralPath $path -Force; $removed = $true
        } else {
            Write-VwWarn (T 'hook_skip_rm' $path)
        }
    }
    if ($removed) { Write-VwInfo (T 'hooks_removed' $script:ST_HOOK_DIR) }
}

# === commands ===

function Invoke-VwStart {
    param([string[]]$ArgList, [string]$Self)
    $ttlSecs = 0; $ttlForce = $false; $raw = ''
    for ($i = 0; $i -lt $ArgList.Count; $i++) {
        switch ($ArgList[$i]) {
            '--ttl' {
                $i++
                $d = ConvertFrom-VwDuration ([string]$ArgList[$i])
                if ($null -eq $d) { Write-VwErr (T 'ttl_bad' ([string]$ArgList[$i])); Stop-VwCommand 1 }
                $ttlSecs = $d
            }
            '--force' { $ttlForce = $true }
            default {
                if ($ArgList[$i] -like '-*') { Write-VwErr (T 'unknown_cmd' $ArgList[$i]); Stop-VwCommand 1 }
                $raw = $ArgList[$i]
            }
        }
    }
    $mount = Resolve-VwMount -Raw $raw -MustExist $true

    # Session already exists for this mount? A repeated start would overwrite the saved
    # pre-session state with the current one (Search already excluded) → stop would not restore
    # the original (Search OFF forever). We refuse idempotently (P2-6, parity with bash).
    $volumeId = Get-VwVolumeId -Mount $mount
    $carrySearchEnabled = $false
    $sfExisting = Get-VwStateFile -Mount $mount
    if (Test-Path -LiteralPath $sfExisting) {
        # Session with an unfinished restore: the previous stop could not bring indexing back
        # because the volume had already been unmounted by then (the normal path — securetrash
        # closes the vault BEFORE invoking the post-close hook). The attribute lives on the
        # volume itself and survives remounting, so the debt has been waiting for exactly this
        # moment: the volume is in front of us again. Pay it off and continue with a normal
        # start — otherwise the exclusion would remain forever and the ghost session would
        # block watching. Mirror of bash.
        $stPending = Read-VwState -Path $sfExisting
        if ($stPending['pending_restore'] -eq '1' -and -not (Test-VwVaultGone -Mount $mount)) {
            if (Enable-VwSearchIndex -Path $mount) {
                Write-VwInfo (T 'restore_finished' $mount)
            } else {
                # Could not pay it off. We do NOT lose the debt: before us, indexing was
                # ENABLED, and the new session must carry that knowledge — otherwise its stop
                # would "restore" a "was disabled" state, and NotContentIndexed would stay on
                # the volume forever, silently.
                Write-VwWarn (T 'restore_search_fail' $mount)
                $carrySearchEnabled = $true
            }
            Remove-Item -LiteralPath $sfExisting -Force -ErrorAction SilentlyContinue
        } else {
            Write-VwWarn (T 'already_watching' $mount); return
        }
    }
    # A debt of THIS volume from a session that ended after eject, under whatever letter it had.
    $debt = if ($volumeId) { Get-VwDebtFile -VolumeId $volumeId } else { $null }
    $debtSettled = $null
    if ($debt -and (Test-Path -LiteralPath $debt)) {
        if (Enable-VwSearchIndex -Path $mount) { Write-VwInfo (T 'restore_finished' $mount) }
        else { Write-VwWarn (T 'restore_search_fail' $mount); $carrySearchEnabled = $true }
        $debtSettled = $debt   # removed once the session below is on disk: it carries the debt on
    }

    # Windows Search: remember the state, then exclude the directory.
    $searchWas = Get-VwSearchState -Path $mount
    # An unpaid debt trumps what we observe now: it reads "excluded" now precisely because
    # we excluded it and could not clear it.
    if ($carrySearchEnabled) { $searchWas = 'enabled' }
    $searchSet = 0
    $searchOk = $true
    if ($searchWas -ne 'disabled') {
        if (Disable-VwSearchIndex -Path $mount) { $searchSet = 1 } else { $searchOk = $false }
    }
    # A carried debt means the attribute is still on the volume and still ours to clear, whether
    # or not this start managed to set it: with search_set=0 the next stop would drop the debt.
    if ($carrySearchEnabled) { $searchSet = 1 }
    # The crawl-scope rule, independent of the attribute: it is what keeps names out of the index.
    $scopeSet = 0
    $scope = Add-VwSearchScope -Path $mount
    # 'partial' is not recorded: stop would then claim the vault stays out of the index.
    if ($scope -eq 'added' -or $scope -eq 'present') { $scopeSet = 1 }
    if ($scope -eq 'failed' -or $scope -eq 'partial') { $searchOk = $false }

    # Session state.
    New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
    $sf = Get-VwStateFile -Mount $mount
    $lines = @(
        "mount=$mount"
        "started=$(Get-VwNow)"
        "search_was=$searchWas"
        "search_set=$searchSet"
        "scope_set=$scopeSet"
        "volume=$volumeId"
        "ttl_secs=$ttlSecs"
        "ttl_force=$([int]$ttlForce)"
    )

    # TTL auto-exit via Task Scheduler. VW_NO_SPAWN=1 suppresses it (state unit tests).
    if ($ttlSecs -gt 0 -and $env:VW_NO_SPAWN -ne '1') {
        $label = Register-VwTtlTask -Mount $mount -Seconds $ttlSecs -Self $Self
        $lines += "ttl_label=$label"
    }

    # unmount-guard: always (not only with TTL) — so an eject bypassing stop also auto-restores
    # the Search exclusion. VW_NO_SPAWN=1 suppresses the actual registration (unit tests). Parity with bash.
    if ($env:VW_NO_SPAWN -ne '1') {
        $glabel = Register-VwGuardTask -Mount $mount -Self $Self
        if ($glabel) { $lines += "guard_label=$glabel" }
    }
    Set-Content -LiteralPath $sf -Value $lines -ErrorAction Stop
    if ($debtSettled) { Remove-Item -LiteralPath $debtSettled -Force -ErrorAction SilentlyContinue }

    if ($searchOk) { Write-VwInfo (T 'watching' $mount) }
    else {
        Write-VwInfo (T 'watching_plain' $mount)
        Write-VwWarn (T 'search_fail' $mount)
    }
    if ($ttlSecs -gt 0) { Write-VwInfo (T 'ttl_scheduled' (Format-VwDuration $ttlSecs)) }
    foreach ($c in (Get-VwCloudLines -Mount $mount)) {
        if ($c.Sev -eq 'warn') { Write-VwWarn $c.Text } else { Write-VwInfo $c.Text }
    }
}

function Invoke-VwStop {
    param([string[]]$ArgList)
    $raw = [string]$ArgList[0]
    if (-not $raw) { Write-VwErr (T 'need_mount'); Stop-VwCommand 1 }
    # On close the vault is already unmounted — the directory may be absent; existence not required.
    $mount = Resolve-VwMount -Raw $raw -MustExist $false
    $sf = Get-VwStateFile -Mount $mount
    if (-not (Test-Path -LiteralPath $sf)) {
        # Remove tasks orphaned by an earlier stop that had no rights (LOW-2, s67).
        $left = @(Remove-VwSessionTasks -Mount $mount)
        if ($left.Count -gt 0) { Write-VwWarn (T 'task_remove_fail' ($left -join ', ')) }
        # "Mount it and run vaultwatch stop": the debt waits under the volume, not this path.
        $vid = Get-VwVolumeId -Mount $mount
        $debt = if ($vid) { Get-VwDebtFile -VolumeId $vid } else { $null }
        if ($debt -and (Test-Path -LiteralPath $debt)) {
            if (-not (Enable-VwSearchIndex -Path $mount)) { Write-VwWarn (T 'restore_incomplete' $mount); Stop-VwCommand 1 }
            Write-VwInfo (T 'restore_finished' $mount)
            # A record left behind would let a later stop clear an exclusion the user sets meanwhile.
            try { Remove-Item -LiteralPath $debt -Force -ErrorAction Stop }
            catch { Write-VwWarn (T 'debt_remove_fail' $mount $debt); Stop-VwCommand 1 }
        } else { Write-VwWarn (T 'no_session' $mount) }
        if ($left.Count -gt 0) { Stop-VwCommand 1 }
        return
    }

    $st = Read-VwState -Path $sf
    $started = [int]($st['started']); if (-not $started) { $started = Get-VwNow }
    $searchWas = $st['search_was']
    $searchSet = $st['search_set']
    $scopeSet = $st['scope_set']
    $ttlLabel = $st['ttl_label']
    $volumeId = $st['volume']

    # Remove the auto-exit timer and the unmount-guard (by mount: race-safe even if guard_label
    # never made it into state). What a plain console cannot remove is reported, not hidden;
    # the session itself still ends, so a leftover task has nothing to act on.
    $tasksLeft = @(Remove-VwSessionTasks -Mount $mount -TtlLabel $ttlLabel)

    # Restore EXACTLY what was changed.
    $restoreOk = $true
    $searchNa = $false
    if ($searchSet -eq '1') {
        if (Test-VwVaultGone -Mount $mount) {
            $searchNa = $true   # nothing to re-enable — but claiming "re-enabled" is off-limits too (see report below)
            # The volume is already unmounted (e.g. Explorer eject → guard invoked stop) — there
            # is NOTHING to index, restore is N/A, and that is NOT an error (mirror of bash).
            # Otherwise a stale state file would block the next start forever: the guard is
            # already removed, yet the session "hangs" (AUDIT_2026-08-03 P0-4). A mountpoint
            # folder left behind after an eject lands here too.
        } elseif (-not (Enable-VwSearchIndex -Path $mount)) {
            # TOCTOU: the volume could vanish BETWEEN the check and Enable — recheck; gone →
            # the same N/A branch (debt kept), otherwise an honest restore failure (Codex review
            # P0-4; s67: the gone case used to report success and delete the debt).
            if (Test-VwVaultGone -Mount $mount) { $searchNa = $true } else { $restoreOk = $false }
        }
    }

    # --- session report ---
    $dur = [int]((Get-VwNow) - $started)
    Write-Output (T 'rep_header')
    Write-Output (T 'rep_duration' (Format-VwDuration $dur))
    # "Re-enabled" — only if we truly re-enabled it. The attribute would survive the volume
    # being remounted, so for an unmounted volume the report says outright that indexing is still off.
    if ($searchSet -ne '1') { Write-Output (T 'rep_search_keep') }
    elseif ($searchNa) { Write-Output (T 'rep_search_na') }
    else { Write-Output (T 'rep_search_on' $mount) }
    if ($scopeSet -eq '1') { Write-Output (T 'rep_scope_kept' $mount) }
    $cloud = @(Get-VwCloudLines -Mount $mount)
    if ($cloud.Count -gt 0) {
        foreach ($c in $cloud) { Write-Output "  cloud daemons:   $($c.Text)" }
    } else { Write-Output (T 'rep_cloud_none') }
    $nsnap = Get-VwShadowCount
    if ($nsnap -eq 'unknown') { Write-Output (T 'rep_snap_na') }
    elseif ($nsnap -gt 0)     { Write-Output (T 'rep_snap_some' "$nsnap") }
    else                      { Write-Output (T 'rep_snap_none') }
    Write-Output (T 'rep_swap')

    if ($tasksLeft.Count -gt 0) { Write-VwWarn (T 'task_remove_fail' ($tasksLeft -join ', ')) }
    if ($searchNa) {
        # The restore is still owed: we were the ones who set the exclusion, and it can only be
        # cleared on a mounted volume. We do NOT delete the session — otherwise the report's
        # advice is unactionable, the next start knows nothing about the debt, and the attribute
        # stays on the volume forever. We rewrite the file: the timer and the guard are already
        # removed, only the debt itself remains. Mirror of bash.
        $debtLines = @(
            "mount=$mount"
            "started=$started"
            "search_was=enabled"
            "search_set=1"
            "pending_restore=1"
        )
        $filed = $false
        if ($volumeId) {
            # Filed under the volume: frees this path for whatever is mounted here next. Only once
            # the debt is on disk does the session go; otherwise it stays where it was.
            try {
                Set-Content -LiteralPath (Get-VwDebtFile -VolumeId $volumeId) -Encoding utf8 -Value ($debtLines + "volume=$volumeId") -ErrorAction Stop
                Remove-Item -LiteralPath $sf -Force -ErrorAction SilentlyContinue
                $filed = $true
            } catch { }
        }
        if (-not $filed) { Set-Content -LiteralPath $sf -Encoding utf8 -Value $debtLines }
    }
    elseif ($restoreOk) { Remove-Item -LiteralPath $sf -Force -ErrorAction SilentlyContinue }
    else {
        # A non-zero exit code is mandatory: a stop that failed to restore the exclusions is
        # not a success. Otherwise the securetrash post-close hook and the scheduler would
        # consider the session closed, while the volume's indexing is still off and the
        # state file is alive (mirror of bash).
        Write-VwWarn (T 'restore_incomplete' $mount)
        Stop-VwCommand 1
    }
    if ($tasksLeft.Count -gt 0) { Stop-VwCommand 1 }
}

# Internal command: fires when --ttl expires (from the Task Scheduler task).
function Invoke-VwTtlFire {
    param([string[]]$ArgList)
    $raw = [string]$ArgList[0]; if (-not $raw) { return }
    $mount = Resolve-VwMount -Raw $raw -MustExist $false
    $sf = Get-VwStateFile -Mount $mount
    if (-not (Test-Path -LiteralPath $sf)) { return }   # no session (closed manually) — stay quiet

    $st = Read-VwState -Path $sf
    # A TTL task left over from an earlier session (a stop without rights could not remove it)
    # must not dismount whatever vault is at this mount now (Codex review s67).
    if ([int]$st['ttl_secs'] -le 0) { return }
    $ttlForce = ($st['ttl_force'] -eq '1')

    if (Test-VwMountBusy -Mount $mount) {
        # No second confirmation here, deliberately. _ttl_fire runs from a Task Scheduler task
        # with no console attached: Read-Host reads EOF, that is not 'yes', and the force path
        # could never once fire in production - the flag was dead. Consent for tearing open
        # handles was given, interactively, when the session was started with --force; there is
        # nobody at this end to ask again, and asking a machine is not consent.
        if ($ttlForce) {
            Write-VwWarn (T 'ttl_forcing' $mount)
            Invoke-VwDismount -Mount $mount -Force $true | Out-Null
        } else {
            Write-VwWarn (T 'ttl_busy' $mount); return
        }
    } else {
        Invoke-VwDismount -Mount $mount -Force $false | Out-Null
    }

    if (-not (Test-VwVaultGone -Mount $mount)) {
        Write-VwWarn (T 'ttl_detach_fail' $mount); Stop-VwCommand 1
    }
    Invoke-VwStop -ArgList @($mount)
}

# Internal command: fires from the guard's polling task. Restores the exclusion ONLY if the
# volume is really gone (eject bypassing stop); while the volume is in place — no-op (mirror of bash cmd_guard_fire).
function Invoke-VwGuardFire {
    param([string[]]$ArgList)
    $raw = [string]$ArgList[0]; if (-not $raw) { return }
    $mount = Resolve-VwMount -Raw $raw -MustExist $false
    if (-not (Test-VwVaultGone -Mount $mount)) { return }   # volume in place (or unknown) → no-op
    Invoke-VwStop -ArgList @($mount)                # volume gone → restore + session cleanup (+ guard removal)
}

function Invoke-VwStatus {
    $found = $false
    if (Test-Path -LiteralPath $script:VW_STATE_DIR) {
        foreach ($sf in (Get-ChildItem -LiteralPath $script:VW_STATE_DIR -File -ErrorAction SilentlyContinue)) {
            $found = $true
            $st = Read-VwState -Path $sf.FullName
            $mount = $st['mount']
            $started = [int]($st['started'])
            $searchWas = $st['search_was']
            $ttlSecs = [int]($st['ttl_secs'])
            $now = Get-VwNow
            if ($st['pending_restore'] -eq '1') {
                $vid = if ($st['volume']) { " (volume $($st['volume']))" } else { '' }
                Write-VwInfo (T 'status_debt' $mount $vid); continue
            }
            Write-VwInfo ((T 'status_session' $mount) + " (running $(Format-VwDuration ([int]($now - $started))))")
            Write-VwInfo (T 'status_search' $searchWas)
            if ($ttlSecs -gt 0) {
                $remaining = [int]($started + $ttlSecs - $now)
                if ($remaining -gt 0) { Write-VwInfo (T 'status_ttl' (Format-VwDuration $remaining)) }
            }
        }
    }
    if (-not $found) { Write-VwInfo (T 'status_no_sessions') }
}

function Invoke-VwVersion { Write-Output "vaultwatch $VERSION (Windows, beta)" }

# Require PowerShell 7+: the TTL task (Register-ScheduledTask -Execute pwsh.exe) and the .cmd
# hooks call pwsh.exe. Under Windows PowerShell 5.1 they silently fail to start → auto-dismount
# and the Search exclusion never fire, without a single error. Fail-closed with a clear message (P2-8).
function Assert-VwPs7 {
    param([version]$Version = $PSVersionTable.PSVersion)
    if ($Version.Major -lt 7) {
        Write-VwErr (T 'need_ps7' ([string]$Version))
        Stop-VwCommand 1
    }
}

# Administrator rights in this session (wrapper for Mock).
function Test-VwElevated {
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        return (New-Object System.Security.Principal.WindowsPrincipal($id)).IsInRole(
            [System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

# Fail-closed on `start` only, and for the same reason as the PS7 gate: everything a session
# is FOR happens later, in a scheduled task, where a failure is invisible. Unelevated, the TTL
# task cannot Lock-BitLocker and cannot register at the highest run level - the vault would sit
# open past its timer with a session file claiming it was guarded. stop/status stay ungated:
# tearing a session down and reading it are not privileged, and refusing there would strand the
# Search exclusion on the volume.
# ST_ASSUME_ELEVATED=1 is a TEST-ONLY hook (Pester runs these paths on macOS); it grants
# nothing - without real rights the scheduler and BitLocker refuse exactly as before.
function Assert-VwElevated {
    if ($env:ST_ASSUME_ELEVATED -eq '1') { return }
    if (Test-VwElevated) { return }
    # The launcher and the tray have raised the prompt on the user's behalf since s43, and
    # securetrash does it from its own command line since s45. `vaultwatch start` typed by hand
    # is the same act by the same user, so it asks too - and keeps the refusal for the cases
    # where asking is impossible or refused. Nothing about the fail-closed contract changes:
    # unelevated, the session is still never written.
    if (Test-VwSelfElevateAllowed) {
        Write-VwWarn (T 'elev_ask')
        $code = Invoke-VwSelfElevated -ToolArgs $script:VW_ARGV
        # $null = declined, or the process never started. Any other value is the elevated run's
        # exit code and becomes ours - a caller must not read success out of a failed start.
        if ($null -ne $code) { Stop-VwCommand $code }
        Write-VwErr (T 'elev_declined')
        Stop-VwCommand 1
    }
    Write-VwErr (T 'need_admin')
    Stop-VwCommand 1
}

# May we raise UAC at all? Three refusals, each for a failure we would otherwise ship:
# the elevated child must not prompt again (that loop has no end); a non-interactive caller -
# a securetrash hook, a scheduled task, CI - has nobody to click the dialog and needs the fast
# refusal it already gets today; ST_NO_SELF_ELEVATE=1 turns it off by hand (same name and
# meaning as in securetrash). Wrapper for Mock: UserInteractive cannot be mocked directly.
function Test-VwSelfElevateAllowed {
    if ($script:VW_ELEVATED_CHILD) { return $false }
    if ($env:ST_NO_SELF_ELEVATE -eq '1') { return $false }
    return [Environment]::UserInteractive
}

# Re-launch THIS script through UAC with the arguments it was given, and wait for it.
# Returns the elevated run's exit code, or $null when the prompt was declined / nothing started.
# The `_elevated` sentinel tells the child it IS the elevated copy: it never prompts again and
# holds its window open at the end, so the started session can be read before it disappears.
# Arguments go through ConvertTo-VwArgvSafe and quoting like every other command line we build
# (Get-VwPwshArgs): a mountpoint is a path, and a path can carry spaces.
# Wrapper for Mock: Pester must never open a real UAC prompt.
function Invoke-VwSelfElevated {
    param([string[]]$ToolArgs = @())
    $quoted = @($ToolArgs | ForEach-Object { "`"$(ConvertTo-VwArgvSafe $_)`"" })
    $arg = "-NoProfile -ExecutionPolicy Bypass -File `"$(ConvertTo-VwArgvSafe $PSCommandPath)`" _elevated"
    if ($quoted.Count -gt 0) { $arg = "$arg $($quoted -join ' ')" }
    try {
        $p = Start-Process -FilePath 'pwsh.exe' -Verb RunAs -Wait -PassThru -ArgumentList $arg -ErrorAction Stop
        return $p.ExitCode
    } catch {
        # A declined UAC prompt arrives here as a terminating error. Not an anomaly - it is the
        # user saying no, and the honest answer is that nothing was started.
        return $null
    }
}

function Invoke-VwMain {
    param([string[]]$Argv)
    try {
        Assert-VwPs7
        $self = $PSCommandPath
        # Internal: this is the script re-entered through UAC by Invoke-VwSelfElevated. The
        # sentinel is cut here, so `_elevated` never reaches the dispatch as a command.
        $script:VW_ELEVATED_CHILD = $false
        if ($Argv -and $Argv.Count -ge 1 -and $Argv[0] -eq '_elevated') {
            $script:VW_ELEVATED_CHILD = $true
            $Argv = @(if ($Argv.Count -ge 2) { $Argv[1..($Argv.Count - 1)] } else { @() })
        }
        # The arguments as given: this is what the elevated copy re-runs.
        $script:VW_ARGV = @($Argv)
        # --yes anywhere in the arguments == ST_ASSUME_YES=1 (securetrash contract).
        # After `--` arguments are literal: `stop -- --yes` is a mountpoint with that
        # name, not a flag (mirror of bash).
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
        if (-not $cmd) { Write-Output (Get-VwUsage); exit 1 }
        $rest = @(if ($Argv.Count -ge 2) { $Argv[1..($Argv.Count - 1)] } else { @() })
        switch ($cmd) {
            { $_ -in 'version', '-v', '--version' } { Invoke-VwVersion }
            { $_ -in 'help', '--help', '-h' }       { Write-Output (Get-VwUsage) }
            'install-hooks'   { Invoke-VwInstallHooks -Self $self }
            'uninstall-hooks' { Invoke-VwUninstallHooks }
            'status'          { Invoke-VwStatus }
            'start'           { Assert-VwElevated; Invoke-VwStart -ArgList $rest -Self $self }
            'stop'            { Invoke-VwStop -ArgList $rest }
            '_ttl_fire'       { Invoke-VwTtlFire -ArgList $rest }
            '_guard_fire'     { Invoke-VwGuardFire -ArgList $rest }
            default { Write-VwErr (T 'unknown_cmd' $cmd); [Console]::Error.WriteLine((Get-VwUsage)); exit 1 }
        }
    } catch [VwExit] {
        exit $_.Exception.Code
    } finally {
        # The elevated copy owns its console window, and the window dies with the process. Held
        # open in `finally`, so a start that ENDED IN AN ERROR is read too - that is the message
        # the user needs most, and the one a vanishing window costs them.
        if ($script:VW_ELEVATED_CHILD) {
            [Console]::Out.Write("$(T 'elev_close') ")
            [Console]::In.ReadLine() | Out-Null
        }
    }
}

# Dot-source guard: under `. vaultwatch.ps1` (Pester) main is NOT run; ST_NO_MAIN=1 silences it too.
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
    try { Invoke-VwMain -Argv $args }
    finally { if ($enc0) { try { [Console]::OutputEncoding = $enc0 } catch { } } }
}
