# seedsplit.ps1 — distribute a secret into shares (Shamir Secret Sharing), Windows port (BETA).
# Mirror of the macOS version (bash). Baseline: Windows PowerShell 5.1 (no PS7-only syntax).
#
# Compatibility with the bash version is BYTE-FOR-BYTE: same SSS3 share format, same GF(256)
# tables (generator 0x03, reducing polynomial 0x11b), same integrity wrapper
# (0x55 | len(2B BE) | secret | tag(16B = first 16 bytes of sha256)). A share created on macOS
# reassembles on Windows and vice versa — the KAT set from the bash tests verifies this in Pester.
#
# HONESTLY (as in the bash version): share quality = RNG quality (we use the OS crypto-RNG,
# not something home-grown); the secret is read from stdin/--file, NEVER from argv (argv is
# visible in the process list); shares are exactly as safe as how you STORE and DISTRIBUTE
# them; NO compatibility with SLIP-39 / hardware wallets YET. See README "Scope & limitations".
#
# BETA: the logic is covered by Pester (including KAT cross-compatibility with macOS shares);
# behavior on real hardware with exotic locales/consoles is not widely road-tested.
#
# Data output (shares, secret, version) goes to stdout via Write-Output / raw stream — so that
# `seedsplit split > shares.txt` and pipes work (Write-Host in PS 5.1 does not reach stdout).

$VERSION = '0.5.13'

# --- locale: en by default; ru / uk — if ST_LANG or the system UI locale starts with it ---
function Get-SsLocale {
    $want = if ($env:ST_LANG) { $env:ST_LANG } else { $PSUICulture }
    if ($want -match '^(?i)ru') { return 'ru' }
    if ($want -match '^(?i)uk') { return 'uk' }
    return 'en'
}
$script:SS_LOCALE = if ($env:ST_LOCALE) { $env:ST_LOCALE } else { Get-SsLocale }

# --- output helpers: errors/warnings to stderr, data — via Write-Output at the caller ---
function Write-SsWarn { param([string]$Msg) [Console]::Error.WriteLine("[!] $Msg") }
# SS_QUIET_ERR: silencer for split's internal self-check (mirror of bash `2>/dev/null`) —
# combine-path diagnostics must not leak to stderr while checking the GENERATED shares.
function Write-SsErr  { param([string]$Msg) if ($script:SS_QUIET_ERR) { return }; [Console]::Error.WriteLine("[x] $Msg") }

# --- exit via an exception (Pester-safe: does not kill the host session) ---
class SsExit : System.Exception {
    [int]$Code
    SsExit([int]$code) : base("SsExit:$code") { $this.Code = $code }
}
function Stop-SsCommand { param([int]$Code = 1) throw [SsExit]::new($Code) }

