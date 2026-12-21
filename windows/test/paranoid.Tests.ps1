# Pester 5 — the logic of paranoid.ps1 (the Windows mirror of the launcher). Dot-sourced under
# ST_NO_MAIN=1: defines the functions without starting the interactive loop. paranoid is a thin
# launcher: it does nothing with secrets itself, it only dispatches the five CLIs. So the seams
# are MOCKED (Invoke-PnTool, Read-PnLine, *-State), and the tests verify the orchestration: which
# tool is called with which arguments, instant panic (now --hard), vault open/close, ttl for watch.
# The CLI level (version, exit codes) — via a fresh pwsh.

BeforeAll {
    # The launcher writes what the user must SEE to [Console]::Out, never to the pipeline:
    # every action runs inside `if (Invoke-PnDispatch ...)`, and an if-condition consumes the
    # success stream. So the tests read the console the same way the user does.
    function global:Get-PnScreen {
        param([scriptblock]$Body)
        $sw = New-Object System.IO.StringWriter
        $orig = [Console]::Out
        [Console]::SetOut($sw)
        try { & $Body | Out-Null } finally { [Console]::SetOut($orig) }
        return $sw.ToString()
    }
    # Warnings and refusals go to [Console]::Error, so a test about what the user is told
    # has to read both streams - reading only the screen would miss exactly those lines.
    function global:Get-PnCombinedOutput {
        param([scriptblock]$Body)
        $so = New-Object System.IO.StringWriter
        $se = New-Object System.IO.StringWriter
        $origOut = [Console]::Out
        $origErr = [Console]::Error
        [Console]::SetOut($so); [Console]::SetError($se)
        try { & $Body | Out-Null } finally { [Console]::SetOut($origOut); [Console]::SetError($origErr) }
        return ($so.ToString() + "`n" + $se.ToString())
    }
    $env:ST_NO_MAIN = '1'
    $script:ScriptPath = Join-Path $PSScriptRoot '..\paranoid.ps1'
    . $script:ScriptPath
    Remove-Item Env:\ST_NO_MAIN -ErrorAction SilentlyContinue
}

AfterAll {
    Remove-Item Env:\ST_NO_MAIN -ErrorAction SilentlyContinue
}

Describe 'i18n' {
    It 'returns English chrome by default' {
        $script:PN_LOCALE = 'en'
        (T 'm_panic')      | Should -Match 'PANIC NOW'
        (T 'vault_open')   | Should -Be 'OPEN'
        (T 'vault_closed') | Should -Be 'closed'
    }
    It 'returns Russian chrome under ru locale' {
        $script:PN_LOCALE = 'ru'
        (T 'm_panic')      | Should -Match 'ПАНИКА'
        (T 'vault_open')   | Should -Be 'ОТКРЫТ'
        (T 'vault_closed') | Should -Be 'закрыт'
    }
    It 'falls back to the key for an unknown id' {
        (T 'no_such_key') | Should -Be 'no_such_key'
    }
    It 'returns Ukrainian chrome and exposure text under uk locale (ST_LANG=uk-UA)' {
        $prev = $env:ST_LANG
        $prevLocale = $script:PN_LOCALE
        try {
            $env:ST_LANG = 'uk-UA'
            $script:PN_LOCALE = Get-PnLocale
            $script:PN_LOCALE | Should -Be 'uk'
            (T 'm_panic')      | Should -Match 'ПАНІКА'
            (T 'vault_open')   | Should -Be 'ВІДКРИТИЙ'
            (T 'elev_declined') | Should -Match 'Запит прав відхилено'
            (Get-PnExpText 'title') | Should -Match 'де на цьому компʼютері'
        } finally {
            if ($null -eq $prev) { Remove-Item Env:\ST_LANG -ErrorAction SilentlyContinue } else { $env:ST_LANG = $prev }
            $script:PN_LOCALE = $prevLocale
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
}

Describe 'Get-PnDashboard — read-only status text' {
    BeforeEach {
        $script:PN_LOCALE = 'en'
        # vaultwatch/bitlocker must not touch the real system from the dashboard.
        Mock Get-PnBitLockerState  { 'unknown' }
        Mock Get-PnVaultwatchState { 'idle' }
        Mock Test-PnTool { $true }
    }

    It 'shows OPEN and the at-risk text when the vault is open' {
        Mock Get-PnVaultState { 'open' }
        $out = Get-PnDashboard
        $out | Should -Match 'OPEN'
        $out | Should -Match 'at risk while open'
    }

    It 'shows the closed label when the vault is closed' {
        Mock Get-PnVaultState { 'closed' }
        $out = Get-PnDashboard
        $out | Should -Match 'closed'
    }

    It 'says what will happen when the console has no rights (P0-2)' {
        # The board states the fact and what follows from it. It must not threaten a refusal:
        # picking a vault action now raises a UAC prompt instead of turning the user away.
        Mock Get-PnVaultState { 'closed' }
        Mock Get-PnAdminState { 'no' }
        $out = Get-PnDashboard
        $out | Should -Match 'Admin:'
        $out | Should -Match 'ask Windows for rights'
    }

    It 'does not nag about rights when the console has them' {
        Mock Get-PnVaultState { 'closed' }
        Mock Get-PnAdminState { 'yes' }
        $out = Get-PnDashboard
        $out | Should -Match 'Admin:'
        $out | Should -Not -Match 'ask Windows for rights'
    }

    It 'marks the panic line (not installed) when panic is absent' {
        Mock Get-PnVaultState { 'closed' }
        Mock Test-PnTool { $false } -ParameterFilter { $Tool -eq 'panic' }
        $out = Get-PnDashboard
        ($out -split "`n" | Where-Object { $_ -match 'PANIC NOW' }) | Should -Match 'not installed'
    }

    It 'does not mark the panic line (not installed) when panic is present' {
        Mock Get-PnVaultState { 'closed' }
        Mock Test-PnTool { $true } -ParameterFilter { $Tool -eq 'panic' }
        $out = Get-PnDashboard
        ($out -split "`n" | Where-Object { $_ -match 'PANIC NOW' }) | Should -Not -Match 'not installed'
    }
}

Describe 'Get-PnUpdateSummary — opt-in update check' {
    BeforeEach {
        # A saved answer on the dev machine must not leak into these verdicts.
        $script:OldLad = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_lad_" + [Guid]::NewGuid().ToString('N'))
        Mock Test-PnTool { $true }
        Remove-Item Env:\PARANOID_UPDATE_CHECK -ErrorAction SilentlyContinue
        Remove-Item Env:\PARANOID_UPDATE_FEED  -ErrorAction SilentlyContinue
    }
    AfterEach {
        Remove-Item Env:\PARANOID_UPDATE_CHECK -ErrorAction SilentlyContinue
        Remove-Item Env:\PARANOID_UPDATE_FEED  -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $env:LOCALAPPDATA -Recurse -Force -ErrorAction SilentlyContinue
        $env:LOCALAPPDATA = $script:OldLad
    }
    It 'stays silent when PARANOID_UPDATE_CHECK is unset (privacy default)' {
        Mock Get-PnToolVersion { '0.1.0' }
        Mock Get-PnLatestTag   { 'v9.9.9' }
        Get-PnUpdateSummary | Should -BeNullOrEmpty
    }
    It 'reports a newer release when enabled and available' {
        $feed = New-TemporaryFile
        Set-Content -LiteralPath $feed -Value 'ghostdraft=v0.1.9'
        $env:PARANOID_UPDATE_CHECK = '1'
        $env:PARANOID_UPDATE_FEED  = $feed.FullName
        Mock Get-PnToolVersion { '0.1.7' }
        $s = Get-PnUpdateSummary
        $s | Should -Match 'ghostdraft 0.1.7'
        $s | Should -Match '0\.1\.9'
        Remove-Item -LiteralPath $feed -ErrorAction SilentlyContinue
    }
    It 'is silent when the installed version is already latest' {
        $feed = New-TemporaryFile
        Set-Content -LiteralPath $feed -Value 'ghostdraft=v0.1.9'
        $env:PARANOID_UPDATE_CHECK = '1'
        $env:PARANOID_UPDATE_FEED  = $feed.FullName
        Mock Get-PnToolVersion { '0.1.9' }
        Get-PnUpdateSummary | Should -BeNullOrEmpty
        Remove-Item -LiteralPath $feed -ErrorAction SilentlyContinue
    }
    It 'does not flag when installed is newer than the feed (no false positive)' {
        $feed = New-TemporaryFile
        Set-Content -LiteralPath $feed -Value 'ghostdraft=v0.1.9'
        $env:PARANOID_UPDATE_CHECK = '1'
        $env:PARANOID_UPDATE_FEED  = $feed.FullName
        Mock Get-PnToolVersion { '0.2.0' }
        Get-PnUpdateSummary | Should -BeNullOrEmpty
        Remove-Item -LiteralPath $feed -ErrorAction SilentlyContinue
    }
}

Describe 'update check consent — asked once, saved, toggled with item 7' {
    BeforeEach {
        $script:PN_LOCALE = 'en'
        $script:OldLad = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_lad_" + [Guid]::NewGuid().ToString('N'))
        Remove-Item Env:\PARANOID_UPDATE_CHECK -ErrorAction SilentlyContinue
        Mock Invoke-PnPause { }
    }
    AfterEach {
        Remove-Item Env:\PARANOID_UPDATE_CHECK -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $env:LOCALAPPDATA -Recurse -Force -ErrorAction SilentlyContinue
        $env:LOCALAPPDATA = $script:OldLad
    }
    It 'is unanswered on a fresh install, and the check stays off' {
        Get-PnUpdateConsent | Should -Be ''
        Get-PnUpdateSummary | Should -BeNullOrEmpty
    }
    It 'a yes on the first start turns the check on and is not asked again' {
        Mock Read-PnLine { 'y' }
        Get-PnScreen { Request-PnUpdateConsent } | Should -Match 'github\.com'
        Get-PnUpdateConsent | Should -Be 'on'
        Get-PnScreen { Request-PnUpdateConsent } | Out-Null
        Should -Invoke Read-PnLine -Times 1 -Exactly
    }
    It 'Russian "да" counts as yes' {
        Mock Read-PnLine { 'Да' }
        Get-PnScreen { Request-PnUpdateConsent } | Out-Null
        Get-PnUpdateConsent | Should -Be 'on'
    }
    It 'Enter alone is a no, and the no is saved' {
        Mock Read-PnLine { '' }
        Get-PnScreen { Request-PnUpdateConsent } | Out-Null
        Get-PnUpdateConsent | Should -Be 'off'
    }
    It 'EOF saves nothing, so the question comes back next start' {
        Mock Read-PnLine { $null }
        Get-PnScreen { Request-PnUpdateConsent } | Out-Null
        Get-PnUpdateConsent | Should -Be ''
    }
    It 'PARANOID_UPDATE_CHECK overrides the saved answer both ways' {
        Set-PnUpdateConsent 'on'
        $env:PARANOID_UPDATE_CHECK = '0'
        Get-PnUpdateConsent | Should -Be 'off'
        Set-PnUpdateConsent 'off'
        $env:PARANOID_UPDATE_CHECK = '1'
        Get-PnUpdateConsent | Should -Be 'on'
    }
    It 'item 7 flips the saved answer and the dashboard shows it' {
        Mock Get-PnVaultState { 'closed' }
        Mock Get-PnBitLockerState { 'unknown' }
        Mock Get-PnVaultwatchState { 'idle' }
        Mock Test-PnTool { $true }
        Mock Get-PnUpdateSummary { '' }
        (Get-PnDashboard) | Should -Match '7\) Update check   off'
        Invoke-PnDispatch '7' | Should -BeFalse
        Get-PnUpdateConsent | Should -Be 'on'
        (Get-PnDashboard) | Should -Match '7\) Update check   on'
        Invoke-PnDispatch '7' | Out-Null
        Get-PnUpdateConsent | Should -Be 'off'
    }
    It 'item 7 under an environment override changes nothing and says why' {
        $env:PARANOID_UPDATE_CHECK = '1'
        Get-PnScreen { Invoke-PnDispatch '7' } | Should -Match 'PARANOID_UPDATE_CHECK=1'
        Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'paranoid-tools\update-consent') | Should -BeFalse
    }
    It 'changing the answer drops the cached summary' {
        $dir = Join-Path $env:LOCALAPPDATA 'paranoid-tools'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'update-check') -Value 'ghostdraft 0.1.7'
        Set-PnUpdateConsent 'off'
        Test-Path -LiteralPath (Join-Path $dir 'update-check') | Should -BeFalse
    }
}

