# securetrash.ps1 — honest secure file deletion on Windows (BETA port).
# Mirror of the macOS version (bash). Baseline: Windows PowerShell 5.1 (no PS7-only syntax).
# IMPORTANT: the port is marked BETA — logic is tested via Pester, BitLocker/VHDX/VeraCrypt
# behavior is NOT verified on real hardware.

$VERSION = '0.5.18'

# --- language detection ---
# Output language selection. English by default. Russian / Ukrainian — if ST_LANG
# (or, when it is unset, $PSUICulture) starts with 'ru' / 'uk'. The result is fixed once.
# A pre-set ST_LOCALE is respected (the host — launcher/GUI — may override it).
function Get-StLocale {
    $want = if ($env:ST_LANG) { $env:ST_LANG } else { $PSUICulture }
    if ($want -match '^(?i)ru') { return 'ru' }
    if ($want -match '^(?i)uk') { return 'uk' }
    return 'en'
}
$script:ST_LOCALE = if ($env:ST_LOCALE) { $env:ST_LOCALE } else { Get-StLocale }

# --- i18n strings ---
# Message hashtable, key "<locale>:<key>". Dynamic values go through -f in T().
$script:Messages = @{
    'en:beta_banner'        = 'BETA: Windows port. Logic tested via Pester; BitLocker/VHDX/VeraCrypt behavior NOT validated on real hardware.'
    'ru:beta_banner'        = 'BETA: порт под Windows. Логика проверена через Pester; поведение BitLocker/VHDX/VeraCrypt на реальном железе НЕ проверено.'
    'uk:beta_banner'        = 'BETA: порт для Windows. Логіку перевірено через Pester; поведінку BitLocker/VHDX/VeraCrypt на реальному залізі НЕ перевірено.'

    'en:confirm_suffix'     = '[type yes]'
    'ru:confirm_suffix'     = '[введи yes]'
    'uk:confirm_suffix'     = '[введи yes]'

    'en:usage'              = @'
Usage: securetrash <command> [args]

Commands:
  check                       Audit the environment and give an honest verdict on guarantees
  setup                       Create %USERPROFILE%\SecureTrash and check BitLocker
  empty                       Empty %USERPROFILE%\SecureTrash
  shred <path>...             Delete a file/folder (best-effort; on SSD NOT a guarantee — see check)
  vault create|open|close|reset|destroy|status|destroy-old   Encrypted container (crypto-shred)
  version                     Show the version

Flags:
  --yes                       Skip confirmation prompts (for scripts)
'@
    'ru:usage'              = @'
Usage: securetrash <command> [args]

Commands:
  check                       Аудит окружения и честный вердикт о гарантиях
  setup                       Создать %USERPROFILE%\SecureTrash, проверить BitLocker
  empty                       Опустошить %USERPROFILE%\SecureTrash
  shred <path>...             Удалить файл/папку (best-effort; на SSD НЕ гарантия — см. check)
  vault create|open|close|reset|destroy|status|destroy-old   Зашифрованный контейнер (crypto-shred)
  version                     Показать версию

Flags:
  --yes                       Пропустить подтверждения (для скриптов)
'@
    'uk:usage'              = @'
Usage: securetrash <command> [args]

Commands:
  check                       Аудит середовища й чесний вердикт про гарантії
  setup                       Створити %USERPROFILE%\SecureTrash, перевірити BitLocker
  empty                       Спорожнити %USERPROFILE%\SecureTrash
  shred <path>...             Видалити файл/теку (best-effort; на SSD НЕ гарантія — див. check)
  vault create|open|close|reset|destroy|status|destroy-old   Зашифрований контейнер (crypto-shred)
  version                     Показати версію

Flags:
  --yes                       Пропустити підтвердження (для скриптів)
'@

    'en:setup_dir_ready'    = 'Folder ready: {0}'
    'ru:setup_dir_ready'    = 'Папка готова: {0}'
    'uk:setup_dir_ready'    = 'Тека готова: {0}'

    'en:bl_off_setup'       = 'BitLocker is OFF — turn it on, otherwise deletion on SSD gives no guarantees.'
    'ru:bl_off_setup'       = 'BitLocker ВЫКЛЮЧЕН — включи его, иначе удаление на SSD не даёт гарантий.'
    'uk:bl_off_setup'       = 'BitLocker ВИМКНЕНО — увімкни його, інакше видалення на SSD не дає гарантій.'

    'en:check_header'       = '=== SecureTrash: environment audit ==='
    'ru:check_header'       = '=== SecureTrash: аудит окружения ==='
    'uk:check_header'       = '=== SecureTrash: аудит середовища ==='

    'en:bl_on'              = 'BitLocker: ON — system drive is encrypted, base protection present.'
    'ru:bl_on'              = 'BitLocker: ВКЛЮЧЕН — системный диск зашифрован, базовая защита есть.'
    'uk:bl_on'              = 'BitLocker: УВІМКНЕНО — системний диск зашифрований, базовий захист є.'

    'en:bl_off_check'       = 'BitLocker is OFF — the main protection is missing! Enable it: Settings -> Privacy & security -> Device encryption / BitLocker.'
    'ru:bl_off_check'       = 'BitLocker ВЫКЛЮЧЕН — главная защита отсутствует! Включи: Параметры -> Конфиденциальность и защита -> Шифрование устройства / BitLocker.'
    'uk:bl_off_check'       = 'BitLocker ВИМКНЕНО — головного захисту немає! Увімкни: Параметри -> Конфіденційність і захист -> Шифрування пристрою / BitLocker.'
    'en:bl_unknown_check'   = 'BitLocker: unknown — could not determine status; assume the drive is NOT protected.'
    'ru:bl_unknown_check'   = 'BitLocker: неизвестно — не удалось определить статус; считай, что диск НЕ защищён.'
    'uk:bl_unknown_check'   = 'BitLocker: невідомо — стан визначити не вдалося; вважай, що диск НЕ захищений.'

    'en:bl_unknown_elevate' = 'BitLocker: unknown — reading the status needs an elevated prompt. Assume the drive is NOT protected; re-run this from an administrator PowerShell to get a verdict.'
    'ru:bl_unknown_elevate' = 'BitLocker: неизвестно — чтобы прочитать статус, нужны права администратора. Считай, что диск НЕ защищён; для вердикта повтори из PowerShell от имени администратора.'
    'uk:bl_unknown_elevate' = 'BitLocker: невідомо — щоб прочитати стан, потрібні права адміністратора. Вважай, що диск НЕ захищений; для вердикту повтори з PowerShell від імені адміністратора.'

    'en:disk_ssd'           = '  Disk: SSD.'
    'ru:disk_ssd'           = '  Диск: SSD.'
    'uk:disk_ssd'           = '  Диск: SSD.'

    'en:ssd_no_guarantee'   = 'Overwriting (cipher /w) on SSD gives NO guarantees (wear leveling, COW, TRIM).'
    'ru:ssd_no_guarantee'   = 'Перезапись (cipher /w) на SSD НЕ даёт гарантий (wear leveling, COW, TRIM).'
    'uk:ssd_no_guarantee'   = 'Перезапис (cipher /w) на SSD НЕ дає гарантій (wear leveling, COW, TRIM).'

    'en:ssd_real_guarantee' = "Real guarantee on SSD: BitLocker + crypto-shred via 'securetrash vault'."
    'ru:ssd_real_guarantee' = "Реальная гарантия на SSD: BitLocker + crypto-shred через 'securetrash vault'."
    'uk:ssd_real_guarantee' = "Справжня гарантія на SSD: BitLocker + crypto-shred через 'securetrash vault'."

    'en:disk_hdd'           = '  Disk: HDD.'
    'ru:disk_hdd'           = '  Диск: HDD.'
    'uk:disk_hdd'           = '  Диск: HDD.'

    'en:disk_unknown'       = '  Disk: type could not be determined.'
    'ru:disk_unknown'       = '  Диск: тип определить не удалось.'
    'uk:disk_unknown'       = '  Диск: тип визначити не вдалося.'

    'en:hdd_effective'      = 'On HDD, overwriting (cipher /w) is best-effort and usually helps — but it is NOT a guarantee (no control over bad/remapped sectors).'
    'ru:hdd_effective'      = 'На HDD перезапись (cipher /w) — best-effort и обычно помогает, но это НЕ гарантия (нет контроля над bad/remapped-секторами).'
    'uk:hdd_effective'      = 'На HDD перезапис (cipher /w) — best-effort і зазвичай допомагає, але це НЕ гарантія (немає контролю над bad/remapped-секторами).'

    'en:unknown_effective'  = 'Disk type unknown — treat overwriting as NO guarantee (it may be an SSD). Rely on BitLocker + vault.'
    'ru:unknown_effective'  = 'Тип диска неизвестен — считай перезапись БЕЗ гарантии (это может быть SSD). Полагайся на BitLocker + vault.'
    'uk:unknown_effective'  = 'Тип диска невідомий — вважай перезапис БЕЗ гарантії (це може бути SSD). Покладайся на BitLocker + vault.'

    'en:vault_native'       = 'Vault: native BitLocker VHDX available.'
    'ru:vault_native'       = 'Vault: доступен нативный BitLocker VHDX.'
    'uk:vault_native'       = 'Vault: доступний нативний BitLocker VHDX.'

    'en:vault_veracrypt'    = 'Vault: BitLocker unavailable; VeraCrypt is present, but use its GUI (automated VeraCrypt is disabled in BETA — CLI password leaks on argv).'
    'ru:vault_veracrypt'    = 'Vault: BitLocker недоступен; VeraCrypt найден, но используйте его GUI (автоматический VeraCrypt в BETA отключён — пароль CLI утекает в argv).'
    'uk:vault_veracrypt'    = 'Vault: BitLocker недоступний; VeraCrypt знайдено, але користуйся його GUI (автоматичний VeraCrypt у BETA вимкнено — пароль CLI витікає в argv).'

    'en:vault_none'         = 'Vault: unavailable — enable BitLocker or install VeraCrypt.'
    'ru:vault_none'         = 'Vault: недоступен — включи BitLocker или поставь VeraCrypt.'
    'uk:vault_none'         = 'Vault: недоступний — увімкни BitLocker або встанови VeraCrypt.'

    # Why BitLocker management is missing. The edition is named ONLY when the registry says so:
    # a missing cmdlet alone does not prove Home (a removed module or a policy looks the same).
    'en:bl_home'            = 'This Windows edition (Home) cannot turn BitLocker on for a new volume: that comes with Pro, Enterprise and Education. The vault is a BitLocker-encrypted volume, so it cannot run here. This says nothing about your system drive: Device Encryption may well be protecting it — it just cannot encrypt the volume this vault needs.'
    'ru:bl_home'            = 'Эта редакция Windows (Home) не умеет включать BitLocker на новом томе: это есть в Pro, Enterprise и Education. Сейф — том под BitLocker, поэтому здесь он не работает. Про системный диск это ничего не говорит: его вполне может защищать Device Encryption — просто зашифровать нужный сейфу том она не может.'
    'uk:bl_home'            = 'Ця редакція Windows (Home) не вміє вмикати BitLocker на новому томі: це є в Pro, Enterprise та Education. Сейф — том під BitLocker, тому тут він не працює. Про системний диск це нічого не каже: його цілком може захищати «Шифрування пристрою» — просто зашифрувати потрібний сейфу том воно не може.'
    'en:bl_absent'          = 'The BitLocker management commands are not available in this environment, and the edition is not reported as Home. Something else is in the way: the BitLocker feature or its PowerShell module is not installed, or a policy blocks it.'
    'ru:bl_absent'          = 'Командлеты управления BitLocker в этой среде недоступны, при этом редакция не определяется как Home. Мешает что-то другое: не установлен компонент BitLocker или его модуль PowerShell, либо доступ закрыт политикой.'
    'uk:bl_absent'          = 'Командлети керування BitLocker у цьому середовищі недоступні, хоча редакція не визначається як Home. Заважає щось інше: не встановлено компонент BitLocker чи його модуль PowerShell, або доступ закрито політикою.'

    'en:check_verdict'      = "Verdict: for secrets, use 'securetrash vault' (preventively)."
    'ru:check_verdict'      = "Итог: для секретов используй 'securetrash vault' (превентивно)."
    'uk:check_verdict'      = "Підсумок: для секретів використовуй 'securetrash vault' (превентивно)."

    'en:snap_present'       = 'Volume Shadow Copies: {0}. A shadow copy taken while the file was still outside the vault holds a FULL copy of it, and neither shred nor cipher /w can reach into one. List them with `vssadmin list shadows`, delete with `vssadmin delete shadows /for=C: /oldest` (both need an elevated prompt). Files kept inside the vault are safe from this: a shadow copy captures the container as ciphertext.'
    'ru:snap_present'       = 'Теневых копий (VSS): {0}. Копия, снятая пока файл ещё лежал вне сейфа, хранит его ПОЛНУЮ копию — ни shred, ни cipher /w туда не дотянутся. Посмотреть: `vssadmin list shadows`, удалить: `vssadmin delete shadows /for=C: /oldest` (то и другое — из консоли администратора). На то, что лежит В СЕЙФЕ, это не действует: копия захватывает контейнер шифротекстом.'
    'uk:snap_present'       = 'Тіньових копій (VSS): {0}. Копія, створена, поки файл ще лежав поза сейфом, зберігає його ПОВНУ копію — ні shred, ні cipher /w туди не дістануться. Переглянути: `vssadmin list shadows`, видалити: `vssadmin delete shadows /for=C: /oldest` (і те, й інше — з консолі адміністратора). На те, що лежить У СЕЙФІ, це не діє: копія захоплює контейнер шифротекстом.'
    'en:snap_none'          = 'Volume Shadow Copies: none right now. System Protection creates them on its own, so a file left outside the vault can end up inside one later. (File History does not leave shadow copies behind — it keeps its own file copies, a separate channel.) Files created inside the vault are unaffected.'
    'ru:snap_none'          = 'Теневых копий (VSS) сейчас нет. «Защита системы» создаёт их сама, поэтому файл вне сейфа может попасть в копию позже. («История файлов» теневых копий не оставляет — она хранит собственные копии файлов, это отдельный канал.) На созданное внутри сейфа это не влияет.'
    'uk:snap_none'          = 'Тіньових копій (VSS) зараз немає. «Захист системи» створює їх сам, тож файл поза сейфом може потрапити в копію пізніше. («Історія файлів» тіньових копій не лишає — вона зберігає власні копії файлів, це окремий канал.) На створене всередині сейфа це не впливає.'
    'en:snap_unknown'       = 'Volume Shadow Copies: unknown — reading them needs an elevated prompt. Assume one may hold a copy of anything that was outside the vault.'
    'ru:snap_unknown'       = 'Теневые копии (VSS): неизвестно — чтобы их прочитать, нужна консоль администратора. Считай, что копия того, что лежало вне сейфа, может быть в одной из них.'
    'uk:snap_unknown'       = 'Тіньові копії (VSS): невідомо — щоб їх прочитати, потрібна консоль адміністратора. Вважай, що копія того, що лежало поза сейфом, може бути в одній із них.'
    'en:ssd_note'           = 'SSD: overwriting is not a guarantee. Real protection is BitLocker.'
    'ru:ssd_note'           = 'SSD: перезапись не гарантия. Реальная защита — BitLocker.'
    'uk:ssd_note'           = 'SSD: перезапис — не гарантія. Справжній захист — BitLocker.'

    'en:ssd_bl_off_note'    = 'And BitLocker is OFF — data may be recoverable.'
    'ru:ssd_bl_off_note'    = 'И BitLocker ВЫКЛЮЧЕН — данные могут быть восстановимы.'
    'uk:ssd_bl_off_note'    = 'І BitLocker ВИМКНЕНО — дані ще можна відновити.'

    'en:hdd_note'           = 'HDD: free-space overwrite attempted (best-effort). On SSD/COW filesystems this is NOT a guarantee — rely on BitLocker + vault.'
    'ru:hdd_note'           = 'HDD: перезапись свободного места выполнена (best-effort). На SSD/COW-ФС это НЕ гарантия — полагайтесь на BitLocker + vault.'
    'uk:hdd_note'           = 'HDD: перезапис вільного місця виконано (best-effort). На SSD/COW-ФС це НЕ гарантія — покладайся на BitLocker + vault.'

    'en:unknown_note'       = 'Disk type unknown: free-space overwrite is best-effort and NOT a guarantee (could be an SSD) — rely on BitLocker + vault.'
    'ru:unknown_note'       = 'Тип диска неизвестен: перезапись свободного места — best-effort и НЕ гарантия (может быть SSD) — полагайтесь на BitLocker + vault.'
    'uk:unknown_note'       = 'Тип диска невідомий: перезапис вільного місця — best-effort і НЕ гарантія (може бути SSD) — покладайся на BitLocker + vault.'

    'en:cipher_wipe_note'   = 'Best-effort: overwriting free space via cipher /w (this can be SLOW). Not a guarantee on SSD/COW filesystems.'
    'ru:cipher_wipe_note'   = 'Best-effort: перезапись свободного места через cipher /w (это может быть МЕДЛЕННО). Не гарантия на SSD/COW-ФС.'
    'uk:cipher_wipe_note'   = 'Best-effort: перезапис вільного місця через cipher /w (це може бути ПОВІЛЬНО). Не гарантія на SSD/COW-ФС.'

    'en:cipher_failed'      = 'cipher /w failed (exit {0}) — free space was NOT overwritten.'
    'ru:cipher_failed'      = 'cipher /w завершился с ошибкой (код {0}) — свободное место НЕ перезаписано.'
    'uk:cipher_failed'      = 'cipher /w завершився з помилкою (код {0}) — вільне місце НЕ перезаписано.'

    'en:shred_need_path'    = 'shred: provide a path.'
    'ru:shred_need_path'    = 'shred: укажи путь.'
    'uk:shred_need_path'    = 'shred: вкажи шлях.'

    'en:not_found'          = 'Not found: {0}'
    'ru:not_found'          = 'Не найдено: {0}'
    'uk:not_found'          = 'Не знайдено: {0}'

    'en:shred_confirm'      = 'Permanently delete {0}?'
    'ru:shred_confirm'      = 'Удалить безвозвратно {0}?'
    'uk:shred_confirm'      = 'Видалити безповоротно {0}?'

    'en:shred_protected'    = 'Refusing to shred a protected system path: {0}'
    'ru:shred_protected'    = 'Отказ: защищённый системный путь не удаляем: {0}'
    'uk:shred_protected'    = 'Відмова: захищений системний шлях не видаляємо: {0}'

    'en:shred_reparse'      = 'Refusing to shred a junction/symlink/reparse-point: {0} — pass the real target path instead.'
    'ru:shred_reparse'      = 'Отказ: {0} — junction/symlink/reparse-point; передай реальный путь к цели вместо ссылки.'
    'uk:shred_reparse'      = 'Відмова: {0} — junction/symlink/reparse-point; передай справжній шлях до цілі замість посилання.'

    'en:cancelled'          = 'Cancelled.'
    'ru:cancelled'          = 'Отменено.'
    'uk:cancelled'          = 'Скасовано.'

    'en:deleted'            = 'Deleted: {0}'
    'ru:deleted'            = 'Удалено: {0}'
    'uk:deleted'            = 'Видалено: {0}'

    'en:empty_no_dir'       = "No {0} folder (run 'securetrash setup')."
    'ru:empty_no_dir'       = "Нет папки {0} (запусти 'securetrash setup')."
    'uk:empty_no_dir'       = "Немає теки {0} (запусти 'securetrash setup')."

    'en:empty_already'      = 'Folder is already empty.'
    'ru:empty_already'      = 'Папка уже пуста.'
    'uk:empty_already'      = 'Тека вже порожня.'

    'en:empty_confirm'      = 'Empty {0} permanently?'
    'ru:empty_confirm'      = 'Опустошить {0} безвозвратно?'
    'uk:empty_confirm'      = 'Спорожнити {0} безповоротно?'

    'en:emptied'            = 'Folder emptied: {0}'
    'ru:emptied'            = 'Папка опустошена: {0}'
    'uk:emptied'            = 'Теку спорожнено: {0}'

    # Named so nobody mistakes it for their Windows account password. It is a NEW password,
    # invented here, and it is the only thing standing between the vault and whoever holds it.
    'en:vault_pass'         = 'Set a password for this vault (a new one - not your Windows password)'
    'ru:vault_pass'         = 'Придумай пароль для этого сейфа (новый, не пароль Windows)'
    'uk:vault_pass'         = 'Вигадай пароль для цього сейфа (новий, не пароль Windows)'
    'en:vault_pass_again'   = 'Repeat that vault password'
    'ru:vault_pass_again'   = 'Повтори пароль сейфа'
    'uk:vault_pass_again'   = 'Повтори пароль сейфа'
    'en:vault_pass_short'   = 'That password is {0} characters; {1} is where this stops warning. A forgotten password cannot be recovered, and the password is the whole attack surface (see THREAT-MODEL.md) - 5-6 diceware words beat any length rule. Your call.'
    'ru:vault_pass_short'   = 'В пароле {0} символов; предупреждать перестаём с {1}. Забытый пароль не восстановить, а сам пароль — это вся поверхность атаки (см. THREAT-MODEL.md); 5-6 слов diceware надёжнее любого правила о длине. Решать тебе.'
    'uk:vault_pass_short'   = 'У паролі {0} символів; попереджати перестаємо з {1}. Забутий пароль не відновити, а сам пароль — це вся поверхня атаки (див. THREAT-MODEL.md); 5-6 слів diceware надійніші за будь-яке правило про довжину. Вирішувати тобі.'
    'en:vault_pass_short_use' = 'Use this short password anyway?'
    'ru:vault_pass_short_use' = 'Всё равно использовать этот короткий пароль?'
    'uk:vault_pass_short_use'= 'Однаково використати цей короткий пароль?'
    'en:vault_pass_empty'   = 'Empty password - nothing was created. Run create again when you have one in mind.'
    'ru:vault_pass_empty'   = 'Пустой пароль — ничего не создано. Запусти create снова, когда придумаешь пароль.'
    'uk:vault_pass_empty'   = 'Порожній пароль — нічого не створено. Запусти create знову, коли вигадаєш пароль.'
    'en:vault_pass_mismatch' = 'The passwords do not match - let us take it from the top. A typo here would lock the vault forever: a password cannot be recovered.'
    'ru:vault_pass_mismatch' = 'Пароли не совпали — начнём сначала. Опечатка здесь заперла бы сейф навсегда: пароль не восстановить.'
    'uk:vault_pass_mismatch'= 'Паролі не збіглися — почнімо спочатку. Друкарська помилка тут замкнула б сейф назавжди: пароль не відновити.'

    'en:vault_exists'       = 'Container already exists: {0}'
    'ru:vault_exists'       = 'Контейнер уже существует: {0}'
    'uk:vault_exists'       = 'Контейнер уже існує: {0}'

    'en:vault_created'      = 'Container created: {0} (size {1}).'
    'ru:vault_created'      = 'Контейнер создан: {0} (размер {1}).'
    'uk:vault_created'      = 'Контейнер створено: {0} (розмір {1}).'

    'en:vault_create_next'  = 'The vault is closed - there is no disk yet. Open it: securetrash vault open'
    'ru:vault_create_next'  = 'Сейф закрыт - диска ещё нет. Чтобы он появился: securetrash vault open'
    'uk:vault_create_next'  = 'Сейф закритий - диска ще немає. Щоб він зʼявився: securetrash vault open'

    'en:vault_preventive'   = 'Vault protects only what is created/moved INSIDE it. Plaintext that already existed outside is not erased by this — for that you need BitLocker. While mounted, contents can still leak via Windows Search, swap/pagefile, VSS shadow copies or cloud sync.'
    'ru:vault_preventive'   = 'Vault защищает только то, что создано/перемещено ВНУТРЬ. Уже лежавший снаружи plaintext этим не стирается — для него нужен BitLocker. Пока контейнер смонтирован, содержимое может утечь через Windows Search, swap/pagefile, теневые копии VSS или облачную синхронизацию.'
    'uk:vault_preventive'   = 'Vault захищає лише те, що створено/переміщено ВСЕРЕДИНУ. Відкритий текст, що вже лежав зовні, цим не стирається — для нього потрібен BitLocker. Поки контейнер змонтовано, вміст може витекти через Windows Search, swap/pagefile, тіньові копії VSS або хмарну синхронізацію.'

    'en:vault_no_container_open' = "No container. Run 'securetrash vault create' first."
    'ru:vault_no_container_open' = "Нет контейнера. Сначала 'securetrash vault create'."
    'uk:vault_no_container_open'= "Немає контейнера. Спершу 'securetrash vault create'."

    'en:vault_mounted'      = 'Mounted: {0}'
    'ru:vault_mounted'      = 'Смонтировано: {0}'
    'uk:vault_mounted'      = 'Змонтовано: {0}'
    'en:vault_already_open' = 'Already open: {0}'
    'ru:vault_already_open' = 'Уже открыт: {0}'
    'uk:vault_already_open' = 'Уже відкритий: {0}'
    'en:vault_already_closed' = 'Already closed: {0}'
    'ru:vault_already_closed' = 'Уже закрыт: {0}'
    'uk:vault_already_closed'= 'Уже закритий: {0}'
    'en:vault_open_noletter' = 'Container is attached but has no drive letter — nothing can reach it, so that is not open either. Detaching it and opening properly.'
    'ru:vault_open_noletter' = 'Контейнер подключён, но буквы диска у него нет — добраться до него нечем, это тоже не «открыт». Отключаю и открываю по-настоящему.'
    'uk:vault_open_noletter'= 'Контейнер підключено, але літери диска в нього немає — дістатися до нього нічим, це теж не «відкритий». Відключаю й відкриваю по-справжньому.'
    'en:vault_open_locked'  = 'Container is attached at {0} but LOCKED — that is not open. Detaching it and opening properly.'
    'ru:vault_open_locked'  = 'Контейнер подключён ({0}), но ЗАБЛОКИРОВАН — это не «открыт». Отключаю и открываю по-настоящему.'
    'uk:vault_open_locked'  = 'Контейнер підключено ({0}), але ЗАБЛОКОВАНО — це не «відкритий». Відключаю й відкриваю по-справжньому.'

    'en:vault_detach_fail'  = 'Could not unmount (not open?).'
    'ru:vault_detach_fail'  = 'Не удалось размонтировать (не открыт?).'
    'uk:vault_detach_fail'  = 'Не вдалося розмонтувати (не відкритий?).'

    'en:vault_hook_failed'  = 'vault {0} hook failed (ignored)'
    'ru:vault_hook_failed'  = 'хук vault {0} завершился с ошибкой (игнорирую)'
    'uk:vault_hook_failed'  = 'хук vault {0} завершився з помилкою (ігнорую)'

    'en:vault_reveal_failed' = 'could not open the volume in Explorer (ignored)'
    'ru:vault_reveal_failed' = 'не удалось открыть том в Explorer (игнорирую)'
    'uk:vault_reveal_failed'= 'не вдалося відкрити том у Провіднику (ігнорую)'

    'en:vault_closed'       = 'Unmounted — data is encrypted at rest again. Note: copies that leaked while mounted (swap/pagefile, VSS, Search index, cloud sync) are NOT covered by this.'
    'ru:vault_closed'       = 'Размонтировано — данные снова зашифрованы на диске. Внимание: копии, утёкшие пока контейнер был смонтирован (swap/pagefile, VSS, индекс Search, облако), этим НЕ покрываются.'
    'uk:vault_closed'       = 'Розмонтовано — дані на диску знову зашифровані. Увага: копії, що витекли, поки контейнер був змонтований (swap/pagefile, VSS, індекс Search, хмара), на них це НЕ поширюється.'

    'en:vault_no_container' = 'No container: {0}'
    'ru:vault_no_container' = 'Нет контейнера: {0}'
    'uk:vault_no_container' = 'Немає контейнера: {0}'

    'en:vault_bad_container' = 'Not a valid vault container (expected an encrypted container file): {0}'
    'ru:vault_bad_container' = 'Невалидный контейнер (ожидается файл зашифрованного контейнера): {0}'
    'uk:vault_bad_container'= 'Невалідний контейнер (очікується файл зашифрованого контейнера): {0}'

    'en:vault_destroy_confirm' = 'DESTROY the container and everything inside ({0})?'
    'ru:vault_destroy_confirm' = 'УНИЧТОЖИТЬ контейнер и всё внутри ({0})?'
    'uk:vault_destroy_confirm'= 'ЗНИЩИТИ контейнер і все всередині ({0})?'

    'en:vault_destroyed'    = 'Container removed (crypto-shred). Recovery now depends on password strength and that no copies/backups/snapshots (VSS, File History, cloud) remain.'
    'ru:vault_destroyed'    = 'Контейнер удалён (crypto-shred). Восстановление теперь зависит от стойкости пароля и того, что не осталось копий/бэкапов/снимков (VSS, История файлов, облако).'
    'uk:vault_destroyed'    = 'Контейнер видалено (crypto-shred). Відновлення тепер залежить від стійкості пароля й того, чи не лишилося копій/бекапів/знімків (VSS, Історія файлів, хмара).'

    'en:vault_destroy_busy' = 'Vault is still MOUNTED (or its state could not be determined) and was not unmounted — refusing to delete while the volume may be decrypted and live. Close it first: ''securetrash vault close'', then destroy.'
    'ru:vault_destroy_busy' = 'Контейнер ещё СМОНТИРОВАН (или состояние определить не удалось) и не был размонтирован — не удаляю, пока том может быть расшифрован и активен. Сначала закрой: ''securetrash vault close'', потом destroy.'
    'uk:vault_destroy_busy' = 'Контейнер ще ЗМОНТОВАНО (або стан визначити не вдалося), і його не розмонтовано — не видаляю, поки том може бути розшифрованим і активним. Спершу закрий: ''securetrash vault close'', потім destroy.'

    'en:vault_unavailable'  = 'Vault unavailable — enable BitLocker or install VeraCrypt. No silent fake encryption.'
    'ru:vault_unavailable'  = 'Vault недоступен — включи BitLocker или поставь VeraCrypt. Никакого молчаливого "как будто зашифровали".'
    'uk:vault_unavailable'  = 'Vault недоступний — увімкни BitLocker або встанови VeraCrypt. Жодного тихого "ніби зашифрували".'

    'en:vault_status_open'  = 'Container is OPEN (mounted at {0}).'
    'ru:vault_status_open'  = 'Контейнер ОТКРЫТ (смонтирован: {0}).'
    'uk:vault_status_open'  = 'Контейнер ВІДКРИТИЙ (змонтовано: {0}).'

    'en:vault_status_closed' = 'Container exists but is CLOSED (not mounted): {0}'
    'ru:vault_status_closed' = 'Контейнер существует, но ЗАКРЫТ (не смонтирован): {0}'
    'uk:vault_status_closed'= 'Контейнер існує, але ЗАКРИТИЙ (не змонтовано): {0}'

    'en:vault_status_unknown' = 'Container exists, but its state could NOT be determined (Storage cmdlets unavailable or the image could not be read): {0}. Do not assume it is closed.'
    'ru:vault_status_unknown' = 'Контейнер есть, но состояние определить НЕ удалось (нет Storage-командлетов или образ не читается): {0}. Не считай его закрытым.'
    'uk:vault_status_unknown'= 'Контейнер є, але стан визначити НЕ вдалося (немає Storage-командлетів або образ не читається): {0}. Не вважай його закритим.'

    'en:vault_status_locked' = 'Container is attached at {0} but LOCKED — the password was not accepted, the contents are unreadable. Detach it: securetrash vault close.'
    'ru:vault_status_locked' = 'Контейнер подключён ({0}), но ЗАБЛОКИРОВАН — пароль принят не был, содержимое недоступно. Отключить: securetrash vault close.'
    'uk:vault_status_locked'= 'Контейнер підключено ({0}), але ЗАБЛОКОВАНО — пароль не прийнято, вміст недоступний. Відключити: securetrash vault close.'

    'en:vault_status_unencrypted' = 'Container is mounted at {0} but NOT encrypted (BitLocker protection is off) — do NOT put secrets in it. This is what a `vault create` that failed halfway leaves behind: destroy it and create it again.'
    'ru:vault_status_unencrypted' = 'Контейнер смонтирован ({0}), но НЕ зашифрован (защита BitLocker выключена) — не клади в него секреты. Так выглядит `vault create`, упавший на полпути: уничтожь контейнер и создай заново.'
    'uk:vault_status_unencrypted'= 'Контейнер змонтовано ({0}), але НЕ зашифровано (захист BitLocker вимкнено) — не клади в нього секрети. Так виглядає `vault create`, що впав на півдорозі: знищ контейнер і створи заново.'

    'en:vault_size_too_small' = 'Size {0} MB is below the BitLocker minimum (64 MB) — the container was NOT created. Pick a bigger size.'
    'ru:vault_size_too_small' = 'Размер {0} МБ меньше минимума BitLocker (64 МБ) — контейнер НЕ создан. Возьми размер больше.'
    'uk:vault_size_too_small'= 'Розмір {0} МБ менший за мінімум BitLocker (64 МБ) — контейнер НЕ створено. Вкажи більший розмір.'

    'en:vault_usage'        = 'vault: provide create|open|close|reset|destroy|status|destroy-old'
    'ru:vault_usage'        = 'vault: укажи create|open|close|reset|destroy|status|destroy-old'
    'uk:vault_usage'        = 'vault: вкажи create|open|close|reset|destroy|status|destroy-old'
    'en:vault_old_none'     = 'Nothing is set aside: {0} does not exist.'
    'ru:vault_old_none'     = 'Отставленного контейнера нет: {0} не существует.'
    'uk:vault_old_none'     = 'Відкладеного контейнера немає: {0} не існує.'
    'en:vault_old_confirm'  = 'DESTROY the set-aside container and everything inside ({0})?'
    'ru:vault_old_confirm'  = 'УНИЧТОЖИТЬ отставленный контейнер и всё внутри ({0})?'
    'uk:vault_old_confirm'  = 'ЗНИЩИТИ відкладений контейнер і все всередині ({0})?'
    'en:vault_old_destroyed' = 'Set-aside container removed (crypto-shred): {0}.'
    'ru:vault_old_destroyed' = 'Отставленный контейнер удалён (crypto-shred): {0}.'
    'uk:vault_old_destroyed'= 'Відкладений контейнер видалено (crypto-shred): {0}.'
    'en:vault_create_fail'  = 'Could not create the container ({0}).'
    'ru:vault_create_fail'  = 'Не удалось создать контейнер ({0}).'
    'uk:vault_create_fail'  = 'Не вдалося створити контейнер ({0}).'
    'en:vault_aside_exists' = 'A previous container is still set aside at {0} — an interrupted reset, or your own backup. It holds real data, so it will not be removed automatically. Move or delete it yourself, then run reset again.'
    'ru:vault_aside_exists' = 'Рядом лежит отставленный контейнер {0} — прерванный reset или твой бэкап. В нём реальные данные, автоматически он не удаляется. Убери или удали его сам, затем повтори reset.'
    'uk:vault_aside_exists' = 'Поруч лежить відкладений контейнер {0} — перерваний reset або твій бекап. У ньому справжні дані, автоматично він не видаляється. Прибери чи видали його сам, потім повтори reset.'
    'en:vault_aside_notice' = 'Note: {0} is on disk — a container set aside by an interrupted reset. Your older data is in there, not in the active vault. Destroy it for good: securetrash vault destroy-old.'
    'ru:vault_aside_notice' = 'Внимание: на диске лежит {0} — контейнер, отставленный прерванным reset. Прежние данные там, а не в активном сейфе. Уничтожить насовсем: securetrash vault destroy-old.'
    'uk:vault_aside_notice' = 'Увага: на диску лежить {0} — контейнер, відкладений перерваним reset. Попередні дані там, а не в активному сейфі. Знищити назовсім: securetrash vault destroy-old.'
    'en:vault_reset_rolled_back' = 'Reset rolled back: the previous vault is back in place ({0}). Nothing was destroyed.'
    'ru:vault_reset_rolled_back' = 'Reset откачен: прежний сейф вернулся на место ({0}). Ничего не уничтожено.'
    'uk:vault_reset_rolled_back'= 'Reset відкочено: попередній сейф повернувся на місце ({0}). Нічого не знищено.'
    'en:vault_restore_fail' = 'Could not move the vault back. Your data is NOT lost — it is at {0}. Move it to {1} manually.'
    'ru:vault_restore_fail' = 'Не удалось вернуть сейф на место. Данные НЕ потеряны — они в {0}. Перенеси их в {1} вручную.'
    'uk:vault_restore_fail' = 'Не вдалося повернути сейф на місце. Дані НЕ втрачено — вони в {0}. Перенеси їх у {1} вручну.'
    'en:vault_aside_busy'  = 'The old container at {0} appears to be MOUNTED — refusing to crypto-shred a live decrypted volume. Eject it, then delete it yourself. The new vault is already in place.'
    'ru:vault_aside_busy'  = 'Старый контейнер {0} выглядит СМОНТИРОВАННЫМ — не уничтожаю живой расшифрованный том. Извлеки его и удали сам. Новый сейф уже на месте.'
    'uk:vault_aside_busy'   = 'Старий контейнер {0}, схоже, ЗМОНТОВАНИЙ — не знищую живий розшифрований том. Відʼєднай його й видали сам. Новий сейф уже на місці.'
    'en:vault_aside_left'   = 'The new vault was created, but the old container could NOT be removed: {0} is still on disk and is still decryptable with the old password. Delete it yourself — until then the crypto-shred promise does not hold.'
    'ru:vault_aside_left'   = 'Новый сейф создан, но старый контейнер удалить НЕ удалось: {0} остался на диске и по-прежнему расшифровывается старым паролем. Удали его сам — до этого обещание crypto-shred не выполнено.'
    'uk:vault_aside_left'   = 'Новий сейф створено, але старий контейнер видалити НЕ вдалося: {0} лишився на диску й досі розшифровується старим паролем. Видали його сам — доти обіцянку crypto-shred не виконано.'
    'en:vault_reset_confirm' = 'RESET the vault — destroy {0} and EVERYTHING inside, then create a fresh empty one?'
    'ru:vault_reset_confirm' = 'СБРОСИТЬ сейф — уничтожить {0} и ВСЁ внутри, затем создать новый пустой?'
    'uk:vault_reset_confirm'= 'СКИНУТИ сейф — знищити {0} і ВСЕ всередині, потім створити новий порожній?'
    'en:vault_reset_done'   = 'Vault reset — old container crypto-shredded, fresh empty vault created. It is closed: open it with the NEW password. (Old contents are unrecoverable only if your password was strong and no copies/backups/snapshots (VSS, File History, cloud) remain.)'
    'ru:vault_reset_done'   = 'Сейф сброшен — старый контейнер crypto-shred, создан новый пустой. Он закрыт: открывай НОВЫМ паролем. (Старое невосстановимо только если пароль был стойким и не осталось копий/бэкапов/снимков (VSS, История файлов, облако).)'
    'uk:vault_reset_done'   = 'Сейф скинуто — старий контейнер crypto-shred, створено новий порожній. Він закритий: відкривай НОВИМ паролем. (Старе невідновне, лише якщо пароль був стійким і не лишилося копій/бекапів/знімків (VSS, Історія файлів, хмара).)'

    # VeraCrypt: automated creation/mounting is disabled in BETA (the password leaks via argv).
    'en:vault_vc_manual'    = 'VeraCrypt detected, but automated VeraCrypt vault is NOT supported in this BETA: passing the password on the command line would leak it (visible via ps/WMI/ETW). Create and mount the container with the VeraCrypt GUI instead, then move secrets into the mounted drive.'
    'ru:vault_vc_manual'    = 'VeraCrypt найден, но автоматический VeraCrypt-vault в этой BETA НЕ поддерживается: передача пароля в командной строке привела бы к его утечке (виден через ps/WMI/ETW). Создайте и смонтируйте контейнер через GUI VeraCrypt, затем перенесите секреты на смонтированный диск.'
    'uk:vault_vc_manual'    = 'VeraCrypt знайдено, але автоматичний VeraCrypt-vault у цій BETA НЕ підтримується: передача пароля в командному рядку призвела б до його витоку (видно через ps/WMI/ETW). Створи й змонтуй контейнер через GUI VeraCrypt, потім перенеси секрети на змонтований диск.'

    # "BitLocker password" read as the system BitLocker or the Windows account password - a
    # live user asked which one it wanted. It is the vault's own password, set at vault create;
    # BitLocker is merely the machinery underneath, and saying so helps nobody at this prompt.
    'en:vault_unlock_prompt' = 'Vault password (the one you set when this vault was created - not your Windows password)'
    'ru:vault_unlock_prompt' = 'Пароль сейфа (тот, что задавался при создании этого сейфа, — не пароль Windows)'
    'uk:vault_unlock_prompt'= 'Пароль сейфа (той, що задавали під час створення цього сейфа, — не пароль Windows)'

    'en:vault_unlock_fail'  = 'BitLocker unlock FAILED — the volume is still locked, contents are not accessible.'
    'ru:vault_unlock_fail'  = 'Разблокировка BitLocker НЕ удалась — том всё ещё заблокирован, содержимое недоступно.'
    'uk:vault_unlock_fail'  = 'Розблокувати BitLocker НЕ вдалося — том досі заблокований, вміст недоступний.'

    'en:diskpart_failed'    = 'diskpart failed (exit {0}).'
    'ru:diskpart_failed'    = 'diskpart завершился с ошибкой (код {0}).'
    'uk:diskpart_failed'    = 'diskpart завершився з помилкою (код {0}).'

    'en:vault_attach_fail'  = 'Could not attach the vault container: {0}'
    'ru:vault_attach_fail'  = 'Не удалось подключить контейнер сейфа: {0}'
    'uk:vault_attach_fail'  = 'Не вдалося підключити контейнер сейфа: {0}'
    'en:vault_residue'      = 'The vault volume is still attached ({0}) and could not be detached. It was locked first; run "securetrash vault close" or restart Windows to detach it.'
    'ru:vault_residue'      = 'Том сейфа всё ещё подключён ({0}) и отключить его не удалось. Сначала он был заперт; выполни «securetrash vault close» или перезагрузи Windows, чтобы его отключить.'
    'uk:vault_residue'      = 'Том сейфа досі підключено ({0}), і відключити його не вдалося. Спершу його замкнуто; виконай «securetrash vault close» або перезавантаж Windows, щоб його відключити.'
    'en:vault_layout'       = 'the container holds {0} data partitions, exactly one was expected'
    'ru:vault_layout'       = 'в контейнере разделов с данными: {0}, ожидался ровно один'
    'uk:vault_layout'       = 'у контейнері розділів із даними: {0}, очікувався рівно один'

    'en:bad_size'           = 'Invalid size (must be a positive integer, MB): {0}'
    'ru:bad_size'           = 'Некорректный размер (нужно целое положительное число, МБ): {0}'
    'uk:bad_size'           = 'Некоректний розмір (потрібне ціле додатне число, МБ): {0}'

    'en:bad_letter'         = 'Invalid drive letter (must be A-Z): {0}'
    'ru:bad_letter'         = 'Некорректная буква диска (нужна A-Z): {0}'
    'uk:bad_letter'         = 'Некоректна літера диска (потрібна A-Z): {0}'

    'en:bad_path'           = 'Unsafe container path (contains quotes or newlines): {0}'
    'ru:bad_path'           = 'Небезопасный путь контейнера (содержит кавычки или переводы строк): {0}'
    'uk:bad_path'           = 'Небезпечний шлях контейнера (містить лапки або переведення рядка): {0}'

    'en:no_free_letter'     = 'No free drive letter available (D..Z all in use).'
    'ru:no_free_letter'     = 'Нет свободной буквы диска (D..Z все заняты).'
    'uk:no_free_letter'     = 'Немає вільної літери диска (D..Z усі зайняті).'

    'en:need_admin'         = 'vault {0} needs an elevated console: it works through diskpart and BitLocker, and Windows hands those to administrators only. NOTHING was changed. Open "PowerShell 7" with a right-click -> "Run as administrator", then run the command again.'
    'ru:need_admin'         = 'vault {0} требует консоли администратора: команда работает через diskpart и BitLocker, а их Windows отдаёт только администратору. НИЧЕГО не изменено. Открой «PowerShell 7» правой кнопкой → «Запуск от имени администратора» и повтори команду.'
    'uk:need_admin'         = 'vault {0} потребує консолі адміністратора: команда працює через diskpart і BitLocker, а їх Windows дає лише адміністраторові. НІЧОГО не змінено. Відкрий «PowerShell 7» правою кнопкою → «Запустити від імені адміністратора» й повтори команду.'

    'en:elev_ask'           = 'vault {0} needs administrator rights - Windows will ask now. Confirm, and the command runs in its own window; type the vault password there.'
    'ru:elev_ask'           = 'vault {0} требует прав администратора — Windows сейчас спросит. Подтверди, и команда выполнится в отдельном окне; пароль сейфа вводи там.'
    'uk:elev_ask'           = 'vault {0} потребує прав адміністратора — Windows зараз спитає. Підтверди, і команда виконається в окремому вікні; пароль сейфа вводь там.'
    'en:elev_declined'      = 'The rights prompt was declined - NOTHING was changed.'
    'ru:elev_declined'      = 'Запрос прав отклонён — НИЧЕГО не изменено.'
    'uk:elev_declined'      = 'Запит прав відхилено — НІЧОГО не змінено.'
    'en:elev_close'         = 'Press Enter to close this window'
    'ru:elev_close'         = 'Нажми Enter, чтобы закрыть это окно'
    'uk:elev_close'         = 'Натисни Enter, щоб закрити це вікно'

    'en:vault_status_need_admin' = 'Container exists, but its state cannot be READ without an elevated console (Get-DiskImage is administrator-only): {0}. Do NOT assume it is closed — re-run from an administrator PowerShell for a verdict.'
    'ru:vault_status_need_admin' = 'Контейнер есть, но состояние НЕ прочитать без консоли администратора (Get-DiskImage доступен только ему): {0}. НЕ считай его закрытым — для вердикта повтори из PowerShell от имени администратора.'
    'uk:vault_status_need_admin'= 'Контейнер є, але стан НЕ прочитати без консолі адміністратора (Get-DiskImage доступний лише в ній): {0}. НЕ вважай його закритим — для вердикту повтори з PowerShell від імені адміністратора.'

    'en:check_admin_needed' = 'This console has NO administrator rights: vault create/open/close/destroy/reset will ask Windows for them (diskpart and BitLocker are administrator-only) and run in a separate elevated window - decline the prompt and nothing happens. panic cannot lock the vault from here at all. Start PowerShell as administrator to keep everything in this window.'
    'ru:check_admin_needed' = 'Эта консоль БЕЗ прав администратора: vault create/open/close/destroy/reset попросят их у Windows (diskpart и BitLocker доступны только администратору) и выполнятся в отдельном окне с правами — откажешь в запросе, не произойдёт ничего. panic отсюда сейф не запрёт вовсе. Чтобы всё шло в этом окне, запусти PowerShell от имени администратора.'
    'uk:check_admin_needed' = 'Ця консоль БЕЗ прав адміністратора: vault create/open/close/destroy/reset попросять їх у Windows (diskpart і BitLocker доступні лише адміністраторові) і виконаються в окремому вікні з правами — відхилиш запит — не станеться нічого. panic звідси сейф не замкне взагалі. Щоб усе йшло в цьому вікні, запусти PowerShell від імені адміністратора.'
    'en:check_admin_ok'     = 'Administrator rights: present — the vault commands are available.'
    'ru:check_admin_ok'     = 'Права администратора: есть — команды vault доступны.'
    'uk:check_admin_ok'     = 'Права адміністратора: є — команди vault доступні.'

    'en:mft_resident'       = 'A file under roughly 700 bytes — which is what a seed phrase or a key IS — has no data blocks of its own on NTFS: its contents live inside the MFT record. Deleting it frees the record but leaves those bytes there, and cipher /w overwrites free CLUSTERS, never the MFT. No userland tool can reach into it. This is another reason the real answer is to create the secret inside the vault, where the MFT of the outer disk only ever sees ciphertext.'
    'ru:mft_resident'       = 'Файл примерно до 700 байт — а seed-фраза или ключ именно такие — на NTFS не имеет собственных блоков данных: содержимое лежит внутри записи MFT. Удаление освобождает запись, но эти байты остаются в ней, а cipher /w перезаписывает свободные КЛАСТЕРЫ и до MFT не добирается. Ни один userland-инструмент туда не дотянется. Это ещё одна причина создавать секрет сразу внутри сейфа: MFT внешнего диска видит только шифротекст.'
    'uk:mft_resident'       = 'Файл приблизно до 700 байтів — а seed-фраза чи ключ саме такі — на NTFS не має власних блоків даних: вміст лежить усередині запису MFT. Видалення звільняє запис, але ці байти лишаються в ньому, а cipher /w перезаписує вільні КЛАСТЕРИ й до MFT не дістається. Жоден userland-інструмент туди не дотягнеться. Це ще одна причина створювати секрет одразу всередині сейфа: MFT зовнішнього диска бачить лише шифротекст.'

    'en:unknown_cmd'        = 'Unknown command: {0}'
    'ru:unknown_cmd'        = 'Неизвестная команда: {0}'
    'uk:unknown_cmd'        = 'Невідома команда: {0}'
}