# --- i18n (seedsplit message taxonomy; mirror of bash t()) ---
function T {
    param([string]$Key, [string]$A, [string]$B)
    $loc = $script:SS_LOCALE
    switch ("${loc}:${Key}") {
        'en:unknown_cmd'          { return "Unknown command: $A" }
        'ru:unknown_cmd'          { return "Неизвестная команда: $A" }
        'uk:unknown_cmd'          { return "Невідома команда: $A" }
        'en:split_bad_arg'        { return "split: unknown argument: $A" }
        'ru:split_bad_arg'        { return "split: неизвестный аргумент: $A" }
        'uk:split_bad_arg'        { return "split: невідомий аргумент: $A" }
        'en:split_file_unreadable'{ return "split: file not readable: $A" }
        'ru:split_file_unreadable'{ return "split: файл недоступен: $A" }
        'uk:split_file_unreadable'{ return "split: файл недоступний: $A" }
        'en:split_empty_secret'   { return 'split: empty secret (feed it via stdin or --file)' }
        'ru:split_empty_secret'   { return 'split: пустой секрет (подай через stdin или --file)' }
        'uk:split_empty_secret'   { return 'split: порожній секрет (подай через stdin або --file)' }
        'en:split_prompt'         { return 'Secret to split (not echoed; Enter when done)' }
        'ru:split_prompt'         { return 'Секрет для разбиения (ввод не отображается; Enter — готово)' }
        'uk:split_prompt'         { return 'Секрет для розбиття (введення не відображається; Enter — готово)' }
        'en:split_nt_not_num'     { return 'split: -n/-t must be numbers' }
        'ru:split_nt_not_num'     { return 'split: -n/-t должны быть числами' }
        'uk:split_nt_not_num'     { return 'split: -n/-t мають бути числами' }
        'en:split_t_min'          { return 'split: threshold -t must be >=2 (else a share equals the whole secret)' }
        'ru:split_t_min'          { return 'split: порог -t должен быть >=2 (иначе доля = весь секрет)' }
        'uk:split_t_min'          { return 'split: поріг -t має бути >=2 (інакше частка = увесь секрет)' }
        'en:split_n_lt_t'         { return "split: number of shares -n ($A) must be >= threshold -t ($B)" }
        'ru:split_n_lt_t'         { return "split: число долей -n ($A) должно быть >= порога -t ($B)" }
        'uk:split_n_lt_t'         { return "split: кількість часток -n ($A) має бути >= порога -t ($B)" }
        'en:split_n_max'          { return 'split: -n cannot exceed 255 (GF(256) evaluation points)' }
        'ru:split_n_max'          { return 'split: -n не может превышать 255 (точки оценки GF(256))' }
        'uk:split_n_max'          { return 'split: -n не може перевищувати 255 (точки оцінки GF(256))' }
        'en:split_secret_big'     { return 'split: secret too large (>65535 bytes)' }
        'ru:split_secret_big'     { return 'split: секрет слишком большой (>65535 байт)' }
        'uk:split_secret_big'     { return 'split: секрет завеликий (>65535 байт)' }
        'en:split_selfcheck_fail' { return 'split: internal self-check FAILED — the generated shares do not reconstruct the secret. Nothing was printed; do NOT rely on any partial output. Please re-run and report this.' }
        'ru:split_selfcheck_fail' { return 'split: внутренняя self-проверка НЕ ПРОШЛА — сгенерированные доли не собирают секрет. Ничего не напечатано; НЕ полагайся на частичный вывод. Перезапусти и сообщи об этом.' }
        'uk:split_selfcheck_fail' { return 'split: внутрішня самоперевірка НЕ ПРОЙДЕНА — згенеровані частки не збирають секрет. Нічого не надруковано; НЕ покладайся на частковий вивід. Перезапусти й повідом про це.' }
        'en:combine_not_sss2'     { return "combine: line does not look like an SSS2/SSS3 share: $A" }
        'ru:combine_not_sss2'     { return "combine: строка не похожа на долю формата SSS2/SSS3: $A" }
        'uk:combine_not_sss2'     { return "combine: рядок не схожий на частку формату SSS2/SSS3: $A" }
        'en:combine_bad_parity'   { return "combine: share x=${A} has a parity field of the wrong length — the share is readable but cannot be repaired. Re-copy it from the paper." }
        'ru:combine_bad_parity'   { return "combine: у доли x=${A} поле parity неверной длины — доля читается, но чинить её нечем. Перепиши её с бумаги заново." }
        'uk:combine_bad_parity'   { return "combine: у частки x=${A} поле parity має неправильну довжину — частка читається, але виправити її нічим. Перепиши її з паперу наново." }
        'en:combine_repaired'     { return "share x=${A}: ${B} mistyped byte(s) corrected from the parity field." }
        'ru:combine_repaired'     { return "доля x=${A}: по parity исправлено байт с опечаткой: ${B}." }
        'uk:combine_repaired'     { return "частка x=${A}: за parity виправлено байтів з одруківкою: ${B}." }
        'en:combine_unrepairable' { return "combine: share x=${A} is damaged beyond what the parity field can fix (SSS3 corrects up to 2 mistyped bytes per share). Re-copy it from the paper." }
        'ru:combine_unrepairable' { return "combine: доля x=${A} повреждена сильнее, чем чинит parity (SSS3 исправляет до 2 байт с опечаткой на долю). Перепиши её с бумаги заново." }
        'uk:combine_unrepairable' { return "combine: частка x=${A} пошкоджена сильніше, ніж виправляє parity (SSS3 виправляє до 2 байтів з одруківкою на частку). Перепиши її з паперу наново." }
        'en:combine_corrupt'      { return "combine: share corrupted (checksum mismatch): x=$A" }
        'ru:combine_corrupt'      { return "combine: доля повреждена (контрольная сумма не сошлась): x=$A" }
        'uk:combine_corrupt'      { return "combine: частка пошкоджена (контрольна сума не збіглася): x=$A" }
        'en:combine_bad_x'        { return "combine: invalid share index x=$A" }
        'ru:combine_bad_x'        { return "combine: недопустимый номер доли x=$A" }
        'uk:combine_bad_x'        { return "combine: неприпустимий номер частки x=$A" }
        'en:combine_diff_splits'  { return "combine: shares from DIFFERENT splits (set-id mismatch: $A != $B)" }
        'ru:combine_diff_splits'  { return "combine: доли от РАЗНЫХ сплитов (set-id не совпал: $A != $B)" }
        'uk:combine_diff_splits'  { return "combine: частки з РІЗНИХ розбиттів (set-id не збігся: $A != $B)" }
        'en:combine_diff_t'       { return "combine: shares declare a different threshold T ($A != $B) — incompatible set" }
        'ru:combine_diff_t'       { return "combine: доли заявляют разный порог T ($A != $B) — несовместимый набор" }
        'uk:combine_diff_t'       { return "combine: частки заявляють різний поріг T ($A != $B) — несумісний набір" }
        'en:combine_dup'          { return "combine: duplicate share x=$A" }
        'ru:combine_dup'          { return "combine: повторяющаяся доля x=$A" }
        'uk:combine_dup'          { return "combine: частка x=$A повторюється" }
        'en:combine_diff_len'     { return 'combine: shares of different length — incompatible set' }
        'ru:combine_diff_len'     { return 'combine: доли разной длины — несовместимый набор' }
        'uk:combine_diff_len'     { return 'combine: частки різної довжини — несумісний набір' }
        'en:combine_no_shares'    { return 'combine: no shares provided' }
        'ru:combine_no_shares'    { return 'combine: не подано ни одной доли' }
        'uk:combine_no_shares'    { return 'combine: не подано жодної частки' }
        'en:combine_below'        { return "combine: below threshold — need at least $A shares, got $B" }
        'ru:combine_below'        { return "combine: ниже порога — нужно минимум $A долей, подано $B" }
        'uk:combine_below'        { return "combine: нижче порога — потрібно щонайменше $A часток, подано $B" }
        'en:combine_coincident'   { return 'combine: coincident share points' }
        'ru:combine_coincident'   { return 'combine: совпадающие точки долей' }
        'uk:combine_coincident'   { return 'combine: збігаються точки часток' }
        'en:combine_integrity'    { return 'combine: reconstruction failed the integrity check (corrupted shares or incompatible set)' }
        'ru:combine_integrity'    { return 'combine: восстановление не прошло проверку целостности (повреждение долей или несовместимый набор)' }
        'uk:combine_integrity'    { return 'combine: відновлення не пройшло перевірку цілісності (пошкоджені частки або несумісний набір)' }
        'en:verify_ok'            { return "verify: shares are consistent, the secret is recoverable ($A bytes). The secret is NOT shown." }
        'ru:verify_ok'            { return "verify: доли согласованы, секрет восстановим ($A байт). Секрет НЕ показан." }
        'uk:verify_ok'            { return "verify: частки узгоджені, секрет відновлюваний ($A байт). Секрет НЕ показано." }
        'en:pp_sealed_win_v2'     { return 'These shares are passphrase-encrypted in the authenticated format (magic SSPP2). The bytes below are the SEALED container, NOT the secret — strip the first 5 bytes, decrypt with: ... | openssl enc -d -aes-256-cbc -pbkdf2 -md sha256 -iter 600000 ; the last 16 bytes of the result are a sha256 tag over the secret - they must match, or the passphrase was wrong.' }
        'ru:pp_sealed_win_v2'     { return 'Доли зашифрованы passphrase в аутентифицированном формате (магия SSPP2). Байты ниже — ЗАПЕЧАТАННЫЙ контейнер, НЕ секрет: убери первые 5 байт и расшифруй ... | openssl enc -d -aes-256-cbc -pbkdf2 -md sha256 -iter 600000 ; последние 16 байт результата — sha256-тег секрета, он обязан совпасть, иначе passphrase неверный.' }
        'uk:pp_sealed_win_v2'     { return 'Частки зашифровано passphrase в автентифікованому форматі (магія SSPP2). Байти нижче — ЗАПЕЧАТАНИЙ контейнер, НЕ секрет: прибери перші 5 байтів і розшифруй ... | openssl enc -d -aes-256-cbc -pbkdf2 -md sha256 -iter 600000 ; останні 16 байтів результату — sha256-тег секрету, він мусить збігтися, інакше passphrase неправильний.' }
        'en:pp_sealed_win_v1'     { return 'These shares are passphrase-encrypted in the authenticated format (magic SSPP1). The bytes below are the SEALED container, NOT the secret — strip the first 5 bytes, decrypt with: ... | openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 ; the last 16 bytes of the result are a sha256 tag over the secret - they must match, or the passphrase was wrong.' }
        'ru:pp_sealed_win_v1'     { return 'Доли зашифрованы passphrase в аутентифицированном формате (магия SSPP1). Байты ниже — ЗАПЕЧАТАННЫЙ контейнер, НЕ секрет: убери первые 5 байт и расшифруй ... | openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 ; последние 16 байт результата — sha256-тег секрета, он обязан совпасть, иначе passphrase неверный.' }
        'uk:pp_sealed_win_v1'     { return 'Частки зашифровано passphrase в автентифікованому форматі (магія SSPP1). Байти нижче — ЗАПЕЧАТАНИЙ контейнер, НЕ секрет: прибери перші 5 байтів і розшифруй ... | openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 ; останні 16 байтів результату — sha256-тег секрету, він мусить збігтися, інакше passphrase неправильний.' }
        'en:pp_sealed_win'        { return 'These shares are passphrase-encrypted (openssl AES-256-CBC/PBKDF2, created with -p). The bytes below are the SEALED container, NOT the secret — decrypt them: ... | openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000' }
        'ru:pp_sealed_win'        { return 'Доли зашифрованы passphrase (openssl AES-256-CBC/PBKDF2, сделаны с -p). Байты ниже — ЗАПЕЧАТАННЫЙ контейнер, НЕ секрет — расшифруй: ... | openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000' }
        'uk:pp_sealed_win'        { return 'Частки зашифровано passphrase (openssl AES-256-CBC/PBKDF2, створено з -p). Байти нижче — ЗАПЕЧАТАНИЙ контейнер, НЕ секрет — розшифруй: ... | openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000' }
        default                   { return $Key }
    }
}