Describe 'CLI: update и _update-check (для трея)' {
    BeforeEach {
        $script:OldLad = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_lad_" + [Guid]::NewGuid().ToString('N'))
        Remove-Item Env:\PARANOID_UPDATE_CHECK -ErrorAction SilentlyContinue
    }
    AfterEach {
        Remove-Item -LiteralPath $env:LOCALAPPDATA -Recurse -Force -ErrorAction SilentlyContinue
        $env:LOCALAPPDATA = $script:OldLad
    }
    It 'paranoid update runs item 6 and does not start the tray or the menu' {
        Mock Invoke-PnActUpdate { }
        Mock Start-PnTray { }
        Mock Read-PnLine { $null }
        Invoke-PnMain -Argv @('update')
        Should -Invoke Invoke-PnActUpdate -Times 1 -Exactly
        Should -Invoke Start-PnTray -Times 0
    }
    It '_update-check without consent touches nothing' {
        Mock Get-PnLatestTag { 'v9.9.9' }
        Invoke-PnMain -Argv @('_update-check')
        Should -Invoke Get-PnLatestTag -Times 0
        Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'paranoid-tools\update-check') | Should -BeFalse
    }
    It '_update-check with consent writes the cache the tray reads' {
        Set-PnUpdateConsent 'on'
        Mock Test-PnTool { $true }
        Mock Get-PnToolVersion { '0.1.0' }
        Mock Get-PnLatestTag { 'v0.2.0' }
        Invoke-PnMain -Argv @('_update-check')
        (Get-Content -LiteralPath (Join-Path $env:LOCALAPPDATA 'paranoid-tools\update-check') -Raw) | Should -Match '0\.1\.0'
    }
}

Describe 'ConvertTo-PnConsoleText — glyphs the console cannot encode' {
    # Windows PowerShell 5.1 writes [Console]::Out in the OEM codepage (437/866): no arrows
    # there, and the update banner came out as "? update available: ghostdraft 0.1.7?0.1.9".
    # ASCII stands in for the OEM codepage here: it lacks the arrows the same way.
    It 'replaces the arrows with ASCII when the encoding cannot hold them' {
        $t = "$([char]0x2B06) update available: ghostdraft 0.1.7$([char]0x2192)0.1.9"
        ConvertTo-PnConsoleText $t ([System.Text.Encoding]::ASCII) |
            Should -BeExactly '^ update available: ghostdraft 0.1.7->0.1.9'
    }
    It 'keeps the arrows when the encoding holds them' {
        $t = "$([char]0x2B06) ghostdraft 0.1.7$([char]0x2192)0.1.9"
        ConvertTo-PnConsoleText $t ([System.Text.Encoding]::UTF8) | Should -BeExactly $t
    }
    It 'leaves Cyrillic alone (the OEM codepage of a Russian Windows holds it)' {
        ConvertTo-PnConsoleText 'доступно обновление' ([System.Text.Encoding]::UTF8) |
            Should -BeExactly 'доступно обновление'
    }
}

Describe 'Get-PnDashboard — opt-in update line' {
    BeforeEach {
        $script:PN_LOCALE = 'en'
        Mock Get-PnBitLockerState  { 'unknown' }
        Mock Get-PnVaultwatchState { 'idle' }
        Mock Get-PnVaultState { 'closed' }
        Mock Test-PnTool { $true }
    }
    It 'shows the update line when a summary is present' {
        Mock Get-PnUpdateSummary { 'ghostdraft 0.1.7' + [char]0x2192 + '0.1.9' }
        ((Get-PnDashboard) -join "`n") | Should -Match 'update available'
    }
    It 'omits the update line when the summary is empty' {
        Mock Get-PnUpdateSummary { '' }
        ((Get-PnDashboard) -join "`n") | Should -Not -Match 'update available'
    }
}