# T — localized string by key. Dynamics via -f with positional arguments.
# Fallback: if the key is not in the table, return the key itself.
function T {
    param(
        [Parameter(Mandatory = $true)][string]$Key,
        [Parameter(ValueFromRemainingArguments = $true)][object[]]$FmtArgs
    )
    $full = "$script:ST_LOCALE`:$Key"
    if ($script:Messages.ContainsKey($full)) {
        $tmpl = $script:Messages[$full]
        if ($FmtArgs -and $FmtArgs.Count -gt 0) { return ($tmpl -f $FmtArgs) }
        return $tmpl
    }
    return $Key
}

# --- output helpers ---
# info → stdout, warn/err → stderr. Same as the bash version (info to stdout, warn/err to &2)
# and the other four ps1 ports. Write-Host won't do here: it writes to the host, so
# `securetrash check > file` and output parsing by the launcher (windows/paranoid.ps1) got nothing.
function Write-StInfo { param([string]$Msg) Write-Output "[ok] $Msg" }
function Write-StWarn { param([string]$Msg) [Console]::Error.WriteLine("[!] $Msg") }
function Write-StErr  { param([string]$Msg) [Console]::Error.WriteLine("[x] $Msg") }

# Finish a command with an exit code. Inside commands we do NOT call exit directly
# (that would kill the Pester runner) — we throw StExit, the dispatcher catches it and exits.
class StExit : System.Exception {
    [int]$Code
    StExit([int]$code) : base("StExit:$code") { $this.Code = $code }
}
function Stop-StCommand {
    param([int]$Code = 1)
    throw [StExit]::new($Code)
}

