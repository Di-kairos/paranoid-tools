# Pester 5 — логика vaultwatch.ps1 (Windows-порт). Дот-сорс под ST_NO_MAIN=1: определяет
# функции, не запуская диспетчер. vaultwatch трогает Search/Task Scheduler/BitLocker/VSS,
# поэтому эти примитивы МОКАЮТСЯ: тест проверяет оркестровку (state write/read на start/stop/
# status, TTL-планирование, restore, _ttl_fire, парсинг длительности, hooks). CLI — через pwsh.

BeforeAll {
    $env:ST_NO_MAIN = '1'
    # Неэлевированные пути, которые гоняет сьют, не должны тянуться за UAC: Start-Process
    # -Verb RunAs открыл бы на Windows-раннере настоящий диалог и повесил бы прогон на нём.
    # Снимается только внутри Describe, где обёртка самоэлевации замокана.
    $env:ST_NO_SELF_ELEVATE = '1'
    $script:ScriptPath = Join-Path $PSScriptRoot '..\vaultwatch.ps1'
    . $script:ScriptPath
    Remove-Item Env:\ST_NO_MAIN -ErrorAction SilentlyContinue
}

AfterAll {
    Remove-Item Env:\ST_NO_MAIN -ErrorAction SilentlyContinue
    Remove-Item Env:\ST_NO_SELF_ELEVATE -ErrorAction SilentlyContinue
}

Describe 'duration parsing' {
    It 'parses units and bare seconds' {
        (ConvertFrom-VwDuration '30m') | Should -Be 1800
        (ConvertFrom-VwDuration '2h')  | Should -Be 7200
        (ConvertFrom-VwDuration '45s') | Should -Be 45
        (ConvertFrom-VwDuration '1d')  | Should -Be 86400
        (ConvertFrom-VwDuration '90')  | Should -Be 90
    }
    It 'returns null on garbage' {
        (ConvertFrom-VwDuration 'abc') | Should -Be $null
        (ConvertFrom-VwDuration '3x')  | Should -Be $null
    }
}