function Get-SsUsage {
    if ($script:SS_LOCALE -eq 'uk') {
        return @'
Usage: seedsplit <command> [args]

Commands:
  split [-n N] [-t T] [--file F]   Розбити секрет (зі stdin або --file) на N часток;
                                   будь-які T відновлюють його. Типово: -n 3 -t 2.
  combine [FILE...]                Відновити секрет із >=T часток
                                   (читає зі stdin по рядку на частку або з FILE).
  verify  [FILE...]                Перевірити відновлюваність із >=T часток БЕЗ друку секрету.
  version                          Показати версію

Секрет читається зі stdin/--file, НІКОЛИ з argv (argv видно в списку процесів).
seedsplit ПОКИ НЕ сумісний зі SLIP-39 / апаратними гаманцями — рішення на майбутній пак.
Частки безпечні рівно настільки, наскільки безпечно ти їх зберігаєш.
'@
    }
    if ($script:SS_LOCALE -eq 'ru') {
        return @'
Usage: seedsplit <command> [args]

Commands:
  split [-n N] [-t T] [--file F]   Разбить секрет (из stdin или --file) на N долей;
                                   любые T восстанавливают его. По умолчанию: -n 3 -t 2.
  combine [FILE...]                Восстановить секрет из >=T долей
                                   (читает из stdin по строке на долю, либо из FILE).
  verify  [FILE...]                Проверить восстановимость из >=T долей БЕЗ печати секрета.
  version                          Показать версию

Секрет читается из stdin/--file, НИКОГДА из argv (argv виден в списке процессов).
seedsplit ПОКА не совместим со SLIP-39 / аппаратными кошельками — решение на будущий пак.
Доли безопасны ровно настолько, насколько безопасно ты их хранишь.
'@
    }
    return @'
Usage: seedsplit <command> [args]

Commands:
  split [-n N] [-t T] [--file F]   Split a secret (from stdin or --file) into N
                                   shares; any T reconstruct it. Default: -n 3 -t 2.
  combine [FILE...]                Reconstruct the secret from >=T shares
                                   (read from stdin, one per line, or from FILEs).
  verify  [FILE...]                Check that >=T shares reconstruct WITHOUT printing the secret.
  version                          Show the version

Secret is read from stdin/--file, NEVER argv (argv is visible in the process list).
seedsplit does NOT yet interoperate with SLIP-39 / hardware wallets — a later scope decision.
Shares are only as safe as where you store them.
'@
}

# === byte/hash primitives ===

# All bytes of stdin (raw, no newline translation). The secret may be binary.
function Read-SsStdinBytes {
    $stdin = [Console]::OpenStandardInput()
    $ms = New-Object System.IO.MemoryStream
    try {
        $buf = New-Object byte[] 4096
        while ($true) {
            $read = $stdin.Read($buf, 0, $buf.Length)
            if ($read -le 0) { break }
            $ms.Write($buf, 0, $read)
        }
        return ,$ms.ToArray()
    } finally { $ms.Dispose() }
}

# Raw bytes to stdout without a newline/re-encoding (matters for a binary secret).
function Write-SsStdoutBytes {
    param([byte[]]$Bytes)
    $stdout = [Console]::OpenStandardOutput()
    if ($Bytes.Length -gt 0) { $stdout.Write($Bytes, 0, $Bytes.Length) }
    $stdout.Flush()
}

