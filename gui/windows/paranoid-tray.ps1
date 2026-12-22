# paranoid-tray.ps1 — native Windows system-tray agent on top of the same signed PowerShell ports
# of Paranoid Tools (Phase B). Mirror of the macOS ParanoidBar.
#
# HONESTY (as in Phase A): the tray holds NO secrets and adds NO crypto. It shows status and
# launches the same CLIs (securetrash / panic / paranoid) in a NEW console window — output and
# password input go into the CLI itself, not through the GUI. A convenience layer, not a new tool.
#
# Launch (Windows, pwsh 7): pwsh -File paranoid-tray.ps1   (lives in the tray until "Quit").
# Menu/status logic can be dot-sourced under ST_NO_MAIN=1 for Pester (the WinForms loop won't start).

# --- status (read-only) ---
function Get-PtVaultMount {
    if ($env:ST_VAULT_VOLUME) { return $env:ST_VAULT_VOLUME }
    # The sidecar sits next to the container ITSELF (`<vault>.mount`), not in the profile: with
    # ST_VAULT_PATH an open custom vault would otherwise show as closed (found by Codex).
    $container = Get-PtVaultContainer
    if (-not $container) { return $null }
    $sidecar = "$container.mount"
    if (Test-Path -LiteralPath $sidecar) { $m = (Get-Content -LiteralPath $sidecar -Raw).Trim(); if ($m) { return $m } }
    return $null
}
# Vault container. ST_VAULT_PATH is the same override the CLI honors (AUDIT_2026-07-03 P0-1):
# without it the tray would show "vault not set up" next to an existing custom vault.
function Get-PtVaultContainer {
    if ($env:ST_VAULT_PATH) { return $env:ST_VAULT_PATH }
    $homeDir = if ($env:USERPROFILE) { $env:USERPROFILE } elseif ($env:HOME) { $env:HOME } else { $null }
    if (-not $homeDir) { return $null }
    return (Join-Path $homeDir 'SecureVault.vhdx')
}
# Mount points of all volumes — drive letters AND folder mount points (`C:\Vault\`).
# Wrapper for Mock. $null = the table could not be read (no CIM, WMI refusal, no rights).
function Get-PtMountPoints {
    try {
        $vols = Get-CimInstance -ClassName Win32_Volume -ErrorAction Stop
        if ($null -eq $vols) { return $null }
        return @($vols | ForEach-Object { $_.Name } | Where-Object { $_ })
    } catch { return $null }
}
# A drive letter in the volume table is not evidence that the vault is open. Locking a
# BitLocker volume keeps its letter and its Win32_Volume entry — the data is gone but the
# letter stays, which is exactly what R5 is about and exactly what the R5 test believed could
# not happen ("a locked VHDX gives no letter"). It does. On the live run the tray wrote
# "Vault is OPEN — at risk while open" over a volume panic had just locked (s46).
# One DriveInfo probe of the vault's own letter settles it; .IsReady is the call the mount
# table enumeration avoids, and avoiding it for every drive is not a reason to skip it here.
# Unreadable → treated as open: the contract's worst lie is 'closed' over a live vault.
function Test-PtMountUsable {
    param([string]$Mount)
    try {
        if ($Mount -notmatch '^[A-Za-z]:\\?$') { return $true }   # folder mount: nothing cheap to ask
        return ([System.IO.DriveInfo]::new($Mount)).IsReady
    } catch { return $true }
}
function Get-PtVaultState {
    # open / closed / none / unknown. We ask the volume table, not `Test-Path`: a vault
    # mounted into a folder leaves that folder in place after eject — the tray would write
    # "OPEN — at risk" over a closed vault (mirror of the launcher and bash `_status_vault`).
    $m = Get-PtVaultMount
    if ($m) {
        $points = Get-PtMountPoints
        if ($null -eq $points) { return 'unknown' }
        $needle = ([string]$m).TrimEnd('\', '/')
        foreach ($p in $points) {
            if ($p.TrimEnd('\', '/') -ieq $needle) {
                if (Test-PtMountUsable -Mount $m) { return 'open' }
                break   # attached but locked — R5, and the container below answers 'closed'
            }
        }
    }
    $container = Get-PtVaultContainer
    if ($container -and (Test-Path -LiteralPath $container)) { return 'closed' }
    return 'none'
}
# BitLocker status (platform honesty, mirror of macOS fileVaultOn). No answer -> "unknown", and
# fv_off covers both cases: 'off / unknown', which is honestly true.
#
# Not Get-BitLockerVolume: unelevated it waits about FIVE SECONDS on the WMI provider before it
# refuses, and the menu asked on every rebuild - every click and every poll tick - on the tray's
# only UI thread. A click then drew its menu seconds later or, with the next tick queued behind
# it, not at all: the "menu opens on some clicks and not others" of s46-s47 (measured on the live
# VM, s48: 5.1 s per call, 1 ms for the shell property). Explorer answers the same question from
# its property system, with no rights and no wait.
# System.Volume.BitLockerProtection: 1 = on, 2 = off, 3 = encrypting, 4 = decrypting,
# 5 = suspended, 6 = on and locked; empty = no BitLocker on this volume or this SKU. Only 1 and 6
# are "protected" - encrypting/suspended is not a disk that holds against a thief yet.
function Get-PtBitLockerProtection {
    # Wrapper for Mock: Pester must not depend on the CI agent's disk.
    param([string]$MountPoint)
    try { return (New-Object -ComObject Shell.Application).NameSpace($MountPoint).Self.ExtendedProperty('System.Volume.BitLockerProtection') }
    catch { return $null }
}
function Test-PtBitLocker {
    param([string]$MountPoint = $env:SystemDrive)
    return ((Get-PtBitLockerProtection -MountPoint $MountPoint) -in @(1, 6))
}

# The single-instance mutex. windows/paranoid.ps1 asks for the same name to learn whether a tray
# is already up; the Pester suites keep the two spellings equal.
$PtTrayMutexName = 'Local\ParanoidTools.Tray'

# --- localization: dictionary in code, mirror of macOS `strings` (keys 1:1, parity — Pester).
# Honest wording ("at risk") is translated without softening. ---
$script:PtStrings = @{
    en = @{
        vault_label='Vault:'; vault_open_risk='OPEN — at risk'; vault_closed='closed'; vault_not_setup='not set up'
        vault_unknown='state unknown — volume table unreadable'; vault_ask='Ask securetrash for the vault state'
        fv_label='BitLocker:'; fv_on='ON'; fv_off='off / unknown'
        status_item='Status — full read-only check'; panic_item='PANIC NOW — hide & lock'
        vault_menu='Vault'; vault_close='Close the vault'; vault_open='Open the vault'; vault_create='Create a vault'
        vault_delete='Delete the vault…'
        launcher_item='Open the full launcher (paranoid)'; settings_item='Settings…'; login_item='Start at login'
        login_admin_item='Start at login WITH admin rights (no UAC for vault and PANIC)'
        login_admin_on='Autostart now runs the tray as administrator: the panic hotkey fires with no prompt. The tray also holds administrator rights for the whole session - anything that compromises it is compromised with them.'
        login_admin_off='Elevated autostart removed. The tray starts as a normal user again, and vault actions and PANIC ask for rights when you use them.'
        login_admin_declined='Rights declined - the autostart setting was not changed.'
        login_admin_stale='Elevated autostart points at another copy of the tray, so logon still starts that one - this installed copy is not what runs. Pick "Start at login WITH admin rights" again to re-point it here.'
        setup_item='Setup guide…'; quit_item='Quit Paranoid Bar'
        ttl_expired='timer ran out'; auto_exit_in='closes by itself in'; watching_no_ttl='guarding, no timer'
        tip_open='Vault is OPEN — at risk while open'; tip_closed='Vault closed'
        notif_ttl_warn='Vault auto-closes in {0}'; notif_ttl_expired='vaultwatch TTL expired — vault is still OPEN'
        notif_long_open='Vault open for 30+ minutes (no vaultwatch)'; notif_panic_arm='Press again to PANIC'
        uac_suffix='(asks for admin rights)'; notif_uac_declined='Admin rights declined — NOTHING was done'
        notif_uac_declined_panic='Admin rights declined — clipboard cleared and screen locked; encrypted volumes were NOT closed'
        notif_hotkey_fail='Panic hotkey unavailable (taken by another app)'
        vw_start='Guard the vault — close it automatically after…'; vw_stop='Stop guarding the vault (vaultwatch)'
        vw_needs_open='Guard the vault (vaultwatch) — open the vault first'
        ttl_30m='30 minutes'; ttl_1h='1 hour'; ttl_2h='2 hours'; ttl_4h='4 hours'; ttl_none='No timer — until I close it'
        notepad_menu='Notepad — text that never touches the disk (ghostdraft)'
        ghost_note='Write a note — it vanishes when you close it'; ghost_pipe='Paste text to look at it — nothing is saved'
        secrets_menu='Secrets — split into shares / combine (seedsplit)'
        split_item='Split a secret into shares'; combine_item='Combine shares back into the secret'
        press_enter_close='Done. Press Enter to close this window'
        notif_hotkey_moved='Panic hotkey is now {0}, pressed twice (was Ctrl+Alt+Shift+P). Change it in Settings.'
        hint_combine='Paste the shares, one per line. Then press Ctrl-Z and Enter.'
        hint_pipe='Paste the text, then press Ctrl-Z and Enter. Nothing is written to disk.'
        hint_split='Type the secret (it is not shown). You get 3 shares, and any 2 of them bring it back: write each one down and keep them in different places.'
        set_title='Paranoid Bar — Settings'
        set_vol='Vault volume:'; set_poll='Poll interval (s):'; set_lang='Language:'; set_hotkey='Panic hotkey:'
        set_save='Save'; set_cancel='Cancel'; set_setup_btn='Show setup guide'; hk_off='Off'; lang_system='System'
        ob_title='Paranoid Bar — Welcome'
        ob_sub='A status bar over the same signed CLIs. Secrets never pass through the GUI.'
        ob_cli_ok='CLIs installed (all 5 tools + launcher)'; ob_cli_missing='CLIs not found — install first'
        ob_vault_ok='Vault created'; ob_vault_missing='No vault yet'; ob_create_btn='Create vault…'
        ob_hotkey_line='Panic hotkey'; ob_login_line='Start at login'; ob_enable_btn='Enable'
        ob_risk='An open vault is always "at risk" — the GUI never hides that.'; ob_done='Done'
        ob_icon_line='Icon on the taskbar (Windows hides new icons under ^)'; ob_show_btn='Show it'
        ob_howto='Click the padlock icon, left or right button, for the menu.'
        set_vol_auto='automatic - leave empty'
        upd_item='Update available: {0}'; upd_check_item='Check for updates once a day'
        notif_update='Update available: {0}. Install it from the tray menu: "Update available".'
        ob_update_line='Check for updates once a day (one request to github.com)'
    }
    ru = @{
        vault_label='Сейф:'; vault_open_risk='ОТКРЫТ — под риском'; vault_closed='закрыт'; vault_not_setup='не создан'
        vault_unknown='состояние неизвестно — таблица томов недоступна'; vault_ask='Спросить securetrash о состоянии сейфа'
        fv_label='BitLocker:'; fv_on='включён'; fv_off='выкл / неизвестно'
        status_item='Статус — полная проверка (только чтение)'; panic_item='ПАНИКА — спрятать и заблокировать'
        vault_menu='Сейф'; vault_close='Закрыть сейф'; vault_open='Открыть сейф'; vault_create='Создать сейф'
        vault_delete='Удалить сейф…'
        launcher_item='Открыть полный лаунчер (paranoid)'; settings_item='Настройки…'; login_item='Запускать при входе'
        login_admin_item='Запускать при входе С ПРАВАМИ администратора (без UAC для сейфа и ПАНИКИ)'
        login_admin_on='Автозапуск теперь поднимает трей администратором: хоткей паники срабатывает без диалога. Всю сессию трей держит права администратора — что скомпрометирует его, скомпрометирует с правами.'
        login_admin_off='Элевированный автозапуск убран. Трей снова стартует обычным пользователем, а сейф и ПАНИКА запрашивают права в момент использования.'
        login_admin_declined='В правах отказано — настройка автозапуска не изменена.'
        login_admin_stale='Элевированный автозапуск ведёт на другую копию трея: при входе поднимается она, а не эта установленная. Выбери «Запускать при входе С ПРАВАМИ» ещё раз — задача переедет сюда.'
        setup_item='Гид по настройке…'; quit_item='Выйти из Paranoid Bar'
        ttl_expired='таймер истёк'; auto_exit_in='закроется сам через'; watching_no_ttl='охрана без таймера'
        tip_open='Сейф ОТКРЫТ — под риском, пока открыт'; tip_closed='Сейф закрыт'
        notif_ttl_warn='Сейф авто-закроется через {0}'; notif_ttl_expired='TTL vaultwatch истёк — сейф всё ещё ОТКРЫТ'
        notif_long_open='Сейф открыт дольше 30 минут (без vaultwatch)'; notif_panic_arm='Нажмите ещё раз для ПАНИКИ'
        uac_suffix='(запросит права администратора)'; notif_uac_declined='В правах отказано — НИЧЕГО не сделано'
        notif_uac_declined_panic='В правах отказано — буфер очищен и экран заперт; шифр-тома НЕ закрыты'
        notif_hotkey_fail='Хоткей паники недоступен (занят другим приложением)'
        vw_start='Сторожить сейф — закрыть сам через…'; vw_stop='Снять охрану сейфа (vaultwatch)'
        vw_needs_open='Сторожить сейф (vaultwatch) — сначала открой сейф'
        ttl_30m='30 минут'; ttl_1h='1 час'; ttl_2h='2 часа'; ttl_4h='4 часа'; ttl_none='Без таймера — пока не закрою сам'
        notepad_menu='Блокнот — текст, который не попадает на диск (ghostdraft)'
        ghost_note='Написать заметку — исчезнет, когда закроешь'; ghost_pipe='Вставить текст и посмотреть — ничего не сохраняется'
        secrets_menu='Секреты — разбить на доли / собрать (seedsplit)'
        split_item='Разбить секрет на доли'; combine_item='Собрать секрет из долей'
        press_enter_close='Готово. Нажми Enter, чтобы закрыть окно'
        notif_hotkey_moved='Хоткей паники теперь {0}, двойное нажатие (был Ctrl+Alt+Shift+P). Сменить — в Настройках.'
        hint_combine='Вставь доли, по одной на строку. Затем нажми Ctrl-Z и Enter.'
        hint_pipe='Вставь текст, затем нажми Ctrl-Z и Enter. На диск ничего не пишется.'
        hint_split='Введи секрет (он не отображается). Получится 3 доли, любые 2 из них его восстановят: запиши каждую и храни в разных местах.'
        set_title='Paranoid Bar — Настройки'
        set_vol='Том сейфа:'; set_poll='Интервал опроса (с):'; set_lang='Язык:'; set_hotkey='Хоткей паники:'
        set_save='Сохранить'; set_cancel='Отмена'; set_setup_btn='Показать гид'; hk_off='Выкл'; lang_system='Системный'
        ob_title='Paranoid Bar — Добро пожаловать'
        ob_sub='Панель статуса поверх тех же подписанных CLI. Секреты через GUI не проходят.'
        ob_cli_ok='CLI установлены (все 5 инструментов + лаунчер)'; ob_cli_missing='CLI не найдены — сначала установите'
        ob_vault_ok='Сейф создан'; ob_vault_missing='Сейф ещё не создан'; ob_create_btn='Создать сейф…'
        ob_hotkey_line='Хоткей паники'; ob_login_line='Запускать при входе'; ob_enable_btn='Включить'
        ob_risk='Открытый сейф всегда «под риском» — GUI этого не прячет.'; ob_done='Готово'
        ob_icon_line='Иконка на панели задач (новые Windows прячет под ^)'; ob_show_btn='Показать'
        ob_howto='Меню — по клику на иконку-замок, левой или правой кнопкой.'
        set_vol_auto='автоматически — оставь пустым'
        upd_item='Доступно обновление: {0}'; upd_check_item='Проверять обновления раз в сутки'
        notif_update='Доступно обновление: {0}. Установить — в меню трея: «Доступно обновление».'
        ob_update_line='Проверять обновления раз в сутки (один запрос к github.com)'
    }
    uk = @{
        vault_label='Сейф:'; vault_open_risk='ВІДКРИТИЙ — під загрозою'; vault_closed='закритий'; vault_not_setup='не створений'
        vault_unknown='стан невідомий — таблиця томів недоступна'; vault_ask='Запитати securetrash про стан сейфа'
        fv_label='BitLocker:'; fv_on='увімкнено'; fv_off='вимк / невідомо'
        status_item='Стан — повна перевірка (лише читання)'; panic_item='ПАНІКА — сховати й замкнути'
        vault_menu='Сейф'; vault_close='Закрити сейф'; vault_open='Відкрити сейф'; vault_create='Створити сейф'
        vault_delete='Видалити сейф…'
        launcher_item='Відкрити повний лаунчер (paranoid)'; settings_item='Налаштування…'; login_item='Запускати під час входу'
        login_admin_item='Запускати під час входу З ПРАВАМИ адміністратора (без UAC для сейфа й ПАНІКИ)'
        login_admin_on='Автозапуск тепер піднімає трей від адміністратора: сполучення клавіш паніки спрацьовує без діалогу. Трей працює з правами адміністратора весь сеанс: якщо його скомпрометують, то разом із цими правами.'
        login_admin_off='Автозапуск з підвищеними правами прибрано. Трей знову стартує від звичайного користувача, а сейф і ПАНІКА просять права в момент використання.'
        login_admin_declined='У правах відмовлено — налаштування автозапуску не змінено.'
        login_admin_stale='Автозапуск з підвищеними правами веде на іншу копію трея: під час входу піднімається вона, а не ця встановлена. Вибери «Запускати під час входу З ПРАВАМИ» ще раз — завдання переїде сюди.'
        setup_item='Гід із налаштування…'; quit_item='Вийти з Paranoid Bar'
        ttl_expired='таймер скінчився'; auto_exit_in='закриється сам за'; watching_no_ttl='охорона без таймера'
        tip_open='Сейф ВІДКРИТИЙ — під загрозою, поки відкритий'; tip_closed='Сейф закритий'
        notif_ttl_warn='Сейф автозакриється за {0}'; notif_ttl_expired='TTL vaultwatch скінчився — сейф досі ВІДКРИТИЙ'
        notif_long_open='Сейф відкритий понад 30 хвилин (без vaultwatch)'; notif_panic_arm='Натисни ще раз для ПАНІКИ'
        uac_suffix='(попросить права адміністратора)'; notif_uac_declined='У правах відмовлено — НІЧОГО не зроблено'
        notif_uac_declined_panic='У правах відмовлено — буфер очищено, екран заблоковано; шифр-томи НЕ закрито'
        notif_hotkey_fail='Сполучення клавіш паніки недоступне (зайняте іншим застосунком)'
        vw_start='Стерегти сейф — автоматично закрити через…'; vw_stop='Зняти охорону сейфа (vaultwatch)'
        vw_needs_open='Стерегти сейф (vaultwatch) — спершу відкрий сейф'
        ttl_30m='30 хвилин'; ttl_1h='1 година'; ttl_2h='2 години'; ttl_4h='4 години'; ttl_none='Без таймера — доки не закрию сам'
        notepad_menu='Нотатник — текст, який не потрапляє на диск (ghostdraft)'
        ghost_note='Написати нотатку — зникне, коли закриєш'; ghost_pipe='Вставити текст і подивитися — нічого не зберігається'
        secrets_menu='Секрети — розділити на частки / зібрати (seedsplit)'
        split_item='Розділити секрет на частки'; combine_item='Зібрати секрет із часток'
        press_enter_close='Готово. Натисни Enter, щоб закрити вікно'
        notif_hotkey_moved='Сполучення клавіш паніки тепер {0}, подвійне натискання (було Ctrl+Alt+Shift+P). Змінити — у Налаштуваннях.'
        hint_combine='Встав частки, по одній на рядок. Потім натисни Ctrl-Z і Enter.'
        hint_pipe='Встав текст, потім натисни Ctrl-Z і Enter. На диск нічого не пишеться.'
        hint_split='Введи секрет (він не показується). Вийдуть 3 частки, і будь-які 2 з них його відновлять: запиши кожну й тримай у різних місцях.'
        set_title='Paranoid Bar — Налаштування'
        set_vol='Том сейфа:'; set_poll='Інтервал опитування (с):'; set_lang='Мова:'; set_hotkey='Клавіші паніки:'
        set_save='Зберегти'; set_cancel='Скасувати'; set_setup_btn='Показати гід'; hk_off='Вимк'; lang_system='Системна'
        ob_title='Paranoid Bar — Ласкаво просимо'
        ob_sub='Панель стану поверх тих самих підписаних CLI. Секрети через GUI не проходять.'
        ob_cli_ok='CLI встановлено (усі 5 інструментів + лаунчер)'; ob_cli_missing='CLI не знайдено — спершу встанови'
        ob_vault_ok='Сейф створено'; ob_vault_missing='Сейфа ще немає'; ob_create_btn='Створити сейф…'
        ob_hotkey_line='Сполучення клавіш паніки'; ob_login_line='Запускати під час входу'; ob_enable_btn='Увімкнути'
        ob_risk='Відкритий сейф завжди «під загрозою» — GUI цього не ховає.'; ob_done='Готово'
        ob_icon_line='Іконка на панелі завдань (Windows ховає нові іконки під ^)'; ob_show_btn='Показати'
        ob_howto='Меню — за кліком на іконку-замок, лівою або правою кнопкою.'
        set_vol_auto='автоматично — лиши порожнім'
        upd_item='Є оновлення: {0}'; upd_check_item='Перевіряти оновлення раз на добу'
        notif_update='Є оновлення: {0}. Встановити — у меню трея: «Є оновлення».'
        ob_update_line='Перевіряти оновлення раз на добу (один запит до github.com)'
    }
}
# Note: fv_label on Windows = BitLocker (platform honesty), on macOS = FileVault.
# The key itself is identical — key parity is preserved, the values are platform-specific.
# notif_hotkey_fail mirrors the macOS key (added by review T3): honest hotkey status.

function Resolve-PtLang {
    param([string]$Override = 'system', [string]$SystemLang = (Get-Culture).TwoLetterISOLanguageName)
    if ($Override -in @('en', 'ru', 'uk')) { return $Override }
    if ($SystemLang -like 'ru*') { return 'ru' } elseif ($SystemLang -like 'uk*') { return 'uk' } else { return 'en' }
}
function Get-PtL {
    param([Parameter(Mandatory)][string]$Key, [string]$Lang)
    # Language is a settings field (Task 10), default 'system' → Resolve-PtLang picks en/ru by culture.
    if (-not $Lang) { $Lang = Resolve-PtLang -Override ((Get-PtSettings).Language) }
    $t = $script:PtStrings[$Lang]
    if ($t -and $t.ContainsKey($Key)) { return $t[$Key] } else { return $Key }
}

# Menu specification (label + CLI command). As a separate function → Pester checks the structure
# WITHOUT WinForms. '' in Command = separator; $null = submenu header (expanded below).
function Get-PtMenuSpec {
    # -Lang: one language resolve per call (not 12 settings reads inside Get-PtL) + determinism
    # in tests regardless of the CI host's culture.
    param([string]$VaultState = (Get-PtVaultState),
          [string]$Lang = (Resolve-PtLang -Override ((Get-PtSettings).Language)),
          [bool]$FvOn = (Test-PtBitLocker),
          [bool]$Elevated = (Test-PtAdmin),
          # vaultwatch is already guarding THIS vault (a session file for its mount exists).
          [bool]$Watching = $false,
          [string]$Mount = (Get-PtVaultMount),
          # Newer releases as the launcher summarised them ('' = none or the check is off).
          [string]$UpdateSummary = '')
    # On 'unknown' the item promises no action: opening/closing/creating blindly is guessing,
    # so we call the read-only `vault status` and label it exactly that.
    $vaultToggle = switch ($VaultState) { 'open' { 'securetrash vault close' } 'closed' { 'securetrash vault open' } 'unknown' { 'securetrash vault status' } default { 'securetrash vault create --open' } }
    $vaultLabel  = switch ($VaultState) { 'open' { Get-PtL 'vault_close' -Lang $Lang } 'closed' { Get-PtL 'vault_open' -Lang $Lang } 'unknown' { Get-PtL 'vault_ask' -Lang $Lang } default { Get-PtL 'vault_create' -Lang $Lang } }
    # Empty/Destroy only make sense with an existing container (open|closed) — on 'none' we
    # grey them out so the destructive actions aren't active "into the void" (P2-7). Same on
    # 'unknown': we don't offer the irreversible on top of a state we don't know.
    $hasVault = $VaultState -in @('open', 'closed')
    # Honest status header at the top of the menu (P1, mirror of macOS rebuildMenu header() lines) —
    # without it the tray stayed silent about "vault open"/BitLocker-off risk, unlike macOS.
    $vaultStatusText = switch ($VaultState) { 'open' { Get-PtL 'vault_open_risk' -Lang $Lang } 'closed' { Get-PtL 'vault_closed' -Lang $Lang } 'unknown' { Get-PtL 'vault_unknown' -Lang $Lang } default { Get-PtL 'vault_not_setup' -Lang $Lang } }
    $fvText = if ($FvOn) { Get-PtL 'fv_on' -Lang $Lang } else { Get-PtL 'fv_off' -Lang $Lang }
    # The three tools the tray used to leave to the launcher. Someone who opens the menu to find
    # "the notepad" or "split my seed" should find it here, not learn that a console exists.
    # vaultwatch guards an OPEN vault only, so on any other state the item stays visible but
    # says what it needs - a missing item teaches nothing, a greyed one teaches the order.
    $m = "'" + ([string]$Mount -replace "'", "''") + "'"
    $vwItem = if ($VaultState -ne 'open') {
        [pscustomobject]@{ Label = (Get-PtL 'vw_needs_open' -Lang $Lang); Command = ''; Enabled = $false }
    } elseif ($Watching) {
        [pscustomobject]@{ Label = (Get-PtL 'vw_stop' -Lang $Lang); Command = "vaultwatch stop $m"; Enabled = $true }
    } else {
        [pscustomobject]@{ Label = (Get-PtL 'vw_start' -Lang $Lang); Command = $null; Enabled = $true; Children = @(
            foreach ($t in '30m', '1h', '2h', '4h') {
                [pscustomobject]@{ Label = (Get-PtL "ttl_$t" -Lang $Lang); Command = "vaultwatch start --ttl $t $m"; Enabled = $true }
            }
            [pscustomobject]@{ Label = (Get-PtL 'ttl_none' -Lang $Lang); Command = "vaultwatch start $m"; Enabled = $true }
        ) }
    }
    return @(
        [pscustomobject]@{ Label = ((Get-PtL 'vault_label' -Lang $Lang) + ' ' + $vaultStatusText); Command = ''; Enabled = $false }
        [pscustomobject]@{ Label = ((Get-PtL 'fv_label' -Lang $Lang) + ' ' + $fvText);              Command = ''; Enabled = $false }
        [pscustomobject]@{ Label = '-';                              Command = '';                  Enabled = $true }
        [pscustomobject]@{ Label = (Get-PtL 'status_item' -Lang $Lang);   Command = 'securetrash check'; Enabled = $true }
        # --hard = parity with the launcher's "PANIC NOW" (hide&lock + cloud daemons + recents)
        # The label says up front that the button will ask for rights: a user who expects an
        # instant lock should know a UAC prompt stands between the press and the vault closing.
        [pscustomobject]@{ Label = ((Get-PtL 'panic_item' -Lang $Lang) + $(if ($Elevated) { '' } else { ' ' + (Get-PtL 'uac_suffix' -Lang $Lang) })); Command = 'panic now --hard';  Enabled = $true }
        # The menu spec is a pure function (it is compared in tests), so the timestamp is added
        # at launch time in Invoke-PtTool, not baked into the label here.
        [pscustomobject]@{ Label = '-';                              Command = '';                  Enabled = $true }
        [pscustomobject]@{ Label = $vaultLabel;                      Command = $vaultToggle;        Enabled = $true }
        # One item, not Reset + Destroy: those led to the same place. The launcher asks whether a
        # new empty vault takes the old one's place, and runs reset or destroy accordingly.
        [pscustomobject]@{ Label = (Get-PtL 'vault_delete' -Lang $Lang); Command = 'paranoid delete-vault'; Enabled = $hasVault }
        $vwItem
        [pscustomobject]@{ Label = '-';                              Command = '';                  Enabled = $true }
        [pscustomobject]@{ Label = (Get-PtL 'notepad_menu' -Lang $Lang); Command = $null; Enabled = $true; Children = @(
            [pscustomobject]@{ Label = (Get-PtL 'ghost_note' -Lang $Lang); Command = 'ghostdraft new --clipboard'; Enabled = $true }
            [pscustomobject]@{ Label = (Get-PtL 'ghost_pipe' -Lang $Lang); Command = 'ghostdraft pipe';            Enabled = $true }
        ) }
        [pscustomobject]@{ Label = (Get-PtL 'secrets_menu' -Lang $Lang); Command = $null; Enabled = $true; Children = @(
            [pscustomobject]@{ Label = (Get-PtL 'split_item' -Lang $Lang);   Command = 'seedsplit split';   Enabled = $true }
            [pscustomobject]@{ Label = (Get-PtL 'combine_item' -Lang $Lang); Command = 'seedsplit combine'; Enabled = $true }
        ) }
        [pscustomobject]@{ Label = '-';                              Command = '';                  Enabled = $true }
        [pscustomobject]@{ Label = (Get-PtL 'launcher_item' -Lang $Lang); Command = 'paranoid';       Enabled = $true }
        if ($UpdateSummary) {
            [pscustomobject]@{ Label = ((Get-PtL 'upd_item' -Lang $Lang) -replace '\{0\}', $UpdateSummary); Command = 'paranoid update'; Enabled = $true }
        }
        [pscustomobject]@{ Label = '-';                              Command = '';                  Enabled = $true }
        [pscustomobject]@{ Label = (Get-PtL 'login_item' -Lang $Lang);    Command = '__autostart__';     Enabled = $true }
        # Deliberately a second, separate item rather than a third state of the first one: this
        # one changes the security posture of the machine, and a switch like that should be
        # picked, not cycled into by clicking the same line twice.
        [pscustomobject]@{ Label = (Get-PtL 'login_admin_item' -Lang $Lang); Command = '__autostart_admin__'; Enabled = $true }
        [pscustomobject]@{ Label = (Get-PtL 'upd_check_item' -Lang $Lang); Command = '__updatecheck__'; Enabled = $true }
        [pscustomobject]@{ Label = (Get-PtL 'settings_item' -Lang $Lang); Command = '__settings__';      Enabled = $true }
        [pscustomobject]@{ Label = (Get-PtL 'setup_item' -Lang $Lang);    Command = '__setup__';         Enabled = $true }
        [pscustomobject]@{ Label = '-';                              Command = '';                  Enabled = $true }
        [pscustomobject]@{ Label = (Get-PtL 'quit_item' -Lang $Lang);     Command = '__quit__';          Enabled = $true }
    )
}

# The menu that gets drawn when the real one could not be built. A rebuild throws AFTER it has
# emptied the strip, and an empty ContextMenuStrip is one Windows refuses to display: the icon
# then answers a click with nothing at all, which from the outside is a dead tray (Mr.Di, s47).
# So a failure keeps a menu of its own - it names the failure and still offers the way out.
function Get-PtFallbackMenuSpec {
    param([string]$Message = '',
          [string]$Lang = (Resolve-PtLang -Override ((Get-PtSettings).Language)))
    # One line, bounded: an exception message can carry a stack of lines and any length, and a
    # menu item is neither a log nor a place to paste a path 400 characters long.
    $line = (($Message -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -First 1)
    if (-not $line) { $line = 'menu could not be built' }
    $line = $line.Trim()
    if ($line.Length -gt 120) { $line = $line.Substring(0, 117) + '...' }
    return @(
        [pscustomobject]@{ Label = ('Paranoid Bar: ' + $line);           Command = '';          Enabled = $false }
        [pscustomobject]@{ Label = '-';                                  Command = '';          Enabled = $true }
        [pscustomobject]@{ Label = (Get-PtL 'launcher_item' -Lang $Lang); Command = 'paranoid';  Enabled = $true }
        [pscustomobject]@{ Label = (Get-PtL 'quit_item' -Lang $Lang);     Command = '__quit__';  Enabled = $true }
    )
}

# The pwsh that autostart should start. A full path, not bare `pwsh`: at login PATH may not
# contain pwsh (especially with WindowStyle Hidden and no shell initialization) → autostart
# silently broke. The path is quoted by the callers (Program Files\PowerShell\7 has a space).
# The Microsoft Store build resolves to its package folder, whose name carries the version
# (...\WindowsApps\Microsoft.PowerShell_7.6.6.0_arm64__...\pwsh.exe): the next Store update
# removes that folder, and both autostarts would have died without a word (live VM, s48). Its
# app-execution alias under %LOCALAPPDATA% survives updates and starts elevated from a task too.
function Get-PtPwshPath {
    param([string]$Resolved = (Get-Command pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source)
    if ($Resolved -like '*\WindowsApps\Microsoft.PowerShell_*' -and $env:LOCALAPPDATA) {
        $alias = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\pwsh.exe'
        if (Test-Path -LiteralPath $alias) { return $alias }
    }
    if ($Resolved) { return $Resolved }
    return 'pwsh'
}

# --- autostart at login (HKCU Run; no admin rights/signature needed) ---
# The copy autostart must point at: the INSTALLED tray, not whichever copy happens to be running.
# An entry or a task registered from a clone keeps starting THAT clone forever - every later
# update refreshes lib\ and the machine goes on booting the old code (live VM run, s57: the task
# pointed at a clone from 14.09 while lib\ already held 16.11). The installed tray sits in lib\
# next to the `paranoid` shim on PATH, so the shim is how it is found; with no install at all
# (the tray started straight from a clone) the running copy is all there is.
#
# Answered once per process, PATH scan and file probe both: this sits on the poll path
# (Test-PtAutostart runs on every menu rebuild) and this very thread has been frozen by a slow
# probe before (the BitLocker one, s48). An install directory on an unreachable share would
# make Test-Path block for its SMB timeout on every rebuild otherwise.
# ponytail: cached for the life of the process - a tray started from a clone BEFORE the first
# install keeps offering that clone until it is restarted (the launcher starts the next one from
# lib\ anyway).
# $Resolved bypasses the cache so Pester can check every branch without an install on the runner.
function Get-PtAutostartScript {
    param([string]$Resolved)
    if (-not $PSBoundParameters.ContainsKey('Resolved')) {
        if ($null -eq $script:PtAutostartScript) {
            $shim = [string](Get-Command 'paranoid.cmd' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
            $script:PtAutostartScript = Get-PtAutostartScript -Resolved $shim
        }
        return $script:PtAutostartScript
    }
    if ($Resolved) {
        $installed = Join-Path (Split-Path -Parent $Resolved) (Join-Path 'lib' 'paranoid-tray.ps1')
        # -PathType Leaf: a DIRECTORY named paranoid-tray.ps1 would otherwise be handed to
        # pwsh -File as the autostart target (Codex review, s57).
        if (Test-Path -LiteralPath $installed -PathType Leaf) { return $installed }
    }
    return (Join-Path $PSScriptRoot 'paranoid-tray.ps1')
}

# Registry key spec as a separate function → Pester checks it WITHOUT writing to the registry.
function Get-PtAutostartSpec {
    $script = Get-PtAutostartScript
    # -NoProfile -ExecutionPolicy Bypass, as the elevated task has always had: a profile slows the
    # start and can print into a hidden window, and a clone unpacked from a downloaded ZIP carries
    # the mark of the web that RemoteSigned refuses.
    return [pscustomobject]@{
        Path  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
        Name  = 'ParanoidTray'
        Value = "`"$(Get-PtPwshPath)`" -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File `"$script`""
    }
}
function Test-PtAutostart {
    # ON only if the stored value matches the CURRENT spec: a stale entry (the script/pwsh
    # moved) is a broken autostart and does not deserve the "on" checkmark.
    $s = Get-PtAutostartSpec
    $v = (Get-ItemProperty -LiteralPath $s.Path -Name $s.Name -ErrorAction SilentlyContinue).$($s.Name)
    return ($v -eq $s.Value)
}
function Enable-PtAutostart {
    $s = Get-PtAutostartSpec
    Set-ItemProperty -LiteralPath $s.Path -Name $s.Name -Value $s.Value
}
function Disable-PtAutostart {
    $s = Get-PtAutostartSpec
    Remove-ItemProperty -LiteralPath $s.Path -Name $s.Name -ErrorAction SilentlyContinue
}

# --- autostart WITH administrator rights (Task Scheduler, RunLevel Highest) ---
# Why a task and not HKCU Run: a Run entry starts the tray as a plain user, and every vault
# action and PANIC then costs a UAC prompt. A scheduled task registered at the highest run
# level starts it already elevated, so the panic hotkey fires with no dialog at all - which is
# the whole point of a panic hotkey (live Windows run, s45).
#
# The price is real and belongs next to the switch, not in a footnote: the tray then runs as
# administrator for the whole session, and anything that compromises it is compromised with
# administrator rights. That is why this is off by default and has to be turned on by hand.
#
# Registering and removing the task both need rights themselves, so both go through one UAC
# prompt via the `_autostart_admin_*` sentinels below - the same re-entry trick the launcher
# uses, with no command line to quote.
function Get-PtAutostartTaskSpec {
    $script = Get-PtAutostartScript
    return [pscustomobject]@{
        TaskName = 'ParanoidTools-Tray'
        Execute  = (Get-PtPwshPath)
        Argument = "-WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File `"$script`""
        UserId   = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    }
}

# Wrapper for Mock: the tests must never touch the real Task Scheduler.
function Get-PtScheduledTask {
    param([string]$TaskName)
    try { return Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop } catch { return $null }
}

# ON only when a task exists AND its action still matches the current spec - a task pointing at
# a moved script or a moved pwsh is a broken autostart, not an enabled one. Same rule as the
# registry check above, for the same reason.
function Test-PtAutostartTask {
    $spec = Get-PtAutostartTaskSpec
    $task = Get-PtScheduledTask -TaskName $spec.TaskName
    if (-not $task) { return $false }
    foreach ($a in @($task.Actions)) {
        if ($a.Execute -eq $spec.Execute -and $a.Arguments -eq $spec.Argument) { return $true }
    }
    return $false
}

# A task under our name whose action points somewhere else: an old copy of the tray starts at
# every logon while this menu honestly shows the switch off, and nothing says so. Turning the
# switch on again re-points it (Register-ScheduledTask -Force overwrites), so the notice has one
# concrete click behind it.
function Test-PtAutostartTaskStale {
    $spec = Get-PtAutostartTaskSpec
    if (-not (Get-PtScheduledTask -TaskName $spec.TaskName)) { return $false }
    return (-not (Test-PtAutostartTask))
}

# The privileged half, executed inside the elevated child. Interactive logon (not S4U): the tray
# draws a menu and balloons, so it needs the logged-on session to exist.
function Register-PtAutostartTask {
    $spec = Get-PtAutostartTaskSpec
    $action    = New-ScheduledTaskAction -Execute $spec.Execute -Argument $spec.Argument
    $trigger   = New-ScheduledTaskTrigger -AtLogOn -User $spec.UserId
    $principal = New-ScheduledTaskPrincipal -UserId $spec.UserId -LogonType Interactive -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
    Register-ScheduledTask -TaskName $spec.TaskName -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings -Force | Out-Null
}

function Unregister-PtAutostartTask {
    $spec = Get-PtAutostartTaskSpec
    Unregister-ScheduledTask -TaskName $spec.TaskName -Confirm:$false -ErrorAction SilentlyContinue
}

# Re-enter this script through UAC to do one of those two things. $true = the prompt was
# accepted and the child finished; $false = declined, and then nothing changed.
# Wrapper for Mock: Pester must never open a real UAC prompt.
function Invoke-PtAutostartAdminElevated {
    param([ValidateSet('install', 'remove')][string]$Action)
    $self = Join-Path $PSScriptRoot 'paranoid-tray.ps1'
    $argv = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $self, "_autostart_admin_$Action")
    try {
        Start-Process -FilePath 'pwsh' -Verb RunAs -Wait -ArgumentList $argv -ErrorAction Stop | Out-Null
        return $true
    } catch { return $false }
}

# The two mechanisms must never both be armed: the tray would start twice at logon, once with
# rights and once without, and the plain copy would keep asking for UAC while the elevated one
# is already running. Switching in either direction clears the other.
# Success is the task's state afterwards, not "the elevated child ran": that child exits 0 even
# when Register-ScheduledTask failed inside it (review, s48).
function Set-PtAutostartAdmin {
    param([bool]$On)
    if ($On) {
        if (-not (Invoke-PtAutostartAdminElevated -Action 'install')) { return $false }
        if (-not (Test-PtAutostartTask)) { return $false }
        Disable-PtAutostart
        return $true
    }
    if (-not (Invoke-PtAutostartAdminElevated -Action 'remove')) { return $false }
    return (-not (Test-PtAutostartTask))
}

# --- vaultwatch status (read-only over the same session files the vaultwatch CLI writes) ---
function Get-PtVwStateDir {
    if ($env:VW_STATE_DIR) { return $env:VW_STATE_DIR }
    # $homeDir — see Get-PtVaultMount: assigning to the automatic $HOME throws an exception.
    $homeDir = if ($env:USERPROFILE) { $env:USERPROFILE } elseif ($env:HOME) { $env:HOME } else { $null }
    if (-not $homeDir) { return $null }
    return (Join-Path $homeDir '.vaultwatch\sessions')
}
# Same format as the vaultwatch CLI (Format-VwDuration): "1h 5m 9s" / "5m 9s".
function Format-PtDuration {
    param([int]$S)
    $h = [math]::Floor($S / 3600); $m = [math]::Floor(($S % 3600) / 60); $sec = $S % 60
    if ($h -gt 0) { return "${h}h ${m}m ${sec}s" } else { return "${m}m ${sec}s" }
}
# NotifyIcon.Text on .NET Framework (PS 5.1) throws ArgumentException at >63 characters
# (on .NET Core the limit is 127, but we keep 63 — the common denominator). RU worst-case
# tooltip («…под риском… - авто-выход через 23h 59m 59s») = 68 chars. Truncate with ellipsis.
# '&' in a ToolStripMenuItem is the mnemonic marker: Windows eats it and underlines the next
# letter instead. 'PANIC NOW - hide & lock' therefore reached the live menu as 'hide  lock',
# with the word missing and a stray double space (live Windows run, s47). Doubling it prints one.
function ConvertTo-PtMenuLabel {
    param([string]$Label)
    return ($Label -replace '&', '&&')
}
function Limit-PtTrayText {
    param([string]$Text, [int]$Max = 63)
    if ($Text.Length -le $Max) { return $Text }
    return $Text.Substring(0, $Max - 1) + [char]0x2026
}
# The hover text of the icon. It used to be the bare state - "Vault closed" - with no name on it,
# and with no vault at all it still said "closed" (live Windows run, s48): a stranger's icon in the
# tray that reports on a vault that does not exist. Now: whose icon, then the same state words as
# the menu header, then the TTL on its own line. The tray is pwsh 7 only (.NET 8+: 127 chars, the
# 63 above is the .NET Framework ceiling), and a line break is allowed in it.
function Get-PtTrayTooltip {
    param([string]$State, [object]$Ttl = $null, [string]$Lang = 'en')
    $status = switch ($State) {
        'open'    { Get-PtL 'vault_open_risk' -Lang $Lang }
        'closed'  { Get-PtL 'vault_closed' -Lang $Lang }
        'unknown' { Get-PtL 'vault_unknown' -Lang $Lang }
        default   { Get-PtL 'vault_not_setup' -Lang $Lang }
    }
    $text = "Paranoid Tools`n" + (Get-PtL 'vault_label' -Lang $Lang) + ' ' + $status
    if ($State -eq 'open' -and $null -ne $Ttl) {
        $text += "`n" + $(if ($Ttl -eq 0) { Get-PtL 'ttl_expired' -Lang $Lang } else { (Get-PtL 'auto_exit_in' -Lang $Lang) + ' ' + (Format-PtDuration $Ttl) })
    }
    return (Limit-PtTrayText $text -Max 127)
}

# The tray icon used to be [System.Drawing.SystemIcons]::Shield - the very artwork Windows draws
# for UAC and for Windows Security. In the overflow flyout it sat one icon away from Windows
# Security's own shield and could not be told apart, so a click meant for us could land on
# Microsoft's icon and do nothing we could answer for (live Windows run, s47).
# Our own glyph instead, and it carries the vault state the way the macOS status bar does:
# a closed padlock when the vault is closed, an open one while it is open and at risk.
function Get-PtTrayGlyph {
    # Segoe MDL2 Assets / Segoe Fluent Icons: E72E Lock, E785 Unlock. Same codepoints in both
    # fonts, so Windows 10 and 11 draw the same picture.
    param([bool]$Open)
    if ($Open) { return [char]0xE785 } else { return [char]0xE72E }
}
function Get-PtIconFontFamily {
    # Fluent (Windows 11) first, MDL2 (Windows 10) after it. Neither present -> $null, and the
    # caller keeps the system shield: a wrong-looking icon still beats no icon at all.
    $installed = (New-Object System.Drawing.Text.InstalledFontCollection).Families | ForEach-Object { $_.Name }
    foreach ($f in @('Segoe Fluent Icons', 'Segoe MDL2 Assets')) { if ($installed -contains $f) { return $f } }
    return $null
}
function Test-PtLightTaskbar {
    # The taskbar follows SystemUsesLightTheme, not the app theme. Missing value = dark, which is
    # the Windows default. Read once at startup: a theme switched mid-session keeps the old glyph
    # colour until the next start.
    # ponytail: read once; re-read on WM_SETTINGCHANGE if anyone ever complains.
    try {
        return ((Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' `
                    -Name 'SystemUsesLightTheme' -ErrorAction Stop).SystemUsesLightTheme -eq 1)
    } catch { return $false }
}
function New-PtGlyphIcon {
    param([Parameter(Mandatory)][char]$Glyph, [string]$Family, [bool]$Light = $false)
    if (-not $Family) { return $null }
    try {
        $size = 32
        $bmp = New-Object System.Drawing.Bitmap $size, $size
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.Clear([System.Drawing.Color]::Transparent)
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $font = New-Object System.Drawing.Font($Family, 26, [System.Drawing.GraphicsUnit]::Pixel)
        $brush = if ($Light) { [System.Drawing.Brushes]::Black } else { [System.Drawing.Brushes]::White }
        $fmt = New-Object System.Drawing.StringFormat
        $fmt.Alignment = [System.Drawing.StringAlignment]::Center
        $fmt.LineAlignment = [System.Drawing.StringAlignment]::Center
        $g.DrawString([string]$Glyph, $font, $brush, (New-Object System.Drawing.RectangleF(0, 0, $size, $size)), $fmt)
        $g.Dispose(); $font.Dispose(); $fmt.Dispose()
        # GetHicon hands out an unmanaged icon handle that Icon.Dispose does not free. We make
        # exactly two of these for the life of the process (open and closed), so there is nothing
        # to leak: no DestroyIcon dance, no icon rebuilt on every redraw.
        return [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    } catch { return $null }
}
# Parse key=value session files (mount/started/ttl_secs). remaining = started+ttl_secs-now;
# $null when ttl_secs=0 (a session without TTL). -Now is parameterized for deterministic tests.
function Get-PtVaultwatchSessions {
    param([int]$Now = [int][DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
    $dir = Get-PtVwStateDir
    if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { return @() }
    $out = @()
    foreach ($f in (Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
        # Per-file try/catch: the file may have been deleted between listing and reading
        # (vaultwatch stop), or written partially/corrupted. One such file must NOT bring
        # down the whole menu/timer rebuild — we simply skip it.
        try {
            $mount = ''; $started = 0L; $ttl = 0L
            foreach ($line in (Get-Content -LiteralPath $f.FullName -ErrorAction Stop)) {
                $i = $line.IndexOf('=')
                if ($i -lt 1) { continue }
                $k = $line.Substring(0, $i); $v = $line.Substring($i + 1)
                switch ($k) {
                    'mount'    { $mount = $v }
                    'started'  { $n = 0L; if ([int64]::TryParse($v, [ref]$n)) { $started = $n } }
                    'ttl_secs' { $n = 0L; if ([int64]::TryParse($v, [ref]$n)) { $ttl = $n } }
                }
            }
            if (-not $mount) { continue }
            $remaining = if ($ttl -gt 0) { [math]::Max(0, $started + $ttl - $Now) } else { $null }
            $out += [pscustomobject]@{ Mount = $mount; Remaining = $remaining }
        } catch { continue }
    }
    return $out
}
# Mount point normalization for comparison (P1): a stale session file of ANOTHER volume would
# otherwise forever mute long_open/ttl of the current vault (sessions weren't scoped). Trim the
# trailing slash (both styles) + lowercase (the Windows FS is case-insensitive).
function Normalize-PtMount {
    param([string]$Mount)
    if (-not $Mount) { return '' }
    return $Mount.TrimEnd('\', '/').ToLowerInvariant()
}

# --- notifications: pure decision engine (Pester), delivery via NotifyIcon.ShowBalloonTip.
# Rules = spec §2, mirror of Swift decideNotifications: each event fires once per "vault
# open" episode; closing the vault resets the episode; a fresh/extended vaultwatch session
# (TTL >= 120s) re-arms the ttl warnings. Event names mirror macOS — do not change.
function New-PtNotifyState {
    [pscustomobject]@{ TtlWarned = $false; TtlExpiredWarned = $false; LongOpenWarned = $false; OpenSince = $null }
}
function Get-PtNotifyEvents {
    param([bool]$Open, [object]$Ttl, [bool]$HasSessions, [int64]$Now, [Parameter(Mandatory)]$State)
    if (-not $Open) { return [pscustomobject]@{ Events = @(); State = (New-PtNotifyState) } }
    $s = [pscustomobject]@{ TtlWarned = $State.TtlWarned; TtlExpiredWarned = $State.TtlExpiredWarned
                            LongOpenWarned = $State.LongOpenWarned; OpenSince = $State.OpenSince }
    if ($null -eq $s.OpenSince) { $s.OpenSince = $Now }
    $events = @()
    if ($null -ne $Ttl) {
        # new/extended session -> re-arm (mirror of the Swift re-arm, review T2)
        if ($Ttl -ge 120) { $s.TtlWarned = $false; $s.TtlExpiredWarned = $false }
        if ($Ttl -gt 0 -and $Ttl -lt 120 -and -not $s.TtlWarned) { $events += 'ttl_warn'; $s.TtlWarned = $true }
        if ($Ttl -eq 0 -and -not $s.TtlExpiredWarned) { $events += 'ttl_expired'; $s.TtlExpiredWarned = $true }
    }
    if (-not $HasSessions -and ($Now - $s.OpenSince) -gt 1800 -and -not $s.LongOpenWarned) {
        $events += 'long_open'; $s.LongOpenWarned = $true
    }
    return [pscustomobject]@{ Events = $events; State = $s }
}

# --- global panic hotkey: RegisterHotKey + a hidden message window (WM_HOTKEY=0x0312).
# Double press within 2s (inclusive) → panic now --hard WITHOUT confirm (double-press = the confirmation;
# --hard = parity with the launcher's "PANIC NOW": hide&lock + cloud daemons + recents); a single —
# arm + balloon. Pure logic (2s window, preset mapping) — Pester; registration — the GUI path.
# RegisterHotKey's result isn't swallowed (mirror of the macOS honesty fix): fail → notif_hotkey_fail. ---
function Test-PtPanicShouldFire {
    param([double]$Now, [object]$ArmedAt, [double]$Window = 2.0)
    if ($null -eq $ArmedAt) { return $false }
    # Clock-jump guard (P2): the system clock may jump backwards (NTP correction/sleep) — the
    # delta is then negative. That's NOT a valid double-press window but a clock artifact, not "instant".
    $d = $Now - [double]$ArmedAt
    return ($d -ge 0 -and $d -le $Window)
}
# MOD_CONTROL=2 MOD_ALT=1 MOD_SHIFT=4; vk: P=0x50, L=0x4C.
# Default Ctrl+Alt+P (s48, Mr.Di): "four keys at once, very fast, twice - that is too big a
# combination". The Shift variants stay selectable in Settings.
# Caveat, named here because nothing else will: Windows sends AltGr as Ctrl+Alt, so on a layout
# where AltGr+P types a character (US-International: ö) two of them within 2 s arm and fire the
# panic. Russian and plain US/UK layouts have nothing on AltGr+P; there, pick a Shift variant.
function Get-PtHotkeySpec {
    param([string]$Preset)
    switch ($Preset) {
        'ctrl-alt-p'       { return [pscustomobject]@{ Modifiers = 3; Vk = 0x50 } }
        'ctrl-alt-shift-p' { return [pscustomobject]@{ Modifiers = 7; Vk = 0x50 } }
        'ctrl-alt-shift-l' { return [pscustomobject]@{ Modifiers = 7; Vk = 0x4C } }
        default { return $null }
    }
}

# --- is the icon on the taskbar or in the hidden-icons flyout ---
# Explorer keeps one key per tray icon under NotifyIconSettings, IsPromoted=1 = on the taskbar;
# the Settings app's "Other system tray icons" switches write the same value. Our key is the one
# whose first tooltip was 'Paranoid Tools' ($notify.Text is set to that before the icon shows).
# The key is per executable PATH, and the Store build of pwsh carries its version in the path:
# every PowerShell update makes a fresh, hidden key. So the choice, once made, is carried over
# to the new key at startup - the icon must not quietly go back into hiding.
function Get-PtNotifyIconKeys {
    # Wrapper for Mock: tests never touch the real registry.
    Get-ChildItem -LiteralPath 'HKCU:\Control Panel\NotifyIconSettings' -ErrorAction SilentlyContinue |
        Where-Object {
            $p = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
            # Both: the first tooltip AND a pwsh host - a stranger's icon that happens to be called
            # "Paranoid Tools" is not ours to move (review, s48).
            $p.InitialTooltip -eq 'Paranoid Tools' -and [string]$p.ExecutablePath -like '*\pwsh.exe'
        }
}
function Set-PtIconPromotedKey {
    # Wrapper for Mock (-Type is a registry-provider parameter a Pester mock does not have).
    param([string]$Path)
    Set-ItemProperty -LiteralPath $Path -Name IsPromoted -Value 1 -Type DWord -ErrorAction SilentlyContinue
}
function Test-PtIconPromoted {
    foreach ($k in @(Get-PtNotifyIconKeys)) {
        if ((Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue).IsPromoted -eq 1) { return $true }
    }
    return $false
}
# -Force: the user asked (Welcome "Show it"). Without it: promote every key of ours only if one of
# them already is. $true = the icon is (now) on the taskbar.
function Sync-PtIconPromotion {
    param([switch]$Force)
    $keys = @(Get-PtNotifyIconKeys)
    if ($keys.Count -eq 0) { return $false }
    if (-not $Force -and -not (Test-PtIconPromoted)) { return $false }
    foreach ($k in $keys) { Set-PtIconPromotedKey -Path $k.PSPath }
    return $true
}

# --- onboarding: pure helpers for the Welcome window checklist (mirror of macOS checklistLine/clisInstalled) ---
# The checklist line is pure for Pester (mirror of Swift checklistLine): ✅+okKey / ❌+missKey.
function Get-PtChecklistLine {
    param([bool]$Ok, [string]$OkKey, [string]$MissKey, [string]$Lang)
    if ($Ok) { return ([char]0x2705 + ' ' + (Get-PtL -Key $OkKey -Lang $Lang)) }
    return ([char]0x274C + ' ' + (Get-PtL -Key $MissKey -Lang $Lang))
}
# The CLI set the tray works on top of: the installer ships them together, so "ready" means
# all five. The `paranoid` launcher is here too — the tray menu calls exactly it, and without
# it the green check would be a lie (only three of the five tools were checked before). macOS mirror.
$script:PtEcosystemClis = @('securetrash', 'vaultwatch', 'panic', 'ghostdraft', 'seedsplit', 'paranoid')
function Test-PtClisInstalled {
    foreach ($t in $script:PtEcosystemClis) {
        if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { return $false }
    }
    return $true
}

# --- tray settings (vault mount point override + poll interval + Phase B: language/hotkey/onboarding) ---
# JSON in %APPDATA%\ParanoidTools\settings.json; the path is overridable via PT_SETTINGS_FILE (tests).

# ComboBox values by index (mirror of macOS langValues/hotkeyValues) — a single source of truth
# for the form (Show-PtSettingsForm) and for sanitization in Get/Set-PtSettings.
$script:PtLangValues = @('system', 'en', 'ru', 'uk')
$script:PtHotkeyValues = @('ctrl-alt-p', 'ctrl-alt-shift-p', 'ctrl-alt-shift-l', 'off')
$script:PtHotkeyLabels = @('Ctrl+Alt+P', 'Ctrl+Alt+Shift+P', 'Ctrl+Alt+Shift+L')
$script:PtHotkeyDefault = 'ctrl-alt-p'
function Get-PtHotkeyLabel {
    param([string]$Preset)
    $i = $script:PtHotkeyValues.IndexOf($Preset)
    if ($i -ge 0 -and $i -lt $script:PtHotkeyLabels.Count) { return $script:PtHotkeyLabels[$i] }
    return $null
}

function Get-PtSettingsFile {
    if ($env:PT_SETTINGS_FILE) { return $env:PT_SETTINGS_FILE }
    $base = if ($env:APPDATA) { $env:APPDATA } elseif ($env:HOME) { Join-Path $env:HOME '.config' } else { $null }
    if (-not $base) { return $null }
    return (Join-Path $base 'ParanoidTools\settings.json')
}
function Get-PtSettings {
    $s = [pscustomobject]@{ VaultVolume = ''; PollSeconds = 15; Language = 'system'
                            PanicHotkey = $script:PtHotkeyDefault; Onboarded = $false; HotkeyV2 = $false }
    $f = Get-PtSettingsFile
    if ($f -and (Test-Path -LiteralPath $f)) {
        try {
            $j = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
            if ($null -ne $j.VaultVolume) { $s.VaultVolume = [string]$j.VaultVolume }
            if ($null -ne ($j.PollSeconds -as [int])) { $s.PollSeconds = [int]$j.PollSeconds }
            if ($null -ne $j.Language)    { $s.Language = [string]$j.Language }
            if ($null -ne $j.PanicHotkey) { $s.PanicHotkey = [string]$j.PanicHotkey }
            # -eq $true, not [bool]: a hand-written "Onboarded":"false" (string) via [bool] would yield $true
            if ($null -ne $j.Onboarded)   { $s.Onboarded = ($j.Onboarded -eq $true) }
            # Written by every save since the default became Ctrl+Alt+P (s48); absent = a file from
            # before, whose Ctrl+Alt+Shift+P was the only default there was, not anybody's choice.
            $s.HotkeyV2 = ($j.HotkeyV2 -eq $true)
        } catch { }   # corrupted file → defaults
    }
    # Clamp to [5, 3600]: a PollSeconds > 3600 hand-written into the JSON otherwise threw on
    # NumericUpDown.Value (Maximum=3600) when opening the settings panel.
    if ($s.PollSeconds -lt 5) { $s.PollSeconds = 5 } elseif ($s.PollSeconds -gt 3600) { $s.PollSeconds = 3600 }
    # Sanitization: junk from hand-edited JSON (or an outdated version) → defaults, by the same
    # principle as the PollSeconds clamp. Lowercase BEFORE -notin: -notin is case-insensitive,
    # Array.IndexOf in the form is not ("RU" would otherwise survive sanitization, yet the form would show System).
    $s.Language = ([string]$s.Language).ToLowerInvariant()
    $s.PanicHotkey = ([string]$s.PanicHotkey).ToLowerInvariant()
    if ($s.Language -notin $script:PtLangValues) { $s.Language = 'system' }
    if ($s.PanicHotkey -notin $script:PtHotkeyValues) { $s.PanicHotkey = $script:PtHotkeyDefault }
    return $s
}
function Set-PtSettings {
    param([string]$VaultVolume = '', [int]$PollSeconds = 15, [string]$Language = 'system',
          [string]$PanicHotkey = $script:PtHotkeyDefault, [bool]$Onboarded = $false)
    if ($PollSeconds -lt 5) { $PollSeconds = 5 } elseif ($PollSeconds -gt 3600) { $PollSeconds = 3600 }
    # Same sanitization + lowercase as in Get-PtSettings: canonical lowercase always goes into the JSON.
    $Language = $Language.ToLowerInvariant()
    $PanicHotkey = $PanicHotkey.ToLowerInvariant()
    if ($Language -notin $script:PtLangValues) { $Language = 'system' }
    if ($PanicHotkey -notin $script:PtHotkeyValues) { $PanicHotkey = $script:PtHotkeyDefault }
    $f = Get-PtSettingsFile
    if (-not $f) { return }
    $dir = Split-Path -Parent $f
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [pscustomobject]@{ VaultVolume = $VaultVolume; PollSeconds = $PollSeconds; Language = $Language
                       PanicHotkey = $PanicHotkey; Onboarded = $Onboarded; HotkeyV2 = $true } | ConvertTo-Json | Set-Content -LiteralPath $f
}
# One-time move of a pre-s48 settings file from the old default to the new one. Only a file that
# still says Ctrl+Alt+Shift+P and was never saved since: someone who picks that combination in
# Settings afterwards gets HotkeyV2 with it and keeps it. $true = moved (the tray then says so).
function Update-PtHotkeyDefault {
    $f = Get-PtSettingsFile
    if (-not $f -or -not (Test-Path -LiteralPath $f)) { return $false }
    $s = Get-PtSettings
    if ($s.HotkeyV2 -or $s.PanicHotkey -ne 'ctrl-alt-shift-p') { return $false }
    Set-PtSettings -VaultVolume $s.VaultVolume -PollSeconds $s.PollSeconds -Language $s.Language `
        -PanicHotkey $script:PtHotkeyDefault -Onboarded $s.Onboarded
    return $true
}

# --- update check: the tray shares the launcher's consent and cache, and never fetches itself.
# The launcher owns the network call (`paranoid _update-check`, run hidden once the cache is a day
# old); the tray only reads what it wrote, so there is still exactly one place that goes online.
function Get-PtStateDir {
    if ($env:LOCALAPPDATA) { return (Join-Path $env:LOCALAPPDATA 'paranoid-tools') }
    if ($env:HOME) { return (Join-Path $env:HOME '.cache/paranoid-tools') }
    return $null
}
# 'on' | 'off' | '' (never asked) — same file and the same PARANOID_UPDATE_CHECK=1/0 override as
# Get-PnUpdateConsent in windows/paranoid.ps1.
function Get-PtUpdateConsent {
    switch ($env:PARANOID_UPDATE_CHECK) { '1' { return 'on' } '0' { return 'off' } }
    $dir = Get-PtStateDir
    if ($dir) {
        $f = Join-Path $dir 'update-consent'
        if (Test-Path -LiteralPath $f) {
            $v = ([string](Get-Content -LiteralPath $f -TotalCount 1 -ErrorAction SilentlyContinue)).Trim()
            if ($v -in 'on', 'off') { return $v }
        }
    }
    return ''
}
function Set-PtUpdateConsent {
    param([ValidateSet('on', 'off')][string]$Value)
    $dir = Get-PtStateDir
    if (-not $dir) { return }
    try {
        New-Item -ItemType Directory -Force -Path $dir -ErrorAction Stop | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'update-consent') -Value $Value -NoNewline -ErrorAction Stop
        Remove-Item -LiteralPath (Join-Path $dir 'update-check') -Force -ErrorAction SilentlyContinue
    } catch { }
}
# The whole text of a file, '' when it is empty or unreadable — never $null, so callers can
# call string methods on it. Get-Content -Raw of an empty file returns nothing, and casting
# that to [string] does NOT give '': it stays $null.
function Read-PtRawText {
    param([string]$Path)
    $t = Get-Content -LiteralPath $Path -Raw -ErrorAction SilentlyContinue
    if ($null -eq $t) { return '' }
    return [string]$t
}
# What the launcher's last check found. Stale = no check yet, or the last one is a day old.
function Get-PtUpdateInfo {
    $dir = Get-PtStateDir
    $f = if ($dir) { Join-Path $dir 'update-check' } else { $null }
    if (-not $f -or -not (Test-Path -LiteralPath $f)) { return [pscustomobject]@{ Summary = ''; Stale = $true } }
    $age = (Get-Date) - (Get-Item -LiteralPath $f).LastWriteTime
    # An EMPTY cache file is the normal state of a machine with nothing to update, and a -Raw
    # read of one returns nothing at all: [string] of that stays $null (both 5.1 and 7), so
    # .Trim() threw and took the WHOLE menu down to the fallback strip (live VM run, s57).
    $sum = Read-PtRawText -Path $f
    return [pscustomobject]@{ Summary = $sum.Trim(); Stale = ($age.TotalSeconds -ge 86400) }
}
# One balloon per new set of versions, across tray restarts: the last one announced is kept on disk.
function Test-PtUpdateNotify {
    param([string]$Summary)
    if (-not $Summary) { return $false }
    $dir = Get-PtStateDir
    if (-not $dir) { return $true }
    $f = Join-Path $dir 'update-notified'
    $last = if (Test-Path -LiteralPath $f) { Read-PtRawText -Path $f } else { '' }
    return ($last.Trim() -ne $Summary)
}
function Set-PtUpdateNotified {
    param([string]$Summary)
    $dir = Get-PtStateDir
    if (-not $dir) { return }
    try {
        New-Item -ItemType Directory -Force -Path $dir -ErrorAction Stop | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'update-notified') -Value $Summary -NoNewline -ErrorAction Stop
    } catch { }
}
# The launcher's own check, in the background: no window, and the tray does not wait for it.
function Start-PtUpdateCheck {
    try { Start-Process -FilePath 'pwsh' -ArgumentList @('-NoProfile', '-Command', 'paranoid _update-check') -WindowStyle Hidden -ErrorAction Stop | Out-Null } catch { }
}

# Wall-clock milliseconds for panic's --trigger-ms. Wall clock, because the number is read in
# another process, which has no access to a stopwatch of ours.
function Get-PtTriggerMs {
    return [string][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
}

# Is THIS process already running as administrator? A separate function so Pester can mock it
# (a test run must never depend on how the CI agent was started).
function Test-PtAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

# Which commands cannot do their job without administrator rights? The vault is diskpart +
# BitLocker, and `panic` has to close BitLocker volumes — the terminal launcher already routes
# both through UAC (Invoke-PnToolAdmin). Started from the tray or from HKCU Run, this process is
# NOT elevated: without the same routing the vault commands refuse and `panic` prints a warning
# over an open vault — an emergency button that only reports it cannot fire (audit F02).
function Test-PtNeedsAdmin {
    param([string]$Command)
    # vaultwatch start/stop too: the guard closes the vault, and closing is diskpart + BitLocker
    # (the launcher routes them through Invoke-PnToolAdmin for the same reason).
    # paranoid delete-vault: elevating the launcher's own window keeps the question, the yes and
    # the new password in one window - unelevated, the launcher would open a second one for them.
    return ($Command -match '^securetrash\s+vault\b' -or $Command -match '^panic\s+now\b' -or
            $Command -match '^vaultwatch\s+(start|stop)\b' -or $Command -match '^paranoid\s+delete-vault\b')
}

# What the new console window runs around the command. It used to be `-NoExit -Command <cmd>`:
# the tool finished and the user was left at a bare `PS C:\wherever>` prompt, in a window titled
# with the path of pwsh.exe inside WindowsApps (live Windows run, s48) - nothing said what the
# window was, whether it was done, or how to get rid of it. Now the title names the action, and
# the end is a line that says how to close it. The launcher is exempt: it has its own Quit.
function Get-PtToolScript {
    param([string]$Command)
    $q = { param($s) "'" + ($s -replace "'", "''") + "'" }
    $title = 'Paranoid Tools - ' + ($Command -replace '\s+--trigger-ms\s+\d+', '')
    $script = "`$Host.UI.RawUI.WindowTitle = $(& $q $title); "
    # These two read to end-of-input and print nothing first: the window opened blank, a cursor
    # and no word about what to paste or how to finish (live Windows run, s48). Ctrl-Z + Enter
    # was checked in that window and does end the input there.
    $hint = switch -Regex ($Command) { '^seedsplit\s+split\b' { 'hint_split' } '^seedsplit\s+combine\b' { 'hint_combine' } '^ghostdraft\s+pipe\b' { 'hint_pipe' } default { $null } }
    if ($hint) { $script += "Write-Host $(& $q (Get-PtL -Key $hint)); " }
    $script += $Command
    if ($Command -notmatch '^paranoid\b') {
        $script += "; [Console]::WriteLine(); [void](Read-Host $(& $q (Get-PtL 'press_enter_close')))"
    }
    return $script
}

# Launch a CLI in a NEW console window (pwsh) — output and secret input go into the CLI itself,
# not the tray. Privileged commands go through UAC unless this process is already elevated.
# Returns $true if the window was started, $false if the rights prompt was declined (or the
# process could not start) — in which case NOTHING was done, and the caller says so.
function Invoke-PtTool {
    param([string]$Command)
    if (-not $Command -or $Command -match '^__\w+__$') { return $true }
    # The moment of the click/press goes with the command, so panic can report the whole path -
    # this tray, the new console and the UAC prompt included - and not just its own tail
    # (audit 2026-09-07, §16.4). Added here rather than in the menu spec: the spec is a pure
    # function the tests compare, and a moving timestamp inside it would make it unstable.
    if ($Command -match '^panic\s+now\b' -and $Command -notmatch '--trigger-ms') {
        $Command = "$Command --trigger-ms $(Get-PtTriggerMs)"
    }
    # The command is fixed (from Get-PtMenuSpec), not from user input → no injection possible.
    $argv = @('-NoProfile', '-Command', (Get-PtToolScript -Command $Command))
    if ((Test-PtNeedsAdmin $Command) -and -not (Test-PtAdmin)) {
        try {
            # -Verb RunAs raises one UAC prompt; declining it surfaces here as a terminating
            # error. That is the user saying no, not an anomaly.
            Start-Process -FilePath 'pwsh' -WorkingDirectory $env:USERPROFILE -Verb RunAs -ArgumentList $argv -ErrorAction Stop | Out-Null
            return $true
        } catch {
            # For the vault, a declined prompt means nothing happened, and that is the honest
            # answer: every vault command needs diskpart and BitLocker. panic is different -
            # clearing the clipboard and locking the screen need no rights at all, and leaving
            # the screen unlocked because someone refused a dialog is the opposite of what the
            # button means. So panic runs anyway, unelevated, and reports which half it did
            # (live Windows run, s45). $false is still returned: the caller says the volumes
            # were not closed.
            if ($Command -match '^panic\s+now\b') {
                # Best effort, and it must not turn into an exception of its own: if even the
                # plain start fails there is nothing further to try, and the caller still has to
                # get its honest $false rather than a crash out of the hotkey handler.
                try { Start-Process -FilePath 'pwsh' -WorkingDirectory $env:USERPROFILE -ArgumentList $argv | Out-Null } catch { }
            }
            return $false
        }
    }
    Start-Process -FilePath 'pwsh' -WorkingDirectory $env:USERPROFILE -ArgumentList $argv | Out-Null
    return $true
}

# WinForms settings dialog (GUI path only; the Get/Set-PtSettings logic is tested separately).
# Returns the applied settings on Save, otherwise $null. Never touches secrets — only paths/interval.
function Show-PtSettingsForm {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $cur = Get-PtSettings
    # One language resolve for the whole form (consistency with T7: not N settings reads in Get-PtL).
    $lang = Resolve-PtLang -Override $cur.Language

    $form = New-Object System.Windows.Forms.Form
    $form.Text = (Get-PtL set_title -Lang $lang)
    $form.FormBorderStyle = 'FixedDialog'; $form.MaximizeBox = $false; $form.MinimizeBox = $false
    $form.StartPosition = 'CenterScreen'; $form.ClientSize = New-Object System.Drawing.Size(440, 230)

    $lblVol = New-Object System.Windows.Forms.Label
    $lblVol.Text = (Get-PtL set_vol -Lang $lang); $lblVol.SetBounds(12, 18, 170, 20)
    $tbVol = New-Object System.Windows.Forms.TextBox
    $tbVol.SetBounds(190, 15, 235, 22); $tbVol.Text = $cur.VaultVolume
    # Empty is the normal value (the vault's own sidecar says where it is mounted); an empty box
    # with no word on it read as a field someone forgot to fill in (live Windows run, s48).
    $tbVol.PlaceholderText = (Get-PtL set_vol_auto -Lang $lang)

    $lblPoll = New-Object System.Windows.Forms.Label
    $lblPoll.Text = (Get-PtL set_poll -Lang $lang); $lblPoll.SetBounds(12, 52, 170, 20)
    $nudPoll = New-Object System.Windows.Forms.NumericUpDown
    $nudPoll.SetBounds(190, 49, 70, 22); $nudPoll.Minimum = 5; $nudPoll.Maximum = 3600; $nudPoll.Value = $cur.PollSeconds

    $lblLang = New-Object System.Windows.Forms.Label
    $lblLang.Text = (Get-PtL set_lang -Lang $lang); $lblLang.SetBounds(12, 86, 170, 20)
    $cbLang = New-Object System.Windows.Forms.ComboBox
    $cbLang.DropDownStyle = 'DropDownList'; $cbLang.SetBounds(190, 83, 150, 22)
    [void]$cbLang.Items.AddRange(@((Get-PtL lang_system -Lang $lang), 'English', 'Русский', 'Українська'))
    $cbLang.SelectedIndex = [math]::Max(0, $script:PtLangValues.IndexOf($cur.Language))

    $lblHk = New-Object System.Windows.Forms.Label
    $lblHk.Text = (Get-PtL set_hotkey -Lang $lang); $lblHk.SetBounds(12, 120, 170, 20)
    $cbHk = New-Object System.Windows.Forms.ComboBox
    $cbHk.DropDownStyle = 'DropDownList'; $cbHk.SetBounds(190, 117, 150, 22)
    [void]$cbHk.Items.AddRange(@($script:PtHotkeyLabels + (Get-PtL hk_off -Lang $lang)))
    $cbHk.SelectedIndex = [math]::Max(0, $script:PtHotkeyValues.IndexOf($cur.PanicHotkey))

    # Setup guide (Show-PtWelcomeForm, Task 11) — opens the Welcome checklist right from Settings.
    $setup = New-Object System.Windows.Forms.Button
    $setup.Text = (Get-PtL set_setup_btn -Lang $lang); $setup.SetBounds(12, 185, 150, 28)
    $setup.Add_Click({ Show-PtWelcomeForm })

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = (Get-PtL set_save -Lang $lang); $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK; $ok.SetBounds(250, 190, 80, 28)
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = (Get-PtL set_cancel -Lang $lang); $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel; $cancel.SetBounds(340, 190, 80, 28)

    $form.Controls.AddRange(@($lblVol, $tbVol, $lblPoll, $nudPoll, $lblLang, $cbLang, $lblHk, $cbHk, $setup, $ok, $cancel))
    $form.AcceptButton = $ok; $form.CancelButton = $cancel

    if ($form.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        # Onboarded — from FRESH settings, not from $cur: while the form was open, Welcome (the
        # Setup button, T11) may have set Onboarded=true — Save with a stale $cur would resurrect onboarding.
        Set-PtSettings -VaultVolume ($tbVol.Text.Trim()) -PollSeconds ([int]$nudPoll.Value) `
            -Language $script:PtLangValues[([math]::Max(0, $cbLang.SelectedIndex))] `
            -PanicHotkey $script:PtHotkeyValues[([math]::Max(0, $cbHk.SelectedIndex))] `
            -Onboarded ((Get-PtSettings).Onboarded)
        return (Get-PtSettings)
    }
    return $null
}

# Welcome window (spec §3, mirror of macOS doWelcome/rebuildWelcome): live checklist + action buttons.
# Buttons redraw the form (close + reopen — acceptable for a dialog). Never touches secrets.
function Show-PtWelcomeForm {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $cur = Get-PtSettings
    $lang = Resolve-PtLang -Override $cur.Language

    $form = New-Object System.Windows.Forms.Form
    $form.Text = (Get-PtL ob_title -Lang $lang)
    $form.FormBorderStyle = 'FixedDialog'; $form.MaximizeBox = $false; $form.MinimizeBox = $false
    $form.StartPosition = 'CenterScreen'; $form.ClientSize = New-Object System.Drawing.Size(620, 364)

    $y = 14
    function Add-PtObLabel {
        # -Width 588 (instead of the default 470) — for lines WITHOUT a button on the right
        # (ob_sub/ob_risk). The default stops short of the button column at x=492; at 330 the
        # icon and update lines wrapped and lost their tail in all three languages (s76).
        param($Form, [string]$Text, [ref]$Y, [single]$Size = 9, [object]$Color = $null, [int]$Width = 470)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $Text; $l.AutoSize = $false
        $l.SetBounds(16, $Y.Value, $Width, 22)
        $l.Font = New-Object System.Drawing.Font('Segoe UI', $Size)
        if ($Color) { $l.ForeColor = $Color }
        $Form.Controls.Add($l); $Y.Value += 28
    }
    function Add-PtObButton {
        param($Form, [string]$Text, [int]$AtY, [scriptblock]$OnClick)
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $Text; $b.SetBounds(492, $AtY - 2, 112, 24)
        $b.Add_Click($OnClick)
        $Form.Controls.Add($b)
    }

    # No emoji here: WinForms draws text through GDI, which has no emoji fallback - the padlock
    # came out as an empty box in front of the name (live Windows run, s48).
    Add-PtObLabel $form 'Paranoid Bar' ([ref]$y) 11
    Add-PtObLabel $form (Get-PtL ob_sub -Lang $lang) ([ref]$y) 8 ([System.Drawing.Color]::Gray) -Width 588
    Add-PtObLabel $form (Get-PtChecklistLine -Ok (Test-PtClisInstalled) -OkKey 'ob_cli_ok' -MissKey 'ob_cli_missing' -Lang $lang) ([ref]$y)
    $hasVault = ((Get-PtVaultState) -ne 'none')
    $vaultY = $y
    Add-PtObLabel $form (Get-PtChecklistLine -Ok $hasVault -OkKey 'ob_vault_ok' -MissKey 'ob_vault_missing' -Lang $lang) ([ref]$y)
    if (-not $hasVault) {
        Add-PtObButton $form (Get-PtL ob_create_btn -Lang $lang) $vaultY { Invoke-PtTool -Command 'securetrash vault create --open' }
    }
    # hotkey: label by the ACTUAL preset (P/L), readiness = preset enabled AND registration really
    # succeeded ($script:hotkeyRegistered, T9) — mirror of the macOS T4 honesty fix (don't swallow RegisterHotKey).
    $preset = $cur.PanicHotkey
    $hkLabel = Get-PtHotkeyLabel -Preset $preset
    if (-not $hkLabel) { $hkLabel = Get-PtHotkeyLabel -Preset $script:PtHotkeyDefault }
    $hkOn = ($null -ne (Get-PtHotkeySpec -Preset $preset)) -and $script:hotkeyRegistered
    $mark = if ($hkOn) { [char]0x2705 } else { [char]0x2B1C }
    $hkY = $y
    Add-PtObLabel $form ("$mark " + (Get-PtL ob_hotkey_line -Lang $lang) + ": $hkLabel (" + [char]0x00D7 + '2)') ([ref]$y)
    if (-not $hkOn) {
        Add-PtObButton $form (Get-PtL ob_enable_btn -Lang $lang) $hkY {
            # ASSUMPTION (mirror of macOS obEnableHotkey): Enable always turns on the default P;
            # restoring the previous preset is Settings territory.
            $s = Get-PtSettings
            Set-PtSettings -VaultVolume $s.VaultVolume -PollSeconds $s.PollSeconds -Language $s.Language `
                -PanicHotkey $script:PtHotkeyDefault -Onboarded $s.Onboarded
            # $script:hotkeyWin only exists inside a running tray (Start-PtTray) — Welcome is
            # always opened from that context (first-run/menu/Settings), so it is in place.
            $ok = $false
            if ($script:hotkeyWin) {
                $spec = Get-PtHotkeySpec -Preset $script:PtHotkeyDefault
                $ok = $script:hotkeyWin.Register($spec.Modifiers, $spec.Vk)
                $script:hotkeyRegistered = $ok
            }
            # Resync an open Settings combo (mirror of macOS obEnableHotkey → hotkeyPopup):
            # Welcome opened from Settings → its Save would otherwise silently roll back the new preset.
            # Index 0 = the default preset in $script:PtHotkeyValues.
            $cb = Get-Variable cbHk -ValueOnly -ErrorAction SilentlyContinue
            if ($cb) { $cb.SelectedIndex = 0 }
            # Registration failure isn't swallowed (mirror of macOS notify): a balloon via the
            # tray's $notify, if it is in scope (Welcome opened from a live Start-PtTray).
            $n = Get-Variable notify -ValueOnly -ErrorAction SilentlyContinue
            if ($n -and -not $ok) {
                $n.ShowBalloonTip(5000, 'Paranoid Tools', (Get-PtL notif_hotkey_fail -Lang $lang), [System.Windows.Forms.ToolTipIcon]::Warning)
            }
            $form.Close(); Show-PtWelcomeForm
        }
    }
    # Either autostart counts: with the elevated task armed, "Enable" here would add the plain one
    # next to it, and at logon whichever copy came first would keep the single-instance mutex.
    $loginOn = [bool](Test-PtAutostart) -or [bool](Test-PtAutostartTask)
    $mark = if ($loginOn) { [char]0x2705 } else { [char]0x2B1C }
    $loginY = $y
    Add-PtObLabel $form ("$mark " + (Get-PtL ob_login_line -Lang $lang)) ([ref]$y)
    if (-not $loginOn) {
        Add-PtObButton $form (Get-PtL ob_enable_btn -Lang $lang) $loginY { Enable-PtAutostart; $form.Close(); Show-PtWelcomeForm }
    }
    # Windows 11 puts a new tray icon in the hidden-icons flyout, so after install the user sees
    # no icon at all and cannot tell whether anything is running (live Windows run, s48).
    $iconOn = Test-PtIconPromoted
    $mark = if ($iconOn) { [char]0x2705 } else { [char]0x2B1C }
    $iconY = $y
    Add-PtObLabel $form ("$mark " + (Get-PtL ob_icon_line -Lang $lang)) ([ref]$y)
    if (-not $iconOn) {
        Add-PtObButton $form (Get-PtL ob_show_btn -Lang $lang) $iconY { [void](Sync-PtIconPromotion -Force); $form.Close(); Show-PtWelcomeForm }
    }
    # The first-run question about the update check, for people who only ever see the tray. Off
    # until someone presses Enable - the same default the launcher's question has.
    $updOn = ((Get-PtUpdateConsent) -eq 'on')
    $mark = if ($updOn) { [char]0x2705 } else { [char]0x2B1C }
    $updY = $y
    Add-PtObLabel $form ("$mark " + (Get-PtL ob_update_line -Lang $lang)) ([ref]$y)
    if (-not $updOn) {
        Add-PtObButton $form (Get-PtL ob_enable_btn -Lang $lang) $updY { Set-PtUpdateConsent 'on'; $form.Close(); Show-PtWelcomeForm }
    }
    Add-PtObLabel $form (Get-PtL ob_howto -Lang $lang) ([ref]$y) -Width 588
    Add-PtObLabel $form ([char]0x26A0 + ' ' + (Get-PtL ob_risk -Lang $lang)) ([ref]$y) 8 ([System.Drawing.Color]::DarkOrange) -Width 588

    $done = New-Object System.Windows.Forms.Button
    $done.Text = (Get-PtL ob_done -Lang $lang); $done.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $done.SetBounds(524, 322, 80, 28)
    $form.Controls.Add($done); $form.AcceptButton = $done
    [void]$form.ShowDialog()
}

# --- WinForms tray (starts only as a standalone script; not under ST_NO_MAIN=1) ---
function Start-PtTray {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    # Two icons, built once: the redraw only picks between them (see Get-PtTrayGlyph for why the
    # system shield is not used). No icon font on the machine -> the shield, as before.
    $iconFamily = Get-PtIconFontFamily
    $lightBar = Test-PtLightTaskbar
    $iconClosed = New-PtGlyphIcon -Glyph (Get-PtTrayGlyph -Open $false) -Family $iconFamily -Light $lightBar
    $iconOpen   = New-PtGlyphIcon -Glyph (Get-PtTrayGlyph -Open $true)  -Family $iconFamily -Light $lightBar
    $notify = New-Object System.Windows.Forms.NotifyIcon
    $notify.Icon = if ($iconClosed) { $iconClosed } else { [System.Drawing.SystemIcons]::Shield }
    $notify.Text = 'Paranoid Tools'
    $notify.Visible = $true

    # A hidden NativeWindow catches WM_HOTKEY (RegisterHotKey requires a window; NotifyIcon has none).
    # Primitives: on .NET 10+ the Message type is forwarded to System.Windows.Forms.Primitives (CS1069 without it).
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Windows.Forms.Primitives -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public class PtHotkeyWindow : NativeWindow {
    public event EventHandler HotkeyPressed;
    // When the first press armed the double-press, in seconds since the epoch; 0 = not armed.
    // It lives here, in the object, and not in a PowerShell $script: variable: the handler runs
    // from WndProc, and what it assigned there was not what it read back on the next press -
    // every press re-armed and the panic never fired (live Windows run, s46).
    public double ArmedAtSeconds;
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mods, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    // The tray is started hidden (-WindowStyle Hidden from the launcher, the Run key and the
    // task), and Windows applies that SW_HIDE to the FIRST window the process shows, whatever it
    // asks for. On a first run that was the Welcome dialog: a modal nobody could see, and the tray
    // stuck inside it with its status timer never started (live Windows run, s48). This hidden
    // window takes that first call instead.
    public PtHotkeyWindow() { CreateHandle(new CreateParams()); ShowWindow(Handle, 0); }
    public bool Register(uint mods, uint vk) { UnregisterHotKey(Handle, 1); return RegisterHotKey(Handle, 1, mods, vk); }
    public void Unregister() { UnregisterHotKey(Handle, 1); }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0312) { var h = HotkeyPressed; if (h != null) h(this, EventArgs.Empty); }
        base.WndProc(ref m);
    }
}
'@
    $script:hotkeyWin = New-Object PtHotkeyWindow
    $script:hotkeyWin.ArmedAtSeconds = 0
    # A LOCAL handle to the same object, because the handler below cannot see $script: variables.
    # It runs from the hidden window's WndProc, where the scriptblock reaches the locals of this
    # function - which is why $notify's balloons work - and finds $script:hotkeyWin empty. Reading
    # a property off $null gives $null and writing one is silently dropped, so every press armed
    # and none ever fired (live Windows run, s46; the first attempt at this bug moved the state
    # into the object but kept reaching it through the invisible variable, and changed nothing).
    $hkWin = $script:hotkeyWin
    # Honest registration status (mirror of macOS hotkeyRegistered, T4/T9): the Welcome checklist
    # (Show-PtWelcomeForm) reads it — the readiness gate = a valid preset AND a registration that really stuck.
    $script:hotkeyRegistered = $false
    $script:hotkeyWin.add_HotkeyPressed({
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() / 1000.0
        $armed = if ($hkWin.ArmedAtSeconds -gt 0) { $hkWin.ArmedAtSeconds } else { $null }
        if (Test-PtPanicShouldFire -Now $now -ArmedAt $armed) {
            $hkWin.ArmedAtSeconds = 0
            if (-not (Invoke-PtTool -Command ('panic now --hard --trigger-ms ' + (Get-PtTriggerMs)))) {
                # The panic hotkey is the one place where a silent no-op is unacceptable: the
                # user pressed it twice believing the vault is being closed.
                # Not "nothing was done": the unelevated run still cleared the clipboard and
                # locked the screen. Only the volumes are left open, and that is what is named.
                $notify.ShowBalloonTip(5000, 'Paranoid Tools', (Get-PtL notif_uac_declined_panic), [System.Windows.Forms.ToolTipIcon]::Error)
            } else { & $pollFast }
        } else {
            $hkWin.ArmedAtSeconds = $now
            $notify.ShowBalloonTip(3000, 'Paranoid Tools', (Get-PtL notif_panic_arm), [System.Windows.Forms.ToolTipIcon]::Warning)
        }
    })
    # PanicHotkey is a settings field (Task 10), default Ctrl+Alt+P → the hotkey is active out of
    # the box. A settings file from before the default changed is moved over once, and says so.
    $hkMoved = try { Update-PtHotkeyDefault } catch { $false }
    $hkSpec = Get-PtHotkeySpec -Preset ((Get-PtSettings).PanicHotkey)
    if ($hkSpec) {
        $script:hotkeyRegistered = $script:hotkeyWin.Register($hkSpec.Modifiers, $hkSpec.Vk)
        if (-not $script:hotkeyRegistered) {
            $notify.ShowBalloonTip(5000, 'Paranoid Tools', (Get-PtL notif_hotkey_fail), [System.Windows.Forms.ToolTipIcon]::Warning)
        } elseif ($hkMoved) {
            $notify.ShowBalloonTip(10000, 'Paranoid Tools', ((Get-PtL notif_hotkey_moved) -replace '\{0\}', (Get-PtHotkeyLabel -Preset $script:PtHotkeyDefault)), [System.Windows.Forms.ToolTipIcon]::Info)
        }
    }

    $menu = New-Object System.Windows.Forms.ContextMenuStrip

    # Settings: mount point override (via the env var Get-PtVaultMount honors) + interval.
    $settings = Get-PtSettings
    if ($settings.VaultVolume) { $env:ST_VAULT_VOLUME = $settings.VaultVolume }
    # First-run: Welcome once (mirror of macOS didOnboard) — AFTER the hotkey block (the checklist
    # sees the current $script:hotkeyRegistered), BEFORE Application::Run. Onboarded=true is written
    # BEFORE showing the form, as on macOS: closing without Done must not show Welcome again on the next start.
    if (-not $settings.Onboarded) {
        Set-PtSettings -VaultVolume $settings.VaultVolume -PollSeconds $settings.PollSeconds `
            -Language $settings.Language -PanicHotkey $settings.PanicHotkey -Onboarded $true
        Show-PtWelcomeForm
    }
    # Periodic polling — the tooltip used to refresh only when the menu opened; now it is live.
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = [math]::Max(5, $settings.PollSeconds) * 1000
    # Local, and an object rather than a value: the rebuild below runs from the timer's Tick and
    # from the icon's MouseDown, and a handler sees this function's locals but not $script:
    # variables. Reading $script:notifyState there gave $null, which Get-PtNotifyEvents takes as
    # a Mandatory parameter - so the rebuild threw instead of drawing (live Windows run, s46).
    $trayState = [pscustomobject]@{ Notify = (New-PtNotifyState); HotkeyRegistered = $false; Rebuilding = $false
                                   TaskOn = $false; TaskCheckedAt = $null
                                   TaskStaleSaid = $false; TaskStalePending = $false
                                   PollMs = [math]::Max(5, $settings.PollSeconds) * 1000; FastUntil = $null; Pending = $false
                                   UpdSpawnedAt = $null
                                   ScriptPath = $PSCommandPath; ScriptStamp = (Get-PtFileStamp $PSCommandPath); SeenStamp = $null
                                   Restart = $false }
    $script:notifyState = $trayState.Notify

    # The UAC shield next to every item that will ask for rights - the mark Windows itself puts
    # on such buttons, so the prompt that follows the click is expected rather than alarming.
    $shieldImage = try { [System.Drawing.SystemIcons]::Shield.ToBitmap() } catch { $null }

    # ONE click handler for every item; the item carries its command in .Tag. The handlers used to
    # be per-item closures (GetNewClosure), and a closure captures only the variables of the scope
    # it is made in - the rebuild's - not this function's $notify, $timer, $hkWin or $rebuild. So
    # Quit could not hide the icon, the elevated-autostart balloons and the hotkey re-arm after
    # Settings/Save never happened, and nothing said so: WinForms swallows what a handler throws.
    # A plain scriptblock runs in the scope that is live when the event fires - this function's,
    # which is inside Application::Run - and sees all of them.
    $onItemClick = {
        param($sender, $e)
        $cmd = [string]$sender.Tag
        try {
            if ($cmd -eq '__quit__') {
                $notify.Visible = $false
                [System.Windows.Forms.Application]::Exit()
            } elseif ($cmd -eq '__autostart__') {
                $trayState.TaskCheckedAt = $null
                if (Test-PtAutostart) { Disable-PtAutostart }
                else {
                    # Plain autostart and the elevated one cannot both be armed, or the tray
                    # starts twice at logon - once with rights, once without. If the elevated
                    # task could not be removed (rights declined), the plain one is NOT added.
                    if ((Test-PtAutostartTask) -and -not (Set-PtAutostartAdmin -On $false)) {
                        $notify.ShowBalloonTip(5000, 'Paranoid Tools', (Get-PtL login_admin_declined), [System.Windows.Forms.ToolTipIcon]::Error)
                    } else {
                        Enable-PtAutostart
                    }
                }
            } elseif ($cmd -eq '__autostart_admin__') {
                $trayState.TaskCheckedAt = $null
                $wasOn = [bool](Test-PtAutostartTask)
                if (Set-PtAutostartAdmin -On (-not $wasOn)) {
                    $msg = if ($wasOn) { Get-PtL login_admin_off } else { Get-PtL login_admin_on }
                    $icon = if ($wasOn) { [System.Windows.Forms.ToolTipIcon]::Info } else { [System.Windows.Forms.ToolTipIcon]::Warning }
                    $notify.ShowBalloonTip(8000, 'Paranoid Tools', $msg, $icon)
                } else {
                    $notify.ShowBalloonTip(5000, 'Paranoid Tools', (Get-PtL login_admin_declined), [System.Windows.Forms.ToolTipIcon]::Error)
                }
            } elseif ($cmd -eq '__settings__') {
                $s = Show-PtSettingsForm
                if ($s) {
                    if ($s.VaultVolume) { $env:ST_VAULT_VOLUME = $s.VaultVolume }
                    else { Remove-Item Env:\ST_VAULT_VOLUME -ErrorAction SilentlyContinue }
                    $trayState.PollMs = [math]::Max(5, $s.PollSeconds) * 1000
                    if (-not $trayState.FastUntil) { $timer.Interval = $trayState.PollMs }
                    # Re-arm the hotkey per the new preset — Register's result isn't swallowed
                    # (honesty, T9): fail → the same balloon as at tray startup.
                    $hkSpec = Get-PtHotkeySpec -Preset $s.PanicHotkey
                    if ($hkSpec) {
                        $trayState.HotkeyRegistered = $hkWin.Register($hkSpec.Modifiers, $hkSpec.Vk)
                        $script:hotkeyRegistered = $trayState.HotkeyRegistered
                        if (-not $trayState.HotkeyRegistered) {
                            $notify.ShowBalloonTip(5000, 'Paranoid Tools', (Get-PtL notif_hotkey_fail), [System.Windows.Forms.ToolTipIcon]::Warning)
                        }
                    } else { $hkWin.Unregister(); $trayState.HotkeyRegistered = $false; $script:hotkeyRegistered = $false }
                }
                # Language change included: the rebuild re-reads the settings by itself.
                & $rebuild
            } elseif ($cmd -eq '__updatecheck__') {
                Set-PtUpdateConsent $(if ((Get-PtUpdateConsent) -eq 'on') { 'off' } else { 'on' })
                & $rebuild
            } elseif ($cmd -eq '__setup__') {
                Show-PtWelcomeForm
            } elseif (Invoke-PtTool -Command $cmd) {
                & $pollFast
            } else {
                # The rights prompt was declined. Silence here reads as "done", which for the vault
                # is the one lie that matters - so it is named (the key existed and nothing used it).
                $key = if ($cmd -match '^panic\s+now\b') { 'notif_uac_declined_panic' } else { 'notif_uac_declined' }
                $notify.ShowBalloonTip(5000, 'Paranoid Tools', (Get-PtL -Key $key), [System.Windows.Forms.ToolTipIcon]::Error)
            }
        } catch {
            $notify.ShowBalloonTip(8000, 'Paranoid Tools', ('menu: ' + $_.Exception.Message), [System.Windows.Forms.ToolTipIcon]::Error)
        }
    }

    # Menu spec -> ToolStrip items, submenus included. Labels go through the escaper; commands go
    # into .Tag for $onItemClick; $Checked maps a command to its checkmark.
    $addItems = {
        param($Items, $Entries, [bool]$Elevated, [hashtable]$Checked)
        foreach ($entry in $Entries) {
            if ($entry.Label -eq '-') { $Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null; continue }
            $it = New-Object System.Windows.Forms.ToolStripMenuItem((ConvertTo-PtMenuLabel $entry.Label))
            if ($null -ne $entry.Enabled) { $it.Enabled = [bool]$entry.Enabled }   # grey-out per spec (P2-7)
            $cmd = [string]$entry.Command
            if ($entry.PSObject.Properties['Children'] -and $entry.Children) {
                & $addItems $it.DropDownItems $entry.Children $Elevated $Checked
            } elseif ($cmd) {
                $it.Tag = $cmd
                if ($Checked.ContainsKey($cmd)) { $it.Checked = [bool]$Checked[$cmd] }
                if (-not $Elevated -and $shieldImage -and (Test-PtNeedsAdmin $cmd)) { $it.Image = $shieldImage }
                $it.Add_Click($onItemClick)
            }
            $Items.Add($it) | Out-Null
        }
    }

    # After an action from the menu the state is about to change - a vault opens, closes, gets a
    # guard - and the icon and its hover text waited for the next regular poll to say so: up to
    # 15 s of a closed padlock over a vault just opened (live VM, s48). For three minutes after an
    # action the poll runs every 2 s, then drops back to the interval from Settings.
    $pollFast = {
        $trayState.FastUntil = (Get-Date).AddMinutes(3)
        $timer.Interval = 2000
    }

    $rebuildCore = {
        if ($trayState.FastUntil -and (Get-Date) -gt $trayState.FastUntil) {
            $trayState.FastUntil = $null
            $timer.Interval = $trayState.PollMs
        }
        # One language resolve for the whole rebuild (one settings read), then -Lang $lang everywhere.
        $lang = Resolve-PtLang -Override ((Get-PtSettings).Language)
        $state = Get-PtVaultState
        $vol = Get-PtVaultMount
        $sessions = Get-PtVaultwatchSessions
        # Scope to the CURRENT volume (P1): a stale session file of a FOREIGN volume (moved/old
        # vault) would otherwise forever mute long_open/ttl of the current vault. The full $sessions
        # list below in the menu stays as is (informational — show all active vaultwatch watches).
        $vaultSessions = @($sessions | Where-Object { (Normalize-PtMount $_.Mount) -eq (Normalize-PtMount $vol) })
        # TTL in the main status — ONLY when the vault is really open: an orphaned session file
        # would otherwise draw "auto-exit in …" over a closed vault (P2-10).
        $ttl = if ($state -eq 'open') {
            ($vaultSessions | Where-Object { $null -ne $_.Remaining } | ForEach-Object { $_.Remaining } | Measure-Object -Minimum).Minimum
        } else { $null }
        # The glyph says what the tooltip says, for the eye that never hovers: open padlock while
        # the vault is open and at risk, closed one otherwise.
        $wantIcon = if ($state -eq 'open') { $iconOpen } else { $iconClosed }
        if ($wantIcon -and -not [object]::ReferenceEquals($notify.Icon, $wantIcon)) { $notify.Icon = $wantIcon }
        $notify.Text = Get-PtTrayTooltip -State $state -Ttl $ttl -Lang $lang
        # Every question that can wait is asked BEFORE the strip is emptied. Some of them wait on
        # WMI (the volume table, BitLocker, the scheduled task), and a COM call on this STA thread
        # pumps window messages while it waits - so the timer, or a click, ran a second rebuild in
        # the middle of the first. The second emptied the strip and filled it; the first then woke
        # up and added its own full set on top: every item twice (live Windows run, s47). From
        # Clear() to the last Add below nothing may wait on anything.
        $elevated = [bool](Test-PtAdmin)
        # Update check: only with consent. A day-old cache starts the launcher's check in the
        # background (at most once an hour, so a failing network is not retried every poll);
        # its result shows up on a later rebuild.
        $updOn = ((Get-PtUpdateConsent) -eq 'on')
        $updSummary = ''
        if ($updOn) {
            $upd = Get-PtUpdateInfo
            $updSummary = $upd.Summary
            if ($upd.Stale -and ($null -eq $trayState.UpdSpawnedAt -or ((Get-Date) - $trayState.UpdSpawnedAt).TotalMinutes -ge 60)) {
                $trayState.UpdSpawnedAt = Get-Date
                Start-PtUpdateCheck
            }
        }
        $spec = @(Get-PtMenuSpec -VaultState $state -Lang $lang -Elevated $elevated -Mount $vol `
                    -Watching ($vaultSessions.Count -gt 0) -UpdateSummary $updSummary)
        # The scheduled-task probe costs ~300 ms of this UI thread (live VM, s48), and the task only
        # changes when someone toggles it - here, where the cache is dropped, or in Task Scheduler.
        # ponytail: 60 s cache; a task deleted by hand shows its old checkmark for up to a minute.
        if ($null -eq $trayState.TaskCheckedAt -or ((Get-Date) - $trayState.TaskCheckedAt).TotalSeconds -gt 60) {
            $trayState.TaskOn = [bool](Test-PtAutostartTask); $trayState.TaskCheckedAt = Get-Date
            # Checked once per tray, and only when the switch reads off - then a second task probe
            # (another ~300 ms) is what tells "never turned on" from "turned on, pointing at an
            # old copy". The second case is invisible otherwise: the wrong tray starts at logon.
            # Only QUEUED here; it is shown at the end of this pass, see below.
            if (-not $trayState.TaskOn -and -not $trayState.TaskStaleSaid -and (Test-PtAutostartTaskStale)) {
                $trayState.TaskStalePending = $true
            }
        }
        $checked = @{ '__autostart__' = [bool](Test-PtAutostart); '__autostart_admin__' = $trayState.TaskOn; '__updatecheck__' = $updOn }
        $menu.Items.Clear()
        # vaultwatch sessions — disabled headers at the top of the menu (mount point + TTL countdown).
        foreach ($s in $sessions) {
            $name = Split-Path -Leaf $s.Mount
            $detail = if ($null -ne $s.Remaining) { "$(Get-PtL 'auto_exit_in' -Lang $lang) $(Format-PtDuration $s.Remaining)" } else { (Get-PtL 'watching_no_ttl' -Lang $lang) }
            $h = New-Object System.Windows.Forms.ToolStripMenuItem((ConvertTo-PtMenuLabel "vaultwatch: $name - $detail"))
            $h.Enabled = $false
            $menu.Items.Add($h) | Out-Null
        }
        if ($sessions.Count -gt 0) { $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null }
        & $addItems $menu.Items $spec $elevated $checked
        # notifications: the engine decides, BalloonTip delivers (10s; text carries no secrets)
        $now = [int64][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $nr = Get-PtNotifyEvents -Open ($state -eq 'open') -Ttl $ttl -HasSessions ($vaultSessions.Count -gt 0) -Now $now -State $trayState.Notify
        $trayState.Notify = $nr.State
        foreach ($e in $nr.Events) {
            $text = switch ($e) {
                'ttl_warn'    { (Get-PtL notif_ttl_warn -Lang $lang) -replace '\{0\}', (Format-PtDuration $ttl) }
                'ttl_expired' { Get-PtL notif_ttl_expired -Lang $lang }
                'long_open'   { Get-PtL notif_long_open -Lang $lang }
            }
            if ($text) { $notify.ShowBalloonTip(10000, 'Paranoid Tools', $text, [System.Windows.Forms.ToolTipIcon]::Warning) }
        }
        if (Test-PtUpdateNotify -Summary $updSummary) {
            Set-PtUpdateNotified -Summary $updSummary
            $notify.ShowBalloonTip(10000, 'Paranoid Tools', ((Get-PtL notif_update -Lang $lang) -replace '\{0\}', $updSummary), [System.Windows.Forms.ToolTipIcon]::Info)
        }
        # LAST, after the balloons above: a new balloon replaces the one on screen, and this one
        # is said once per tray - shown first, a TTL or update balloon in the same pass would
        # wipe it and no later poll would bring it back (Codex review, s57).
        if ($trayState.TaskStalePending) {
            $trayState.TaskStalePending = $false
            $trayState.TaskStaleSaid = $true
            $notify.ShowBalloonTip(10000, 'Paranoid Tools', (Get-PtL login_admin_stale -Lang $lang), [System.Windows.Forms.ToolTipIcon]::Warning)
        }
    }
    # Nothing the rebuild reads is guaranteed: settings can be unreadable, a tool can be missing,
    # the volume table can answer with an error. Whatever it is, it must not cost the user the
    # menu - the strip is already empty by then, and an empty strip never gets drawn.
    $rebuild = {
        # And a rebuild never starts inside another one. The one already running finishes the
        # job; a click that arrives meanwhile shows the strip as it stands - the previous full
        # menu, since nothing is cleared until the probes are done.
        if ($trayState.Rebuilding) { return }
        # Not under an open menu either: a poll tick runs inside the menu's own message loop, and
        # emptying the strip the user is pointing at pulls items out from under the cursor. The
        # refresh waits for the menu to close (review, s48 - the 2 s fast poll made it likely).
        if ($menu.Visible) { $trayState.Pending = $true; return }
        # Updated on disk: this process would go on showing the old menu (live Windows run,
        # s53), so it steps aside for a fresh copy - see Restart-PtTray after the loop.
        if (Test-PtScriptReplaced $trayState) {
            $trayState.Restart = $true
            $notify.Visible = $false
            [System.Windows.Forms.Application]::Exit()
            return
        }
        $trayState.Pending = $false
        $trayState.Rebuilding = $true
        try { & $rebuildCore }
        catch {
            $failure = $_.Exception.Message
            $lang = try { Resolve-PtLang -Override ((Get-PtSettings).Language) } catch { 'en' }
            $menu.Items.Clear()
            & $addItems $menu.Items @(Get-PtFallbackMenuSpec -Message $failure -Lang $lang) $true @{}
        }
        finally { $trayState.Rebuilding = $false }
    }
    $timer.Add_Tick($rebuild)     # live status/TTL polling at the interval from settings
    & $rebuild
    # Refreshed on the click, NOT in the menu's own Opening event. $rebuild starts by emptying
    # Items, and a ContextMenuStrip that is empty when Windows goes to draw it is a strip whose
    # display gets cancelled - the menu then opens on some right-clicks and not on others, which
    # is exactly how it behaved in the live run (s46). MouseDown lands before the strip is shown,
    # so by drawing time the items are back.
    # param($sender, $e), not $_: a scriptblock on a .NET event never gets $_ filled in - PowerShell
    # hands the sender and the event args in through param()/$args and leaves $_ empty. Asking
    # that empty $_ for .Button gave $null on every click, the comparison was always false, and
    # the refresh below never ran once (live Windows run, s47). The right button still opened a
    # menu because the strip is attached to the icon - it just showed whatever the last
    # successful rebuild had left in it.
    $notify.Add_MouseDown({
        param($sender, $e)
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right) { & $rebuild }
    })
    $menu.Add_Closed({ param($sender, $e) if ($trayState.Pending) { & $rebuild } })
    $notify.ContextMenuStrip = $menu
    # NotifyIcon opens its strip on the right button only. On the left one the icon did nothing
    # at all - and an icon that answers nothing is indistinguishable from a tray that died (Mr.Di,
    # s47). macOS opens the same menu on either click; this is that parity.
    # ShowContextMenu is the private method Windows itself calls for the right button: it places
    # the menu at the icon and closes it when focus leaves. If a future runtime renames it, the
    # menu still opens - at the cursor, which is where the icon is anyway.
    $showMenu = [System.Windows.Forms.NotifyIcon].GetMethod('ShowContextMenu',
        [System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic)
    # Shown from a one-shot timer, i.e. after MouseUp has returned, not from inside it. On the live
    # VM (s48) one left click in two drew no menu; the cause turned out to be the BitLocker probe
    # (see Test-PtBitLocker) holding this thread for five seconds, not the click path - but the
    # deferred show is the variant that was measured clean afterwards (8/8 from the hidden-icons
    # flyout, 10/10 on the taskbar), so it stays.
    $leftMenuTimer = New-Object System.Windows.Forms.Timer
    $leftMenuTimer.Interval = 1
    $leftMenuTimer.Add_Tick({
        param($sender, $e)
        $sender.Stop()
        # A handler that throws does it into WinForms, which says nothing: the click looks ignored
        # and we are back to an icon that answers nothing. The balloon is the one channel that
        # works with no window of our own.
        try {
            & $rebuild
            if ($showMenu) { $showMenu.Invoke($notify, $null) }
            else { $menu.Show([System.Windows.Forms.Control]::MousePosition) }
        } catch {
            $notify.ShowBalloonTip(8000, 'Paranoid Tools', ('menu: ' + $_.Exception.Message), [System.Windows.Forms.ToolTipIcon]::Error)
        }
    })
    $notify.Add_MouseUp({
        param($sender, $e)
        if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
        $leftMenuTimer.Stop(); $leftMenuTimer.Start()
    })
    $timer.Start()
    # Explorer writes the key for a new icon a moment after it appears, so the carry-over waits.
    $promoteTimer = New-Object System.Windows.Forms.Timer
    $promoteTimer.Interval = 5000
    $promoteTimer.Add_Tick({ param($sender, $e) $sender.Stop(); try { [void](Sync-PtIconPromotion) } catch { } })
    $promoteTimer.Start()

    [System.Windows.Forms.Application]::Run()
    $timer.Stop()
    if ($trayState.Restart) { Restart-PtTray -Path $trayState.ScriptPath }
}

# The tray's own file was replaced (Update, or an install from any window). Changed AND the same
# on two ticks in a row: a copy caught halfway would start a new tray on half a script.
# ponytail: a write-time check per poll tick, not a FileSystemWatcher - the poll already runs.
function Get-PtFileStamp {
    param([string]$Path)
    try { return (Get-Item -LiteralPath $Path -ErrorAction Stop).LastWriteTimeUtc } catch { return $null }
}
function Test-PtScriptReplaced {
    param($State)
    $now = Get-PtFileStamp $State.ScriptPath
    if (-not $now -or -not $State.ScriptStamp -or $now -eq $State.ScriptStamp) { return $false }
    if ($now -eq $State.SeenStamp) { return $true }
    $State.SeenStamp = $now
    return $false
}
# The mutex goes first: the new copy would otherwise find it held and step aside. Started from
# this process, the new copy inherits its rights - an elevated tray stays elevated.
function Restart-PtTray {
    param([string]$Path)
    try { $script:trayMutex.ReleaseMutex(); $script:trayMutex.Dispose() } catch { }
    Start-Process -FilePath (Get-Process -Id $PID).Path -WindowStyle Hidden `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Path) | Out-Null
}

if (-not $env:ST_NO_MAIN) {
    # Internal: this copy was started through UAC only to register or remove the elevated
    # autostart task. It does the one thing and exits - it never draws a tray.
    if ($args.Count -ge 1 -and $args[0] -eq '_autostart_admin_install') { Register-PtAutostartTask; exit 0 }
    if ($args.Count -ge 1 -and $args[0] -eq '_autostart_admin_remove')  { Unregister-PtAutostartTask; exit 0 }
    # The tray is pwsh 7 and pwsh 7 only: the hotkey helper compiles with a reference to
    # System.Windows.Forms.Primitives, and .NET Framework (Windows PowerShell 5.1) has no such
    # assembly. Without this check a 5.1 launch dumped a C# compiler error instead of an answer.
    if ($PSVersionTable.PSVersion.Major -lt 6) {
        [Console]::Error.WriteLine("[x] paranoid-tray requires PowerShell 7+ (pwsh); running under $($PSVersionTable.PSVersion). Start it with: pwsh -File paranoid-tray.ps1")
        exit 1
    }
    # One tray per session. The launcher starts one whenever it finds none, the login autostart
    # starts one, a user can start one by hand - and two copies meant two icons in the flyout,
    # one of them stale (live Windows run, s47). The second copy steps aside quietly. The mutex
    # is held for the life of the process; Windows releases it when the process ends, crash or not.
    $created = $false
    try { $script:trayMutex = New-Object System.Threading.Mutex($true, $PtTrayMutexName, [ref]$created) }
    catch [System.UnauthorizedAccessException] { $created = $false }   # held by an elevated tray
    if (-not $created) { exit 0 }
    Start-PtTray
}