Describe 'Get-PnVaultMenu — dynamic item 1 + delete gating + watch toggle' {
    BeforeEach {
        $script:PN_LOCALE = 'en'
        Mock Get-PnVaultwatchState { 'idle' }
        Mock Get-PnVaultMount { $null }
        Mock Test-PnTool { $true }
    }

    It 'item 1 reads "Create a vault" when none' {
        Mock Get-PnVaultState { 'none' }
        ((Get-PnVaultMenu) -split "`n" | Where-Object { $_ -match '1\)' }) | Should -Match 'Create a vault'
    }
    It 'item 1 reads "Open the vault" when closed' {
        Mock Get-PnVaultState { 'closed' }
        ((Get-PnVaultMenu) -split "`n" | Where-Object { $_ -match '1\)' }) | Should -Match 'Open the vault'
    }
    It 'item 1 reads "Close the vault" when open' {
        Mock Get-PnVaultState { 'open' }
        ((Get-PnVaultMenu) -split "`n" | Where-Object { $_ -match '1\)' }) | Should -Match 'Close the vault'
    }
    It 'delete (2) is live when a vault exists' {
        Mock Get-PnVaultState { 'closed' }
        ((Get-PnVaultMenu) -split "`n" | Where-Object { $_ -match '2\)' }) | Should -Match 'Delete the vault'
        ((Get-PnVaultMenu) -split "`n" | Where-Object { $_ -match '2\)' }) | Should -Not -Match 'no vault'
    }
    It 'delete (2) greyed (no vault) when none' {
        Mock Get-PnVaultState { 'none' }
        ((Get-PnVaultMenu) -split "`n" | Where-Object { $_ -match '2\)' }) | Should -Match 'no vault'
    }
    It 'delete (2) greyed (not installed) when securetrash absent' {
        Mock Test-PnTool { $false } -ParameterFilter { $Tool -eq 'securetrash' }
        Mock Get-PnVaultState { 'closed' }
        ((Get-PnVaultMenu) -split "`n" | Where-Object { $_ -match '2\)' }) | Should -Match 'not installed'
    }
    # Reset and Destroy were two items leading to the same place (Destroy, then Create).
    It 'has one delete item and no separate reset/destroy' {
        Mock Get-PnVaultState { 'closed' }
        $out = (Get-PnVaultMenu) -join "`n"
        $out | Should -Not -Match 'Reset'
        $out | Should -Not -Match 'Destroy'
        $out | Should -Not -Match '4\)'
    }
    It 'watch (3) shows "Watch vault" when idle' {
        Mock Get-PnVaultState { 'closed' }
        Mock Get-PnVaultwatchState { 'idle' }
        ((Get-PnVaultMenu) -split "`n" | Where-Object { $_ -match '3\)' }) | Should -Match 'Watch vault'
    }
    It 'watch (3) shows "Stop watching" when active' {
        Mock Get-PnVaultState { 'closed' }
        Mock Get-PnVaultwatchState { 'active' }
        ((Get-PnVaultMenu) -split "`n" | Where-Object { $_ -match '3\)' }) | Should -Match 'Stop watching'
    }
}

Describe 'Get-PnDashboard — top-level submenu groups' {
    BeforeEach {
        $script:PN_LOCALE = 'en'
        Mock Get-PnBitLockerState { 'unknown' }
        Mock Get-PnVaultwatchState { 'idle' }
        Mock Get-PnVaultState { 'closed' }
        Mock Test-PnTool { $true }
    }
    It 'shows the three submenu groups (Vault / Notepad / Secrets)' {
        $out = Get-PnDashboard
        $out | Should -Match 'Vault >'
        $out | Should -Match 'Notepad >'
        $out | Should -Match 'Secrets >'
    }
}

Describe 'Format-PnMenuItem' {
    BeforeEach { $script:PN_LOCALE = 'en' }

    It 'renders a bare item without a tool gate' {
        (Format-PnMenuItem 1 'Status') | Should -Be '  1) Status'
    }
    It 'appends (not installed) when the gating tool is absent' {
        Mock Test-PnTool { $false }
        (Format-PnMenuItem 4 'Split' 'seedsplit') | Should -Match 'not installed'
    }
    It 'omits (not installed) when the gating tool is present' {
        Mock Test-PnTool { $true }
        (Format-PnMenuItem 4 'Split' 'seedsplit') | Should -Not -Match 'not installed'
    }
}