Describe 'start — guards a vault and records session state' {
    BeforeEach {
        $script:Work  = Join-Path ([System.IO.Path]::GetTempPath()) ("vw_s_" + [Guid]::NewGuid().ToString('N'))
        $script:Mount = Join-Path $script:Work 'mount'
        New-Item -ItemType Directory -Path $script:Mount -Force | Out-Null
        $script:VW_STATE_DIR = Join-Path $script:Work 'state'
        $env:VW_NO_SPAWN = '1'
        Mock Get-VwSearchState  { 'enabled' }
        Mock Disable-VwSearchIndex { $true }
        Mock Add-VwSearchScope  { 'added' }
        Mock Get-VwCloudLines   { @() }
        Mock Register-VwTtlTask { 'vaultwatch-ttl-test' }
        Mock Register-VwGuardTask { 'vaultwatch-guard-test' }
    }
    AfterEach {
        Remove-Item Env:\VW_NO_SPAWN -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'excludes Windows Search and writes a state file' {
        Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' | Out-Null
        Should -Invoke Disable-VwSearchIndex -Times 1 -Exactly
        $files = @(Get-ChildItem -LiteralPath $script:VW_STATE_DIR -File)
        $files.Count | Should -Be 1
        ($files[0] | Get-Content -Raw) | Should -Match 'search_set=1'
    }

    It 'does not claim the Search exclusion when setting the attribute fails' {
        Mock Disable-VwSearchIndex { $false }
        Mock Write-VwWarn { }
        Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' | Out-Null
        Should -Invoke Write-VwWarn -Times 1 -Exactly -ParameterFilter { $Msg -like '*Windows Search*' }
        $f = @(Get-ChildItem -LiteralPath $script:VW_STATE_DIR -File)[0]
        ($f | Get-Content -Raw) | Should -Match 'search_set=0'
    }

    It 'schedules a TTL task when --ttl is given (VW_NO_SPAWN off)' {
        Remove-Item Env:\VW_NO_SPAWN -ErrorAction SilentlyContinue
        Invoke-VwStart -ArgList @('--ttl', '30m', $script:Mount) -Self 'self.ps1' | Out-Null
        Should -Invoke Register-VwTtlTask -Times 1 -Exactly
        $f = @(Get-ChildItem -LiteralPath $script:VW_STATE_DIR -File)[0]
        ($f | Get-Content -Raw) | Should -Match 'ttl_label=vaultwatch-ttl-test'
        ($f | Get-Content -Raw) | Should -Match 'ttl_secs=1800'
    }

    It 'settles an indexing debt left by a close that happened after unmount' {
        # Штатный путь: securetrash закрывает сейф (detach) и ТОЛЬКО ПОТОМ зовёт post-close
        # хук, поэтому stop почти всегда видит том ушедшим и снять NotContentIndexed не может.
        # Атрибут живёт на самом томе и переживает перемонтирование — значит долг обязан
        # пережить закрытие сессии и погаситься там, где том снова доступен: на следующем start.
        Mock Enable-VwSearchIndex { $true }
        Mock Test-VwVaultGone { $false }
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'pending_restore=1')

        Invoke-VwStart -ArgList @($resolved) -Self 'self.ps1' | Out-Null

        Should -Invoke Enable-VwSearchIndex -Times 1 -Exactly   # долг погашен именно здесь
        (Get-Content -LiteralPath $sf -Raw) | Should -Not -Match 'pending_restore=1'
        (Get-Content -LiteralPath $sf -Raw) | Should -Match 'search_set=1'   # и началась новая сессия
    }

    It 'does not lose the debt when the restore itself fails' {
        # Погасить долг может не получиться. Тогда истинное до-сессионное состояние —
        # «индексация была включена» — обязано переехать в новую сессию: иначе её stop
        # «восстановит» состояние «было исключено», и NotContentIndexed останется навсегда.
        Mock Enable-VwSearchIndex { $false }
        Mock Get-VwSearchState { 'disabled' }   # самый коварный случай
        Mock Test-VwVaultGone { $false }
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'pending_restore=1')

        Invoke-VwStart -ArgList @($resolved) -Self 'self.ps1' | Out-Null

        (Get-Content -LiteralPath $sf -Raw) | Should -Match 'search_was=enabled'
    }

    It 'keeps owning the attribute when both settling the debt and setting it fail' {
        # Codex s67: долг не погашен И атрибут не выставлен → search_set=0, и следующий stop
        # стёр бы единственную запись о долге.
        Mock Enable-VwSearchIndex { $false }
        Mock Disable-VwSearchIndex { $false }
        Mock Test-VwVaultGone { $false }
        Mock Write-VwWarn { }
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'pending_restore=1')
        Invoke-VwStart -ArgList @($resolved) -Self 'self.ps1' | Out-Null
        $raw = Get-Content -LiteralPath $sf -Raw
        $raw | Should -Match 'search_set=1'
        $raw | Should -Match 'search_was=enabled'
    }

    It 'settles a debt of this volume filed under it, whatever the letter is now' {
        Mock Get-VwVolumeId { '\\?\Volume{aaaa}\' }
        Mock Enable-VwSearchIndex { $true }
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        $debt = Get-VwDebtFile -VolumeId '\\?\Volume{aaaa}\'
        Set-Content -LiteralPath $debt -Value @('mount=F:\', 'started=1000', 'search_was=enabled', 'search_set=1', 'pending_restore=1', 'volume=\\?\Volume{aaaa}\')
        $out = (Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1') -join "`n"
        Should -Invoke Enable-VwSearchIndex -Times 1 -Exactly
        $out | Should -Match 'indexing restored'
        (Test-Path -LiteralPath $debt) | Should -BeFalse
        (Get-Content -LiteralPath (Get-VwStateFile -Mount (Resolve-Path $script:Mount).Path) -Raw) | Should -Match 'volume=\\\\\?\\Volume\{aaaa\}'
    }

    It 'keeps the debt record when the session that carries it cannot be written' {
        Mock Get-VwVolumeId { '\\?\Volume{aaaa}\' }
        Mock Enable-VwSearchIndex { $true }
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        $debt = Get-VwDebtFile -VolumeId '\\?\Volume{aaaa}\'
        Set-Content -LiteralPath $debt -Value @('mount=F:\', 'started=1000', 'search_was=enabled', 'search_set=1', 'pending_restore=1')
        Mock Set-Content { Microsoft.PowerShell.Management\Set-Content @PesterBoundParameters }
        Mock Set-Content { throw 'disk full' } -ParameterFilter { $LiteralPath -notlike '*debt_*' }
        { Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' } | Should -Throw '*disk full*'
        (Test-Path -LiteralPath $debt) | Should -BeTrue
    }

    It 'leaves another volume''s debt alone' {
        # Другой сейф получил ту же букву: чужой долг не гасим и не теряем.
        Mock Get-VwVolumeId { '\\?\Volume{bbbb}\' }
        Mock Enable-VwSearchIndex { $true }
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        $debt = Get-VwDebtFile -VolumeId '\\?\Volume{aaaa}\'
        Set-Content -LiteralPath $debt -Value @('mount=F:\', 'started=1000', 'search_was=enabled', 'search_set=1', 'pending_restore=1', 'volume=\\?\Volume{aaaa}\')
        Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' | Out-Null
        Should -Invoke Enable-VwSearchIndex -Times 0 -Exactly
        (Test-Path -LiteralPath $debt) | Should -BeTrue
    }

    It 'still refuses a repeat start when the session owes nothing' {
        Mock Enable-VwSearchIndex { $true }
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1')
        Invoke-VwStart -ArgList @($resolved) -Self 'self.ps1' | Out-Null
        Should -Invoke Disable-VwSearchIndex -Times 0 -Exactly
        Should -Invoke Enable-VwSearchIndex -Times 0 -Exactly
    }


    It 'adds a crawl-scope exclusion rule and records it' {
        Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' | Out-Null
        Should -Invoke Add-VwSearchScope -Times 1 -Exactly
        $f = @(Get-ChildItem -LiteralPath $script:VW_STATE_DIR -File)[0]
        ($f | Get-Content -Raw) | Should -Match 'scope_set=1'
    }

    It 'takes a rule already in place quietly - the normal case from the second open on' {
        # Правило остаётся после закрытия сейфа: при следующем открытии оно уже стоит.
        Mock Add-VwSearchScope { 'present' }
        Mock Write-VwWarn { }
        Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' | Out-Null
        Should -Invoke Write-VwWarn -Times 0 -Exactly
        $f = @(Get-ChildItem -LiteralPath $script:VW_STATE_DIR -File)[0]
        ($f | Get-Content -Raw) | Should -Match 'scope_set=1'
    }

    It 'stays quiet when the indexer is not running' {
        Mock Add-VwSearchScope { 'off' }
        Mock Write-VwWarn { }
        Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' | Out-Null
        Should -Invoke Write-VwWarn -Times 0 -Exactly
        $f = @(Get-ChildItem -LiteralPath $script:VW_STATE_DIR -File)[0]
        ($f | Get-Content -Raw) | Should -Match 'scope_set=0'
    }

    It 'warns when the rule could not be added' {
        Mock Add-VwSearchScope { 'failed' }
        Mock Write-VwWarn { }
        Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' | Out-Null
        Should -Invoke Write-VwWarn -Times 1 -Exactly -ParameterFilter { $Msg -like '*Windows Search*' }
        $f = @(Get-ChildItem -LiteralPath $script:VW_STATE_DIR -File)[0]
        ($f | Get-Content -Raw) | Should -Match 'scope_set=0'
    }

    It 'warns when the rule is in place but the path is still indexed' {
        Mock Add-VwSearchScope { 'partial' }
        Mock Write-VwWarn { }
        Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' | Out-Null
        Should -Invoke Write-VwWarn -Times 1 -Exactly -ParameterFilter { $Msg -like '*Windows Search*' }
        $f = @(Get-ChildItem -LiteralPath $script:VW_STATE_DIR -File)[0]
        # Не записываем: иначе stop пообещал бы «том вне индекса», а путь всё ещё в области.
        ($f | Get-Content -Raw) | Should -Match 'scope_set=0'
    }

    It 'rejects a bad --ttl duration' {
        { Invoke-VwStart -ArgList @('--ttl', 'nope', $script:Mount) -Self 'x' } | Should -Throw
    }

    It 'registers an unmount-guard and records guard_label (VW_NO_SPAWN off, P2-4)' {
        Remove-Item Env:\VW_NO_SPAWN -ErrorAction SilentlyContinue
        Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' | Out-Null
        Should -Invoke Register-VwGuardTask -Times 1 -Exactly
        $f = @(Get-ChildItem -LiteralPath $script:VW_STATE_DIR -File)[0]
        ($f | Get-Content -Raw) | Should -Match 'guard_label=vaultwatch-guard-'
    }

    It 'registers no guard in unit-test mode (VW_NO_SPAWN=1, P2-4)' {
        Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' | Out-Null   # BeforeEach: VW_NO_SPAWN=1
        Should -Invoke Register-VwGuardTask -Times 0 -Exactly
        $f = @(Get-ChildItem -LiteralPath $script:VW_STATE_DIR -File)[0]
        ($f | Get-Content -Raw) | Should -Not -Match 'guard_label='
    }

    It 'does not overwrite pre-session state on a repeat start (P2-6)' {
        # Первый start: Search был ВКЛ → session должна восстановить его на stop.
        Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' | Out-Null
        # Повторный start: Search уже ВЫКЛ нами → НЕ должен переписать сохранённое исходное состояние.
        Mock Get-VwSearchState { 'disabled' }
        Invoke-VwStart -ArgList @($script:Mount) -Self 'self.ps1' | Out-Null
        $sf = Get-VwStateFile -Mount (Resolve-VwMount -Raw $script:Mount -MustExist $false)
        (Get-Content -LiteralPath $sf -Raw) | Should -Match 'search_was=enabled'
        (Get-Content -LiteralPath $sf -Raw) | Should -Match 'search_set=1'
    }
}

Describe 'stop — restores and reports' {
    BeforeEach {
        $script:Work  = Join-Path ([System.IO.Path]::GetTempPath()) ("vw_t_" + [Guid]::NewGuid().ToString('N'))
        $script:Mount = Join-Path $script:Work 'mount'
        New-Item -ItemType Directory -Path $script:Mount -Force | Out-Null
        $script:VW_STATE_DIR = Join-Path $script:Work 'state'
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        Mock Enable-VwSearchIndex { $true }
        Mock Get-VwShadowCount    { 0 }
        Mock Get-VwCloudLines     { @() }
        Mock Unregister-VwTtlTask { $true }
        Mock Unregister-VwGuardTask { $true }
        # Таблица томов под контролем теста: «том на месте» = он в ней есть, а не «папка есть».
        Mock Get-VwMountPoints { @('C:\', ((Resolve-Path $script:Mount).Path + '\')) }
    }
    AfterEach {
        Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 're-enables search, prints a report, and clears the state file' {
        $sf = Get-VwStateFile -Mount (Resolve-Path $script:Mount).Path
        Set-Content -LiteralPath $sf -Value @("mount=$($script:Mount)", "started=1000", 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        $out = (Invoke-VwStop -ArgList @($script:Mount)) -join "`n"
        Should -Invoke Enable-VwSearchIndex -Times 1 -Exactly
        $out | Should -Match 'session report'
        (Test-Path -LiteralPath $sf) | Should -BeFalse
    }

    It 'warns and returns when there is no session' {
        { Invoke-VwStop -ArgList @($script:Mount) } | Should -Not -Throw
    }

    # AUDIT_2026-08-03 P2-12: stop, не восстановивший индексацию, не должен выглядеть успешным —
    # иначе post-close хук securetrash считает сессию закрытой, а том остаётся неиндексируемым.
    It 'failed restore keeps the state file AND fails loudly (P2-12)' {
        Mock Enable-VwSearchIndex { $false }
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        { Invoke-VwStop -ArgList @($resolved) 6>$null } | Should -Throw -ExceptionType ([VwExit])
        (Test-Path -LiteralPath $sf) | Should -BeTrue
    }

    It 'removes an orphaned guard task even when there is no session file (LOW-2)' {
        # session-файла нет, но guard-задача могла осиротеть (провал Unregister) → stop всё равно чистит
        Invoke-VwStop -ArgList @($script:Mount) | Out-Null
        Should -Invoke Unregister-VwGuardTask -Times 1 -Exactly
    }

    It 'removes the unmount-guard task even if guard_label is missing from state (race-safe, P2-4)' {
        $sf = Get-VwStateFile -Mount (Resolve-Path $script:Mount).Path
        # намеренно БЕЗ guard_label в state — снятие должно опираться на mount, не на state
        Set-Content -LiteralPath $sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        Invoke-VwStop -ArgList @($script:Mount) | Out-Null
        Should -Invoke Unregister-VwGuardTask -Times 1 -Exactly
    }

    # AUDIT_2026-08-03 P0-4: Explorer-eject → guard вызывает stop, когда тома уже НЕТ.
    # Restore для несуществующего тома = N/A (не ошибка); state-файл обязан очиститься,
    # иначе следующий start на этот mount вечно отвечает already_watching.
    It 'eject: mount is gone -> restore stays owed, session kept, no false failure (P0-4)' {
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        Mock Get-VwMountPoints { @('C:\') }                     # том ушёл из таблицы
        Remove-Item -LiteralPath $script:Mount -Recurse -Force   # том «изъят» до stop
        Invoke-VwStop -ArgList @($resolved) | Out-Null
        Should -Invoke Enable-VwSearchIndex -Times 0 -Exactly
        # Долг остаётся: исключение ставили мы, снять его можно только на смонтированном
        # томе. Сессия сохраняется как pending_restore, иначе следующий start о нём не знает.
        (Get-Content -LiteralPath $sf -Raw) | Should -Match 'pending_restore=1'
    }

    # Сейф, примонтированный в ПАПКУ: после eject папка остаётся. `Test-Path` считал такой
    # сейф открытым — stop дёргал снятие NotContentIndexed на пустой папке, ловил отказ
    # и навсегда оставлял сессию, блокируя следующий start.
    It 'eject leaves the folder mountpoint behind -> restore stays owed, session kept' {
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        Mock Get-VwMountPoints    { @('C:\') }      # тома нет...
        Mock Enable-VwSearchIndex { $false }        # ...а на папке снятие атрибута провалилось бы
        Invoke-VwStop -ArgList @($resolved) | Out-Null
        (Test-Path -LiteralPath $resolved) | Should -BeTrue     # папка на месте
        Should -Invoke Enable-VwSearchIndex -Times 0 -Exactly
        # Сессия остаётся долгом, а не исчезает: снять атрибут можно только на смонтированном
        # томе, а сам атрибут живёт на томе и переживает перемонтирование.
        (Get-Content -LiteralPath $sf -Raw) | Should -Match 'pending_restore=1'
    }

    It 'does not claim it re-enabled indexing on a volume that is not mounted' {
        # NotContentIndexed остался на самом томе и переживёт перемонтирование — «включено
        # обратно» было бы ложью о состоянии, которое пользователь не может увидеть сам.
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        Mock Get-VwMountPoints { @('C:\') }
        $out = (Invoke-VwStop -ArgList @($resolved)) -join "`n"
        $out | Should -Not -Match 'indexing re-enabled'
        $out | Should -Match 'NOT re-enabled'
        $out | Should -Match 'vaultwatch stop'
    }

    It 'leaves the scope rule in place on purpose and says so' {
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'scope_set=1', 'ttl_secs=0', 'ttl_force=0')
        $out = (Invoke-VwStop -ArgList @($resolved)) -join "`n"
        $out | Should -Match 'exclusion rule .* kept on purpose'
        (Test-Path -LiteralPath $sf) | Should -BeFalse
    }

    It 'says nothing about a scope rule the session never had' {
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'scope_set=0', 'ttl_secs=0', 'ttl_force=0')
        $out = (Invoke-VwStop -ArgList @($resolved)) -join "`n"
        $out | Should -Not -Match 'Search scope'
    }

    It 'after eject the rule is no debt: only the attribute stays owed' {
        # Снять правило с ушедшего тома индексатор не даёт (ERROR_INVALID_DRIVE) — и не нужно.
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'scope_set=1', 'ttl_secs=0', 'ttl_force=0')
        Mock Get-VwMountPoints { @('C:\') }
        Invoke-VwStop -ArgList @($resolved) | Out-Null
        $raw = Get-Content -LiteralPath $sf -Raw
        $raw | Should -Match 'pending_restore=1'
        $raw | Should -Not -Match 'scope_set'
    }

    It 'after eject files the debt under the volume and frees the mount path' {
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'volume=\\?\Volume{aaaa}\')
        Mock Get-VwMountPoints { @('C:\') }
        Invoke-VwStop -ArgList @($resolved) | Out-Null
        (Test-Path -LiteralPath $sf) | Should -BeFalse
        $raw = Get-Content -LiteralPath (Get-VwDebtFile -VolumeId '\\?\Volume{aaaa}\') -Raw
        $raw | Should -Match 'pending_restore=1'
        $raw | Should -Match 'volume='
    }

    It 'keeps the debt when the volume vanishes during the restore itself' {
        # Codex s67: TOCTOU-ветка видела eject, но отчитывалась об успехе и стирала долг.
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1')
        Mock Enable-VwSearchIndex { $false }
        $script:gone = 0
        Mock Test-VwVaultGone { $script:gone++; $script:gone -gt 1 }
        $out = (Invoke-VwStop -ArgList @($resolved)) -join "`n"
        $out | Should -Not -Match 'indexing re-enabled'
        (Get-Content -LiteralPath $sf -Raw) | Should -Match 'pending_restore=1'
    }

    It 'a stop with no session settles this volume''s debt' {
        $resolved = (Resolve-Path $script:Mount).Path
        Mock Get-VwVolumeId { '\\?\Volume{aaaa}\' }
        $debt = Get-VwDebtFile -VolumeId '\\?\Volume{aaaa}\'
        Set-Content -LiteralPath $debt -Value @('mount=F:\', 'started=1000', 'search_was=enabled', 'search_set=1', 'pending_restore=1')
        $out = (Invoke-VwStop -ArgList @($resolved)) -join "`n"
        Should -Invoke Enable-VwSearchIndex -Times 1 -Exactly
        $out | Should -Match 'indexing restored'
        (Test-Path -LiteralPath $debt) | Should -BeFalse
    }

    It 'tasks it cannot remove are named and fail the stop, but the session still ends' {
        # Задачи заведены с правами: из обычной консоли их не снять (живой прогон s67). Сессию
        # при этом не держим: оставшийся TTL иначе мог бы сработать по чужому сейфу на той же букве.
        Mock Unregister-VwGuardTask { $false }
        Mock Write-VwWarn { }
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        { Invoke-VwStop -ArgList @($resolved) } | Should -Throw -ExceptionType ([VwExit])
        Should -Invoke Write-VwWarn -ParameterFilter { $Msg -like '*vaultwatch-guard-*administrator*' }
        Should -Invoke Enable-VwSearchIndex -Times 1 -Exactly
        (Test-Path -LiteralPath $sf) | Should -BeFalse
    }

    It 'a session-less stop removes orphaned tasks and fails if they stay' {
        Mock Unregister-VwTtlTask { $false }
        Mock Write-VwWarn { }
        { Invoke-VwStop -ArgList @($script:Mount) } | Should -Throw -ExceptionType ([VwExit])
        Should -Invoke Unregister-VwGuardTask -Times 1 -Exactly
        Should -Invoke Write-VwWarn -ParameterFilter { $Msg -like '*vaultwatch-ttl-*' }
    }

    It 'a debt that cannot be filed under the volume stays in the session' {
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'volume=\\?\Volume{aaaa}\')
        Mock Get-VwMountPoints { @('C:\') }
        Mock Get-VwDebtFile { Join-Path $script:Work 'no-such-dir\debt_x' }   # write fails for real
        Invoke-VwStop -ArgList @($resolved) | Out-Null
        (Get-Content -LiteralPath $sf -Raw) | Should -Match 'pending_restore=1'
    }

    It 'keeps the session when the volume table cannot be read' {
        # «Не знаем, смонтирован ли» → пробуем восстановить и честно падаем, а не молча чистим.
        $resolved = (Resolve-Path $script:Mount).Path
        $sf = Get-VwStateFile -Mount $resolved
        Set-Content -LiteralPath $sf -Value @("mount=$resolved", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        Mock Get-VwMountPoints    { $null }
        Mock Enable-VwSearchIndex { $false }
        { Invoke-VwStop -ArgList @($resolved) 6>$null } | Should -Throw -ExceptionType ([VwExit])
        (Test-Path -LiteralPath $sf) | Should -BeTrue
    }
}

Describe 'Search crawl scope - URL and COM declarations' {
    It 'builds the exclusion URL with the trailing \* that scope rules require' {
        Get-VwScopeUrl 'E:\' | Should -Be 'file:///E:\*'
        Get-VwScopeUrl 'C:\vaults\v1' | Should -Be 'file:///C:\vaults\v1\*'
    }

    It 'compiles the COM interface declarations' {
        # Порядок слотов vtable тест не проверит — только живая Windows; но опечатку в C# поймает.
        { Initialize-VwCsm } | Should -Not -Throw
        ('VwSearch.Csm' -as [type]) | Should -Not -BeNullOrEmpty
    }

    It 'reports off, not failed, when the indexer service is not running' -Skip:($env:OS -ne 'Windows_NT') {
        Mock Get-Service { [pscustomobject]@{ Status = 'Stopped' } }
        Add-VwSearchScope -Path 'E:\' | Should -Be 'off'
    }

    It 'restarts WSearch once when the indexer does not know the vault letter yet' -Skip:($env:OS -ne 'Windows_NT') {
        # Живой прогон s67: сейф получает букву после unlock — индексатор её не знает до рестарта.
        Mock Get-Service { [pscustomobject]@{ Status = 'Running' } }
        Mock Restart-VwSearchService { }
        Mock Start-Sleep { }
        $script:csmCalls = 0
        Mock Invoke-VwCsmExclude {
            $script:csmCalls++
            # Как в бою: вызов статического метода из PowerShell оборачивает COMException.
            if ($script:csmCalls -lt 3) {
                throw [Management.Automation.MethodInvocationException]::new('wrapped',
                    [Runtime.InteropServices.COMException]::new('no drive', -2147024881))
            }
            1
        }
        Add-VwSearchScope -Path 'F:\' | Should -Be 'added'
        Should -Invoke Restart-VwSearchService -Times 1 -Exactly
    }

    It 'gives up, bounded, when the letter never becomes known' -Skip:($env:OS -ne 'Windows_NT') {
        Mock Get-Service { [pscustomobject]@{ Status = 'Running' } }
        Mock Restart-VwSearchService { }
        Mock Start-Sleep { }
        Mock Invoke-VwCsmExclude { throw [Runtime.InteropServices.COMException]::new('no drive', -2147024881) }
        Add-VwSearchScope -Path 'F:\' | Should -Be 'failed'
        Should -Invoke Restart-VwSearchService -Times 1 -Exactly
    }

    It 'does not restart WSearch for any other COM error' -Skip:($env:OS -ne 'Windows_NT') {
        Mock Get-Service { [pscustomobject]@{ Status = 'Running' } }
        Mock Restart-VwSearchService { }
        Mock Invoke-VwCsmExclude { throw [Runtime.InteropServices.COMException]::new('denied', -2147024891) }
        Add-VwSearchScope -Path 'F:\' | Should -Be 'failed'
        Should -Invoke Restart-VwSearchService -Times 0 -Exactly
    }

    It 'does not take a starting service for a stopped one' -Skip:($env:OS -ne 'Windows_NT') {
        Mock Get-Service { [pscustomobject]@{ Status = 'StartPending' } }
        Mock Invoke-VwCsmExclude { 1 }
        Add-VwSearchScope -Path 'F:\' | Should -Be 'added'
    }

    It 'counts only a confirmed absence of a task as removed' -Skip:($env:OS -ne 'Windows_NT') {
        Mock Unregister-ScheduledTask { Write-Error -Message 'none' -Category ObjectNotFound -ErrorAction Stop }
        Remove-VwTask -Name 'x' | Should -BeTrue
        Mock Unregister-ScheduledTask { Write-Error -Message 'Access is denied.' -Category PermissionDenied -ErrorAction Stop }
        Remove-VwTask -Name 'x' | Should -BeFalse
    }

    It 'maps an existing rule to present' -Skip:($env:OS -ne 'Windows_NT') {
        Mock Get-Service { [pscustomobject]@{ Status = 'Running' } }
        Mock Invoke-VwCsmExclude { 0 }
        Add-VwSearchScope -Path 'F:\' | Should -Be 'present'
    }
}

Describe 'Test-VwVaultGone — the volume table, not the folder' {
    It 'a mounted volume is not gone (trailing backslash and case do not matter)' {
        Mock Get-VwMountPoints { @('C:\', 'C:\Vault\') }
        Test-VwVaultGone -Mount 'C:\Vault'  | Should -BeFalse
        Test-VwVaultGone -Mount 'C:\vault\' | Should -BeFalse
    }

    It 'a folder that is no longer a mountpoint is gone' {
        Mock Get-VwMountPoints { @('C:\') }
        Test-VwVaultGone -Mount 'C:\Vault' | Should -BeTrue
    }

    It 'a neighbouring volume with a longer name is not the vault' {
        # Ровно та ошибка, что была в bash: подстрока вместо целой точки монтирования.
        Mock Get-VwMountPoints { @('C:\', 'C:\Vault Backup\') }
        Test-VwVaultGone -Mount 'C:\Vault' | Should -BeTrue
    }

    It 'an unreadable volume table means "may still be open", not "gone"' {
        Mock Get-VwMountPoints { $null }
        Test-VwVaultGone -Mount 'C:\Vault' | Should -BeFalse
    }
}

Describe '_ttl_fire — auto-exit' {
    BeforeEach {
        $script:Work  = Join-Path ([System.IO.Path]::GetTempPath()) ("vw_f_" + [Guid]::NewGuid().ToString('N'))
        $script:Mount = Join-Path $script:Work 'mount'
        New-Item -ItemType Directory -Path $script:Mount -Force | Out-Null
        $script:VW_STATE_DIR = Join-Path $script:Work 'state'
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        $script:Sf = Get-VwStateFile -Mount (Resolve-Path $script:Mount).Path
        Mock Enable-VwSearchIndex { $true }
        Mock Get-VwShadowCount    { 0 }
        Mock Get-VwCloudLines     { @() }
        Mock Unregister-VwTtlTask { $true }
        Mock Unregister-VwGuardTask { $true }
        Mock Invoke-VwDismount    { $true }
    }
    AfterEach {
        Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'ignores a leftover TTL task when the session at this mount never asked for one' {
        # Codex s67: задача TTL прошлой сессии, которую stop без прав не снял, не должна
        # отсоединять другой сейф, открытый теперь на той же букве.
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        Mock Invoke-VwDismount { $true }
        Invoke-VwTtlFire -ArgList @($script:Mount) | Out-Null
        Should -Invoke Invoke-VwDismount -Times 0 -Exactly
        (Test-Path -LiteralPath $script:Sf) | Should -BeTrue
    }

    It 'dismounts when not busy, then runs stop' {
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=60', 'ttl_force=0')
        Mock Test-VwMountBusy  { $false }
        Mock Get-VwMountPoints { @('C:\') }        # dismount сработал — тома в таблице нет
        Invoke-VwTtlFire -ArgList @($script:Mount) | Out-Null
        Should -Invoke Invoke-VwDismount -Times 1 -Exactly
        # Исключение ставили МЫ, снять его можно только на смонтированном томе — значит долг
        # остаётся. Сессия сохраняется именно как долг (pending_restore): иначе следующий start
        # о нём не знает и NotContentIndexed остаётся на томе навсегда. Зеркало bash.
        (Get-Content -LiteralPath $script:Sf -Raw) | Should -Match 'pending_restore=1'
    }

    It 'does NOT dismount a busy mount without --force' {
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=60', 'ttl_force=0')
        Mock Test-VwMountBusy { $true }
        Invoke-VwTtlFire -ArgList @($script:Mount) | Out-Null
        Should -Invoke Invoke-VwDismount -Times 0 -Exactly
        (Test-Path -LiteralPath $script:Sf) | Should -BeTrue    # сессия сохранена
    }

    It 'does not call a successful dismount a failure over a leftover folder' {
        # Тома в таблице нет, папка-mountpoint осталась: старая проверка `Test-Path`
        # объявила бы «dismount не удался, сейф может быть открыт» — и это была бы ложь.
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=60', 'ttl_force=0')
        Mock Test-VwMountBusy  { $false }
        Mock Get-VwMountPoints { @('C:\') }
        Invoke-VwTtlFire -ArgList @($script:Mount) | Out-Null
        (Test-Path -LiteralPath $script:Mount) | Should -BeTrue   # папка на месте
        # Исключение ставили МЫ, снять его можно только на смонтированном томе — значит долг
        # остаётся. Сессия сохраняется именно как долг (pending_restore): иначе следующий start
        # о нём не знает и NotContentIndexed остаётся на томе навсегда. Зеркало bash.
        (Get-Content -LiteralPath $script:Sf -Raw) | Should -Match 'pending_restore=1'
    }

    It 'keeps the session when the volume table cannot be read after dismount' {
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=60', 'ttl_force=0')
        Mock Test-VwMountBusy  { $false }
        Mock Get-VwMountPoints { $null }
        { Invoke-VwTtlFire -ArgList @($script:Mount) 6>$null } | Should -Throw -ExceptionType ([VwExit])
        (Test-Path -LiteralPath $script:Sf) | Should -BeTrue
    }
}

# --- P1-2: _ttl_fire выполняется в задаче планировщика, где консоли нет. Confirm-Vw читал EOF,
# это не 'yes' — и ветка --force не могла сработать НИ РАЗУ в реальной эксплуатации. Согласие
# на разрыв открытых файлов даётся интерактивно при `start --force`; переспрашивать машину
# бессмысленно, а «ответ» машины согласием не является. ---
Describe '_ttl_fire — --force больше не мёртв в задаче планировщика (P1-2)' {
    BeforeEach {
        $script:Work  = Join-Path ([System.IO.Path]::GetTempPath()) ("vw_ff_" + [Guid]::NewGuid().ToString('N'))
        $script:Mount = Join-Path $script:Work 'mount'
        New-Item -ItemType Directory -Path $script:Mount -Force | Out-Null
        $script:VW_STATE_DIR = Join-Path $script:Work 'state'
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        $script:Sf = Get-VwStateFile -Mount (Resolve-Path $script:Mount).Path
        $script:VW_LOCALE = 'en'
        Mock Enable-VwSearchIndex { $true }
        Mock Get-VwShadowCount    { 0 }
        Mock Get-VwCloudLines     { @() }
        Mock Unregister-VwTtlTask { $true }
        Mock Unregister-VwGuardTask { $true }
        Mock Invoke-VwDismount    { $true }
        Mock Test-VwMountBusy     { $true }
        Mock Get-VwMountPoints    { @('C:\') }
        # Если бы подтверждение осталось, в задаче оно прочитало бы EOF — тест обязан упасть,
        # а не тихо «согласиться» за пользователя.
        Mock Confirm-Vw { throw 'a scheduled task has nobody to ask' }
    }
    AfterEach { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

    It 'форсирует dismount по ttl_force=1 без повторного вопроса' {
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=60', 'ttl_force=1')
        Invoke-VwTtlFire -ArgList @($script:Mount) 6>$null | Out-Null
        Should -Invoke Invoke-VwDismount -Times 1 -Exactly -ParameterFilter { $Force -eq $true }
        Should -Invoke Confirm-Vw -Times 0 -Exactly
    }

    It 'говорит, ПОЧЕМУ рвёт открытые файлы, и предупреждает о риске' {
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=60', 'ttl_force=1')
        Mock Write-VwWarn { }
        Invoke-VwTtlFire -ArgList @($script:Mount) | Out-Null
        Should -Invoke Write-VwWarn -Times 1 -Exactly -ParameterFilter { $Msg -match 'started with --force' }
    }

    It 'без ttl_force по-прежнему НЕ трогает занятый том' {
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=60', 'ttl_force=0')
        Invoke-VwTtlFire -ArgList @($script:Mount) 6>$null | Out-Null
        Should -Invoke Invoke-VwDismount -Times 0 -Exactly
    }
}

# --- P1-3: vssadmin требует консоли администратора и молчит при выключенной службе. Оба
# случая возвращали 0 — то есть отчёт печатал «теневых копий не обнаружено» про единственный
# канал, способный хранить ПОЛНУЮ копию файла, лежавшего вне сейфа. ---
Describe 'Get-VwShadowCount — tri-state, а не успокаивающий ноль (P1-3)' {
    BeforeEach {
        $script:Work  = Join-Path ([System.IO.Path]::GetTempPath()) ("vw_vss_" + [Guid]::NewGuid().ToString('N'))
        $script:Mount = Join-Path $script:Work 'mount'
        New-Item -ItemType Directory -Path $script:Mount -Force | Out-Null
        $script:VW_STATE_DIR = Join-Path $script:Work 'state'
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        $script:Sf = Get-VwStateFile -Mount (Resolve-Path $script:Mount).Path
        $script:VW_LOCALE = 'en'
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=0', 'ttl_secs=0', 'ttl_force=0')
        Mock Get-VwCloudLines { @() }
        Mock Unregister-VwTtlTask { $true }
        Mock Unregister-VwGuardTask { $true }
    }
    AfterEach { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

    It 'сообщает НЕИЗВЕСТНО, когда прочитать не удалось' {
        Mock Get-VwShadowCount { 'unknown' }
        $out = (Invoke-VwStop -ArgList @($script:Mount)) -join "`n"
        $out | Should -Match 'UNKNOWN'
        $out | Should -Not -Match 'none observed'
    }

    It 'сообщает «нет», только когда действительно посмотрел' {
        Mock Get-VwShadowCount { 0 }
        $out = (Invoke-VwStop -ArgList @($script:Mount)) -join "`n"
        $out | Should -Match 'none observed'
    }

    It 'называет число, когда копии есть' {
        Mock Get-VwShadowCount { 4 }
        $out = (Invoke-VwStop -ArgList @($script:Mount)) -join "`n"
        $out | Should -Match '4 present'
    }
}

Describe 'Invoke-VwDismount — force gate (не рвём открытые файлы без --force)' {
    BeforeAll {
        # Lock-BitLocker — системный cmdlet, на macOS-раннере его нет: определяем стаб,
        # чтобы Mock мог перехватить вызов и проверить переданные параметры.
        function Lock-BitLocker { param([string]$MountPoint, [switch]$ForceDismount) }
    }

    It 'does NOT pass -ForceDismount when Force is $false' {
        Mock Lock-BitLocker { }
        Invoke-VwDismount -Mount 'V:\' -Force $false | Out-Null
        Should -Invoke Lock-BitLocker -Times 1 -Exactly -ParameterFilter { -not $ForceDismount }
    }

    It 'passes -ForceDismount only when Force is $true' {
        Mock Lock-BitLocker { }
        Invoke-VwDismount -Mount 'V:\' -Force $true | Out-Null
        Should -Invoke Lock-BitLocker -Times 1 -Exactly -ParameterFilter { [bool]$ForceDismount }
    }
}

Describe 'Test-VwMountBusy — best-effort busy detect (SMB opens)' {
    BeforeAll {
        # Get-SmbOpenFile — системный cmdlet (SMB-модуль), на macOS-раннере отсутствует: стаб под Mock.
        function Get-SmbOpenFile { }
    }

    It 'reports busy when an SMB open file sits on the mount drive' {
        Mock Get-SmbOpenFile { @([pscustomobject]@{ Path = 'V:\secret.kdbx' }) }
        (Test-VwMountBusy -Mount 'V:\') | Should -BeTrue
    }

    It 'reports not busy when no open file matches the drive' {
        Mock Get-SmbOpenFile { @([pscustomobject]@{ Path = 'C:\Users\x\doc.txt' }) }
        (Test-VwMountBusy -Mount 'V:\') | Should -BeFalse
    }

    It 'falls back to not-busy when detection is unavailable (Invoke-VwDismount holds the hard gate)' {
        Mock Get-SmbOpenFile { throw 'not available' }
        (Test-VwMountBusy -Mount 'V:\') | Should -BeFalse
    }
}

Describe 'Assert-VwPs7 — требует PowerShell 7+ (P2-8, fail-closed)' {
    It 'throws on Windows PowerShell 5.1 (TTL/hooks would silently not fire)' {
        { Assert-VwPs7 -Version ([version]'5.1.19041.1') } | Should -Throw
    }
    It 'passes on PowerShell 7+' {
        { Assert-VwPs7 -Version ([version]'7.6.3') } | Should -Not -Throw
    }
}

# --- P0-2: без прав администратора Lock-BitLocker не работает, а задача планировщика не
# регистрируется с наивысшими правами. Сессия при этом заводилась успешно — и TTL молча
# не срабатывал: сейф оставался открытым, а файл сессии утверждал, что за ним следят. ---
# --- s45: `vaultwatch start` из обычной консоли сам поднимает UAC — как лаунчер и трей с s43
# и как securetrash с s45. Отказ остаётся ответом там, где запрос отклонён или его некому
# показать: хук securetrash и задача планировщика по-прежнему получают быстрый отказ. ---
Describe 'start сам поднимает запрос прав (s45)' {

    BeforeEach {
        Remove-Item Env:\ST_ASSUME_ELEVATED -ErrorAction SilentlyContinue
        Remove-Item Env:\ST_NO_SELF_ELEVATE -ErrorAction SilentlyContinue
        $script:VW_LOCALE = 'en'
        $script:VW_ELEVATED_CHILD = $false
        $script:VW_ARGV = @('start', '--ttl', '15m', 'E:\')
        # UserInteractive не мокается — гейт спрашивает её через обёртку.
        Mock Test-VwSelfElevateAllowed { $true }
    }
    AfterEach {
        Remove-Item Env:\ST_ASSUME_ELEVATED -ErrorAction SilentlyContinue
        $env:ST_NO_SELF_ELEVATE = '1'
    }

    It 'перезапускает себя с правами и теми же аргументами вместо отказа' {
        Mock Test-VwElevated { $false }
        Mock Invoke-VwSelfElevated { 0 }

        { Assert-VwElevated } | Should -Throw
        Should -Invoke Invoke-VwSelfElevated -Times 1 -Exactly -ParameterFilter {
            ($ToolArgs -join ' ') -eq 'start --ttl 15m E:\'
        }
    }

    It 'отдаёт код возврата элевированного прогона, а не общий успех' {
        Mock Test-VwElevated { $false }
        Mock Invoke-VwSelfElevated { 7 }

        $code = $null
        try { Assert-VwElevated } catch { $code = $_.Exception.Code }
        $code | Should -Be 7
    }

    It 'при отклонённом запросе не запускает ничего' {
        Mock Test-VwElevated { $false }
        Mock Invoke-VwSelfElevated { $null }

        $code = $null
        try { Assert-VwElevated } catch { $code = $_.Exception.Code }
        $code | Should -Be 1
        (T 'elev_declined') | Should -Match 'nothing was started'
    }

    It 'оставляет прежний отказ, когда UAC поднять нельзя' {
        Mock Test-VwSelfElevateAllowed { $false }
        Mock Test-VwElevated { $false }
        Mock Invoke-VwSelfElevated { throw 'неинтерактивного вызывающего нельзя спрашивать' }

        { Assert-VwElevated } | Should -Throw
        Should -Invoke Invoke-VwSelfElevated -Times 0 -Exactly
    }
}

# Три отказа гейта — это разница между одним диалогом UAC и бесконечным циклом или задачей
# планировщика, повисшей на диалоге, которого никто не видит.
Describe 'Test-VwSelfElevateAllowed (s45)' {
    AfterEach {
        $script:VW_ELEVATED_CHILD = $false
        $env:ST_NO_SELF_ELEVATE = '1'
    }

    It 'отказывает внутри элевированного потомка — второй запрос не кончился бы никогда' {
        Remove-Item Env:\ST_NO_SELF_ELEVATE -ErrorAction SilentlyContinue
        $script:VW_ELEVATED_CHILD = $true
        Test-VwSelfElevateAllowed | Should -BeFalse
    }

    It 'отказывает при ST_NO_SELF_ELEVATE=1' {
        $script:VW_ELEVATED_CHILD = $false
        $env:ST_NO_SELF_ELEVATE = '1'
        Test-VwSelfElevateAllowed | Should -BeFalse
    }

    It 'иначе отвечает интерактивностью сессии' {
        Remove-Item Env:\ST_NO_SELF_ELEVATE -ErrorAction SilentlyContinue
        $script:VW_ELEVATED_CHILD = $false
        Test-VwSelfElevateAllowed | Should -Be ([Environment]::UserInteractive)
    }
}

Describe 'Assert-VwElevated — start требует администратора (P0-2, fail-closed)' {

    BeforeEach { Remove-Item Env:\ST_ASSUME_ELEVATED -ErrorAction SilentlyContinue }
    AfterEach  { Remove-Item Env:\ST_ASSUME_ELEVATED -ErrorAction SilentlyContinue }

    It 'отказывается без прав — иначе TTL не сработает молча' {
        Mock Test-VwElevated { $false }
        { Assert-VwElevated } | Should -Throw
    }

    It 'пропускает с правами' {
        Mock Test-VwElevated { $true }
        { Assert-VwElevated } | Should -Not -Throw
    }

    It 'говорит, что ничего не запущено, и называет нужную консоль' {
        $script:VW_LOCALE = 'en'
        (T 'need_admin') | Should -Match 'administrator'
        (T 'need_admin') | Should -Match 'Nothing was started'
    }

    It 'обе задачи регистрируются с наивысшими правами и без вспышки консоли' {
        # Регистрацию нельзя выполнить на macOS-раннере, а цена молчаливой потери флагов —
        # ровно тот дефект, который здесь чинится: проверяем сам контракт регистрации.
        $src = Get-Content -LiteralPath $script:ScriptPath -Raw
        $src | Should -Match 'RunLevel Highest'
        ([regex]::Matches($src, '-Principal \(New-VwTaskPrincipal\)')).Count |
            Should -Be 2 -Because 'и TTL-задача, и guard-задача'
        # Обе задачи строят аргументы одним Get-VwPwshArgs -Hidden (F03): и скрытое окно, и
        # -ExecutionPolicy Bypass живут в одном месте, поэтому считаем вызовы helper'а.
        ([regex]::Matches($src, "Get-VwPwshArgs -Self \`$Self -Verb '_\w+' -Mount \`$Mount -Hidden")).Count |
            Should -Be 2 -Because 'иначе консоль моргает раз в минуту'
    }
}

Describe 'unmount-guard _guard_fire — restore только если том исчез (P2-4)' {
    BeforeEach {
        $script:Work  = Join-Path ([System.IO.Path]::GetTempPath()) ("vw_g_" + [Guid]::NewGuid().ToString('N'))
        $script:Mount = Join-Path $script:Work 'mount'
        New-Item -ItemType Directory -Path $script:Mount -Force | Out-Null
        $script:VW_STATE_DIR = Join-Path $script:Work 'state'
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        $script:Sf = Get-VwStateFile -Mount (Resolve-VwMount -Raw $script:Mount -MustExist $false)
        Mock Enable-VwSearchIndex   { $true }
        Mock Get-VwShadowCount      { 0 }
        Mock Get-VwCloudLines       { @() }
        Mock Unregister-VwTtlTask   { $true }
        Mock Unregister-VwGuardTask { $true }
    }
    AfterEach { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }

    It 'is a no-op while the mount still exists (fired on a write, not an eject)' {
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        Mock Get-VwMountPoints { @('C:\', ((Resolve-Path $script:Mount).Path + '\')) }
        Invoke-VwGuardFire -ArgList @($script:Mount) | Out-Null
        Should -Invoke Enable-VwSearchIndex -Times 0 -Exactly   # ничего не восстанавливаем
        (Test-Path -LiteralPath $script:Sf) | Should -BeTrue    # сессия на месте
    }

    It 'restores and clears the session when the mount is gone (eject past stop)' {
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        Mock Get-VwMountPoints { @('C:\') }
        Invoke-VwGuardFire -ArgList @($script:Mount) | Out-Null
        # Исключение ставили МЫ, снять его можно только на смонтированном томе — значит долг
        # остаётся. Сессия сохраняется именно как долг (pending_restore): иначе следующий start
        # о нём не знает и NotContentIndexed остаётся на томе навсегда. Зеркало bash.
        (Get-Content -LiteralPath $script:Sf -Raw) | Should -Match 'pending_restore=1'
    }

    It 'restores when the volume is gone but its folder is left behind' {
        # Главный кейс folder-mountpoint: папка на месте, тома нет. Со старой проверкой
        # `Test-Path` guard молчал — и NotContentIndexed не снимался никогда.
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        Mock Get-VwMountPoints { @('C:\') }
        Invoke-VwGuardFire -ArgList @($script:Mount) | Out-Null
        (Test-Path -LiteralPath $script:Mount) | Should -BeTrue
        # Исключение ставили МЫ, снять его можно только на смонтированном томе — значит долг
        # остаётся. Сессия сохраняется именно как долг (pending_restore): иначе следующий start
        # о нём не знает и NotContentIndexed остаётся на томе навсегда. Зеркало bash.
        (Get-Content -LiteralPath $script:Sf -Raw) | Should -Match 'pending_restore=1'
    }

    It 'keeps the exclusion while the volume table cannot be read' {
        Set-Content -LiteralPath $script:Sf -Value @("mount=$($script:Mount)", 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0', 'ttl_force=0')
        Mock Get-VwMountPoints { $null }
        Invoke-VwGuardFire -ArgList @($script:Mount) | Out-Null
        Should -Invoke Enable-VwSearchIndex -Times 0 -Exactly   # вслепую не восстанавливаем
        (Test-Path -LiteralPath $script:Sf) | Should -BeTrue
    }

    It 'with no session is a quiet success' {
        Mock Get-VwMountPoints { @('C:\') }
        { Invoke-VwGuardFire -ArgList @($script:Mount) } | Should -Not -Throw
    }
}

Describe 'status' {
    BeforeEach {
        $script:Work = Join-Path ([System.IO.Path]::GetTempPath()) ("vw_st_" + [Guid]::NewGuid().ToString('N'))
        $script:VW_STATE_DIR = Join-Path $script:Work 'state'
    }
    AfterEach {
        Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'reports no sessions when the state dir is empty' {
        ((Invoke-VwStatus) -join "`n") | Should -Match 'no active sessions'
    }

    It 'lists an active session' {
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:VW_STATE_DIR 'm') -Value @('mount=V:\', 'started=1000', 'search_was=enabled', 'search_set=1', 'ttl_secs=0')
        ((Invoke-VwStatus) -join "`n") | Should -Match 'V:'
    }

    It 'shows an owed restore as a debt, not as a running session' {
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:VW_STATE_DIR 'debt_x') -Value @('mount=F:\', 'started=1000', 'search_was=enabled', 'search_set=1', 'pending_restore=1')
        $out = (Invoke-VwStatus) -join "`n"
        $out | Should -Match 'still owed'
        $out | Should -Not -Match 'session: F:'
    }

    It 'tells two debts at the same letter apart by volume' {
        New-Item -ItemType Directory -Path $script:VW_STATE_DIR -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:VW_STATE_DIR 'debt_a') -Value @('mount=F:\', 'started=1000', 'pending_restore=1', 'volume=VOL-A')
        Set-Content -LiteralPath (Join-Path $script:VW_STATE_DIR 'debt_b') -Value @('mount=F:\', 'started=1000', 'pending_restore=1', 'volume=VOL-B')
        $out = (Invoke-VwStatus) -join "`n"
        $out | Should -Match 'VOL-A'
        $out | Should -Match 'VOL-B'
    }
}

Describe 'hooks' {
    BeforeEach {
        $script:Work = Join-Path ([System.IO.Path]::GetTempPath()) ("vw_h_" + [Guid]::NewGuid().ToString('N'))
        $script:ST_HOOK_DIR = Join-Path $script:Work 'hooks'
    }
    AfterEach {
        Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'installs managed hooks and removes only its own' {
        Invoke-VwInstallHooks -Self 'C:\vw\vaultwatch.ps1' | Out-Null
        (Test-Path (Join-Path $script:ST_HOOK_DIR 'post-open.cmd')) | Should -BeTrue
        (Test-Path (Join-Path $script:ST_HOOK_DIR 'post-close.cmd')) | Should -BeTrue
        Invoke-VwUninstallHooks | Out-Null
        (Test-Path (Join-Path $script:ST_HOOK_DIR 'post-open.cmd')) | Should -BeFalse
    }

    It 'does not overwrite a foreign hook' {
        New-Item -ItemType Directory -Path $script:ST_HOOK_DIR -Force | Out-Null
        $foreign = Join-Path $script:ST_HOOK_DIR 'post-open.cmd'
        Set-Content -LiteralPath $foreign -Value 'echo user-owned'
        Invoke-VwInstallHooks -Self 'C:\vw\vaultwatch.ps1' | Out-Null
        (Get-Content -LiteralPath $foreign -Raw) | Should -Match 'user-owned'
    }
}

Describe 'i18n + CLI' {
    It 'ST_LANG=uk -> Ukrainian strings, usage and yes prompt' {
        $prev = $env:ST_LANG; $prevYes = $env:ST_ASSUME_YES
        try {
            $env:ST_LANG = 'uk-UA'
            $script:VW_LOCALE = Get-VwLocale
            $script:VW_LOCALE | Should -Be 'uk'
            (T 'no_session' 'X:') | Should -Match 'немає активної сесії vaultwatch для X:'
            Get-VwUsage | Should -Match 'Прапорці'
            Mock Read-Host { 'yes' }
            $env:ST_ASSUME_YES = $null
            Confirm-Vw 'q' | Should -BeTrue
            Should -Invoke Read-Host -ParameterFilter { $Prompt -eq 'q [введи yes]' }
        } finally {
            $env:ST_ASSUME_YES = $prevYes
            if ($null -eq $prev) { Remove-Item Env:\ST_LANG -ErrorAction SilentlyContinue } else { $env:ST_LANG = $prev }
            $script:VW_LOCALE = 'en'
        }
    }
    It 'every en string has a ru and a uk twin' {
        # T is a switch, not a table, so parity is read off the source: a missing key
        # prints its own name to the user. Commented-out branches do not count.
        $src = (Get-Content -LiteralPath $script:ScriptPath | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
        $keys = [regex]::Matches($src, "'en:(\w+)'") | ForEach-Object { $_.Groups[1].Value }
        $keys.Count | Should -BeGreaterThan 0
        $missing = foreach ($lang in 'ru', 'uk') {
            $keys | Where-Object { $src -notmatch "'${lang}:$_'" } | ForEach-Object { "${lang}:$_" }
        }
        $missing | Should -BeNullOrEmpty
    }
    It 'returns English watching string by default' {
        $script:VW_LOCALE = 'en'
        (T 'watching' 'V:\') | Should -Match 'Windows Search'
    }
    It 'falls back to the key for an unknown id' {
        (T 'no_such_key') | Should -Be 'no_such_key'
    }
    It 'prints the version (child pwsh)' {
        $out = & pwsh -NoProfile -File $script:ScriptPath version
        # version-agnostic: не привязываемся к конкретному номеру (иначе рвётся на каждом bump)
        ($out -join "`n") | Should -Match 'vaultwatch \d+\.\d+\.\d+'
    }
    It 'exits non-zero on an unknown command (child pwsh)' {
        & pwsh -NoProfile -File $script:ScriptPath bogus *> $null
        $LASTEXITCODE | Should -Not -Be 0
    }
    It 'accepts --yes anywhere in the args instead of treating it as a command (P2-12)' {
        $out = & pwsh -NoProfile -File $script:ScriptPath --yes version
        $LASTEXITCODE | Should -Be 0
        ($out -join "`n") | Should -Match 'vaultwatch \d+\.\d+\.\d+'
        $out = & pwsh -NoProfile -File $script:ScriptPath version --yes
        $LASTEXITCODE | Should -Be 0
        ($out -join "`n") | Should -Match 'vaultwatch \d+\.\d+\.\d+'
    }
    It 'usage documents the --yes flag' {
        (Get-VwUsage) | Should -Match '--yes'
    }
}

# AUDIT_2026-08-03, отложенное из Codex-ревью Pack #1: путь тома вида 'V:\' в аргументах
# задачи планировщика. Хвостовой backslash экранировал закрывающую кавычку — задача получала
# 'V:"' вместо тома и _guard_fire/_ttl_fire срабатывали вхолостую.
Describe 'ConvertTo-VwArgvSafe — хвостовые слэши в argv (Codex Pack #1)' {
    It 'удваивает хвостовой backslash' {
        ConvertTo-VwArgvSafe 'V:\' | Should -Be 'V:\\'
    }
    It 'удваивает все хвостовые слэши, но не трогает середину пути' {
        ConvertTo-VwArgvSafe 'C:\path\to\vault\\' | Should -Be 'C:\path\to\vault\\\\'
        ConvertTo-VwArgvSafe 'C:\path\to\vault'   | Should -Be 'C:\path\to\vault'
    }
    It 'оставляет обычную строку как есть' {
        ConvertTo-VwArgvSafe 'plain' | Should -Be 'plain'
    }
}

# Аудит 2026-09-07, F03: задачи планировщика и хуки стартовали `pwsh -NoProfile -File ...` без
# -ExecutionPolicy Bypass. Процессная политика установленного шима на задачу не переносится: на
# машине с эффективной Restricted задача регистрируется как Ready и на срабатывании не делает
# ничего — TTL истекает при открытом сейфе, guard не возвращает исключение индексации.
Describe 'Фоновые входы несут -ExecutionPolicy Bypass (F03)' {
    It 'аргументы TTL-задачи' {
        $arg = Get-VwPwshArgs -Self 'C:\tools\lib\vaultwatch.ps1' -Verb '_ttl_fire' -Mount 'V:\' -Hidden
        $arg | Should -Match '-ExecutionPolicy Bypass'
        $arg | Should -Match '-WindowStyle Hidden'
        $arg | Should -Match '_ttl_fire'
        # хвостовой backslash по-прежнему удвоен (Codex Pack #1 не сломан)
        $arg | Should -Match ([regex]::Escape('"V:\\"'))
    }
    It 'аргументы guard-задачи' {
        $arg = Get-VwPwshArgs -Self 'C:\tools\lib\vaultwatch.ps1' -Verb '_guard_fire' -Mount 'V:\' -Hidden
        $arg | Should -Match '-ExecutionPolicy Bypass'
        $arg | Should -Match '_guard_fire'
    }
    It 'хук securetrash тоже стартует с Bypass' {
        $dir = Join-Path $TestDrive 'hooks'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $script:ST_HOOK_DIR = $dir
        Write-VwHook -Name 'post-open.cmd' -Action 'start' -Self 'C:\tools\lib\vaultwatch.ps1'
        (Get-Content -LiteralPath (Join-Path $dir 'post-open.cmd') -Raw) | Should -Match '-ExecutionPolicy Bypass'
    }
}