# sha256(bytes) → lowercase hex (like shasum/sha256sum).
function Get-SsSha256Hex {
    param([byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $h = $sha.ComputeHash($Bytes)
        $sb = New-Object System.Text.StringBuilder
        foreach ($b in $h) { [void]$sb.Append($b.ToString('x2')) }
        return $sb.ToString()
    } finally { $sha.Dispose() }
}

function ConvertTo-SsHex {
    param([byte[]]$Bytes)
    $sb = New-Object System.Text.StringBuilder
    foreach ($b in $Bytes) { [void]$sb.Append($b.ToString('x2')) }
    return $sb.ToString()
}

function ConvertFrom-SsHex {
    param([string]$Hex)
    $n = [int]($Hex.Length / 2)
    $bytes = New-Object byte[] $n
    for ($i = 0; $i -lt $n; $i++) {
        $bytes[$i] = [Convert]::ToByte($Hex.Substring($i * 2, 2), 16)
    }
    return ,$bytes
}

# === GF(256): GF_EXP[i]=g^i (g=3), GF_LOG[v]=i. Reducing polynomial 0x11b (AES). ===
$script:GF_EXP = $null
$script:GF_LOG = $null
function Initialize-SsGF {
    $script:GF_EXP = New-Object int[] 256
    $script:GF_LOG = New-Object int[] 256
    $x = 1
    for ($i = 0; $i -lt 255; $i++) {
        $script:GF_EXP[$i] = $x
        $script:GF_LOG[$x] = $i
        $tt = ($x -shl 1) -band 0xff           # xtime(x) = x*2 in GF
        if ($x -band 0x80) { $tt = $tt -bxor 0x1b }
        $x = $tt -bxor $x                        # x*3 = xtime(x) XOR x
    }
}
function Get-SsGFMul {
    param([int]$A, [int]$B)
    if ($A -eq 0 -or $B -eq 0) { return 0 }
    return $script:GF_EXP[($script:GF_LOG[$A] + $script:GF_LOG[$B]) % 255]
}
function Get-SsGFInv {
    param([int]$A)   # A != 0 is guaranteed by the caller (coincident-points check)
    return $script:GF_EXP[(255 - $script:GF_LOG[$A]) % 255]
}

# === Reed-Solomon: correcting typos in a share copied back from paper (SSS3 format) ===
# BYTE-FOR-BYTE mirror of the bash implementation: same GF(256), same generator polynomial,
# same 4 parity bytes per chunk of <=251 bytes. Corrects up to two wrong bytes per chunk;
# a typo in the structural part of the share (setid/T/x) is not corrected — chk4 catches it.
# The decoder is Peterson for t<=2 + root search (equivalent to BM on four syndromes).
$script:RS_PARITY = 4
$script:RS_CHUNK  = 251

# Generator polynomial g(x) = (x+a^0)(x+a^1)(x+a^2)(x+a^3), descending order, G[0]=1.
function Get-SsRsGen {
    $g = @(1)
    for ($i = 0; $i -lt $script:RS_PARITY; $i++) {
        $ai = $script:GF_EXP[$i]
        $ng = New-Object int[] ($g.Count + 1)
        for ($j = 0; $j -lt $g.Count; $j++) {
            $ng[$j]     = $ng[$j] -bxor $g[$j]                       # multiplication by x
            $ng[$j + 1] = $ng[$j + 1] -bxor (Get-SsGFMul $g[$j] $ai)
        }
        $g = $ng
    }
    return $g
}

# Parity for a message (bytes, most significant first) — the remainder of msg*x^4 modulo g.
function Get-SsRsParity {
    param([int[]]$Msg)
    $g = Get-SsRsGen
    $k = $Msg.Count
    $w = New-Object int[] ($k + $script:RS_PARITY)
    for ($i = 0; $i -lt $k; $i++) { $w[$i] = $Msg[$i] }
    for ($i = 0; $i -lt $k; $i++) {
        $coef = $w[$i]
        if ($coef -eq 0) { continue }
        for ($j = 1; $j -le $script:RS_PARITY; $j++) {
            $w[$i + $j] = $w[$i + $j] -bxor (Get-SsGFMul $g[$j] $coef)
        }
    }
    $par = New-Object int[] $script:RS_PARITY
    for ($i = 0; $i -lt $script:RS_PARITY; $i++) { $par[$i] = $w[$k + $i] }
    return ,$par
}

# Syndromes of the codeword: S_i = CW(a^i). All zeros → no errors.
function Get-SsRsSyndromes {
    param([int[]]$Cw)
    $syn = New-Object int[] $script:RS_PARITY
    for ($i = 0; $i -lt $script:RS_PARITY; $i++) {
        $xi = $script:GF_EXP[$i]; $acc = 0
        foreach ($c in $Cw) { $acc = (Get-SsGFMul $acc $xi) -bxor $c }   # Horner's scheme
        $syn[$i] = $acc
    }
    return ,$syn
}

# Correct up to two byte errors. Returns @{ Ok = $true/$false; Cw = ...; Fixed = N }.
# Ok=$false — uncorrectable (honest refusal; we never silently return a wrong word).
function Repair-SsRsCodeword {
    param([int[]]$Cw)
    $cw = @($Cw)
    $n = $cw.Count
    $syn = Get-SsRsSyndromes $cw
    $s0 = $syn[0]; $s1 = $syn[1]; $s2 = $syn[2]; $s3 = $syn[3]
    if ($s0 -eq 0 -and $s1 -eq 0 -and $s2 -eq 0 -and $s3 -eq 0) {
        return @{ Ok = $true; Cw = $cw; Fixed = 0 }
    }

    # --- one error: e = S0, X = S1/S0; verified against S2 and S3 ---
    if ($s0 -ne 0) {
        $X = Get-SsGFMul $s1 (Get-SsGFInv $s0)
        $e = $s0; $ok = $true
        if ((Get-SsGFMul $e $X) -ne $s1) { $ok = $false }
        $x2 = Get-SsGFMul $X $X
        if ((Get-SsGFMul $e $x2) -ne $s2) { $ok = $false }
        $x3 = Get-SsGFMul $x2 $X
        if ((Get-SsGFMul $e $x3) -ne $s3) { $ok = $false }
        if ($ok -and $X -ne 0) {
            $p = $n - 1 - $script:GF_LOG[$X]
            if ($p -ge 0 -and $p -lt $n) {
                $cw[$p] = $cw[$p] -bxor $e
                $chk = Get-SsRsSyndromes $cw
                if ($chk[0] -eq 0 -and $chk[1] -eq 0 -and $chk[2] -eq 0 -and $chk[3] -eq 0) {
                    return @{ Ok = $true; Cw = $cw; Fixed = 1 }
                }
                return @{ Ok = $false; Cw = $cw; Fixed = 0 }
            }
        }
    }

    # --- two errors (Peterson) ---
    $d = (Get-SsGFMul $s1 $s1) -bxor (Get-SsGFMul $s0 $s2)
    if ($d -eq 0) { return @{ Ok = $false; Cw = $cw; Fixed = 0 } }
    $invd = Get-SsGFInv $d
    $l1 = Get-SsGFMul (((Get-SsGFMul $s2 $s1) -bxor (Get-SsGFMul $s0 $s3))) $invd
    $l2 = Get-SsGFMul (((Get-SsGFMul $s1 $s3) -bxor (Get-SsGFMul $s2 $s2))) $invd

    $pos = New-Object 'System.Collections.Generic.List[int]'
    $xv  = New-Object 'System.Collections.Generic.List[int]'
    for ($p = 0; $p -lt $n; $p++) {
        $Xp = $script:GF_EXP[($n - 1 - $p) % 255]
        $z = Get-SsGFInv $Xp
        $v = 1 -bxor (Get-SsGFMul $l1 $z)
        $v = $v -bxor (Get-SsGFMul $l2 (Get-SsGFMul $z $z))
        if ($v -eq 0) { $pos.Add($p); $xv.Add($Xp) }
    }
    if ($pos.Count -ne 2) { return @{ Ok = $false; Cw = $cw; Fixed = 0 } }

    $X1 = $xv[0]; $X2 = $xv[1]
    $den = $X1 -bxor $X2
    if ($den -eq 0) { return @{ Ok = $false; Cw = $cw; Fixed = 0 } }
    $e1 = Get-SsGFMul ($s1 -bxor (Get-SsGFMul $s0 $X2)) (Get-SsGFInv $den)
    $e2 = $s0 -bxor $e1
    if ($e1 -eq 0 -or $e2 -eq 0) { return @{ Ok = $false; Cw = $cw; Fixed = 0 } }
    $cw[$pos[0]] = $cw[$pos[0]] -bxor $e1
    $cw[$pos[1]] = $cw[$pos[1]] -bxor $e2
    $chk2 = Get-SsRsSyndromes $cw
    if ($chk2[0] -eq 0 -and $chk2[1] -eq 0 -and $chk2[2] -eq 0 -and $chk2[3] -eq 0) {
        return @{ Ok = $true; Cw = $cw; Fixed = 2 }
    }
    return @{ Ok = $false; Cw = $cw; Fixed = 0 }
}

# payload hex → parity hex (in chunks of RS_CHUNK bytes).
function Get-SsRsParityHex {
    param([string]$Hex)
    Initialize-SsGF
    $total = [int]($Hex.Length / 2); $off = 0; $out = ''
    while ($off -lt $total) {
        $take = [Math]::Min($script:RS_CHUNK, $total - $off)
        $msg = New-Object int[] $take
        for ($i = 0; $i -lt $take; $i++) { $msg[$i] = [Convert]::ToInt32($Hex.Substring(($off + $i) * 2, 2), 16) }
        foreach ($b in (Get-SsRsParity $msg)) { $out += '{0:x2}' -f $b }
        $off += $take
    }
    return $out
}

# payload hex + parity hex → @{ Ok; Hex; Par; Fixed }. Ok=$false — the decoder did not converge.
# Par is always returned: a typo could have landed in the parity field itself, in which case
# it is the parity that must be repaired (otherwise chk4 would compare against the still
# corrupted par and the repair would never count).
function Repair-SsRsHex {
    param([string]$Hex, [string]$Par)
    Initialize-SsGF
    $total = [int]($Hex.Length / 2); $off = 0; $ci = 0; $out = ''; $outPar = ''; $fixed = 0
    $chunks = [int][Math]::Ceiling($total / [double]$script:RS_CHUNK)
    if ($Par.Length -ne $chunks * $script:RS_PARITY * 2) { return @{ Ok = $false; Hex = $Hex; Par = $Par; Fixed = 0 } }
    while ($off -lt $total) {
        $take = [Math]::Min($script:RS_CHUNK, $total - $off)
        $cw = New-Object int[] ($take + $script:RS_PARITY)
        for ($i = 0; $i -lt $take; $i++) { $cw[$i] = [Convert]::ToInt32($Hex.Substring(($off + $i) * 2, 2), 16) }
        for ($i = 0; $i -lt $script:RS_PARITY; $i++) {
            $cw[$take + $i] = [Convert]::ToInt32($Par.Substring(($ci * $script:RS_PARITY + $i) * 2, 2), 16)
        }
        $r = Repair-SsRsCodeword $cw
        if (-not $r.Ok) { return @{ Ok = $false; Hex = $Hex; Par = $Par; Fixed = 0 } }
        $fixed += $r.Fixed
        for ($i = 0; $i -lt $take; $i++) { $out += '{0:x2}' -f $r.Cw[$i] }
        for ($i = 0; $i -lt $script:RS_PARITY; $i++) { $outPar += '{0:x2}' -f $r.Cw[$take + $i] }
        $off += $take; $ci++
    }
    return @{ Ok = $true; Hex = $out; Par = $outPar; Fixed = $fixed }
}

# === split ===
function Invoke-SsSplit {
    param([string[]]$ArgList)
    $n = 3; $t = 2; $file = ''
    $i = 0
    while ($i -lt $ArgList.Count) {
        switch ($ArgList[$i]) {
            { $_ -in '-n','--shares' }    { $n = $ArgList[$i + 1]; $i += 2 }
            { $_ -in '-t','--threshold' } { $t = $ArgList[$i + 1]; $i += 2 }
            '--file'                      { $file = $ArgList[$i + 1]; $i += 2 }
            default { Write-SsErr (T 'split_bad_arg' $ArgList[$i]); Stop-SsCommand 1 }
        }
    }

    # The secret comes from stdin or --file. Never from argv.
    [byte[]]$secret = $null
    if ($file) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            Write-SsErr (T 'split_file_unreadable' $file); Stop-SsCommand 1
        }
        try { $secret = [System.IO.File]::ReadAllBytes($file) }
        catch { Write-SsErr (T 'split_file_unreadable' $file); Stop-SsCommand 1 }
    } elseif (-not [Console]::IsInputRedirected) {
        # Interactive run: without a prompt the command just sat silent waiting for stdin — that
        # read as a hang, and the typed secret stayed in the console scrollback. -AsSecureString
        # gives echo-free input; we unwrap the string and free the BSTR immediately (mirror of the bash port).
        $sec = Read-Host -Prompt (T 'split_prompt') -AsSecureString
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        try { $line = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
        $secret = [Text.Encoding]::UTF8.GetBytes($line)
        $line = $null
    } else {
        $secret = Read-SsStdinBytes
    }
    if ($null -eq $secret -or $secret.Length -eq 0) {
        Write-SsErr (T 'split_empty_secret'); Stop-SsCommand 1
    }

    if (-not ("$n" -match '^[0-9]+$') -or -not ("$t" -match '^[0-9]+$')) {
        Write-SsErr (T 'split_nt_not_num'); Stop-SsCommand 1
    }
    $n = [int]$n; $t = [int]$t
    if ($t -lt 2)   { Write-SsErr (T 'split_t_min'); Stop-SsCommand 1 }
    if ($n -lt $t)  { Write-SsErr (T 'split_n_lt_t' "$n" "$t"); Stop-SsCommand 1 }
    if ($n -gt 255) { Write-SsErr (T 'split_n_max'); Stop-SsCommand 1 }

    $L = $secret.Length
    if ($L -gt 65535) { Write-SsErr (T 'split_secret_big'); Stop-SsCommand 1 }

    # Random set-id (4-byte nonce) — NOT derived from the secret (otherwise a confirmation oracle).
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $setidBytes = New-Object byte[] 4
        $rng.GetBytes($setidBytes)
        $setidHex = ConvertTo-SsHex $setidBytes

        # Integrity wrapper: 0x55 | len(2B BE) | secret | tag(16B = first 16 bytes of sha256(core)).
        $hi = [int]($L -shr 8); $lo = [int]($L -band 0xff)
        $core = New-Object 'System.Collections.Generic.List[byte]'
        $core.Add([byte]0x55); $core.Add([byte]$hi); $core.Add([byte]$lo)
        $core.AddRange($secret)
        $coreArr = $core.ToArray()
        $tagHex = (Get-SsSha256Hex $coreArr).Substring(0, 32)
        $payloadHex = (ConvertTo-SsHex $coreArr) + $tagHex
        $P = ConvertFrom-SsHex $payloadHex
        $PL = $P.Length

        if ($null -eq $script:GF_EXP) { Initialize-SsGF }

        # (t-1) random bytes per payload byte — the higher coefficients of the polynomials.
        $need = ($t - 1) * $PL
        $rand = New-Object byte[] ([Math]::Max($need, 1))
        if ($need -gt 0) { $rng.GetBytes($rand) }

        # Y[x] accumulates the hex string of each share x=1..n.
        $Y = New-Object string[] ($n + 1)
        for ($x = 1; $x -le $n; $x++) { $Y[$x] = '' }

        $ri = 0
        for ($k = 0; $k -lt $PL; $k++) {
            # Polynomial coefficients for byte k: C[0]=the secret, C[1..t-1]=random.
            $C = New-Object int[] $t
            $C[0] = [int]$P[$k]
            for ($j = 1; $j -lt $t; $j++) { $C[$j] = [int]$rand[$ri]; $ri++ }
            for ($x = 1; $x -le $n; $x++) {
                # Horner: ev = C[t-1]; ev = ev*x XOR C[j], j=t-2..0.
                # IMPORTANT: PowerShell is case-insensitive about names — do NOT call the scalar $y,
                # or it collapses into the share array $Y and clobbers it (in bash case matters).
                $ev = $C[$t - 1]
                for ($j = $t - 2; $j -ge 0; $j--) {
                    $ev = Get-SsGFMul $ev $x
                    $ev = $ev -bxor $C[$j]
                }
                $Y[$x] += ([int]$ev).ToString('x2')
            }
        }

        # Share: SSS3-<setid>-<T>-<x>-<hexY>-<par>-<chk4>. par — RS parity over the bytes of hexY
        # (repairs up to 2 typos), chk4 — a quick integrity check of the whole line. Mirror of bash.
        $shares = New-Object 'System.Collections.Generic.List[string]'
        for ($x = 1; $x -le $n; $x++) {
            $par = Get-SsRsParityHex $Y[$x]
            $body = "SSS3-$setidHex-$t-$x-$($Y[$x])-$par"
            $chk = (Get-SsSha256Hex ([System.Text.Encoding]::ASCII.GetBytes($body))).Substring(0, 4)
            $shares.Add("$body-$chk")
        }

        # Round-trip self-check BEFORE printing (mirror of bash seedsplit): reconstruct the secret
        # by exactly the same path as combine from the first T shares and compare against the
        # original. Catches any breakage of generation/GF math EARLIER than the user hands out
        # shares and wipes the original seed (AUDIT_2026-08-03 P0-2).
        $scOk = $false
        $script:SS_QUIET_ERR = $true
        try {
            $rec = Get-SsRecoveredSecret -Raw (($shares | Select-Object -First $t) -join "`n")
            $scOk = ((ConvertTo-SsHex $rec) -eq (ConvertTo-SsHex $secret))
        } catch { $scOk = $false } finally { $script:SS_QUIET_ERR = $false }
        if (-not $scOk) { Write-SsErr (T 'split_selfcheck_fail'); Stop-SsCommand 1 }

        foreach ($s in $shares) { Write-Output $s }
    } finally { $rng.Dispose() }
}