# The --yes flag (set in Invoke-Main). Confirmation is required by default.
$script:ST_ASSUME_YES_FLAG = $false

# Ask for confirmation. Bypassed by the --yes flag (script scope) or ST_ASSUME_YES=1 (tests).
function Confirm-StAction {
    param([string]$Prompt)
    if ($script:ST_ASSUME_YES_FLAG) { return $true }
    if ($env:ST_ASSUME_YES -eq '1') { return $true }
    $ans = Read-Host "$Prompt $(T 'confirm_suffix')"
    return ($ans -eq 'yes')
}

# --- platform detection (each function wraps an external call for Mock) ---

# Disk kind — tri-state: 'ssd' | 'hdd' | 'unknown' (wrapper for Mock). Honesty over
# guessing (mirror of macOS _disk_kind): an unknown MediaType is NOT treated as HDD — otherwise
# on an SSD with an undeterminable type we would reassure the user "HDD, overwriting helps".
# 'unknown' is read as the worst case (may be an SSD → overwriting is not a guarantee).
function Get-StDiskKind {
    try {
        $disks = Get-PhysicalDisk -ErrorAction Stop
        if (-not $disks) { return 'unknown' }
        $kinds = @($disks | ForEach-Object { $_.MediaType })
        if ($kinds -contains 'SSD') { return 'ssd' }
        if ($kinds -contains 'HDD') { return 'hdd' }
        return 'unknown'   # MediaType empty/Unspecified → honestly unknown
    } catch {
        return 'unknown'
    }
}