Describe 'Get-PnVaultState (4-state: open / closed / none / unknown)' {
    # The usability probe talks to a real drive; these cases are about the table, so it is
    # mocked open and gets its own tests below.
    BeforeEach { Mock Test-PnMountUsable { $true } }
    AfterEach { Remove-Item Env:\ST_VAULT_PATH -ErrorAction SilentlyContinue }

    It 'reports open when the volume is in the volume table' {
        $script:VAULT_VOLUME = 'D:\'
        Mock Get-PnMountPoints { @('C:\', 'D:\') }
        (Get-PnVaultState) | Should -Be 'open'
    }
    It 'reports closed when the container exists but is not mounted' {
        $script:VAULT_VOLUME = 'D:\'
        $container = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_c_" + [Guid]::NewGuid().ToString('N') + ".vhdx")
        Set-Content -LiteralPath $container -Value 'x' -NoNewline
        $env:ST_VAULT_PATH = $container
        Mock Get-PnMountPoints { @('C:\') }
        try { (Get-PnVaultState) | Should -Be 'closed' }
        finally { Remove-Item -LiteralPath $container -Force -ErrorAction SilentlyContinue }
    }
    It 'reports none when neither the volume nor the container exists' {
        $script:VAULT_VOLUME = 'D:\'
        $env:ST_VAULT_PATH = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_c_" + [Guid]::NewGuid().ToString('N') + ".vhdx")
        Mock Get-PnMountPoints { @('C:\') }
        (Get-PnVaultState) | Should -Be 'none'
    }
    It 'reports none (no throw) when the vault volume is null and no container' {
        $script:VAULT_VOLUME = $null
        $env:ST_VAULT_PATH = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_c_" + [Guid]::NewGuid().ToString('N') + ".vhdx")
        Mock Get-PnMountPoints { @('C:\') }
        (Get-PnVaultState) | Should -Be 'none'
    }
    # The main case: a vault mounted into a FOLDER leaves it behind after an eject. The
    # "path exists" check called such a vault open — the dashboard cried "OPEN - at risk".
    It 'a folder left behind by an eject is not an open vault' {
        $script:VAULT_VOLUME = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_v_" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:VAULT_VOLUME -Force | Out-Null
        $env:ST_VAULT_PATH = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_c_" + [Guid]::NewGuid().ToString('N') + ".vhdx")
        Mock Get-PnMountPoints { @('C:\') }
        try { (Get-PnVaultState) | Should -Be 'none' }
        finally { Remove-Item -LiteralPath $script:VAULT_VOLUME -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'a neighbouring volume with a longer name is not the vault' {
        $script:VAULT_VOLUME = 'C:\Vault'
        $env:ST_VAULT_PATH = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_c_" + [Guid]::NewGuid().ToString('N') + ".vhdx")
        Mock Get-PnMountPoints { @('C:\', 'C:\Vault Backup\') }
        (Get-PnVaultState) | Should -Be 'none'
    }
    It 'reports unknown when the volume table cannot be read' {
        $script:VAULT_VOLUME = 'D:\'
        Mock Get-PnMountPoints { $null }
        (Get-PnVaultState) | Should -Be 'unknown'
    }
    # R5 as the live system actually presents it: locking a BitLocker volume takes the data
    # away and leaves the letter and the table entry untouched. The fixtures here used to
    # assume a locked volume drops out of the table, so the dashboard announced OPEN over a
    # volume panic had just locked (live Windows run, s46).
    It 'a locked volume keeps its letter in the table and is still not open' {
        $script:VAULT_VOLUME = 'D:\'
        $container = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_c_" + [Guid]::NewGuid().ToString('N') + ".vhdx")
        Set-Content -LiteralPath $container -Value 'x' -NoNewline
        $env:ST_VAULT_PATH = $container
        Mock Get-PnMountPoints { @('C:\', 'D:\') }
        Mock Test-PnMountUsable { $false }
        try { (Get-PnVaultState) | Should -Be 'closed' }
        finally { Remove-Item -LiteralPath $container -Force -ErrorAction SilentlyContinue }
    }
    It 'a drive that cannot be probed at all stays open — never a false all-clear' {
        $script:VAULT_VOLUME = 'D:\'
        Mock Get-PnMountPoints { @('D:\') }
        Mock Test-PnMountUsable { $true }
        (Get-PnVaultState) | Should -Be 'open'
    }
}

Describe 'unknown vault state — the launcher names it and refuses to guess' {
    BeforeEach {
        $script:VAULT_VOLUME = 'D:\'
        # The dashboard, the menu and watch re-read the drive letter before acting — keep it constant.
        Mock Get-PnVaultMount  { 'D:\' }
        Mock Get-PnMountPoints { $null }
        Mock Invoke-PnPause { }
        Mock Invoke-PnTool  { }
        Mock Get-PnAdminState { 'yes' }   # elevated console: the action runs in-process
    }

    It 'the dashboard says so instead of a green "closed"' {
        Mock Get-PnBitLockerState { 'on' }
        Mock Get-PnVaultwatchState { 'idle' }
        $out = (Get-PnDashboard) -join "`n"
        $out | Should -Match 'could not be determined'
        $out | Should -Not -Match 'closed'
    }

    It 'the vault menu keeps item 1 but promises no action' {
        $out = (Get-PnVaultMenu) -join "`n"
        $out | Should -Match 'state unknown'
        $out | Should -Match 'vault state unknown'   # delete — with the reason
    }

    It 'toggle, delete and watch all refuse instead of guessing' {
        foreach ($act in 'Invoke-PnActVault', 'Invoke-PnActDelete', 'Invoke-PnActWatch') {
            Mock Test-PnTool { $true }
            Mock Get-PnVaultwatchState { 'idle' }
            $out = Get-PnScreen { & $act }
            $out | Should -Match 'Refusing to guess'
        }
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
    }
}

Describe 'Get-PnVaultMount (F2: dynamic drive letter)' {
    AfterEach { Remove-Item Env:\ST_VAULT_VOLUME -ErrorAction SilentlyContinue }

    It 'honors the ST_VAULT_VOLUME override' {
        $env:ST_VAULT_VOLUME = 'X:\'
        (Get-PnVaultMount) | Should -Be 'X:\'
    }

    It 'reads the active drive letter from the securetrash mount sidecar' {
        $tmpHome = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_home_" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tmpHome -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $tmpHome 'SecureVault.vhdx.mount') -Value 'E:\' -NoNewline
        $savedUP = $env:USERPROFILE; $savedHOME = $env:HOME
        try {
            $env:USERPROFILE = $tmpHome; $env:HOME = $tmpHome
            (Get-PnVaultMount) | Should -Be 'E:\'
        } finally {
            $env:USERPROFILE = $savedUP; $env:HOME = $savedHOME
            Remove-Item -LiteralPath $tmpHome -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'returns $null when no sidecar and no override (vault closed)' {
        $tmpHome = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_home_" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tmpHome -Force | Out-Null
        $savedUP = $env:USERPROFILE; $savedHOME = $env:HOME
        try {
            $env:USERPROFILE = $tmpHome; $env:HOME = $tmpHome
            (Get-PnVaultMount) | Should -BeNullOrEmpty
        } finally {
            $env:USERPROFILE = $savedUP; $env:HOME = $savedHOME
            Remove-Item -LiteralPath $tmpHome -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Get-PnToolRepo' {
    It 'returns the panic repo url' {
        (Get-PnToolRepo 'panic') | Should -Match 'github.com/Di-kairos/paranoid-tools'
    }
    It 'returns empty for an unknown tool' {
        (Get-PnToolRepo 'nope') | Should -Be ''
    }
}

Describe 'dispatch — panic (choice 2)' {
    BeforeEach {
        Mock Invoke-PnTool { }
        Mock Get-PnAdminState { 'yes' }   # elevated console: the action runs in-process
        Mock Invoke-PnPause { }
        Mock Test-PnTool { $true } -ParameterFilter { $Tool -eq 'panic' }
    }

    It 'dispatches panic now --hard instantly (no confirm)' {
        # Panic is instant and always --hard: a button that demands "yes" defeats the purpose.
        Invoke-PnDispatch '2' | Should -BeFalse
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'panic' -and ($ToolArgs -contains 'now') -and ($ToolArgs -contains '--hard')
        }
    }

    It 'hands panic the moment of the press, so its report covers the UAC prompt too (s45)' {
        # panic's own stopwatch starts inside the command - after this launcher, after the
        # elevated re-launch and after the rights prompt. Only the caller knows when the person
        # actually pressed the key (audit 2026-09-07, §16.4).
        Invoke-PnDispatch '2' | Should -BeFalse
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            ($ToolArgs -join ' ') -match '--trigger-ms \d{13}'
        }
    }

    It 'declining the rights prompt still clears the clipboard and locks the screen (s45)' {
        # Live Windows run: refusing UAC left the machine exactly as it was, screen included -
        # the opposite of what pressing PANIC means. Only closing volumes needs rights.
        Mock Get-PnAdminState { 'no' }
        Mock Invoke-PnToolElevated { $false }
        Invoke-PnDispatch '2' | Should -BeFalse
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'panic' -and ($ToolArgs -contains 'now')
        }
    }

    It 'an accepted prompt runs panic once, elevated, and not again unelevated (s45)' {
        Mock Get-PnAdminState { 'no' }
        Mock Invoke-PnToolElevated { $true }
        Invoke-PnDispatch '2' | Should -BeFalse
        Should -Invoke Invoke-PnToolElevated -Times 1 -Exactly
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
    }

    It 'when panic is absent, runs nothing' {
        Mock Test-PnTool { $false } -ParameterFilter { $Tool -eq 'panic' }
        Invoke-PnDispatch '2' | Out-Null
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
    }
}

Describe 'top dispatch routes groups to submenu loops (3/4/5)' {
    BeforeEach {
        Mock Invoke-PnMenuVault { }
        Mock Invoke-PnMenuNotepad { }
        Mock Invoke-PnMenuSecrets { }
    }
    It 'choice 3 opens the vault submenu' {
        Invoke-PnDispatch '3' | Should -BeFalse
        Should -Invoke Invoke-PnMenuVault -Times 1 -Exactly
    }
    It 'choice 4 opens the notepad submenu' {
        Invoke-PnDispatch '4' | Out-Null
        Should -Invoke Invoke-PnMenuNotepad -Times 1 -Exactly
    }
    It 'choice 5 opens the secrets submenu' {
        Invoke-PnDispatch '5' | Out-Null
        Should -Invoke Invoke-PnMenuSecrets -Times 1 -Exactly
    }
}

Describe 'vault submenu dispatch — open/close/create smart (item 1) + size' {
    BeforeEach {
        Mock Invoke-PnTool { }
        Mock Get-PnAdminState { 'yes' }   # elevated console: the action runs in-process
        Mock Invoke-PnPause { }
        $script:PN_LOCALE = 'en'
    }

    It 'closes the vault when it is open' {
        Mock Get-PnVaultState { 'open' }
        Invoke-PnVaultDispatch '1' | Should -BeFalse
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'securetrash' -and ($ToolArgs -contains 'vault') -and ($ToolArgs -contains 'close')
        }
    }
    It 'opens the vault when it is closed' {
        Mock Get-PnVaultState { 'closed' }
        Invoke-PnVaultDispatch '1' | Out-Null
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'securetrash' -and ($ToolArgs -contains 'vault') -and ($ToolArgs -contains 'open')
        }
    }
    It 'creates the vault (default size) when none and size empty' {
        Mock Get-PnVaultState { 'none' }
        Mock Read-PnLine { '' }
        Invoke-PnVaultDispatch '1' | Out-Null
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'securetrash' -and (($ToolArgs -join ' ') -eq 'vault create --open')
        }
    }
    It 'creates the vault with a chosen MB size cap' {
        Mock Get-PnVaultState { 'none' }
        Mock Read-PnLine { '5120' }
        Invoke-PnVaultDispatch '1' | Out-Null
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'securetrash' -and ($ToolArgs -contains 'create') -and ($ToolArgs -contains '5120') -and ($ToolArgs -contains '--open')
        }
    }
    It 'invalid size cancels create (nothing dispatched)' {
        Mock Get-PnVaultState { 'none' }
        Mock Read-PnLine { 'big' }
        Invoke-PnVaultDispatch '1' | Out-Null
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
    }
}

Describe 'vault submenu dispatch — delete (item 2): 1 = new vault, 2 = for good, else cancel' {
    BeforeEach {
        Mock Invoke-PnTool { }
        Mock Get-PnAdminState { 'yes' }   # elevated console: the action runs in-process
        Mock Invoke-PnPause { }
        Mock Test-PnTool { $true } -ParameterFilter { $Tool -eq 'securetrash' }
        Mock Get-PnVaultState { 'closed' }
        $script:PN_LOCALE = 'en'
    }

    It '1 means a new vault: securetrash vault reset (default size)' {
        Mock Read-PnLine { '1' } -ParameterFilter { $Prompt -match 'Choose' }
        Mock Read-PnLine { '' }  -ParameterFilter { $Prompt -notmatch 'Choose' }
        Invoke-PnVaultDispatch '2' | Out-Null
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'securetrash' -and (($ToolArgs -join ' ') -eq 'vault reset')
        }
    }
    It 'passes a chosen size to reset' {
        Mock Read-PnLine { '1' }    -ParameterFilter { $Prompt -match 'Choose' }
        Mock Read-PnLine { '2048' } -ParameterFilter { $Prompt -notmatch 'Choose' }
        Invoke-PnVaultDispatch '2' | Out-Null
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'securetrash' -and ($ToolArgs -contains 'reset') -and ($ToolArgs -contains '2048')
        }
    }
    It '2 means destroy, no new vault' {
        Mock Read-PnLine { '2' }
        Invoke-PnVaultDispatch '2' | Out-Null
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'securetrash' -and (($ToolArgs -join ' ') -eq 'vault destroy')
        }
        Should -Invoke Invoke-PnTool -Times 0 -Exactly -ParameterFilter { $ToolArgs -contains 'reset' }
    }
    # A live user read "n" on the old [Y/n] as "cancel" and it deleted for good.
    It 'Enter, 0 and n delete nothing' {
        foreach ($ans in '', '0', 'n') {
            $global:PnTestAnswer = $ans
            Mock Read-PnLine { $global:PnTestAnswer }
            Invoke-PnVaultDispatch '2' | Out-Null
        }
        Remove-Variable -Name PnTestAnswer -Scope Global
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
    }
    It 'names all three outcomes and that "y" cancels the confirm' {
        Mock Read-PnLine { '0' }
        $out = Get-PnScreen { Invoke-PnVaultDispatch '2' | Out-Null }
        $out | Should -Match '1\) A new empty vault'
        $out | Should -Match '2\) Nothing — delete the vault for good'
        $out | Should -Match '0\) Cancel — keep the vault'
        $out | Should -Match '"y" cancels'
    }
    It 'warns before it asks' {
        Mock Read-PnLine { '2' }
        $out = Get-PnScreen { Invoke-PnVaultDispatch '2' | Out-Null }
        $out | Should -Match 'destroys the vault with everything inside'
    }
    It 'is a no-op when there is no vault' {
        Mock Get-PnVaultState { 'none' }
        Invoke-PnVaultDispatch '2' | Out-Null
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
    }
    It 'when securetrash is absent, runs nothing' {
        Mock Test-PnTool { $false } -ParameterFilter { $Tool -eq 'securetrash' }
        Invoke-PnVaultDispatch '2' | Out-Null
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
    }
    It '`paranoid delete-vault` runs the same flow' {
        Mock Read-PnLine { '2' }
        Invoke-PnMain -Argv @('delete-vault')
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter { $ToolArgs -contains 'destroy' }
    }
}

Describe 'vault submenu dispatch — watch toggle (item 3)' {
    BeforeEach {
        Mock Invoke-PnTool { }
        Mock Get-PnAdminState { 'yes' }   # elevated console: the action runs in-process
        Mock Invoke-PnPause { }
        # Via the override: Invoke-PnActWatch refreshes $script:VAULT_VOLUME = Get-PnVaultMount,
        # and Get-PnVaultMount reads ST_VAULT_VOLUME first — so the refresh does not clobber 'V:\'.
        $env:ST_VAULT_VOLUME = 'V:\'
        # The volume is in the table: otherwise the state is unknown and watch honestly refuses to start.
        Mock Get-PnMountPoints { @('C:\', 'V:\') }
    }
    AfterEach { Remove-Item Env:\ST_VAULT_VOLUME -ErrorAction SilentlyContinue }

    It 'passes --ttl when a duration is entered (idle → start)' {
        Mock Get-PnVaultwatchState { 'idle' }
        Mock Read-PnLine { '30m' }
        Invoke-PnVaultDispatch '3' | Out-Null
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'vaultwatch' -and ($ToolArgs -contains 'start') -and
            ($ToolArgs -contains '--ttl') -and ($ToolArgs -contains '30m') -and ($ToolArgs -contains 'V:\')
        }
    }
    It 'omits --ttl when the duration is empty (idle → start)' {
        Mock Get-PnVaultwatchState { 'idle' }
        Mock Read-PnLine { '' }
        Invoke-PnVaultDispatch '3' | Out-Null
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'vaultwatch' -and ($ToolArgs -contains 'start') -and
            ($ToolArgs -contains 'V:\') -and (-not ($ToolArgs -contains '--ttl'))
        }
    }
    It 'stops the watch when already active (active → stop, no TTL prompt)' {
        Mock Get-PnVaultwatchState { 'active' }
        Mock Read-PnLine { '30m' }
        Invoke-PnVaultDispatch '3' | Out-Null
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'vaultwatch' -and ($ToolArgs -contains 'stop') -and ($ToolArgs -contains 'V:\')
        }
        Should -Invoke Read-PnLine -Times 0 -Exactly
    }
    It 'returns $true on back (0)' { (Invoke-PnVaultDispatch '0') | Should -BeTrue }
}

Describe 'notepad submenu dispatch (ghostdraft)' {
    BeforeEach {
        Mock Invoke-PnTool { }
        Mock Get-PnAdminState { 'yes' }   # elevated console: the action runs in-process
        Mock Invoke-PnPause { }
        $script:PN_LOCALE = 'en'
    }
    It '1 (unified note) runs ghostdraft new --clipboard (with a DANGER caveat first)' {
        # The note flow is collapsed into one item: write/edit/copy. On Windows the honest
        # DANGER caveat (no clipboard auto-wipe) is printed via Write-Output before the run,
        # so we verify the call itself (Out-Null swallows the hint), not the return value.
        $out = Get-PnScreen { Invoke-PnNotepadDispatch '1' }
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'ghostdraft' -and ($ToolArgs -contains 'new') -and ($ToolArgs -contains '--clipboard')
        }
        $out | Should -Match 'auto-clear'
    }
    It '2 runs ghostdraft pipe (and shows a paste hint first)' {
        $out = Get-PnScreen { Invoke-PnNotepadDispatch '2' }
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'ghostdraft' -and ($ToolArgs -contains 'pipe')
        }
        $out | Should -Match 'nothing is written to disk'
    }
    It '3 runs nothing (third item collapsed away)' {
        Invoke-PnNotepadDispatch '3' | Out-Null
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
    }
    It 'unknown choice runs nothing' {
        Invoke-PnNotepadDispatch 'x' | Out-Null
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
    }
    It 'returns $true on back (0)' { (Invoke-PnNotepadDispatch '0') | Should -BeTrue }
}

Describe 'secrets submenu dispatch (seedsplit) + status (top 1)' {
    BeforeEach {
        Mock Invoke-PnTool { }
        Mock Get-PnAdminState { 'yes' }   # elevated console: the action runs in-process
        Mock Invoke-PnPause { }
        Mock Test-PnTool { $true }
    }
    It 'top choice 1 runs securetrash check (and vaultwatch status)' {
        Invoke-PnDispatch '1' | Out-Null
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'securetrash' -and ($ToolArgs -contains 'check')
        }
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'vaultwatch' -and ($ToolArgs -contains 'status')
        }
    }
    It 'secrets 1 runs seedsplit split and leaves the prompt to the tool itself' {
        # seedsplit prints the prompt itself (and reads the input without echo) — the launcher
        # dropped its own, otherwise the user got two different instructions in a row (AUDIT_2026-08-03 P2-1).
        $out = Get-PnScreen { Invoke-PnSecretsDispatch '1' }
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'seedsplit' -and ($ToolArgs -contains 'split')
        }
        $out | Should -Not -Match 'Paste the secret'
    }
    It 'secrets 2 runs seedsplit combine (and shows a one-per-line prompt)' {
        $out = Get-PnScreen { Invoke-PnSecretsDispatch '2' }
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'seedsplit' -and ($ToolArgs -contains 'combine')
        }
        $out | Should -Match 'one per line'
    }
    It 'returns $true on back (0)' { (Invoke-PnSecretsDispatch '0') | Should -BeTrue }
}

# --- Found on real hardware: choosing "3 Vault" cleared the screen and showed nothing but the
# "Choose:" prompt. Every menu and action runs inside `if (Invoke-PnDispatch $choice) { break }`
# in the main loop, and an if-condition swallows the whole success stream of what it evaluates —
# so Write-Output from a submenu went nowhere. The unit tests all called the render functions
# directly and never saw it. These drive the dispatch tree the way the loop does. ---
Describe 'menus reach the screen through the dispatch tree (live-hardware regression)' {

    BeforeEach {
        $script:PN_LOCALE = 'en'
        Mock Get-PnVaultState { 'closed' }
        Mock Get-PnVaultwatchState { 'idle' }
        Mock Test-PnTool { $true }
        Mock Get-PnVaultMount { 'D:\' }
        Mock Clear-Host { }
        Mock Invoke-PnTool { }
        Mock Get-PnAdminState { 'yes' }   # elevated console: the action runs in-process
        Mock Invoke-PnPause { }
    }

    It 'the vault submenu is printed, not swallowed by the caller' {
        # Read-PnLine returns '0' so the submenu loop renders once and returns.
        Mock Read-PnLine { '0' }
        $out = Get-PnScreen { Invoke-PnDispatch '3' }
        $out | Should -Match 'Vault — encrypted container'
        $out | Should -Match 'Open the vault'
    }

    It 'the notepad submenu is printed' {
        Mock Read-PnLine { '0' }
        $out = Get-PnScreen { Invoke-PnDispatch '4' }
        $out | Should -Match 'Notepad — ephemeral text'
    }

    It 'the secrets submenu is printed' {
        Mock Read-PnLine { '0' }
        $out = Get-PnScreen { Invoke-PnDispatch '5' }
        $out | Should -Match 'Secrets — Shamir shares'
    }

    It 'a tool run from a menu item shows its output too' {
        # `securetrash check` from item 1 was swallowed the same way: PowerShell captures a
        # child process's stdout into the caller's pipeline.
        Mock Invoke-PnTool { Write-PnScreen 'TOOL SPOKE' }
        Mock Get-PnAdminState { 'yes' }
        $out = Get-PnScreen { Invoke-PnDispatch '1' }
        $out | Should -Match 'TOOL SPOKE'
    }
}

# --- Parity with the macOS launcher, which has had item 6 all along. It was missing here for
# a real reason — there was no umbrella installer on Windows — and that reason is gone. ---
# --- Usability call: telling someone to close the window and reopen PowerShell by right-click
# is a step they have to learn before they can open their own vault. The vault still cannot run
# without administrator rights — that is Windows — but asking for them is now one click. ---
Describe 'admin-only actions ask Windows for rights instead of sending the user away' {

    BeforeEach {
        $script:PN_LOCALE = 'en'
        $script:VAULT_VOLUME = 'D:\'
        Mock Test-PnTool { $true }
        Mock Invoke-PnPause { }
        Mock Invoke-PnTool { }
        Mock Invoke-PnToolElevated { $true }
        Mock Get-PnVaultState { 'closed' }
        Mock Get-PnVaultMount { 'D:\' }
        Mock Get-PnVaultwatchState { 'idle' }
        Mock Read-PnLine { '' }
    }

    It 'runs in-process when the console already has rights (no prompt)' {
        Mock Get-PnAdminState { 'yes' }
        Invoke-PnActVault
        Should -Invoke Invoke-PnTool -Times 1 -Exactly
        Should -Invoke Invoke-PnToolElevated -Times 0 -Exactly
    }

    It 'asks Windows for rights when the console has none' {
        Mock Get-PnAdminState { 'no' }
        Invoke-PnActVault
        Should -Invoke Invoke-PnToolElevated -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'securetrash' -and ($ToolArgs -contains 'open')
        }
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
    }

    It 'says what is about to happen and where the password goes' {
        Mock Get-PnAdminState { 'no' }
        $out = Get-PnScreen { Invoke-PnActVault }
        $out | Should -Match 'administrator rights'
        $out | Should -Match 'own window'
    }

    It 'a declined prompt does nothing and says so' {
        Mock Get-PnAdminState { 'no' }
        Mock Invoke-PnToolElevated { $false }
        $out = Get-PnScreen { Invoke-PnActVault }
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
        $out | Should -Not -Match 're-read'
    }

    It 'delete, watch and panic take the same path' {
        Mock Get-PnAdminState { 'no' }
        Mock Read-PnVaultSize { '' }
        Mock Read-PnLine { '1' } -ParameterFilter { $Prompt -match 'Choose' }   # delete: a new vault
        foreach ($act in 'Invoke-PnActDelete', 'Invoke-PnActWatch', 'Invoke-PnActPanic') {
            Get-PnScreen { & $act } | Out-Null
        }
        Should -Invoke Invoke-PnToolElevated -Times 3 -Exactly
    }

    It 'the dashboard no longer threatens a refusal it will not make' {
        Mock Get-PnAdminState { 'no' }
        Mock Get-PnBitLockerState { 'unknown' }
        $out = Get-PnDashboard
        $out | Should -Match 'ask Windows for rights'
        $out | Should -Not -Match 'will refuse'
    }

    It '_elevated runs one tool and waits before closing the window' {
        # The window is opened by UAC and would otherwise vanish with the output — and with the
        # password prompt the user is supposed to type into.
        Invoke-PnMain -Argv @('_elevated', 'securetrash', 'vault', 'open')
        Should -Invoke Invoke-PnTool -Times 1 -Exactly -ParameterFilter {
            $Tool -eq 'securetrash' -and ($ToolArgs -contains 'vault') -and ($ToolArgs -contains 'open')
        }
        Should -Invoke Read-PnLine -Times 1 -Exactly
    }
}

Describe 'Update (menu item 6) — parity with the macOS launcher' {

    BeforeEach {
        $script:PN_LOCALE = 'en'
        $script:Work = Join-Path ([System.IO.Path]::GetTempPath()) ("pn_upd_" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $script:Work 'windows') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:Work 'windows\install.cmd') -Value '@echo off'
        Set-Content -LiteralPath (Join-Path $script:Work 'windows\install.ps1') -Value '# installer'
        Mock Invoke-PnPause { }
        Mock Read-PnLine { 'yes' }
        Mock Test-PnGitClone { $true }
        Mock Invoke-PnGitPull { $true }
        Mock Invoke-PnInstaller { $true }
    }
    AfterEach {
        Remove-Item Env:\PARANOID_SRC -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'the item is on the dashboard' {
        Mock Get-PnVaultState { 'closed' }
        Mock Get-PnBitLockerState { 'unknown' }
        Mock Get-PnVaultwatchState { 'idle' }
        Mock Test-PnTool { $true }
        (Get-PnDashboard) | Should -Match '6\) Update'
    }

    It 'choice 6 runs the update' {
        Mock Invoke-PnActUpdate { }
        Invoke-PnDispatch '6' | Should -BeFalse
        Should -Invoke Invoke-PnActUpdate -Times 1 -Exactly
    }

    It 'PARANOID_SRC wins when it points at a clone' {
        $env:PARANOID_SRC = $script:Work
        Get-PnUpdateSource | Should -Be $script:Work
    }

    It 'a directory without the installer is not a clone' {
        $env:PARANOID_SRC = ([System.IO.Path]::GetTempPath())
        Get-PnUpdateSource | Should -Not -Be ([System.IO.Path]::GetTempPath())
    }

    It 'refuses to guess when no clone is known, and installs nothing' {
        Mock Get-PnUpdateSource { '' }
        $err = Get-PnScreen { Invoke-PnActUpdate }   # the refusal goes to stderr; screen stays clean
        Should -Invoke Invoke-PnInstaller -Times 0 -Exactly
        $err | Should -Not -Match 'Running the installer'
    }

    It 'a confirmation that is not "yes" cancels before touching anything' {
        $env:PARANOID_SRC = $script:Work
        Mock Read-PnLine { 'y' }
        $out = Get-PnScreen { Invoke-PnActUpdate }
        Should -Invoke Invoke-PnGitPull -Times 0 -Exactly
        Should -Invoke Invoke-PnInstaller -Times 0 -Exactly
        $out | Should -Match 'Cancelled'
    }

    It 'pulls the clone, then runs the installer' {
        $env:PARANOID_SRC = $script:Work
        $out = Get-PnScreen { Invoke-PnActUpdate }
        Should -Invoke Invoke-PnGitPull -Times 1 -Exactly
        Should -Invoke Invoke-PnInstaller -Times 1 -Exactly
        $out | Should -Match 'Update finished'
    }

    It 'still installs when the pull fails, and says nothing new arrived' {
        $env:PARANOID_SRC = $script:Work
        Mock Invoke-PnGitPull { $false }
        $out = Get-PnCombinedOutput { Invoke-PnActUpdate }
        Should -Invoke Invoke-PnInstaller -Times 1 -Exactly
        # The closing line is the one people read: a run that pulled nothing must not end
        # like a successful update (live Windows run, s55).
        $out | Should -Not -Match 'Update finished'
        $out | Should -Match 'nothing new arrived'
    }

    It 'installs from a plain copy when it is not a git clone, and does not call it an update' {
        $env:PARANOID_SRC = $script:Work
        Mock Test-PnGitClone { $false }
        $out = Get-PnCombinedOutput { Invoke-PnActUpdate }
        Should -Invoke Invoke-PnGitPull -Times 0 -Exactly
        Should -Invoke Invoke-PnInstaller -Times 1 -Exactly
        $out | Should -Not -Match 'Update finished'
        $out | Should -Match 'not a git clone'
        $out | Should -Match 'nothing new arrived'
    }

    It 'does not report success when the installer failed' {
        $env:PARANOID_SRC = $script:Work
        Mock Invoke-PnInstaller { $false }
        $out = Get-PnScreen { Invoke-PnActUpdate }
        $out | Should -Not -Match 'Update finished'
    }
}

Describe 'dispatch — quit and unknown' {
    BeforeEach {
        Mock Invoke-PnTool { }
        Mock Get-PnAdminState { 'yes' }   # elevated console: the action runs in-process
        Mock Invoke-PnPause { }
    }

    It 'returns $true for 0' { (Invoke-PnDispatch '0') | Should -BeTrue }
    It 'returns $true for q' { (Invoke-PnDispatch 'q') | Should -BeTrue }
    It 'returns $true for Q' { (Invoke-PnDispatch 'Q') | Should -BeTrue }
    It 'returns $false for an unknown choice (redraws the menu)' {
        (Invoke-PnDispatch 'zzz') | Should -BeFalse
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
    }
}

Describe 'CLI surface (child pwsh)' {
    It 'prints the version' {
        $out = & pwsh -NoProfile -File $script:ScriptPath version
        ($out -join "`n") | Should -Match 'paranoid 0\.1\.0'
    }
    It 'exposure --json prints valid JSON, and a bad option exits non-zero' {
        $out = & pwsh -NoProfile -File $script:ScriptPath exposure --json
        $LASTEXITCODE | Should -Be 0
        (($out -join "`n") | ConvertFrom-Json).report | Should -Be 'exposure'
        & pwsh -NoProfile -File $script:ScriptPath exposure --nope *> $null
        $LASTEXITCODE | Should -Not -Be 0
    }
    It 'exits non-zero on an unknown command' {
        & pwsh -NoProfile -File $script:ScriptPath bogus *> $null
        $LASTEXITCODE | Should -Not -Be 0
    }
}

# --- s45: "the menu takes five to seven seconds" is a statement about the four state probes the
# dashboard runs on every redraw. PARANOID_TIMING=1 prints what each one cost on that machine,
# so the next report is a number instead of a screen recording. Off by default. ---
Describe 'PARANOID_TIMING — измеритель проб дашборда (s45)' {
    BeforeEach {
        Mock Get-PnVaultMount { 'X:\' }
        Mock Get-PnVaultState { 'closed' }
        Mock Get-PnBitLockerState { 'unknown' }
        Mock Get-PnVaultwatchState { 'idle' }
        Mock Get-PnAdminState { 'no' }
    }
    AfterEach { Remove-Item Env:\PARANOID_TIMING -ErrorAction SilentlyContinue }

    It 'по умолчанию ничего не печатает — это диагностика, а не украшение' {
        Remove-Item Env:\PARANOID_TIMING -ErrorAction SilentlyContinue
        (Get-PnDashboard) | Should -Not -Match 'timing:'
    }

    It 'с PARANOID_TIMING=1 печатает все четыре пробы и сумму' {
        $env:PARANOID_TIMING = '1'
        $out = Get-PnDashboard
        $out | Should -Match 'timing:'
        foreach ($probe in @('vault mount', 'vault state', 'bitlocker', 'vaultwatch')) {
            $out | Should -Match ([regex]::Escape($probe) + ' \d+ms')
        }
        $out | Should -Match 'total \d+ms'
    }

    It 'измеритель возвращает значение пробы, а не съедает его' {
        $env:PARANOID_TIMING = '1'
        (Measure-PnProbe 'x' { 'value' }) | Should -Be 'value'
        Remove-Item Env:\PARANOID_TIMING -ErrorAction SilentlyContinue
        (Measure-PnProbe 'x' { 'value' }) | Should -Be 'value'
    }
}

# s47: nothing used to start the tray, so a user who ran `paranoid` saw no icon and could not
# tell whether the tools were on the machine at all. The launcher now brings one up.
Describe 'the launcher starts the tray' {
    BeforeEach {
        Remove-Item Env:\PARANOID_NO_TRAY -ErrorAction SilentlyContinue
        Mock Start-Process { }
        Mock Get-PnTrayScript { 'C:\pt\lib\paranoid-tray.ps1' }
    }
    AfterEach { Remove-Item Env:\PARANOID_NO_TRAY -ErrorAction SilentlyContinue }

    It 'starts a hidden pwsh on the tray script when none is running' {
        Mock Test-PnTrayRunning { $false }
        Start-PnTray
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq 'pwsh' -and $WindowStyle -eq 'Hidden' -and
            ($ArgumentList -join ' ') -match '-File C:\\pt\\lib\\paranoid-tray\.ps1$'
        }
    }
    It 'starts nothing when a tray is already up - one icon, not two' {
        Mock Test-PnTrayRunning { $true }
        Start-PnTray
        Should -Invoke Start-Process -Times 0 -Exactly
    }
    It 'starts nothing under PARANOID_NO_TRAY=1' {
        $env:PARANOID_NO_TRAY = '1'
        Mock Test-PnTrayRunning { $false }
        Start-PnTray
        Should -Invoke Start-Process -Times 0 -Exactly
    }
    It 'starts nothing when the tray script is not on disk, and does not throw' {
        Mock Test-PnTrayRunning { $false }
        Mock Get-PnTrayScript { $null }
        { Start-PnTray } | Should -Not -Throw
        Should -Invoke Start-Process -Times 0 -Exactly
    }
    It 'swallows a failed start: the launcher must still come up' {
        Mock Test-PnTrayRunning { $false }
        Mock Start-Process { throw 'pwsh not found' }
        { Start-PnTray } | Should -Not -Throw
    }
    It 'asks for the same mutex the tray holds' {
        # Two spellings of one name in two files; drift would make the launcher start a second
        # tray every time, forever.
        $tray = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\gui\windows\paranoid-tray.ps1') -Raw
        $m = [regex]::Match($tray, "(?m)^\`$PtTrayMutexName = '([^']+)'")
        $m.Success | Should -BeTrue
        $m.Groups[1].Value | Should -Be $script:PN_TRAY_MUTEX
    }
}

# --- paranoid exposure: the read-only report (mirror of the macOS one, test/paranoid.bats) ---
Describe 'paranoid exposure' {
    BeforeEach {
        $script:PN_LOCALE = 'en'
        # A clean machine: BitLocker on, no shadow copies, Search off, no OneDrive, no history,
        # clipboard history off, no Notepad tabs, SSD, vault closed. Each test flips one seam.
        Mock Get-PnBitLockerState { 'on' }
        Mock Get-PnRegValue { $null }
        Mock Get-PnShadowCount { 0 }
        Mock Get-PnSearchState { 'off' }
        Mock Get-PnKnownFolder { 'C:\Users\u\Desktop' }
        Mock Get-PnHistoryFiles { @() }
        Mock Get-PnNotepadTabCount { 0 }
        Mock Get-PnDiskKind { 'ssd' }
        Mock Get-PnVaultState { 'closed' }
        Mock Invoke-PnTool { }
        $script:savedOd = @($env:OneDrive, $env:OneDriveConsumer, $env:OneDriveCommercial)
        Remove-Item Env:\OneDrive, Env:\OneDriveConsumer, Env:\OneDriveCommercial -ErrorAction SilentlyContinue
    }
    AfterEach {
        $env:OneDrive = $script:savedOd[0]; $env:OneDriveConsumer = $script:savedOd[1]; $env:OneDriveCommercial = $script:savedOd[2]
    }

    It 'reports the ten channels THREAT-MODEL.md maps, in order' {
        (Get-PnExposureRows).id | Should -Be @('bitlocker', 'pagefile', 'shadowcopies', 'search', 'onedrive',
            'history', 'clipboard', 'notepad', 'disk', 'vault')
    }
    It 'runs no ecosystem tool: asking for the report cannot change the machine' {
        Get-PnExposure | Out-Null
        Should -Invoke Invoke-PnTool -Times 0 -Exactly
    }
    It 'every row is one of the three states' {
        (Get-PnExposureRows).state | ForEach-Object { $_ | Should -BeIn @('clear', 'action', 'stuck') }
    }
    It 'BitLocker off is something you can still fix, and the pagefile goes plaintext with it' {
        Mock Get-PnBitLockerState { 'off' }
        $r = Get-PnExposureRows
        ($r | Where-Object id -eq 'bitlocker').state | Should -Be 'action'
        ($r | Where-Object id -eq 'pagefile').state | Should -Be 'stuck'
        ($r | Where-Object id -eq 'pagefile').detail | Should -Match 'pagefile.sys in the clear'
    }
    It 'EncryptPagingFile clears the pagefile even without BitLocker' {
        Mock Get-PnBitLockerState { 'off' }
        Mock Get-PnRegValue { 1 } -ParameterFilter { $Name -eq 'NtfsEncryptPagingFile' }
        ((Get-PnExposureRows) | Where-Object id -eq 'pagefile').state | Should -Be 'clear'
    }
    # Silence must not look like safety.
    It 'an unreadable state is "could not", never clear' {
        Mock Get-PnBitLockerState { 'unknown' }
        Mock Get-PnShadowCount { 'unknown' }
        Mock Get-PnSearchState { 'unknown' }
        Mock Get-PnNotepadTabCount { -1 }
        Mock Get-PnDiskKind { 'unknown' }
        Mock Get-PnVaultState { 'unknown' }
        $r = Get-PnExposureRows
        foreach ($id in 'bitlocker', 'pagefile', 'shadowcopies', 'search', 'notepad', 'disk', 'vault') {
            ($r | Where-Object id -eq $id).state | Should -Be 'stuck' -Because $id
        }
        ($r | Where-Object id -eq 'shadowcopies').detail | Should -Match 'administrators only'
    }
    It 'counts shadow copies and names them as unreachable' {
        Mock Get-PnShadowCount { 3 }
        $row = (Get-PnExposureRows) | Where-Object id -eq 'shadowcopies'
        $row.state | Should -Be 'stuck'
        $row.detail | Should -Match '^3 on this machine'
    }
    It 'OneDrive with the Desktop moved into it says the file left within the minute' {
        $env:OneDrive = 'C:\Users\u\OneDrive'
        Mock Get-PnKnownFolder { 'C:\Users\u\OneDrive\Desktop' } -ParameterFilter { $Name -eq 'Desktop' }
        $row = (Get-PnExposureRows) | Where-Object id -eq 'onedrive'
        $row.state | Should -Be 'stuck'
        $row.detail | Should -Match 'the Desktop live inside it'
        $row.detail | Should -Not -Match 'Documents'
    }
    It 'OneDrive in use without moved folders is still a copy off this PC' {
        $env:OneDrive = 'C:\Users\u\OneDrive'
        ((Get-PnExposureRows) | Where-Object id -eq 'onedrive').detail | Should -Match '^in use — anything you put'
    }
    It 'PowerShell history is counted across files' {
        $dir = Join-Path $TestDrive 'psrl'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'ConsoleHost_history.txt') -Value @('a', 'b', 'c')
        Set-Content -LiteralPath (Join-Path $dir 'Code_history.txt') -Value @('d')
        Mock Get-PnHistoryFiles { @((Join-Path $dir 'ConsoleHost_history.txt'), (Join-Path $dir 'Code_history.txt')) }
        $row = (Get-PnExposureRows) | Where-Object id -eq 'history'
        $row.state | Should -Be 'action'
        $row.detail | Should -Match '^4 commands kept in plaintext'
    }
    It 'cloud clipboard outranks local history: a synced copy cannot be taken back' {
        Mock Get-PnRegValue { 1 } -ParameterFilter { $Name -in 'EnableCloudClipboard', 'EnableClipboardHistory' }
        ((Get-PnExposureRows) | Where-Object id -eq 'clipboard').state | Should -Be 'stuck'
    }
    It 'local clipboard history is something you can still clear' {
        Mock Get-PnRegValue { 1 } -ParameterFilter { $Name -eq 'EnableClipboardHistory' }
        $row = (Get-PnExposureRows) | Where-Object id -eq 'clipboard'
        $row.state | Should -Be 'action'
        $row.detail | Should -Match 'Win\+V'
    }
    It 'unsaved Notepad tabs are counted and left alone' {
        Mock Get-PnNotepadTabCount { 2 }
        $row = (Get-PnExposureRows) | Where-Object id -eq 'notepad'
        $row.state | Should -Be 'action'
        $row.detail | Should -Match '^2 held on disk'
    }
    It 'an open vault is an action; a missing one too' {
        Mock Get-PnVaultState { 'open' }
        ((Get-PnExposureRows) | Where-Object id -eq 'vault').state | Should -Be 'action'
        Mock Get-PnVaultState { 'none' }
        ((Get-PnExposureRows) | Where-Object id -eq 'vault').state | Should -Be 'action'
    }
    It '--json carries ten rows and a summary that adds up' {
        $j = Get-PnExposure -ExpArgs @('--json') | ConvertFrom-Json
        $j.report | Should -Be 'exposure'
        $j.platform | Should -Be 'windows'
        @($j.rows).Count | Should -Be 10
        ($j.summary.clear + $j.summary.action + $j.summary.stuck) | Should -Be 10
    }
    It 'rejects an unknown option' {
        Get-PnExposure -ExpArgs @('--nope') 2>$null | Should -BeNullOrEmpty
    }
    It 'the text report carries the title, every row and the summary' {
        $t = Get-PnExposure
        $t | Should -Match 'PARANOID EXPOSURE'
        $t | Should -Match 'Volume Shadow Copies'
        $t | Should -Match '\d+ clear · \d+ you can still fix · \d+ cannot be taken back'
    }
    It 'renders in Russian' {
        $script:PN_LOCALE = 'ru'
        $t = Get-PnExposure
        $t | Should -Match 'где на этом компьютере уже может лежать копия секрета'
        $t | Should -Match 'Теневые копии \(VSS\)'
    }
    It 'wraps by characters, so Cyrillic lines stay within the width' {
        $lines = Format-PnWrap ('слово ' * 40) '    ' 30
        $lines | ForEach-Object { $_.Length | Should -BeLessOrEqual 34 }
    }
}

# Live Windows run, s53: after Update the menu kept drawing the old version - the running process
# holds the code it loaded. The loop now notices its own file changed and starts it afresh.
Describe 'Invoke-PnMain - restarts itself when its own file changes' {
    BeforeEach {
        Mock Start-PnTray { }
        Mock Request-PnUpdateConsent { }
        Mock Clear-Host { }
        Mock Get-PnDashboard { 'dash' }
        Mock Invoke-PnDispatch { $false }
        Mock Restart-PnLauncher { }
        $global:PnTestStamps = [System.Collections.Queue]::new()
    }
    AfterEach { Remove-Variable -Name PnTestStamps -Scope Global -ErrorAction SilentlyContinue }

    It 'restarts once the stamp moves, and stops reading the old menu' {
        foreach ($t in 1, 1, 2) { $global:PnTestStamps.Enqueue([datetime]::FromFileTimeUtc($t)) }
        Mock Get-PnFileStamp { $global:PnTestStamps.Dequeue() }
        Mock Read-PnLine { '6' }
        Get-PnScreen { Invoke-PnMain -Argv @() } | Should -Match 'restarting it with the new version'
        Should -Invoke Restart-PnLauncher -Times 1 -Exactly
        Should -Invoke Invoke-PnDispatch -Times 2 -Exactly
    }
    It 'does not restart while the file is unchanged' {
        Mock Get-PnFileStamp { [datetime]::FromFileTimeUtc(1) }
        $global:PnTestStamps.Enqueue('1'); $global:PnTestStamps.Enqueue($null)
        Mock Read-PnLine { $global:PnTestStamps.Dequeue() }
        Invoke-PnMain -Argv @()
        Should -Invoke Restart-PnLauncher -Times 0 -Exactly
    }
}

# --- `paranoid | tee`: Clear-Host has no console buffer under a redirect and threw into stderr
# on every redraw (s57). The screen is cleared only on a real console. ---
Describe 'Clear-PnScreen skips Clear-Host when stdout is redirected' {
    BeforeEach { Mock Clear-Host { } }
    AfterEach { $script:PN_REDIRECTED = [Console]::IsOutputRedirected }

    It 'clears on a console' {
        $script:PN_REDIRECTED = $false
        Clear-PnScreen
        Should -Invoke Clear-Host -Times 1 -Exactly
    }

    It 'leaves the cursor alone under a redirect' {
        $script:PN_REDIRECTED = $true
        Clear-PnScreen
        Should -Invoke Clear-Host -Times 0 -Exactly
    }
}