# === reconstruction: parsing + ALL checks + Lagrange interpolation at zero ===
# Returns the secret as [byte[]]; on any error prints err and Stop-SsCommand 1.
function Get-SsRecoveredSecret {
    param([string]$Raw)
    if ($null -eq $script:GF_EXP) { Initialize-SsGF }

    $XS = New-Object 'System.Collections.Generic.List[int]'
    $YS = New-Object 'System.Collections.Generic.List[string]'
    $notices = New-Object 'System.Collections.Generic.List[string]'
    $ylen = $null; $tDecl = $null; $setidSeen = $null; $cnt = 0

    foreach ($line in ($Raw -split "`r?`n")) {
        if ([string]::IsNullOrEmpty($line)) { continue }
        $par = ''
        if ($line -match '^SSS3-([0-9a-f]{8})-([0-9]+)-([0-9]+)-([0-9a-f]+)-([0-9a-f]+)-([0-9a-f]{4})$') {
            $fmt = 'SSS3'
            $sid = $Matches[1]; $Tstr = $Matches[2]; $xstr = $Matches[3]
            $yh = $Matches[4]; $par = $Matches[5]; $chk = $Matches[6]
        } elseif ($line -match '^SSS2-([0-9a-f]{8})-([0-9]+)-([0-9]+)-([0-9a-f]+)-([0-9a-f]{4})$') {
            $fmt = 'SSS2'
            $sid = $Matches[1]; $Tstr = $Matches[2]; $xstr = $Matches[3]
            $yh = $Matches[4]; $chk = $Matches[5]
        } else {
            Write-SsErr (T 'combine_not_sss2' $line); Stop-SsCommand 1
        }
        if ($fmt -eq 'SSS3') {
            # The parity length must match the number of chunks: a share can look intact
            # yet be unrepairable — we say so immediately (mirror of bash).
            $chunks = [int][Math]::Ceiling(($yh.Length / 2) / [double]$script:RS_CHUNK)
            if ($par.Length -ne $chunks * $script:RS_PARITY * 2) {
                Write-SsErr (T 'combine_bad_parity' $xstr); Stop-SsCommand 1
            }
            $body = "SSS3-$sid-$Tstr-$xstr-$yh-$par"
        } else { $body = "SSS2-$sid-$Tstr-$xstr-$yh" }
        $want = (Get-SsSha256Hex ([System.Text.Encoding]::ASCII.GetBytes($body))).Substring(0, 4)
        if ($chk -ne $want) {
            # The checksum did not match. SSS3 has parity — repair the longest part of the share,
            # but only if chk4 matches after the fix: RS does not cover setid/T/x, and a wrong x
            # would yield a wrong reconstruction (mirror of bash).
            $repaired = $false
            if ($fmt -eq 'SSS3') {
                $r = Repair-SsRsHex $yh $par
                if ($r.Ok -and $r.Fixed -gt 0) {
                    $tryBody = "SSS3-$sid-$Tstr-$xstr-$($r.Hex)-$($r.Par)"
                    $tryWant = (Get-SsSha256Hex ([System.Text.Encoding]::ASCII.GetBytes($tryBody))).Substring(0, 4)
                    if ($chk -eq $tryWant) {
                        $yh = $r.Hex; $par = $r.Par; $repaired = $true
                        # Accumulate rather than print: "repaired" is appropriate only after the
                        # 128-bit payload tag has matched (mirror of bash).
                        [void]$notices.Add((T 'combine_repaired' $xstr $r.Fixed))
                    }
                }
            }
            if (-not $repaired) {
                if ($fmt -eq 'SSS3') { Write-SsErr (T 'combine_unrepairable' $xstr) }
                else { Write-SsErr (T 'combine_corrupt' $xstr) }
                Stop-SsCommand 1
            }
        }
        $x = [int]$xstr
        if ($x -lt 1 -or $x -gt 255) { Write-SsErr (T 'combine_bad_x' $xstr); Stop-SsCommand 1 }
        if ($null -eq $setidSeen) { $setidSeen = $sid }
        elseif ($sid -ne $setidSeen) { Write-SsErr (T 'combine_diff_splits' $sid $setidSeen); Stop-SsCommand 1 }
        if ($null -eq $tDecl) { $tDecl = $Tstr }
        elseif ($Tstr -ne $tDecl) { Write-SsErr (T 'combine_diff_t' $Tstr $tDecl); Stop-SsCommand 1 }
        if ($XS.Contains($x)) { Write-SsErr (T 'combine_dup' $xstr); Stop-SsCommand 1 }
        if ($null -eq $ylen) { $ylen = $yh.Length }
        if ($yh.Length -ne $ylen) { Write-SsErr (T 'combine_diff_len'); Stop-SsCommand 1 }
        $XS.Add($x); $YS.Add($yh); $cnt++
    }

    if ($cnt -lt 1) { Write-SsErr (T 'combine_no_shares'); Stop-SsCommand 1 }
    if ($null -ne $tDecl -and $cnt -lt [int]$tDecl) {
        Write-SsErr (T 'combine_below' "$tDecl" "$cnt"); Stop-SsCommand 1
    }

    # Lagrange weights at zero: w_i = prod_{j!=i} x_j * inv(x_i XOR x_j).
    $m = $cnt
    $W = New-Object int[] $m
    for ($i = 0; $i -lt $m; $i++) {
        $num = 1; $xi = $XS[$i]
        for ($j = 0; $j -lt $m; $j++) {
            if ($j -eq $i) { continue }
            $xj = $XS[$j]; $den = $xi -bxor $xj
            if ($den -eq 0) { Write-SsErr (T 'combine_coincident'); Stop-SsCommand 1 }
            $num = Get-SsGFMul $num $xj
            $num = Get-SsGFMul $num (Get-SsGFInv $den)
        }
        $W[$i] = $num
    }

    # Reconstruction of each payload byte: acc = XOR_i ( y_i[p] * w_i ).
    $PL = [int]($ylen / 2)
    $payload = New-Object byte[] $PL
    for ($p = 0; $p -lt $PL; $p++) {
        $acc = 0
        for ($i = 0; $i -lt $m; $i++) {
            $yb = [Convert]::ToInt32($YS[$i].Substring($p * 2, 2), 16)
            if ($yb -ne 0) { $acc = $acc -bxor (Get-SsGFMul $yb $W[$i]) }
        }
        $payload[$p] = [byte]$acc
    }

    # Wrapper: magic(0x55) | len(2) | secret | tag(16).
    $failMsg = T 'combine_integrity'
    if ($PL -lt 20) { Write-SsErr $failMsg; Stop-SsCommand 1 }
    if ($payload[0] -ne 0x55) { Write-SsErr $failMsg; Stop-SsCommand 1 }
    $len = ([int]$payload[1] -shl 8) -bor [int]$payload[2]
    if ($PL -ne $len + 19) { Write-SsErr $failMsg; Stop-SsCommand 1 }
    $core = New-Object byte[] ($len + 3)
    [Array]::Copy($payload, 0, $core, 0, $len + 3)
    $tagHave = (ConvertTo-SsHex $payload).Substring(($PL * 2) - 32, 32)
    $tagWant = (Get-SsSha256Hex $core).Substring(0, 32)
    if ($tagHave -ne $tagWant) { Write-SsErr $failMsg; Stop-SsCommand 1 }

    # Integrity confirmed — only now do we report the repaired shares.
    foreach ($n in $notices) { Write-SsWarn $n }

    $secret = New-Object byte[] $len
    [Array]::Copy($payload, 3, $secret, 0, $len)
    return ,$secret
}