# Explorer's answer to "is this volume BitLocker-protected": no rights needed and a millisecond.
# Get-BitLockerVolume, unelevated, waits about five seconds on the WMI provider and then refuses,
# so `check` - the tray's Status item, an unelevated window - paid that wait to print "unknown,
# re-run as administrator" (live VM, s48). System.Volume.BitLockerProtection: 1 = on, 2 = off,
# 3/4 = encrypting/decrypting, 5 = suspended, 6 = on and locked; empty = no BitLocker here.
# Wrapper for Mock.
function Get-StBitLockerProtection {
    param([string]$MountPoint)
    try { return (New-Object -ComObject Shell.Application).NameSpace($MountPoint).Self.ExtendedProperty('System.Volume.BitLockerProtection') }
    catch { return $null }
}

# Is BitLocker on for the system drive? Same verdict as the tri-state below, as a boolean:
# anything but a confirmed 'on' is $false (Home, no rights, suspended).
function Get-StBitLockerOn {
    return ((Get-StBitLockerState) -eq 'on')
}

# Tri-state BitLocker: on / off / unknown. Distinguishes "off" from "could not determine"
# (cmdlet absent on Windows Home / status neither On nor Off), so that `check` does not print
# a false "OFF" when the status is actually unknown. Mirror of macOS `_fv_state` (F5, v0.4.12).
function Get-StBitLockerState {
    $p = Get-StBitLockerProtection -MountPoint $env:SystemDrive
    if ($p -in @(1, 6)) { return 'on' }
    if ($p -eq 2) { return 'off' }
    # Encrypting, decrypting, suspended: in between, and the cmdlet may still say "On" for it -
    # so 'unknown' here. Only a missing answer (Home, no property) falls through to the cmdlet.
    if ($null -ne $p -and "$p" -ne '') { return 'unknown' }
    try {
        $v = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction Stop
        if ($v.ProtectionStatus -eq 'On')  { return 'on' }
        if ($v.ProtectionStatus -eq 'Off') { return 'off' }
        return 'unknown'
    } catch {
        return 'unknown'
    }
}

# Can this machine put BitLocker on a new volume (the native VHDX vault path)?
# Home is a flat no: it may ship manage-bde and the BitLocker module (Device Encryption
# uses them) but cannot encrypt a new volume, so the edition is checked before the cmdlet.
# Elsewhere the presence of Enable-BitLocker = the machine has BitLocker management.
function Get-StBitLockerCapable {
    if ((Get-StWindowsEdition) -like 'Core*') { return $false }
    try {
        $cmd = Get-Command Enable-BitLocker -ErrorAction Stop
        return ($null -ne $cmd)
    } catch {
        return $false
    }
}

# Windows edition id from the registry (Home = Core / CoreN / CoreSingleLanguage /
# CoreCountrySpecific; Pro = Professional). Wrapper for Mock; empty string when unreadable.
function Get-StWindowsEdition {
    try {
        $key = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' `
            -Name EditionID -ErrorAction Stop
        return [string]$key.EditionID
    } catch {
        return ''
    }
}

# WHY the vault has no BitLocker: 'home' (the edition cannot encrypt a new volume)
# or 'absent' (they are gone for some other reason - feature not installed, module removed,
# policy). The distinction is the difference between "buy a different Windows" and "fix this
# machine", and the user cannot guess it from a cmdlet that simply is not there. Never called
# when Get-StBitLockerCapable is true.
function Get-StBitLockerAbsentReason {
    if ((Get-StWindowsEdition) -like 'Core*') { return 'home' }
    return 'absent'
}

# Path to VeraCrypt: on PATH or in the standard Program Files.
function Get-StVeraCryptPath {
    try {
        $cmd = Get-Command VeraCrypt -ErrorAction SilentlyContinue
        if ($cmd) { return $cmd.Source }
    } catch { }
    # On Windows ProgramFiles is always set; guard against null (cross-platform run).
    if ($env:ProgramFiles) {
        $std = Join-Path $env:ProgramFiles 'VeraCrypt\VeraCrypt.exe'
        if (Test-Path $std) { return $std }
    }
    return $null
}

# --- input validation (#3: protection against diskpart injection) ---

# Validate the size: digits only (MB for diskpart), zero is forbidden — `reset 0` would pass
# validation, destroy the vault and fail on recreate (Codex review AUDIT_2026-08-03 P0-1).
function Assert-StValidSize {
    param([string]$Size)
    if ($Size -notmatch '^\d+[bkmgtBKMGT]?$' -or (Convert-StSizeToMb -Size $Size) -le 0) {
        Write-StErr (T 'bad_size' $Size); Stop-StCommand
    }
}

# Size in MB for diskpart. bash accepts hdiutil suffixes (`1g`, `500m`), and a user
# coming from the macOS version or from the GUIDE writes those — ps1 used to just reject them.
# A bare number is read as MB (the historical ps1 format, and what diskpart expects).
# A fractional result is rounded UP: `vault create 1500k` must yield a container, not 1 MB.
function Convert-StSizeToMb {
    param([string]$Size)
    if ($Size -notmatch '^(\d+)([bkmgtBKMGT]?)$') { return 0 }
    # The regex lets through any number of digits. Without this cutoff `vault create 999...9t`
    # would crash the [int64] cast with a raw OverflowException past Write-StErr/Stop-StCommand.
    # 0 = "invalid size" → Assert-StValidSize handles it with the regular error.
    if ($Matches[1].Length -gt 15) { return 0 }
    $n = [double]$Matches[1]
    $mb = switch ($Matches[2].ToLower()) {
        'b' { $n / 1MB }
        'k' { $n / 1KB }
        'g' { $n * 1KB }
        't' { $n * 1MB }
        default { $n }        # '' and 'm' are already megabytes
    }
    return [int64][Math]::Ceiling($mb)
}

# Validate the drive letter: exactly one A-Z.
function Assert-StValidDriveLetter {
    param([string]$DriveLetter)
    if ($DriveLetter -notmatch '^[A-Za-z]$') { Write-StErr (T 'bad_letter' $DriveLetter); Stop-StCommand }
}

# Validate the container path: no CR/LF or double quotes (they break the diskpart script).
function Assert-StValidVaultPath {
    param([string]$Path)
    if ($Path -match '["\r\n]') { Write-StErr (T 'bad_path' $Path); Stop-StCommand }
}

# Pick a FREE drive letter D..Z (the first one not taken by the FileSystem provider).
function Get-StFreeDriveLetter {
    $used = @(Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue |
              ForEach-Object { $_.Name.ToUpperInvariant() })
    foreach ($c in [char[]]([char]'D'..[char]'Z')) {
        if ($used -notcontains "$c") { return "$c" }
    }
    Write-StErr (T 'no_free_letter'); Stop-StCommand
}

# --- vault external-call wrappers (for Mock in Pester) ---
# TODO: long-term, replace diskpart with the native cmdlets New-VHD / Mount-DiskImage
#       (they need no text-script generation and are more injection-resistant).

# Create a BitLocker-protected VHDX. Wrapper over diskpart + Enable-BitLocker.
# $Size/$DriveLetter/$Path must be validated by the caller (#3).
function New-StBitLockerVault {
    param(
        [string]$Path,
        [string]$Size,
        [System.Security.SecureString]$Password,
        [string]$DriveLetter = 'V'
    )
    # diskpart script: create vdisk, attach, partition, format NTFS, assign.
    $script = @"
create vdisk file="$Path" maximum=$Size type=expandable
select vdisk file="$Path"
attach vdisk
create partition primary
format fs=ntfs quick label=SecretVault
assign letter=$DriveLetter
"@
    Invoke-StDiskpart -Script $script
    # -UsedSpaceOnly on a volume formatted seconds ago: there is no pre-existing plaintext to
    # leave behind, and full-volume encryption of a large container would otherwise run for
    # minutes in the background — with the vault sitting unlocked all that time. Everything
    # written later is encrypted as it lands.
    Enable-BitLocker -MountPoint "$($DriveLetter):" -PasswordProtector -Password $Password `
        -EncryptionMethod Aes256 -UsedSpaceOnly -ErrorAction Stop | Out-Null
}

# Run diskpart with a script (wrapper for Mock). We check the exit code (#3).
function Invoke-StDiskpart {
    param([string]$Script)
    $tmp = [System.IO.Path]::GetTempFileName()
    try {
        Set-Content -Path $tmp -Value $Script -Encoding ASCII
        & diskpart /s $tmp | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-StErr (T 'diskpart_failed' $LASTEXITCODE); Stop-StCommand }
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

# Best-effort free-space overwrite on the target's drive root (#1a).
# cipher /w gives NO guarantees on SSD/COW; just a call wrapper + Mock.
function Invoke-StCipherWipe { param([string]$DriveRoot) & cipher /w:$DriveRoot | Out-Null }

# Attach the vault WITHOUT a drive letter and return its volume path (\\?\Volume{...}\).
# `diskpart attach vdisk` let Windows hand the still-locked volume the letter it remembered, at
# once: Explorer then opened a volume it could not read ("Location is not available - Access is
# denied"), BitLocker put its own "Unlock drive E:" toast next to our password prompt, and our
# `assign letter=` raced that automatic letter - "[x] diskpart failed" in red on an open that
# then went through on the retry (live VM, s48). Now the volume has no letter until it is
# unlocked, and Unlock-BitLocker takes the volume path. Wrapper for Mock.
# The one data partition of the container. Ours is MBR with a single IFS (0x07) partition, as
# diskpart makes it; GPT's is 'Basic'. EFI, MSR, recovery - never a candidate, and more than one
# data partition is not a container we made: refuse rather than unlock whichever came first.
function Select-StVaultPartition {
    param([object[]]$Partitions)
    $data = @($Partitions | Where-Object { $_ -and $_.Type -in @('IFS', 'Basic') })
    if ($data.Count -ne 1) { throw (T 'vault_layout' $data.Count) }
    return $data[0]
}
function Get-StVaultPartition {
    param([string]$Path)
    Select-StVaultPartition -Partitions @(Get-DiskImage -ImagePath $Path -ErrorAction Stop |
        Get-Disk -ErrorAction Stop | Get-Partition -ErrorAction Stop)
}
function Mount-StVaultNoLetter {
    param([string]$Path)
    Mount-DiskImage -ImagePath $Path -StorageType VHDX -NoDriveLetter -ErrorAction Stop | Out-Null
    $vol = Get-StVaultPartition -Path $Path | Get-Volume -ErrorAction Stop
    if (-not $vol -or -not $vol.Path) { throw 'the vault volume did not appear after attach' }
    return $vol.Path
}
# Give the unlocked volume a drive letter. Windows picks a free one and assigns it in the same
# step, so nothing can take it between the choice and the assignment - the race the old
# "pick a letter, then diskpart assign" had by construction. Returns the letter. Wrapper for Mock.
function Add-StVaultDriveLetter {
    param([string]$Path)
    $part = Get-StVaultPartition -Path $Path
    if ([string]$part.DriveLetter -notmatch '^[A-Za-z]$') {
        $part | Add-PartitionAccessPath -AssignDriveLetter -ErrorAction Stop
        $part = Get-StVaultPartition -Path $Path
    }
    if ([string]$part.DriveLetter -notmatch '^[A-Za-z]$') { throw 'no drive letter was assigned' }
    return ([string]$part.DriveLetter).ToUpperInvariant()
}

# Lock a BitLocker volume by letter or volume path, closing open handles. Wrapper for Mock.
function Lock-StBitLockerVault {
    param([string]$MountPoint)
    Lock-BitLocker -MountPoint $MountPoint -ForceDismount -ErrorAction Stop | Out-Null
}

# Unlock a BitLocker volume and check the status (#9). Wrapper for Mock.
# -MountPoint: a drive letter or a volume path; open passes the volume path (no letter yet).
function Unlock-StBitLockerVault {
    param([string]$MountPoint, [System.Security.SecureString]$Password)
    Unlock-BitLocker -MountPoint $MountPoint -Password $Password -ErrorAction Stop | Out-Null
    $v = Get-BitLockerVolume -MountPoint $MountPoint -ErrorAction Stop
    return ($v.LockStatus -eq 'Unlocked')
}

# State of the BitLocker/vhdx container — tri-state (wrapper for Mock). Prints one of:
#   'mounted'   — vhdx attached (the volume may be decrypted and live);
#   'unmounted' — vhdx definitely NOT attached;
#   'unknown'   — could not determine (no Get-DiskImage / error / non-Windows run).
# Critical for destroy: on 'unknown' we must not delete blindly (fail-closed) — otherwise
# uncertainty would be read as "not mounted" and we would wipe a live volume.
function Get-StVaultState {
    param([string]$Path)
    try {
        $img = Get-DiskImage -ImagePath $Path -ErrorAction Stop
        if ($null -eq $img) { return 'unknown' }
        if ($img.Attached) { return 'mounted' } else { return 'unmounted' }
    } catch {
        return 'unknown'
    }
}

# Current root of the mounted VHDX (e.g. 'D:\'); $null if it could not be determined
# (no Storage module / no letter). Wrapper for Mock.
function Get-StMountedVaultRoot {
    param([string]$Path)
    try {
        $part = Get-DiskImage -ImagePath $Path -ErrorAction Stop | Get-Disk -ErrorAction Stop |
                Get-Partition -ErrorAction Stop | Where-Object DriveLetter | Select-Object -First 1
        if ($part -and $part.DriveLetter) { return "$($part.DriveLetter):\" }
    } catch { }
    return $null
}

# Volume path of an attached container ('\\?\Volume{...}\'); $null if it could not be
# determined. A container attached with -NoDriveLetter (a failed open, a panic between attach
# and letter) has no letter to probe by, and the volume path is the mount point BitLocker
# itself accepts. Wrapper for Mock.
function Get-StVaultVolumePath {
    param([string]$Path)
    try {
        $vol = Get-StVaultPartition -Path $Path | Get-Volume -ErrorAction Stop
        if ($vol -and $vol.Path) { return $vol.Path }
    } catch { }
    return $null
}

# BitLocker protection of an ALREADY attached vault volume: 'protected' (unlocked and
# encrypted), 'locked' (attached, password not accepted), 'unencrypted' (attached, no
# protection — what a half-failed create leaves behind), or 'unknown'. Attached is neither
# readable nor encrypted, so `status` must not read "mounted" as "open". Wrapper for Mock.
function Get-StVaultProtection {
    param([string]$MountRoot)
    if (-not $MountRoot) { return 'unknown' }
    try {
        # A letter root goes in as 'E:', a volume path keeps its trailing backslash —
        # '\\?\Volume{...}' without it is not a mount point BitLocker accepts.
        $mp = if ($MountRoot -match '^[A-Za-z]:\\?$') { $MountRoot.TrimEnd('\') } else { $MountRoot }
        $v = Get-BitLockerVolume -MountPoint $mp -ErrorAction Stop
        if ($v.LockStatus -eq 'Locked')   { return 'locked' }
        if ($v.ProtectionStatus -eq 'On') { return 'protected' }
        # Protection off is NOT the same as plaintext: a suspended volume (and one still being
        # encrypted or decrypted) reads Off while the data is ciphertext. Only 'FullyDecrypted'
        # earns the plaintext verdict — 'unencrypted' tells the person to destroy the container
        # and create it again, and saying that over real data is the worst answer here.
        if ($v.VolumeStatus -and $v.VolumeStatus -ne 'FullyDecrypted') { return 'protected' }
        return 'unencrypted'
    } catch {
        # No BitLocker cmdlets, or a VeraCrypt/foreign volume: unknown, never a verdict.
        return 'unknown'
    }
}

# Unmount/detach the container (wrapper for Mock).
function Dismount-StVault {
    param([string]$Path)
    $script = @"
select vdisk file="$Path"
detach vdisk
"@
    Invoke-StDiskpart -Script $script
}

# Delete the container file = crypto-shred (wrapper for Mock).
function Remove-StVaultContainer {
    param([string]$Path)
    Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
}

# --- "set the old container aside" (reset without a data-loss window) ---
# reset must survive a create failure: the old vault moves to <vault>.old, the new one
# is created in the regular place, and only after success is the old one crypto-shredded.
# Mirror of bash (_vault_aside_path / mv). Wrappers — so Pester can mock them.
# IMPORTANT: .old is inserted BEFORE the extension, not appended. Get-DiskImage accepts
# only .vhd/.vhdx/.iso — with the name `SecureVault.vhdx.old` any state check
# would answer with an error, an eternal 'unknown' and a fail-closed refusal, i.e. there
# would be nothing to check or delete the set-aside container with.
function Get-StAsidePath {
    param([string]$VaultPath)
    $ext = [System.IO.Path]::GetExtension($VaultPath)
    if ([string]::IsNullOrEmpty($ext)) { return "$VaultPath.old" }
    $base = $VaultPath.Substring(0, $VaultPath.Length - $ext.Length)
    return "$base.old$ext"
}

# Is there a set-aside container. Deliberately via .NET, not Test-Path: the check runs
# on EVERY vault command, and Test-Path is mocked in tests with narrow -ParameterFilter —
# an extra call would break unrelated tests ("no mock matched the call").
function Test-StAsidePresent {
    param([string]$VaultPath)
    $p = Get-StAsidePath $VaultPath
    return ([System.IO.File]::Exists($p) -or [System.IO.Directory]::Exists($p))
}

function Move-StVaultAside {
    param([string]$VaultPath)
    $aside = Get-StAsidePath $VaultPath
    # An existing .old is the user's DATA, deleting it here is forbidden. The caller
    # must refuse beforehand; the check is duplicated because Move-Item -Force
    # with an existing .old DIRECTORY would put the container INSIDE it and stay silent.
    if (Test-StAsidePresent -VaultPath $VaultPath) { Write-StErr (T 'vault_aside_exists' $aside); Stop-StCommand }
    Move-Item -LiteralPath $VaultPath -Destination $aside -ErrorAction Stop
}

function Restore-StVaultAside {
    param([string]$VaultPath)
    $aside = Get-StAsidePath $VaultPath
    if (-not (Test-StAsidePresent -VaultPath $VaultPath)) { return }
    if ([System.IO.File]::Exists($VaultPath) -or [System.IO.Directory]::Exists($VaultPath)) {
        # The most likely create failure is Enable-BitLocker AFTER diskpart has already
        # attached the vhdx. Such a file is locked: without detach it can't be deleted and the rollback won't pass.
        try { Dismount-StVault -Path $VaultPath } catch { }
        Remove-Item -LiteralPath $VaultPath -Force -Recurse -ErrorAction SilentlyContinue
    }
    # Move-Item -Force into an existing DIRECTORY puts the source INSIDE it and stays silent,
    # so the target must be free: more honest to fail than to "successfully" bury the vault.
    if ([System.IO.File]::Exists($VaultPath) -or [System.IO.Directory]::Exists($VaultPath)) { throw "restore target still present: $VaultPath" }
    Move-Item -LiteralPath $aside -Destination $VaultPath -ErrorAction Stop
}

# Restrict the object's ACL to the current user + SYSTEM/Administrators (#15).
# Wrapper for Mock: on non-Windows / with the API absent we skip silently.
function Set-StPrivateAcl {
    param([string]$Path)
    try {
        $acl = New-Object System.Security.AccessControl.DirectorySecurity
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            $acl = New-Object System.Security.AccessControl.FileSecurity
        }
        $acl.SetAccessRuleProtection($true, $false)  # disable inheritance, drop inherited entries
        $rights = [System.Security.AccessControl.FileSystemRights]::FullControl
        $inherit = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit'
        $prop = [System.Security.AccessControl.PropagationFlags]::None
        $allow = [System.Security.AccessControl.AccessControlType]::Allow
        $ids = @(
            [System.Security.Principal.WindowsIdentity]::GetCurrent().User,
            (New-Object System.Security.Principal.SecurityIdentifier 'S-1-5-18'),  # SYSTEM
            (New-Object System.Security.Principal.SecurityIdentifier 'S-1-5-32-544') # Administrators
        )
        foreach ($id in $ids) {
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($id, $rights, $inherit, $prop, $allow)
            $acl.AddAccessRule($rule)
        }
        Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
    } catch {
        # ACL is best-effort hardening; unavailable on a non-Windows run (Pester on mac).
    }
}

# --- backend metadata (#10: which backend created the container) ---
# The sidecar file <vault>.backend holds 'bitlocker' or 'veracrypt' (one line).
function Get-StBackendPath { param([string]$VaultPath) return "$VaultPath.backend" }

function Write-StVaultBackend {
    param([string]$VaultPath, [string]$Backend)
    $bp = Get-StBackendPath $VaultPath
    Set-Content -LiteralPath $bp -Value $Backend -Encoding ASCII -NoNewline
    Set-StPrivateAcl -Path $bp
}

# Read the recorded backend; if there is no sidecar — $null (legacy/unknown).
function Read-StVaultBackend {
    param([string]$VaultPath)
    $bp = Get-StBackendPath $VaultPath
    if (Test-Path -LiteralPath $bp) { return (Get-Content -LiteralPath $bp -Raw).Trim() }
    return $null
}

# Does it look like a valid container (not an arbitrary path)? Mirror of bash
# _is_sparsebundle: destroy/reset must not destroy what we did not create
# (e.g. ST_VAULT_PATH pointed at a directory or a foreign file). VHDX starts
# with the magic 'vhdxfile'; a VeraCrypt container is indistinguishable random bytes,
# so only the structural check remains for it (a file, not a directory).
function Test-StVaultContainer {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item -or $item.PSIsContainer) { return $false }
    if ((Read-StVaultBackend -VaultPath $Path) -eq 'veracrypt') { return $true }
    try {
        # FileShare ReadWrite|Delete: a mounted VHDX is held by the virtual-disk stack —
        # a plain OpenRead would fail and a legitimate destroy would get a false bad_container.
        $fs = [System.IO.FileStream]::new($item.FullName,
            [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
            [System.IO.FileShare]([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
        try {
            $buf = New-Object byte[] 8
            if ($fs.Read($buf, 0, 8) -lt 8) { return $false }
            return ([System.Text.Encoding]::ASCII.GetString($buf) -eq 'vhdxfile')
        } finally { $fs.Dispose() }
    } catch {
        # The file exists but is unreadable (locked by the mounted stack) — we cannot disprove it,
        # so we let it pass: destroy itself stays fail-closed on state (Get-StVaultState).
        return $true
    }
}

# --- vault lifecycle hooks (ecosystem integration point; mirror of bash ST_HOOK_DIR) ---
# The hook directory matches where `vaultwatch install-hooks` puts post-open.cmd/
# post-close.cmd. Resolved at call time — the env override (ST_HOOK_DIR) works in tests.
function Get-StHookDir {
    if ($env:ST_HOOK_DIR) { return $env:ST_HOOK_DIR }
    return (Join-Path (Get-StHomeDir) '.securetrash\hooks')
}

# Run a vault lifecycle hook (securetrash/CLAUDE.md contract + mirror of bash
# _run_vault_hook): invoked ONLY if the file exists; a hook failure does NOT fail the vault
# operation (warn only) — the integration (vaultwatch/panic) is optional.
function Invoke-StVaultHook {
    param([string]$Event, [string]$Mount)
    $hook = Join-Path (Get-StHookDir) "$Event.cmd"
    if (-not (Test-Path -LiteralPath $hook)) { return }
    try {
        $global:LASTEXITCODE = 0   # reset so a stale code doesn't produce a false warn
        & $hook $Mount | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-StWarn (T 'vault_hook_failed' $Event) }
    } catch {
        Write-StWarn (T 'vault_hook_failed' $Event)
    }
}

# Open the mounted volume in Explorer so the user immediately sees where to put files
# (mirror of macOS `open <mount>`). The volume is ALREADY mounted → reveal is best-effort: an
# Explorer launch error does NOT fail a successful open. Disable: ST_VAULT_NO_REVEAL=1.
function Show-StVaultInExplorer {
    param([string]$Mount)
    if ($env:ST_VAULT_NO_REVEAL -eq '1') { return }
    try { Start-Process -FilePath 'explorer.exe' -ArgumentList $Mount -ErrorAction Stop | Out-Null }
    catch { Write-StWarn (T 'vault_reveal_failed') }
}

# The sidecar <vault>.mount holds the active mount point (drive letter with '\'). Needed because
# Get-StFreeDriveLetter picks the letter dynamically: the close hook and the launcher (paranoid.ps1)
# otherwise don't know the real volume. Written on open, read on close, cleaned on close/destroy.
function Get-StMountPath { param([string]$VaultPath) return "$VaultPath.mount" }

function Write-StVaultMount {
    param([string]$VaultPath, [string]$Mount)
    $mp = Get-StMountPath $VaultPath
    Set-Content -LiteralPath $mp -Value $Mount -Encoding ASCII -NoNewline
    Set-StPrivateAcl -Path $mp
}

function Read-StVaultMount {
    param([string]$VaultPath)
    $mp = Get-StMountPath $VaultPath
    if (Test-Path -LiteralPath $mp) { return (Get-Content -LiteralPath $mp -Raw).Trim() }
    return $null
}

function Remove-StVaultMount {
    param([string]$VaultPath)
    $mp = Get-StMountPath $VaultPath
    if (Test-Path -LiteralPath $mp) { Remove-Item -LiteralPath $mp -Force -ErrorAction SilentlyContinue }
}

# --- paths ---
# Profile base: USERPROFILE on Windows; HOME as fallback (cross-platform Pester run).
function Get-StHomeDir {
    if ($env:USERPROFILE) { return $env:USERPROFILE }
    if ($env:HOME) { return $env:HOME }
    return (Get-Location).Path
}
function Get-StTrashDir { return (Join-Path (Get-StHomeDir) 'SecureTrash') }
# ST_VAULT_PATH lets a GUI/tray/launcher (paranoid.ps1 reads the same env) point at a
# non-standard container — otherwise destroy/reset/open would silently work on the default
# while the UI shows a custom one (AUDIT_2026-07-03 P0-1). Parity with bash securetrash.
function Get-StVaultPath {
    if ($env:ST_VAULT_PATH) { return $env:ST_VAULT_PATH }
    return (Join-Path (Get-StHomeDir) 'SecureVault.vhdx')
}

# --- commands ---

function Invoke-StVersion {
    Write-Output "securetrash $VERSION (Windows, beta)"
}

# Environment audit: an honest verdict on deletion guarantees.
# Are we running with administrator rights (wrapper for Mock).
function Test-StElevated {
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object System.Security.Principal.WindowsPrincipal($id)
        return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

# Refuse a vault operation that cannot possibly work in this session. Every vault command goes
# through diskpart (create/attach/detach vdisk) and the BitLocker cmdlets, and Windows gives both
# to administrators only. Without the gate the user gets diskpart's raw failure — or, worse,
# a half-made container: `create` used to reach Enable-BitLocker and leave an attached,
# UNENCRYPTED volume behind. An honest refusal that changes nothing is the only correct answer.
#
# ST_ASSUME_ELEVATED=1 is a TEST-ONLY hook (Pester drives these paths on macOS and on an
# unelevated runner). It grants no privilege whatsoever: without real rights diskpart still
# refuses — the hook only skips this precheck.
function Assert-StVaultElevated {
    param([string]$Action)
    if ($env:ST_ASSUME_ELEVATED -eq '1') { return }
    if (Test-StElevated) { return }
    # One UAC prompt beats the instruction to close the window and reopen PowerShell by
    # right-click: the launcher and the tray have raised it themselves since s43, and a direct
    # `securetrash vault open` is the same act by the same user. Refusal stays the fallback -
    # it is what the user gets when the prompt is declined or cannot be raised at all.
    if (Test-StSelfElevateAllowed) {
        Write-StWarn (T 'elev_ask' $Action)
        $code = Invoke-StSelfElevated -ToolArgs $script:ST_ARGV
        # $null = the prompt was declined or the process could not start. Anything else is the
        # elevated run's own exit code, and it becomes ours: a script that checks $LASTEXITCODE
        # must not read "success" out of a vault command that failed in the other window.
        if ($null -ne $code) { Stop-StCommand -Code $code }
        Write-StErr (T 'elev_declined')
        Stop-StCommand
    }
    Write-StErr (T 'need_admin' $Action)
    Stop-StCommand
}

# May we raise UAC for this run at all?
# - the elevated child must never prompt again: without real rights the loop would be endless;
# - a non-interactive caller (scheduled task, CI, a script in a pipeline) has nobody to click
#   the dialog, and a fast honest refusal beats a run that hangs on an invisible prompt;
# - ST_NO_SELF_ELEVATE=1 turns it off explicitly - the hook the test suite and automation use.
function Test-StSelfElevateAllowed {
    if ($script:ST_ELEVATED_CHILD) { return $false }
    if ($env:ST_NO_SELF_ELEVATE -eq '1') { return $false }
    return [Environment]::UserInteractive
}

# pwsh for the elevated re-launch. The tools are supported on PowerShell 7 and the shim on PATH
# starts it anyway, so the elevated copy must be the same one (mirror of windows/paranoid.ps1).
function Get-StPwshPath {
    $cmd = Get-Command pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return 'pwsh'
}

# Re-launch THIS script through UAC with the arguments it was given, and wait for it to finish.
# Returns the elevated run's exit code, or $null when the prompt was declined / nothing started.
#
# The `_elevated` sentinel goes in front: it tells the child it is already the elevated copy
# (so it never prompts again) and makes it hold the window open at the end, so its output stays
# readable and the vault password has somewhere to be typed. -File takes one known path
# ($PSCommandPath) plus plain word arguments - nothing has to survive a second round of quoting.
# Wrapper for Mock: Pester must never open a real UAC prompt.
function Invoke-StSelfElevated {
    param([string[]]$ToolArgs = @())
    $argv = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '_elevated') + $ToolArgs
    try {
        $p = Start-Process -FilePath (Get-StPwshPath) -Verb RunAs -Wait -PassThru -ArgumentList $argv -ErrorAction Stop
        return $p.ExitCode
    } catch {
        # Declining the UAC prompt surfaces here as a terminating error. Not an anomaly: it is
        # the user saying no, and the honest answer is that nothing was done.
        return $null
    }
}

# How many shadow copies (VSS) the system holds — the Windows analog of local APFS snapshots.
# A copy taken while the file still lay outside the vault stores it IN FULL: neither shred
# nor `cipher /w` can reach into it. Wrapper for Mock; CIM unavailability → 'unknown'.
function Get-StSnapshotCount {
    # Without administrator rights the VSS provider returns an EMPTY list, not an error —
    # counting that as "no copies" would mean lying in the most dangerous direction.
    if (-not (Test-StElevated)) { return 'unknown' }
    try {
        # A hung VSS/WMI provider would otherwise stall every shred.
        $shadows = @(Get-CimInstance -ClassName Win32_ShadowCopy -OperationTimeoutSec 10 -ErrorAction Stop)
        return $shadows.Count
    } catch {
        return 'unknown'
    }
}

function Write-StSnapshotNote {
    $n = Get-StSnapshotCount
    if ($n -eq 'unknown') { Write-StWarn (T 'snap_unknown') }
    elseif ($n -eq 0)     { Write-StInfo (T 'snap_none') }
    else                  { Write-StWarn (T 'snap_present' $n) }
}

function Invoke-StCheck {
    Write-Output (T 'beta_banner')
    Write-Output (T 'check_header')

    switch (Get-StBitLockerState) {
        'on'    { Write-StInfo (T 'bl_on') }
        'off'   { Write-StWarn (T 'bl_off_check') }
        # Undetermined → conservative, assume unprotected. Without elevation Get-BitLockerVolume
        # simply refuses, so name the missing ingredient instead of a dead-end "could not
        # determine" — the shadow-copy line below has said it that way all along.
        default {
            # On Home the cmdlet is absent, so the state is permanently 'unknown' - and "could
            # not determine" sends the user hunting for a setting that does not exist here.
            if (-not (Get-StBitLockerCapable) -and (Get-StBitLockerAbsentReason) -eq 'home') {
                Write-StWarn (T 'bl_home')
            }
            elseif (Test-StElevated) { Write-StWarn (T 'bl_unknown_check') }
            else                     { Write-StWarn (T 'bl_unknown_elevate') }
        }
    }

    switch (Get-StDiskKind) {
        'ssd' {
            Write-Output (T 'disk_ssd')
            Write-StWarn (T 'ssd_no_guarantee')
            Write-StInfo (T 'ssd_real_guarantee')
        }
        'hdd' {
            Write-Output (T 'disk_hdd')
            Write-StInfo (T 'hdd_effective')
        }
        default {
            Write-Output (T 'disk_unknown')
            Write-StWarn (T 'unknown_effective')
        }
    }

    # Vault availability: native BitLocker / VeraCrypt fallback / none. When BitLocker is out,
    # the REASON comes first: "unavailable - enable BitLocker" is advice a Home user cannot act
    # on, and it is the whole vault that is unavailable to them, not a switch they forgot.
    if (Get-StBitLockerCapable) {
        Write-StInfo (T 'vault_native')
    } else {
        $blWhy = if ((Get-StBitLockerAbsentReason) -eq 'home') { 'bl_home' } else { 'bl_absent' }
        Write-StWarn (T $blWhy)
        if (Get-StVeraCryptPath) { Write-StInfo (T 'vault_veracrypt') }
        else                     { Write-StWarn (T 'vault_none') }
    }

    Write-StSnapshotNote

    Write-StWarn (T 'mft_resident')

    # The vault is the tool's whole answer for SSD, and in an unelevated console it cannot run
    # at all. Better to learn that from `check` than from a refusal mid-way through create.
    if (Test-StElevated) { Write-StInfo (T 'check_admin_ok') }
    else { Write-StWarn (T 'check_admin_needed') }

    Write-Output ''
    Write-Output (T 'check_verdict')
}

# Environment setup: trash folder, BitLocker warning. Idempotent.
function Invoke-StSetup {
    $trash = Get-StTrashDir
    if (-not (Test-Path -LiteralPath $trash)) {
        New-Item -ItemType Directory -Path $trash -Force | Out-Null
    }
    Set-StPrivateAcl -Path $trash   # #15: restrict access to the trash folder
    Write-StInfo (T 'setup_dir_ready' $trash)
    if (-not (Get-StBitLockerOn)) {
        Write-StWarn (T 'bl_off_setup')
    }
}

# Drive root (e.g. 'C:\') for a given path — the target of cipher /w.
function Get-StDriveRootForPath {
    param([string]$Path)
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        $root = [System.IO.Path]::GetPathRoot($full)
        if ($root) { return $root }
    } catch { }
    return $null
}

# Honest note on guarantees by disk kind.
# Post-shred note: disk kind + shadow copies. Snapshots cut across disk type —
# even where the overwrite is honest, a copy inside a shadow copy survives the deletion.
function Write-StHonestDiskNote {
    $kind = Get-StDiskKind
    if ($kind -eq 'ssd') {
        Write-StWarn (T 'ssd_note')
        if (-not (Get-StBitLockerOn)) { Write-StErr (T 'ssd_bl_off_note') }
    } elseif ($kind -eq 'unknown') {
        Write-StWarn (T 'unknown_note')
    } else {
        Write-StInfo (T 'hdd_note')
    }
    Write-StWarn (T 'mft_resident')
    Write-StSnapshotNote
}

# Best-effort overwrite of free space on the roots of affected drives (#1a).
# This is NOT a guarantee (especially SSD/COW) — we warn honestly. cipher /w is slow.
function Invoke-StFreeSpaceWipe {
    param([string[]]$Paths)
    $roots = @($Paths | ForEach-Object { Get-StDriveRootForPath $_ } |
               Where-Object { $_ } | Select-Object -Unique)
    foreach ($root in $roots) {
        Write-StWarn (T 'cipher_wipe_note')
        Invoke-StCipherWipe -DriveRoot $root
        if ($LASTEXITCODE -ne 0) { Write-StWarn (T 'cipher_failed' $LASTEXITCODE) }
    }
}

# Delete a path without following junctions/symlinks/reparse points.
# Remove-Item -Recurse in PS 5.1 traverses junctions and deletes the target directory's contents.
# Solution: recurse ourselves; each ReparsePoint is deleted without -Recurse (the link entry only).
function Remove-StItemSafe {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return }
    if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        # Delete only the junction/symlink entry, NOT the target.
        Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
        return
    }
    if ($item.PSIsContainer) {
        Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue | ForEach-Object {
            Remove-StItemSafe -Path $_.FullName
        }
        Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
    } else {
        Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
    }
}

# Protected system path? We refuse to shred drive roots and system trees
# (Windows, ProgramFiles, ProgramData, the Users root, the user's own profile). Children
# of the profile (~\file) and user-temp are allowed. Mirror of macOS _is_protected_path: canon
# path via GetFullPath (resolves .., normalizes separators) + case-insensitive comparison
# (the Windows FS is case-insensitive). GetFullPath does not resolve reparse points — which is
# exactly what we want (the guard checks the path "as given"; reparse points are caught by the
# separate check below) — the guard catches the path as given; acceptable for a local-deletion CLI.
function Test-StProtectedPath {
    param([string]$Path)
    # Failed to parse → fail-closed. On .NET Framework (Windows PowerShell 5.1) paths with
    # an asterisk land here too: GetFullPath throws on `*`/`?` there, while .NET Core (7) doesn't.
    # NTFS won't let such a filename be created anyway, so the refusal blocks no one.
    try { $full = [System.IO.Path]::GetFullPath($Path) } catch { return $true }
    if (-not $full) { return $true }
    $norm = $full.TrimEnd('\')
    if ($norm -match '^[A-Za-z]:$') { $norm = "$norm\" }   # "C:" → "C:\" (drive root)

    $sysDrive = if ($env:SystemDrive) { $env:SystemDrive.TrimEnd('\') } else { 'C:' }
    $sysRoot  = if ($env:SystemRoot)  { $env:SystemRoot.TrimEnd('\') }  else { "$sysDrive\Windows" }
    $userProf = if ($env:USERPROFILE) { $env:USERPROFILE.TrimEnd('\') } else { '' }

    # Exact matches: system drive root, system trees, the Users root, the profile itself.
    $exact = @("$sysDrive\", $sysRoot, "$sysDrive\Program Files",
               "$sysDrive\Program Files (x86)", "$sysDrive\ProgramData", "$sysDrive\Users")
    if ($userProf) { $exact += $userProf }
    foreach ($e in $exact) { if ($e -and ($norm -ieq $e)) { return $true } }

    # System subtrees — by prefix (but NOT \Users\*: profile children are allowed).
    $prefixes = @($sysRoot, "$sysDrive\Program Files",
                  "$sysDrive\Program Files (x86)", "$sysDrive\ProgramData")
    foreach ($pre in $prefixes) { if ($pre -and ($norm -like "$pre\*")) { return $true } }

    # The root of any drive X:\ (not just the system one).
    if ($norm -match '^[A-Za-z]:\\$') { return $true }
    return $false
}

# Permanently delete the given paths + best-effort wipe + honest note (#1,#7).
function Invoke-StShred {
    param([string[]]$Paths)
    if (-not $Paths -or $Paths.Count -eq 0) {
        Write-StErr (T 'shred_need_path'); Stop-StCommand
    }
    foreach ($p in $Paths) {
        if (-not (Test-Path -LiteralPath $p)) { Write-StErr (T 'not_found' $p); Stop-StCommand }
        if (Test-StProtectedPath $p) { Write-StErr (T 'shred_protected' $p); Stop-StCommand }
        $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            Write-StErr (T 'shred_reparse' $p); Stop-StCommand
        }
    }
    if (-not (Confirm-StAction (T 'shred_confirm' ($Paths -join ' ')))) {
        Write-StWarn (T 'cancelled'); Stop-StCommand
    }
    foreach ($p in $Paths) {
        Remove-StItemSafe -Path $p
        Write-StInfo (T 'deleted' $p)
    }
    Invoke-StFreeSpaceWipe -Paths $Paths
    Write-StHonestDiskNote
}

# Empty the trash folder while keeping the folder itself (#1,#7).
function Invoke-StEmpty {
    $trash = Get-StTrashDir
    if (-not (Test-Path -LiteralPath $trash)) { Write-StErr (T 'empty_no_dir' $trash); Stop-StCommand }
    $items = Get-ChildItem -LiteralPath $trash -Force -ErrorAction SilentlyContinue
    if (-not $items -or $items.Count -eq 0) { Write-StInfo (T 'empty_already'); return }
    if (-not (Confirm-StAction (T 'empty_confirm' $trash))) {
        Write-StWarn (T 'cancelled'); Stop-StCommand
    }
    # Enumerate the contents and delete via Remove-StItemSafe — junctions are not followed.
    Get-ChildItem -LiteralPath $trash -Force | ForEach-Object {
        Remove-StItemSafe -Path $_.FullName
    }
    Write-StInfo (T 'emptied' $trash)
    Invoke-StFreeSpaceWipe -Paths @($trash)
    Write-StHonestDiskNote
}

# Read the container password as a SecureString (#13: keep the password SecureString
# end-to-end, never materialize plaintext). ST_VAULT_PASS is a TEST-ONLY hook
# (documented as test-only); in production the plain password never goes to argv (#2).
function Get-StVaultPasswordSecure {
    param([string]$Prompt = (T 'vault_pass'))
    # A password just confirmed for `create --open` is reused once, so that creating a vault
    # from a menu asks twice (new + confirm) instead of three times. Consumed and cleared
    # here: the next prompt in the same process must ask again.
    if ($script:StVaultReusePassword) {
        $reuse = $script:StVaultReusePassword
        $script:StVaultReusePassword = $null
        return $reuse
    }
    # TEST-ONLY hook: ST_VAULT_PASS is used only in Pester/scripts, not in production.
    if ($env:ST_VAULT_PASS) {
        return (ConvertTo-SecureString -String $env:ST_VAULT_PASS -AsPlainText -Force)
    }
    return (Read-Host -AsSecureString $Prompt)
}

# Where the short-password warning stops. NOT a rule and not a strength meter: it is the point
# below which we say out loud what a weak password costs on a vault that has no reset. Real
# resistance is entropy (see THREAT-MODEL.md), which no length check can measure.
# ST_VAULT_PASS_MIN=0 silences the warning entirely.
$script:StVaultPassMin = if ($env:ST_VAULT_PASS_MIN) { [int]$env:ST_VAULT_PASS_MIN } else { 12 }

# Read a NEW container password: twice, with a length floor. Separate from
# Get-StVaultPasswordSecure on purpose — on unlock a typo merely fails to mount, on create
# it locks the vault forever (there is no reset, by design). Both halves stay SecureString;
# the comparison unwraps them into unmanaged BSTRs that are zeroed in finally (#13).
# ST_VAULT_PASS keeps its bypass: it is the test-only hook, there is nothing to confirm against.
function Get-StVaultPasswordNewSecure {
    if ($env:ST_VAULT_PASS) {
        return (ConvertTo-SecureString -String $env:ST_VAULT_PASS -AsPlainText -Force)
    }
    # A loop, not a single shot. A short password or a typo used to abort create outright, and
    # on Windows that means walking back through the UAC prompt, the size question and the menu
    # to reach this prompt again — for a slip made at the keyboard. And the length is a WARNING
    # now, not a rule: the vault has no reset and we say exactly what that costs, but a tool
    # that overrides its owner on their own secret is a tool that gets worked around.
    while ($true) {
        $first = Read-Host -AsSecureString (T 'vault_pass')
        if ($first.Length -eq 0) { Write-StWarn (T 'vault_pass_empty'); Stop-StCommand }
        if ($first.Length -lt $script:StVaultPassMin) {
            Write-StWarn (T 'vault_pass_short' $first.Length $script:StVaultPassMin)
            if (-not (Confirm-StAction (T 'vault_pass_short_use'))) { continue }
        }
        $again = Read-Host -AsSecureString (T 'vault_pass_again')
        $b1 = [IntPtr]::Zero; $b2 = [IntPtr]::Zero
        try {
            $b1 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($first)
            $b2 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($again)
            # Compared in unmanaged memory, char by char. PtrToStringBSTR would hand back two
            # managed System.String copies of the password: strings are immutable, so they cannot be
            # wiped and simply sit in the heap until a GC that may never come while the process
            # lives. The BSTRs below are zeroed in finally; nothing else ever holds the plaintext.
            # Not constant-time, deliberately: both sides are the same human typing the same secret
            # twice, so there is no attacker to leak a timing difference to.
            $same = ($first.Length -eq $again.Length)
            if ($same) {
                for ($i = 0; $i -lt $first.Length; $i++) {
                    if ([Runtime.InteropServices.Marshal]::ReadInt16($b1, $i * 2) -ne
                        [Runtime.InteropServices.Marshal]::ReadInt16($b2, $i * 2)) { $same = $false; break }
                }
            }
        } finally {
            if ($b1 -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b1) }
            if ($b2 -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b2) }
        }
        if (-not $same) { Write-StWarn (T 'vault_pass_mismatch'); continue }
        return $first
    }
}

# --- shared low-level operations (reused by create/destroy/reset) ---
# Create the container. WITHOUT an existence check — the caller does it (create checks;
# reset calls after destroy, when the container is known to be gone). Size is in MB for diskpart.
function Invoke-StVaultCreateNow {
    # -KeepFailedContainer: the caller owns the rollback and will clean the path itself.
    # Only `reset` passes it (Restore-StVaultAside removes the leftover before moving the
    # set-aside vault back). A plain create never sets it — see the catch block below.
    # -SkipPreventive: `create --open` goes straight on to open, which prints the same warning
    # over the mounted volume. Saying it twice in one run is how a warning stops being read.
    param([string]$Size = '1024', [switch]$KeepFailedContainer, [switch]$SkipPreventive)
    $vaultPath = Get-StVaultPath
    Assert-StValidVaultPath -Path $vaultPath
    Assert-StValidSize -Size $Size
    if (Get-StBitLockerCapable) {
        # diskpart understands only an MB number: suffixes (1g/500m) are expanded here,
        # the message keeps what the user typed.
        $mb = Convert-StSizeToMb -Size $Size
        # BitLocker refuses volumes under 64 MB (0x8031006F) — and it refuses AFTER diskpart has
        # created, attached and formatted the vhdx. Checked here, before anything exists on disk.
        if ($mb -lt 64) { Write-StErr (T 'vault_size_too_small' $mb); Stop-StCommand }
        # Native: VHDX + Enable-BitLocker. The password is SecureString end-to-end (#13).
        # New container → confirmed twice with a length floor (a typo here has no reset).
        $sec = Get-StVaultPasswordNewSecure
        # Kept for `create --open`, which opens the fresh container without asking again.
        $script:StVaultLastNewPassword = $sec
        $letter = Get-StFreeDriveLetter                 # #3: a free letter, not a hardcoded 'V'
        Assert-StValidDriveLetter -DriveLetter $letter
        try {
            New-StBitLockerVault -Path $vaultPath -Size $mb -Password $sec -DriveLetter $letter
        } catch {
            # Enable-BitLocker fails only AFTER diskpart has attached and formatted the vhdx, so
            # what is left is an UNENCRYPTED mounted volume that occupies the vault's path — and
            # `status` used to report it as an open vault. Remove it, exactly as the macOS branch
            # does (securetrash: _vault_create_now). Detach first: an attached vhdx cannot be deleted.
            try { Dismount-StVault -Path $vaultPath } catch { }
            # Skipped only when the caller says it owns the rollback (reset). Ownership is passed
            # explicitly and never inferred from a .old container lying around: a stale aside from
            # an interrupted reset is unrelated to a plain create, and letting it suppress this
            # cleanup would leave exactly the unencrypted mounted volume described above.
            if (-not $KeepFailedContainer) {
                try { Remove-StVaultContainer -Path $vaultPath } catch { }
            }
            Write-StErr (T 'vault_create_fail' $vaultPath)
            Stop-StCommand
        }
        Set-StPrivateAcl -Path $vaultPath               # #15: ACL on the container
        Write-StVaultBackend -VaultPath $vaultPath -Backend 'bitlocker'  # #10
        # diskpart leaves the vhdx attached and BitLocker hands it back unlocked, so create used
        # to end with an open vault nobody asked to open — walk away and the secrets sit exposed.
        # macOS never had this: `hdiutil create` does not attach. A vault is opened by `vault
        # open`, deliberately and with the password. Best-effort: a detach that fails leaves the
        # volume mounted, which `status` now reports truthfully.
        try { Dismount-StVault -Path $vaultPath } catch { }
        Write-StInfo (T 'vault_created' $vaultPath $Size)
        if (-not $SkipPreventive) { Write-StWarn (T 'vault_preventive') }
    } elseif (Get-StVeraCryptPath) {
        # #2: automated VeraCrypt is disabled (the password would leak via argv). Use the GUI.
        Write-StWarn (T 'vault_vc_manual'); Stop-StCommand
    } else {
        $blWhy = if ((Get-StBitLockerAbsentReason) -eq 'home') { 'bl_home' } else { 'bl_absent' }
        Write-StErr (T $blWhy)
        Write-StErr (T 'vault_unavailable'); Stop-StCommand
    }
}
# Container destruction mechanism WITHOUT confirm (the caller does it: destroy and reset
# confirm their own way). fail-closed as on macOS: a BitLocker/vhdx is deleted ONLY on a
# reliable 'unmounted' (mounted → unmount and re-check; unknown → refusal).
# VeraCrypt: the state cannot be determined via Get-DiskImage — Remove with -ErrorAction Stop
# fails on its own if the file is busy (also fail-closed). Cleans up the backend+mount sidecars.
function Assert-StVaultUnmounted {
    param([string]$VaultPath)
    $backend = Read-StVaultBackend -VaultPath $VaultPath
    if ($backend -ne 'veracrypt') {
        $state = Get-StVaultState -Path $VaultPath
        switch ($state) {
            'mounted' {
                Dismount-StVault -Path $VaultPath
                if ((Get-StVaultState -Path $VaultPath) -ne 'unmounted') {
                    Write-StErr (T 'vault_destroy_busy'); Stop-StCommand
                }
            }
            'unmounted' { }
            default { Write-StErr (T 'vault_destroy_busy'); Stop-StCommand }  # unknown → fail-closed
        }
    }
}