# Shares come from FILE arguments (concatenated) or from stdin (text, one share per line).
function Read-SsCombineInput {
    param([string[]]$ArgList)
    if ($ArgList -and $ArgList.Count -ge 1) {
        $parts = @()
        foreach ($f in $ArgList) {
            if (-not (Test-Path -LiteralPath $f -PathType Leaf)) {
                Write-SsErr (T 'split_file_unreadable' $f); Stop-SsCommand 1
            }
            $parts += [System.IO.File]::ReadAllText($f)
        }
        return ($parts -join "`n")
    }
    $bytes = Read-SsStdinBytes
    return [System.Text.Encoding]::UTF8.GetString($bytes)
}

function Invoke-SsCombine {
    param([string[]]$ArgList)
    $raw = Read-SsCombineInput $ArgList
    $secret = Get-SsRecoveredSecret $raw
    # The passphrase-mode container (-p, macOS/Linux). Two shapes: the authenticated format
    # starts with the ASCII magic "SSPP1" (0x53 0x53 0x50 0x50 0x31), the legacy one starts with
    # the bare openssl "Salted__". On Windows we do no auto-decryption (no hard dependency on
    # openssl) — we honestly warn and hand over the container as is, to be decrypted with an
    # openssl pipeline.
    if ($secret.Length -ge 5 -and
        $secret[0] -eq 0x53 -and $secret[1] -eq 0x53 -and $secret[2] -eq 0x50 -and $secret[3] -eq 0x50 -and
        ($secret[4] -eq 0x32 -or $secret[4] -eq 0x31)) {
        # The version byte is the work factor: SSPP2 was written with 600000 iterations, SSPP1
        # with 200000, and openssl stores neither. Handing over the wrong number would look
        # exactly like a wrong passphrase to whoever decrypts this container elsewhere.
        $k = if ($secret[4] -eq 0x32) { 'pp_sealed_win_v2' } else { 'pp_sealed_win_v1' }
        Write-SsWarn (T $k)
    }
    elseif ($secret.Length -ge 8 -and
        $secret[0] -eq 0x53 -and $secret[1] -eq 0x61 -and $secret[2] -eq 0x6C -and $secret[3] -eq 0x74 -and
        $secret[4] -eq 0x65 -and $secret[5] -eq 0x64 -and $secret[6] -eq 0x5F -and $secret[7] -eq 0x5F) {
        Write-SsWarn (T 'pp_sealed_win')
    }
    Write-SsStdoutBytes $secret
}