function Invoke-StVaultDestroyNow {
    $vaultPath = Get-StVaultPath
    Assert-StVaultUnmounted -VaultPath $vaultPath
    Remove-StVaultContainer -Path $vaultPath
    $bp = Get-StBackendPath $vaultPath
    if (Test-Path -LiteralPath $bp) { Remove-Item -LiteralPath $bp -Force -ErrorAction SilentlyContinue }
    Remove-StVaultMount -VaultPath $vaultPath
    Write-StInfo (T 'vault_destroyed')
}

# Encrypted container management: create|open|close|reset|destroy.
# Backend (#10): create writes the sidecar <vault>.backend; open/close/destroy
# read it and dispatch. The VeraCrypt path (#2) is GUI instructions only;
# the password NEVER goes to argv.
function Invoke-StVault {
    param([string[]]$VaultArgs)
    $sub = if ($VaultArgs -and $VaultArgs.Count -ge 1) { $VaultArgs[0] } else { '' }
    $vaultPath = Get-StVaultPath
    # A surviving .old is the trace of an interrupted reset. The user must learn WHERE their
    # data is: status would otherwise show "vault closed", but it's a different vault (mirror of bash).
    if (Test-StAsidePresent -VaultPath $vaultPath) {
        Write-StWarn (T 'vault_aside_notice' (Get-StAsidePath $vaultPath))
    }

    # Every subcommand below except `status` mutates the container through diskpart/BitLocker,
    # and both are administrator-only. Checked ONCE here, before any check, prompt or confirm:
    # asking for a password and only then failing on privileges is the rudest possible order.
    if ($sub -in @('create', 'open', 'close', 'destroy', 'reset', 'destroy-old')) {
        Assert-StVaultElevated -Action $sub
    }

    switch ($sub) {
        'create' {
            if (Test-Path -LiteralPath $vaultPath) { Write-StErr (T 'vault_exists' $vaultPath); Stop-StCommand }
            # --open: create AND open in one go. The bare command stays create-only on purpose
            # (a vault nobody asked to open must not be left mounted), but a person who picked
            # "create" in a menu expects a disk, not a container file (live macOS run, s55).
            $rest = @($VaultArgs | Select-Object -Skip 1)
            $wantOpen = $rest -contains '--open'
            $sizeArgs = @($rest | Where-Object { $_ -ne '--open' })
            $size = if ($sizeArgs.Count -ge 1) { $sizeArgs[0] } else { '1024' }  # MB for diskpart
            Invoke-StVaultCreateNow -Size $size -SkipPreventive:$wantOpen
            if ($wantOpen) {
                # Reuse the password just confirmed, then walk the normal open path - attach,
                # unlock, letter, sidecar, hook. Re-entering Invoke-StVault instead of copying
                # that path keeps one open in the tool.
                $script:StVaultReusePassword = $script:StVaultLastNewPassword
                $script:StVaultLastNewPassword = $null
                Invoke-StVault -VaultArgs @('open')
            }
            else {
                # create detaches on purpose, so nothing is mounted yet: say where the disk
                # comes from, or the person hunts for a drive letter no command has handed out
                # (parity with bash; live macOS run, s55 - created from the tray, no volume).
                Write-StInfo (T 'vault_create_next')
            }
        }
        'open' {
            if (-not (Test-Path -LiteralPath $vaultPath)) { Write-StErr (T 'vault_no_container_open'); Stop-StCommand }
            # Idempotency: already mounted → don't duplicate the attach (AUDIT P2-5, parity with bash).
            if ((Get-StVaultState -Path $vaultPath) -eq 'mounted') {
                $curRoot = Get-StMountedVaultRoot -Path $vaultPath
                # Attached is not open (same verdict as `vault status`): a panic locks the volume
                # and leaves the container attached, and "Already open" over ciphertext sent the
                # person to Explorer's "Access is denied" (live Windows run, s46-s48). Locked is
                # detached and opened properly below; plaintext is refused, not called open.
                # No drive letter at all (attached with -NoDriveLetter: an open interrupted
                # between attach and letter, a panic in the same gap) — whatever BitLocker would
                # say about it, nothing on the machine can reach the volume, so this is not
                # "already open" either. Redone the same way as locked: detach, then open for
                # real. Probing such a container by the sidecar letter is worse than useless —
                # that letter is from an older mount and may now belong to another volume.
                if (-not $curRoot) {
                    Write-StWarn (T 'vault_open_noletter')
                    try { Dismount-StVault -Path $vaultPath }
                    catch { Write-StErr (T 'vault_detach_fail'); Stop-StCommand }
                }
                else {
                    switch (Get-StVaultProtection -MountRoot $curRoot) {
                        'locked' {
                            Write-StWarn (T 'vault_open_locked' $curRoot)
                            try { Dismount-StVault -Path $vaultPath }
                            catch { Write-StErr (T 'vault_detach_fail'); Stop-StCommand }
                        }
                        'unencrypted' { Write-StWarn (T 'vault_status_unencrypted' $curRoot); Stop-StCommand }
                        default {
                            # Refresh the mount sidecar: a legacy vault may have been mounted before the
                            # sidecar existed (or the write failed) — without it ghostdraft/paranoid can't find
                            # the volume's real letter (AUDIT_2026-08-03 P0-3, Codex review). Best-effort.
                            try { Write-StVaultMount -VaultPath $vaultPath -Mount $curRoot } catch { }
                            Write-StInfo (T 'vault_already_open' $vaultPath); return
                        }
                    }
                }
            }
            $backend = Read-StVaultBackend -VaultPath $vaultPath
            # Legacy/unknown sidecar: assume bitlocker only if the unlock cmdlet exists. Opening needs
            # UNLOCK, not Get-StBitLockerCapable (= can CREATE): Home says no to creating, yet a vault
            # carried over from a Pro machine must still open there (Codex review, s63).
            if (-not $backend) {
                $backend = if (Get-Command Unlock-BitLocker -ErrorAction SilentlyContinue) { 'bitlocker' } else { '' }
            }

            if ($backend -eq 'veracrypt') {
                # #2/#10: a VeraCrypt container opens only through the GUI.
                Write-StWarn (T 'vault_vc_manual'); Stop-StCommand
            } elseif ($backend -eq 'bitlocker') {
                Assert-StValidVaultPath -Path $vaultPath
                # Attach with no drive letter (see Mount-StVaultNoLetter for why), unlock by volume
                # path, and only then take a letter. A failed attach may still have attached the
                # vhdx, so it is detached either way.
                try { $volPath = Mount-StVaultNoLetter -Path $vaultPath }
                catch {
                    $why = $_.Exception.Message
                    try { Dismount-StVault -Path $vaultPath } catch { }
                    Write-StErr (T 'vault_attach_fail' $why); Stop-StCommand
                }
                # ...then unlock BitLocker and check the status (#9). A wrong password makes
                # Unlock-BitLocker THROW (0x80310027) rather than return false, so the throw is
                # caught here — otherwise the raw HRESULT surfaced instead of our message. Either
                # way the vhdx is already attached: detach it, or a failed open would leave an
                # attached locked volume behind (found on real hardware, 2026-08-13).
                $sec = Get-StVaultPasswordSecure -Prompt (T 'vault_unlock_prompt')
                $unlocked = $false
                try { $unlocked = Unlock-StBitLockerVault -MountPoint $volPath -Password $sec } catch { $unlocked = $false }
                if (-not $unlocked) {
                    try { Dismount-StVault -Path $vaultPath } catch { }
                    Write-StErr (T 'vault_unlock_fail'); Stop-StCommand
                }
                # Unlocked but unusable without a letter: detach rather than leave a decrypted
                # volume attached where nothing can reach it and nothing will close it. Locked
                # FIRST, so that if the detach fails as well, what stays behind is ciphertext -
                # and that case is said out loud, not folded into "no free letter" (review, s48).
                try { $letter = Add-StVaultDriveLetter -Path $vaultPath }
                catch {
                    try { Lock-StBitLockerVault -MountPoint $volPath } catch { }
                    $detached = $true
                    try { Dismount-StVault -Path $vaultPath } catch { $detached = $false }
                    Write-StErr (T 'no_free_letter')
                    if (-not $detached) { Write-StErr (T 'vault_residue' $volPath) }
                    Stop-StCommand
                }
                $vol = "$($letter):"
                Write-StInfo (T 'vault_mounted' $vol)
                Write-StWarn (T 'vault_preventive')
                # Post-mount actions are best-effort: the volume is ALREADY mounted, so a
                # sidecar/ACL write error or a hook failure must NOT turn a successful open into a
                # failure (mirror of the hook policy: an integration failure = warn, not fatal).
                try {
                    $mountRoot = "$($letter):\"
                    Write-StVaultMount -VaultPath $vaultPath -Mount $mountRoot
                    Invoke-StVaultHook -Event 'post-open' -Mount $mountRoot
                } catch {
                    Write-StWarn (T 'vault_hook_failed' 'post-open')
                }
                # Reveal — after the hook and regardless of its outcome (mirror of the macOS order).
                Show-StVaultInExplorer -Mount "$($letter):\"
            } else {
                $blWhy = if ((Get-StBitLockerAbsentReason) -eq 'home') { 'bl_home' } else { 'bl_absent' }
                Write-StErr (T $blWhy)
                Write-StErr (T 'vault_unavailable'); Stop-StCommand
            }
        }
        'close' {
            $backend = Read-StVaultBackend -VaultPath $vaultPath
            if ($backend -eq 'veracrypt') {
                Write-StWarn (T 'vault_vc_manual'); Stop-StCommand
            }
            # Detached for sure: diskpart would only fail with a raw HRESULT (live run, s65).
            # 'unknown' still goes to diskpart - we do not call a vault closed on a guess.
            if ((Get-StVaultState -Path $vaultPath) -eq 'unmounted') {
                Write-StInfo (T 'vault_already_closed' $vaultPath); return
            }
            # Read the real volume BEFORE unmounting (after detach the letter disappears).
            $mount = Read-StVaultMount -VaultPath $vaultPath
            try {
                Dismount-StVault -Path $vaultPath
                Write-StInfo (T 'vault_closed')
                # post-close hook + mount-sidecar cleanup (only after a successful detach).
                if ($mount) { Invoke-StVaultHook -Event 'post-close' -Mount $mount }
                Remove-StVaultMount -VaultPath $vaultPath
            } catch {
                Write-StErr (T 'vault_detach_fail'); Stop-StCommand
            }
        }
        'destroy' {
            # Checked BEFORE the confirm prompt: don't ask about a nonexistent/foreign path
            # (mirror of bash _vault_assert_destroyable).
            if (-not (Test-Path -LiteralPath $vaultPath)) { Write-StErr (T 'vault_no_container' $vaultPath); Stop-StCommand }
            if (-not (Test-StVaultContainer -Path $vaultPath)) { Write-StErr (T 'vault_bad_container' $vaultPath); Stop-StCommand }
            if (-not (Confirm-StAction (T 'vault_destroy_confirm' $vaultPath))) {
                Write-StWarn (T 'cancelled'); Stop-StCommand
            }
            Invoke-StVaultDestroyNow
        }
        'reset' {
            # "Clear the vault, keep the vault itself" with a REAL guarantee: in-place overwrite
            # is best-effort (the same key keeps decrypting the residual blocks). The honest
            # way is a crypto-shred of the container (throw away the key) + create a new empty one
            # (new key → the old is dead). One confirm for the whole operation.
            # The size is validated BEFORE destroy: a typo in the size must not get to destroy
            # the old vault (mirror of bash, AUDIT_2026-07-03 P2-2 / AUDIT_2026-08-03 P0-1).
            $resetSize = if ($VaultArgs.Count -ge 2) { $VaultArgs[1] } else { '1024' }
            Assert-StValidSize -Size $resetSize
            if (-not (Test-Path -LiteralPath $vaultPath)) { Write-StErr (T 'vault_no_container' $vaultPath); Stop-StCommand }
            if (-not (Test-StVaultContainer -Path $vaultPath)) { Write-StErr (T 'vault_bad_container' $vaultPath); Stop-StCommand }
            if (-not (Confirm-StAction (T 'vault_reset_confirm' $vaultPath))) {
                Write-StWarn (T 'cancelled'); Stop-StCommand
            }
            # There must be no window between "the old vault is gone" and "the new one is
            # ready": destroy used to go first, and a create failure (no space, diskpart/BitLocker
            # refusal, cancel at the password prompt) left the user with no vault at all. Now
            # the old container is set aside to <vault>.old, the new one is created in the
            # regular place, and only after success is the old one crypto-shredded. Mirror of bash.
            $aside = Get-StAsidePath $vaultPath
            # A surviving .old is an interrupted reset or the user's manual backup. Silently
            # razing it = destroying the only copy of the data. We refuse.
            if (Test-StAsidePresent -VaultPath $vaultPath) { Write-StErr (T 'vault_aside_exists' $aside); Stop-StCommand }
            Assert-StVaultUnmounted -VaultPath $vaultPath   # only a detached vhdx may be renamed
            Move-StVaultAside -VaultPath $vaultPath
            # finally, not catch: the rollback must run even on a cancel/StExit from inside
            # create, and the original error must not be swallowed in the process.
            $stCreated = $false
            try {
                Invoke-StVaultCreateNow -Size $resetSize -KeepFailedContainer
                $stCreated = $true
            } finally {
                if (-not $stCreated) {
                    try {
                        Restore-StVaultAside -VaultPath $vaultPath
                        Write-StWarn (T 'vault_reset_rolled_back' $vaultPath)
                    } catch {
                        Write-StErr (T 'vault_restore_fail' $aside $vaultPath)
                    }
                }
            }
            # While create was running, a volume may have been mounted from .old — shredding
            # blindly is forbidden, it would raze the backing store of a live decrypted volume (mirror of bash).
            if ((Get-StVaultState -Path $aside) -ne 'unmounted') {
                Write-StErr (T 'vault_aside_busy' $aside); Stop-StCommand
            }
            # Only now is the old container destroyed. A failure here is no small thing:
            # a copy decryptable with the old password remains next to the new vault.
            try {
                Remove-StVaultContainer -Path $aside
            } catch {
                Write-StErr (T 'vault_aside_left' $aside); Stop-StCommand
            }
            Remove-StVaultMount -VaultPath $vaultPath
            Write-StInfo (T 'vault_reset_done')
        }
        'destroy-old' {
            # The official way to remove a container set aside by an interrupted reset.
            # A separate command, not part of destroy: the targets differ, and mixing them
            # in one confirmation is a straight road to a miss.
            $oldPath = Get-StAsidePath $vaultPath
            if (-not (Test-StAsidePresent -VaultPath $vaultPath)) {
                Write-StErr (T 'vault_old_none' $oldPath); Stop-StCommand
            }
            if (-not (Test-StVaultContainer -Path $oldPath)) {
                Write-StErr (T 'vault_bad_container' $oldPath); Stop-StCommand
            }
            # Early check — so we don't ask about a volume known to be busy.
            if ((Get-StVaultState -Path $oldPath) -ne 'unmounted') {
                Write-StErr (T 'vault_aside_busy' $oldPath); Stop-StCommand
            }
            if (-not (Confirm-StAction (T 'vault_old_confirm' $oldPath))) {
                Write-StWarn (T 'cancelled'); Stop-StCommand
            }
            # And AGAIN before the deletion: the confirmation waits for input indefinitely,
            # and in that time the container can be mounted. The backing store of a live
            # decrypted volume must not be razed.
            if ((Get-StVaultState -Path $oldPath) -ne 'unmounted') {
                Write-StErr (T 'vault_aside_busy' $oldPath); Stop-StCommand
            }
            Remove-StVaultContainer -Path $oldPath
            Write-StInfo (T 'vault_old_destroyed' $oldPath)
        }
        'status' {
            # Read-only: does the container exist and is it mounted. Mirror of bash `vault status`
            # (no container → error and a non-zero code; otherwise OPEN/CLOSED).
            if (-not (Test-Path -LiteralPath $vaultPath)) { Write-StErr (T 'vault_no_container' $vaultPath); Stop-StCommand }
            $state = Get-StVaultState -Path $vaultPath
            # 'unknown' (no Storage module, Get-DiskImage failed) is NOT the same as "closed".
            # Saying "CLOSED" without having been able to check means lying in the reassuring
            # direction. The exit code says the same thing as the text, so a script that only
            # checks `$?` is not told "closed" either — bash does the same since its own
            # unknown branch landed.
            if ($state -eq 'unknown') {
                # Unelevated is the overwhelmingly common reason Get-DiskImage says nothing, and
                # "could not determine" leaves the user with no next step. Same shape as the
                # BitLocker line in `check`: name the missing ingredient, keep the refusal.
                if (-not (Test-StElevated) -and $env:ST_ASSUME_ELEVATED -ne '1') {
                    Write-StWarn (T 'vault_status_need_admin' $vaultPath)
                } else {
                    Write-StWarn (T 'vault_status_unknown' $vaultPath)
                }
                Stop-StCommand
            } elseif ($state -eq 'mounted') {
                # The real volume, not a guess: the letter is picked dynamically at open.
                $curRoot = Get-StMountedVaultRoot -Path $vaultPath
                $mount = $curRoot
                if (-not $mount) { $mount = Read-StVaultMount -VaultPath $vaultPath }
                if (-not $mount) { $mount = $vaultPath }
                # Attached is not the same as open: a failed unlock leaves the vhdx attached and
                # LOCKED, a create that died on Enable-BitLocker leaves it attached and PLAINTEXT.
                # Both used to print "OPEN" — reassuring and false. 'unknown' (VeraCrypt, no
                # cmdlets) keeps the old wording: no verdict without evidence.
                # Asked about the volume we actually have, never about $mount: the sidecar letter
                # is from an older mount and may now belong to somebody else's volume, and the
                # container path is not a mount point at all.
                $probe = if ($curRoot) { $curRoot } else { Get-StVaultVolumePath -Path $vaultPath }
                switch (Get-StVaultProtection -MountRoot $probe) {
                    'locked'      { Write-StWarn (T 'vault_status_locked' $probe) }
                    'unencrypted' { Write-StWarn (T 'vault_status_unencrypted' $probe) }
                    default       { Write-StInfo (T 'vault_status_open' $mount) }
                }
            } else {
                Write-StInfo (T 'vault_status_closed' $vaultPath)
            }
        }
        default {
            Write-StErr (T 'vault_usage'); Stop-StCommand
        }
    }
}

function Show-StUsage {
    Write-Output (T 'usage')
}

# Subcommand dispatcher. Commands throw StExit on error — we catch and exit.
function Invoke-Main {
    param([string[]]$Argv)
    try {
        # Internal: this is the script re-entered through UAC by Invoke-StSelfElevated. The
        # sentinel is cut here and never reaches the dispatch, so `_elevated` is not a command.
        $script:ST_ELEVATED_CHILD = $false
        if ($Argv -and $Argv.Count -ge 1 -and $Argv[0] -eq '_elevated') {
            $script:ST_ELEVATED_CHILD = $true
            $Argv = @(if ($Argv.Count -ge 2) { $Argv[1..($Argv.Count - 1)] } else { @() })
        }
        # The arguments as given, before --yes is cut: this is what the elevated copy re-runs.
        $script:ST_ARGV = @($Argv)
        # #14: --yes is the global confirmation flag. Cut it from args, set script scope.
        $script:ST_ASSUME_YES_FLAG = $false
        if ($Argv -and ($Argv -contains '--yes')) {
            $script:ST_ASSUME_YES_FLAG = $true
            $Argv = @($Argv | Where-Object { $_ -ne '--yes' })
        }
        $cmd = if ($Argv -and $Argv.Count -ge 1) { $Argv[0] } else { '' }
        if (-not $cmd) { Show-StUsage; exit 1 }
        # The outer @() is mandatory: if-as-expression unwraps a one-element
        # array into a scalar string, and indexing would yield the first CHARACTER, not the argument.
        $rest = @(if ($Argv.Count -ge 2) { $Argv[1..($Argv.Count - 1)] } else { @() })

        # Aliases -v/--version/-h/--help — parity with bash: a user coming from the
        # macOS version or plain habit must not get "Unknown command".
        switch ($cmd) {
            { $_ -in @('version', '-v', '--version') } { Invoke-StVersion; break }
            { $_ -in @('help', '-h', '--help') }       { Show-StUsage; break }
            'check'   { Invoke-StCheck }
            'setup'   { Invoke-StSetup }
            'shred'   { Invoke-StShred -Paths $rest }
            'empty'   { Invoke-StEmpty }
            'vault'   { Invoke-StVault -VaultArgs $rest }
            default {
                Write-StErr (T 'unknown_cmd' $cmd)
                Show-StUsage
                exit 1
            }
        }
    } catch [StExit] {
        exit $_.Exception.Code
    } finally {
        # The elevated copy owns its console window, and that window dies with the process -
        # taking the output with it. Held open in `finally`, so a command that ENDED IN AN ERROR
        # gets read too: that is the message the user needs most.
        if ($script:ST_ELEVATED_CHILD) {
            [Console]::Out.Write("$(T 'elev_close') ")
            [Console]::In.ReadLine() | Out-Null
        }
    }
}

# --- dot-source guard ---
# On dot-source ($MyInvocation.InvocationName -eq '.') or ST_NO_MAIN=1 the dispatcher
# does NOT run — only the functions are defined (needed for Pester).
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
    try { Invoke-Main -Argv $args }
    finally { if ($enc0) { try { [Console]::OutputEncoding = $enc0 } catch { } } }
}