function Invoke-SsVerify {
    param([string[]]$ArgList)
    $raw = Read-SsCombineInput $ArgList
    $secret = Get-SsRecoveredSecret $raw
    Write-Output (T 'verify_ok' "$($secret.Length)")
}

function Invoke-SsVersion { Write-Output "seedsplit $VERSION (Windows, beta)" }

function Invoke-SsMain {
    param([string[]]$Argv)
    try {
        $cmd = if ($Argv -and $Argv.Count -ge 1) { $Argv[0] } else { '' }
        if (-not $cmd) { Write-Output (Get-SsUsage); exit 1 }
        $rest = @(if ($Argv.Count -ge 2) { $Argv[1..($Argv.Count - 1)] } else { @() })
        switch ($cmd) {
            { $_ -in 'version','-v','--version' } { Invoke-SsVersion }
            { $_ -in 'help','--help','-h' }       { Write-Output (Get-SsUsage) }
            'split'   {
                # Shares are written to stdout with LF (\n) newlines, not CRLF: a share file
                # created on Windows must reassemble with the bash version on macOS unmodified
                # (bash `read -r` would keep the \r and break the share regex). The function
                # returns lines (Write-Output) — convenient for tests; the CLI joins them with \n.
                $lines = @(Invoke-SsSplit -ArgList $rest)
                if ($lines.Count -gt 0) {
                    $text = ($lines -join "`n") + "`n"
                    Write-SsStdoutBytes ([System.Text.Encoding]::ASCII.GetBytes($text))
                }
            }
            'combine' { Invoke-SsCombine -ArgList $rest }
            'verify'  { Invoke-SsVerify  -ArgList $rest }
            default   { Write-SsErr (T 'unknown_cmd' $cmd); [Console]::Error.WriteLine((Get-SsUsage)); exit 1 }
        }
    } catch [SsExit] {
        exit $_.Exception.Code
    }
}

# Dot-source guard: under `. seedsplit.ps1` (Pester) main does NOT run; ST_NO_MAIN=1 silences it too.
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
    try { Invoke-SsMain -Argv $args }
    finally { if ($enc0) { try { [Console]::OutputEncoding = $enc0 } catch { } } }
}
