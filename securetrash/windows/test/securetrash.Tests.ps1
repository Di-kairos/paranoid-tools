# Pester 5 tests for securetrash.ps1 (Windows port, BETA).
# All Windows-specific cmdlets/exes are mocked — only the dispatcher,
# i18n and branching are checked. Real BitLocker/VHDX/VeraCrypt behavior is NOT verified.

BeforeAll {
    $env:ST_NO_MAIN = '1'   # disable the dispatcher on dot-source
    # The vault commands refuse outright without an elevated console (Assert-StVaultElevated).
    # These tests drive those paths with every system call mocked, and they also run on macOS,
    # where the elevation probe cannot answer at all — so the precheck is skipped file-wide.
    # The gate's own behavior is tested in its Describe, which clears this hook.
    $env:ST_ASSUME_ELEVATED = '1'
    # And the unelevated paths they DO drive must not reach for UAC: Start-Process -Verb RunAs
    # would open a real prompt on a Windows runner and hang the suite on it.
    $env:ST_NO_SELF_ELEVATE = '1'
    $script:ScriptPath = Join-Path $PSScriptRoot '..\securetrash.ps1'
    . $script:ScriptPath

    # Write-StWarn/Write-StErr write directly to [Console]::Error (parity with bash warn/err >&2),
    # and PowerShell redirection does not catch that output. The helper swaps the console stderr
    # for a StringWriter and returns stdout+information stream+stderr as a single string.
    function global:Get-StCombinedOutput {
        param([scriptblock]$Body)
        $sw = New-Object System.IO.StringWriter
        $orig = [Console]::Error
        [Console]::SetError($sw)
        try { $out = & $Body 6>&1 } finally { [Console]::SetError($orig) }
        return ((@($out) -join "`n") + "`n" + $sw.ToString())
    }
}

AfterAll {
    Remove-Item Env:\ST_NO_MAIN -ErrorAction SilentlyContinue
    Remove-Item Env:\ST_ASSUME_ELEVATED -ErrorAction SilentlyContinue
    Remove-Item Env:\ST_NO_SELF_ELEVATE -ErrorAction SilentlyContinue
}

# --- P0-2: on Windows the whole vault runs on diskpart + BitLocker, and both are
# administrator-only. Unelevated, `vault create` used to reach Enable-BitLocker and leave an
# attached UNENCRYPTED volume behind, and `open` failed with diskpart's raw output. The gate
# has to refuse BEFORE anything is asked for or touched. ---
Describe 'vault refuses an unelevated console (P0-2)' {

    BeforeEach {
        Remove-Item Env:\ST_ASSUME_ELEVATED -ErrorAction SilentlyContinue
        Remove-Item Env:\ST_LANG -ErrorAction SilentlyContinue
        $script:ST_LOCALE = 'en'
        $env:ST_ASSUME_YES = '1'
    }
    AfterEach { $env:ST_ASSUME_ELEVATED = '1' }

    It 'refuses every mutating subcommand without reaching diskpart or the password prompt' {
        Mock Test-StElevated { $false }
        Mock Invoke-StDiskpart { throw 'diskpart must never be reached unelevated' }
        Mock Get-StVaultPasswordNewSecure { throw 'the password must not be asked for' }
        Mock Get-StVaultPasswordSecure { throw 'the password must not be asked for' }
        Mock Remove-StVaultContainer { throw 'nothing may be deleted' }

        foreach ($sub in @('create', 'open', 'close', 'destroy', 'reset', 'destroy-old')) {
            { Invoke-StVault -VaultArgs @($sub) 6>$null 3>$null } |
                Should -Throw -Because "$sub cannot work without administrator rights"
        }
        Should -Invoke Invoke-StDiskpart -Times 0 -Exactly
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
    }

    It 'names the console it needs and says nothing was changed' {
        Mock Test-StElevated { $false }
        $out = Get-StCombinedOutput { try { Invoke-StVault -VaultArgs @('create') } catch { } }
        $out | Should -Match 'administrator'
        $out | Should -Match 'NOTHING was changed'
    }

    It 'lets read-only `status` through — reading is not a privileged act' {
        Mock Test-StElevated { $false }
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -and $LiteralPath -match 'vhdx' }
        Mock Get-StVaultState { 'unmounted' }

        $out = Get-StCombinedOutput { Invoke-StVault -VaultArgs @('status') }
        $out | Should -Match 'CLOSED'
        $out | Should -Not -Match 'NOTHING was changed'
    }

    It 'blames the missing rights, not the query, when the state cannot be read unelevated' {
        # Get-DiskImage is administrator-only: "state could not be determined" alone left the
        # user with no next step, while the actual fix is one elevated console away.
        Mock Test-StElevated { $false }
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -and $LiteralPath -match 'vhdx' }
        Mock Get-StVaultState { 'unknown' }

        $out = Get-StCombinedOutput { try { Invoke-StVault -VaultArgs @('status') } catch { } }
        $out | Should -Match 'administrator'
        $out | Should -Match 'cannot be READ'
        # Matched on the phrase unique to the CLOSED verdict. Not on the word "closed": the
        # refusal itself says "do NOT assume it is closed", and -Match is case-insensitive.
        $out | Should -Not -Match 'not mounted'
    }

    It 'check names the MFT-resident copy a small secret leaves behind' {
        # A seed phrase is a few hundred bytes: NTFS keeps it inside the MFT record, where
        # cipher /w (which overwrites free clusters) never reaches. Not fixable from userland —
        # so it gets named, like the SSD and snapshot limits before it.
        Mock Test-StElevated { $true }
        Mock Get-StDiskKind { 'hdd' }
        Mock Get-StBitLockerState { 'on' }
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'MFT'
    }

    It 'check warns that the vault commands cannot run in this console' {
        Mock Test-StElevated { $false }
        Mock Get-StDiskKind { 'ssd' }
        Mock Get-StBitLockerState { 'on' }
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'NO administrator rights'
    }

    It 'check confirms the vault commands are available in an elevated one' {
        Mock Test-StElevated { $true }
        Mock Get-StDiskKind { 'ssd' }
        Mock Get-StBitLockerState { 'on' }
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'Administrator rights: present'
    }
}

# --- s45: a direct `securetrash vault ...` raises UAC itself, the way the launcher and the
# tray have since s43. The refusal is not gone - it is what is left when the prompt is declined
# or cannot be raised, and it must still be the ONLY outcome for a non-interactive caller. ---
Describe 'vault raises the rights prompt itself (s45)' {

    BeforeEach {
        Remove-Item Env:\ST_ASSUME_ELEVATED -ErrorAction SilentlyContinue
        Remove-Item Env:\ST_NO_SELF_ELEVATE -ErrorAction SilentlyContinue
        Remove-Item Env:\ST_LANG -ErrorAction SilentlyContinue
        $script:ST_LOCALE = 'en'
        $env:ST_ASSUME_YES = '1'
        $script:ST_ELEVATED_CHILD = $false
        $script:ST_ARGV = @('vault', 'open')
        # UserInteractive cannot be mocked - the gate asks it through a wrapper.
        Mock Test-StSelfElevateAllowed { $true }
    }
    AfterEach {
        $env:ST_ASSUME_ELEVATED = '1'
        $env:ST_NO_SELF_ELEVATE = '1'
    }

    It 're-runs itself elevated with the arguments it was given, instead of refusing' {
        Mock Test-StElevated { $false }
        Mock Invoke-StSelfElevated { 0 }
        Mock Invoke-StDiskpart { throw 'the unelevated copy must not touch diskpart' }

        $out = Get-StCombinedOutput { try { Invoke-StVault -VaultArgs @('open') } catch { } }
        Should -Invoke Invoke-StSelfElevated -Times 1 -Exactly -ParameterFilter {
            ($ToolArgs -join ' ') -eq 'vault open'
        }
        $out | Should -Match 'Windows will ask now'
        $out | Should -Not -Match 'NOTHING was changed'
    }

    # A typographic apostrophe would not survive here: PowerShell accepts U+2019 as a
    # single-quote DELIMITER, so it opens a string that runs to the next one, hundreds of
    # lines away, and the file stops parsing.
    It 'exits with the code of the elevated run, not a blanket success' {
        Mock Test-StElevated { $false }
        Mock Invoke-StSelfElevated { 3 }

        $code = $null
        try { Invoke-StVault -VaultArgs @('open') 6>$null 3>$null } catch { $code = $_.Exception.Code }
        $code | Should -Be 3
    }

    It 'says nothing was changed when the prompt is declined' {
        Mock Test-StElevated { $false }
        Mock Invoke-StSelfElevated { $null }
        Mock Invoke-StDiskpart { throw 'a declined prompt must change nothing' }

        $out = Get-StCombinedOutput { try { Invoke-StVault -VaultArgs @('open') } catch { } }
        $out | Should -Match 'declined'
        $out | Should -Match 'NOTHING was changed'
        Should -Invoke Invoke-StDiskpart -Times 0 -Exactly
    }

    It 'keeps the plain refusal when UAC cannot be raised' {
        Mock Test-StSelfElevateAllowed { $false }
        Mock Test-StElevated { $false }
        Mock Invoke-StSelfElevated { throw 'a non-interactive caller must never be prompted' }

        $out = Get-StCombinedOutput { try { Invoke-StVault -VaultArgs @('open') } catch { } }
        $out | Should -Match 'administrator'
        $out | Should -Match 'NOTHING was changed'
        Should -Invoke Invoke-StSelfElevated -Times 0 -Exactly
    }
}

# The guard that decides whether the prompt may be raised at all. Its three refusals are the
# difference between one UAC dialog and an endless loop / a scheduled task hanging on a dialog
# nobody can see.
Describe 'Test-StSelfElevateAllowed (s45)' {
    AfterEach {
        Remove-Item Env:\ST_NO_SELF_ELEVATE -ErrorAction SilentlyContinue
        $env:ST_NO_SELF_ELEVATE = '1'
        $script:ST_ELEVATED_CHILD = $false
    }

    It 'refuses inside the elevated child - a second prompt would never end' {
        Remove-Item Env:\ST_NO_SELF_ELEVATE -ErrorAction SilentlyContinue
        $script:ST_ELEVATED_CHILD = $true
        Test-StSelfElevateAllowed | Should -BeFalse
    }

    It 'refuses when ST_NO_SELF_ELEVATE=1' {
        $script:ST_ELEVATED_CHILD = $false
        $env:ST_NO_SELF_ELEVATE = '1'
        Test-StSelfElevateAllowed | Should -BeFalse
    }

    It 'otherwise answers with the interactivity of the session' {
        Remove-Item Env:\ST_NO_SELF_ELEVATE -ErrorAction SilentlyContinue
        $script:ST_ELEVATED_CHILD = $false
        Test-StSelfElevateAllowed | Should -Be ([Environment]::UserInteractive)
    }
}

# --- s45: on Windows Home the BitLocker cmdlets simply do not exist, so the vault can never
# run there. The old texts told that user to "enable BitLocker" and reported the vault state as
# "could not be determined" - advice for a switch their edition does not have, and a verdict
# that sounds like a transient glitch. The reason has to be named, and named only when the
# registry actually says Home: a missing cmdlet alone can also mean a removed module or a policy. ---
Describe 'Windows Home: the vault is unavailable by edition, and says so (s45)' {

    BeforeEach {
        $script:ST_LOCALE = 'en'
        $env:ST_ASSUME_YES = '1'
        Mock Get-StDiskKind { 'ssd' }
        Mock Get-StVeraCryptPath { $null }
        Mock Test-StElevated { $true }
        # A path that does not exist: with the real one, a developer who has a vault got
        # "Container already exists" instead of the edition refusal under test (s48).
        $script:PtSavedVaultPath = $env:ST_VAULT_PATH
        $env:ST_VAULT_PATH = Join-Path ([System.IO.Path]::GetTempPath()) "st-home-$([guid]::NewGuid().ToString('N')).vhdx"
    }
    AfterEach { $env:ST_VAULT_PATH = $script:PtSavedVaultPath }

    It 'names the edition in check instead of advising a switch that is not there' {
        Mock Get-StBitLockerCapable { $false }
        Mock Get-StBitLockerState { 'unknown' }
        Mock Get-StWindowsEdition { 'Core' }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'edition \(Home\)'
        $out | Should -Match 'Pro, Enterprise and Education'
        # And it must not read as a temporary failure to look:
        $out | Should -Not -Match 'could not be determined'
    }

    It 'does not call the machine unencrypted - Device Encryption may still hold the system drive' {
        Mock Get-StBitLockerCapable { $false }
        Mock Get-StBitLockerState { 'unknown' }
        Mock Get-StWindowsEdition { 'CoreSingleLanguage' }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'Device Encryption'
    }

    It 'blames the environment, not the edition, when the registry does not say Home' {
        Mock Get-StBitLockerCapable { $false }
        Mock Get-StBitLockerState { 'unknown' }
        Mock Get-StWindowsEdition { 'Professional' }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'not reported as Home'
        $out | Should -Not -Match 'edition \(Home\)'
    }

    It 'refuses vault create with the reason, before anything is created' {
        Mock Get-StBitLockerCapable { $false }
        Mock Get-StWindowsEdition { 'Core' }
        Mock Invoke-StDiskpart { throw 'nothing may reach diskpart on Home' }

        $out = Get-StCombinedOutput { try { Invoke-StVault -VaultArgs @('create') } catch { } }
        $out | Should -Match 'edition \(Home\)'
        $out | Should -Match 'unavailable'
        Should -Invoke Invoke-StDiskpart -Times 0 -Exactly
    }
}

Describe 'Get-StBitLockerCapable: Home is never capable, cmdlets or not (s63)' {
    # Home may well ship manage-bde and the BitLocker module (Device Encryption needs them),
    # yet it cannot turn BitLocker on for a new volume. A present Enable-BitLocker must not
    # send a Home user into create and fail at the encryption step.
    BeforeEach {
        Mock Get-Command { [pscustomobject]@{ Name = 'Enable-BitLocker' } } -ParameterFilter { $Name -eq 'Enable-BitLocker' }
    }
    It 'says no on every Home edition even when Enable-BitLocker exists' {
        foreach ($id in @('Core', 'CoreN', 'CoreSingleLanguage', 'CoreCountrySpecific')) {
            Mock Get-StWindowsEdition { $id }.GetNewClosure()
            Get-StBitLockerCapable | Should -BeFalse -Because "$id is a Home edition"
        }
    }
    It 'says yes on Pro when Enable-BitLocker exists' {
        Mock Get-StWindowsEdition { 'Professional' }
        Get-StBitLockerCapable | Should -BeTrue
    }
}

Describe 'Get-StBitLockerAbsentReason (s45)' {
    It 'reads every Home edition id as the edition, and everything else as an environment fault' {
        foreach ($id in @('Core', 'CoreN', 'CoreSingleLanguage', 'CoreCountrySpecific')) {
            Mock Get-StWindowsEdition { $id }.GetNewClosure()
            Get-StBitLockerAbsentReason | Should -Be 'home' -Because "$id is a Home edition"
        }
        foreach ($id in @('Professional', 'Enterprise', 'Education', 'ServerStandard', '')) {
            Mock Get-StWindowsEdition { $id }.GetNewClosure()
            Get-StBitLockerAbsentReason | Should -Be 'absent' -Because "$id is not Home"
        }
    }
}

# --- P0-1: securetrash.ps1 must respect ST_VAULT_PATH (the destructive target = container) ---
# Otherwise the GUI/tray/launcher show one vault (via ST_VAULT_*) while destroy/reset/open
# hit the hardcoded default. Parity with bash securetrash.
Describe 'vault container path env override (P0-1)' {
    AfterEach { Remove-Item Env:\ST_VAULT_PATH -ErrorAction SilentlyContinue }

    It 'Get-StVaultPath honors ST_VAULT_PATH when set' {
        $env:ST_VAULT_PATH = 'C:\custom\myvault.vhdx'
        Get-StVaultPath | Should -Be 'C:\custom\myvault.vhdx'
    }

    It 'Get-StVaultPath falls back to the default when ST_VAULT_PATH is unset' {
        Remove-Item Env:\ST_VAULT_PATH -ErrorAction SilentlyContinue
        Get-StVaultPath | Should -Match 'SecureVault\.vhdx$'
    }
}

Describe 'dispatcher' {

    BeforeEach {
        $env:ST_ASSUME_YES = '1'
        Remove-Item Env:\ST_LANG -ErrorAction SilentlyContinue
        $script:ST_LOCALE = 'en'
    }

    It 'no-arg shows usage and exits non-zero' {
        # Invoke-Main with empty arguments must show usage and exit with code 1.
        $code = & pwsh -NoProfile -Command "`$env:ST_NO_MAIN='1'; . '$script:ScriptPath'; Invoke-Main -Argv @()"
        $LASTEXITCODE | Should -Be 1
        ($code -join "`n") | Should -Match 'Usage:'
    }

    It 'unknown command exits non-zero with message' {
        # 2>&1: the error message goes to stderr (parity with bash), usage to stdout.
        $out = & pwsh -NoProfile -Command "`$env:ST_NO_MAIN='1'; . '$script:ScriptPath'; Invoke-Main -Argv @('bogus')" 2>&1
        $LASTEXITCODE | Should -Be 1
        ($out -join "`n") | Should -Match 'Unknown command'
    }

    It 'version prints beta label' {
        $out = Invoke-StVersion 6>&1
        ($out -join "`n") | Should -Match 'Windows, beta'
        # The version is not pinned — check the semver format, not a specific number.
        ($out -join "`n") | Should -Match '\d+\.\d+\.\d+'
    }

    It 'usage documents the --yes flag' {
        $out = (Show-StUsage 6>&1) -join "`n"
        $out | Should -Match '--yes'
    }

    It 'usage lists vault status and destroy-old (bash parity)' {
        $out = (Show-StUsage 6>&1) -join "`n"
        $out | Should -Match 'status'
        $out | Should -Match 'destroy-old'
    }

    It 'accepts -v/--version and -h/--help aliases (bash parity)' {
        foreach ($flag in @('-v', '--version')) {
            $out = & pwsh -NoProfile -Command "`$env:ST_NO_MAIN='1'; . '$script:ScriptPath'; Invoke-Main -Argv @('$flag')"
            $LASTEXITCODE | Should -Be 0 -Because "$flag must not be an unknown command"
            ($out -join "`n") | Should -Match 'securetrash \d+\.\d+\.\d+'
        }
        foreach ($flag in @('-h', '--help')) {
            $out = & pwsh -NoProfile -Command "`$env:ST_NO_MAIN='1'; . '$script:ScriptPath'; Invoke-Main -Argv @('$flag')"
            $LASTEXITCODE | Should -Be 0 -Because "$flag must not be an unknown command"
            ($out -join "`n") | Should -Match 'Usage:'
        }
    }

    It 'writes info to stdout, not to the host (launcher/redirect parity)' {
        # 1>&1 does not merge the information stream: if the message went to Write-Host, this would be empty.
        $out = & pwsh -NoProfile -Command "`$env:ST_NO_MAIN='1'; . '$script:ScriptPath'; Write-StInfo 'hello' 6>`$null"
        ($out -join "`n") | Should -Match 'hello'
    }

    It 'writes warn/err to stderr, not to stdout (bash parity)' {
        $out = & pwsh -NoProfile -Command "`$env:ST_NO_MAIN='1'; . '$script:ScriptPath'; Write-StWarn 'warned'; Write-StErr 'failed'" 2>$null
        ($out -join "`n") | Should -Not -Match 'warned'
        ($out -join "`n") | Should -Not -Match 'failed'
    }
}

Describe 'size units — bash parity (P2-8)' {

    It 'accepts the hdiutil-style suffixes bash accepts' {
        Convert-StSizeToMb -Size '1g'   | Should -Be 1024
        Convert-StSizeToMb -Size '512'  | Should -Be 512      # bare number = MB
        Convert-StSizeToMb -Size '512m' | Should -Be 512
        Convert-StSizeToMb -Size '1t'   | Should -Be 1048576
        Convert-StSizeToMb -Size '2048k'| Should -Be 2
        Convert-StSizeToMb -Size '1500k'| Should -Be 2        # rounds up, not down to 1 MB
    }

    It 'rejects an absurdly long number instead of throwing a raw overflow' {
        $huge = ('9' * 40) + 't'
        Convert-StSizeToMb -Size $huge | Should -Be 0
        { Assert-StValidSize -Size $huge 6>$null } | Should -Throw -ExceptionType ([StExit])
    }

    It 'rejects zero and garbage exactly like bash' {
        { Assert-StValidSize -Size '0'  6>$null } | Should -Throw
        { Assert-StValidSize -Size '0g' 6>$null } | Should -Throw
        { Assert-StValidSize -Size '1x' 6>$null } | Should -Throw
        { Assert-StValidSize -Size ''   6>$null } | Should -Throw
        { Assert-StValidSize -Size '5g' 6>$null } | Should -Not -Throw
    }
}

Describe 'Get-StBitLockerState — tri-state, зеркало macOS _fv_state (F5)' {
    BeforeAll {
        # Pester mocks only existing commands; on a runner without the BitLocker module — a stub.
        if (-not (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue)) {
            function script:Get-BitLockerVolume { [CmdletBinding()] param($MountPoint) }
        }
    }
    # The cmdlet path is what answers when Explorer's property does not.
    BeforeEach { Mock Get-StBitLockerProtection { $null } }
    It 'свойство Проводника 1/6 -> on, 2 -> off, без вызова медленного cmdlet (s48)' {
        Mock Get-BitLockerVolume { throw 'must not be asked' }
        Mock Get-StBitLockerProtection { 1 }; Get-StBitLockerState | Should -Be 'on'
        Mock Get-StBitLockerProtection { 6 }; Get-StBitLockerState | Should -Be 'on'
        Mock Get-StBitLockerProtection { 2 }; Get-StBitLockerState | Should -Be 'off'
        Should -Invoke Get-BitLockerVolume -Times 0 -Exactly
    }
    It 'шифруется/приостановлен (3/4/5) — unknown, даже если cmdlet скажет On' {
        Mock Get-BitLockerVolume { [pscustomobject]@{ ProtectionStatus = 'On' } }
        foreach ($v in 3, 4, 5) {
            Mock Get-StBitLockerProtection { $v }.GetNewClosure()
            Get-StBitLockerState | Should -Be 'unknown'
            Get-StBitLockerOn | Should -BeFalse
        }
    }
    It 'ProtectionStatus On -> on' {
        Mock Get-BitLockerVolume { [pscustomobject]@{ ProtectionStatus = 'On' } }
        Get-StBitLockerState | Should -Be 'on'
    }
    It 'ProtectionStatus Off -> off' {
        Mock Get-BitLockerVolume { [pscustomobject]@{ ProtectionStatus = 'Off' } }
        Get-StBitLockerState | Should -Be 'off'
    }
    It 'ProtectionStatus Unknown -> unknown' {
        Mock Get-BitLockerVolume { [pscustomobject]@{ ProtectionStatus = 'Unknown' } }
        Get-StBitLockerState | Should -Be 'unknown'
    }
    It 'cmdlet бросает (Windows Home, нет Get-BitLockerVolume) -> unknown, не ложный off' {
        Mock Get-BitLockerVolume { throw 'not available' }
        Get-StBitLockerState | Should -Be 'unknown'
    }
}

Describe 'Get-StVaultProtection — what the probe is asked and how the answer is read' {
    BeforeAll {
        if (-not (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue)) {
            function script:Get-BitLockerVolume { [CmdletBinding()] param($MountPoint) }
        }
    }

    # A drive letter goes in as 'E:' (the cmdlet's own form), a volume path keeps its trailing
    # backslash: '\\?\Volume{...}' without it is not a mount point at all. Same form `vault open`
    # already hands to Unlock-BitLocker on the letterless attach.
    It 'a letter root is trimmed to E:, a volume path is passed through untouched' {
        $script:seen = @()
        Mock Get-BitLockerVolume { $script:seen += $MountPoint; [pscustomobject]@{ ProtectionStatus = 'On' } }
        Get-StVaultProtection -MountRoot 'E:\' | Out-Null
        Get-StVaultProtection -MountRoot '\\?\Volume{5c1b}\' | Out-Null
        $script:seen[0] | Should -Be 'E:'
        $script:seen[1] | Should -Be '\\?\Volume{5c1b}\'
    }

    It 'Locked wins over everything else' {
        Mock Get-BitLockerVolume { [pscustomobject]@{ LockStatus = 'Locked'; ProtectionStatus = 'On'; VolumeStatus = 'FullyEncrypted' } }
        Get-StVaultProtection -MountRoot 'E:\' | Should -Be 'locked'
    }

    # Protection Off is not plaintext: suspended (and mid-conversion) volumes read Off over
    # ciphertext, and 'unencrypted' tells the person to destroy the container and start again.
    It 'suspended / converting protection is NOT called plaintext' {
        foreach ($vs in 'FullyEncrypted', 'EncryptionInProgress', 'DecryptionInProgress') {
            Mock Get-BitLockerVolume { [pscustomobject]@{ LockStatus = 'Unlocked'; ProtectionStatus = 'Off'; VolumeStatus = $vs } }.GetNewClosure()
            Get-StVaultProtection -MountRoot 'E:\' | Should -Be 'protected'
        }
    }

    It 'a genuinely decrypted volume is still called plaintext' {
        Mock Get-BitLockerVolume { [pscustomobject]@{ LockStatus = 'Unlocked'; ProtectionStatus = 'Off'; VolumeStatus = 'FullyDecrypted' } }
        Get-StVaultProtection -MountRoot 'E:\' | Should -Be 'unencrypted'
    }

    It 'no mount point and a throwing cmdlet both answer unknown, never a verdict' {
        Get-StVaultProtection -MountRoot '' | Should -Be 'unknown'
        Mock Get-BitLockerVolume { throw 'not available' }
        Get-StVaultProtection -MountRoot 'E:\' | Should -Be 'unknown'
    }
}

Describe 'check' {

    BeforeEach {
        Remove-Item Env:\ST_LANG -ErrorAction SilentlyContinue
        $script:ST_LOCALE = 'en'
    }

    It 'SSD + BitLocker ON -> honest SSD line + native vault availability (EN)' {
        Mock Get-StDiskKind { 'ssd' }
        Mock Get-StBitLockerState { 'on' }
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'BitLocker: ON'
        $out | Should -Match 'NO guarantees'
        $out | Should -Match 'native BitLocker VHDX available'
    }

    It 'BitLocker OFF -> loud English warning' {
        Mock Get-StDiskKind { 'ssd' }
        Mock Get-StBitLockerState { 'off' }
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'BitLocker is OFF'
        $out | Should -Match 'main protection is missing'
    }

    It 'BitLocker unknown -> honest "unknown", not a false OFF (mirror of macOS F5)' {
        Mock Get-StDiskKind { 'ssd' }
        Mock Get-StBitLockerState { 'unknown' }
        Mock Get-StBitLockerCapable { $false }
        Mock Get-StVeraCryptPath { $null }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'BitLocker: unknown'
        $out | Should -Match 'NOT protected'
        $out | Should -Not -Match 'BitLocker is OFF'
    }

    # On real hardware the unknown verdict came from missing rights, not from a broken query:
    # Get-BitLockerVolume refuses without elevation, and an elevated re-run answered at once.
    It 'BitLocker unknown without elevation -> names the elevated prompt as the missing piece' {
        Mock Get-StDiskKind { 'ssd' }
        Mock Get-StBitLockerState { 'unknown' }
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }
        Mock Test-StElevated { $false }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'elevated prompt'
        $out | Should -Match 'NOT protected'
    }

    It 'BitLocker unknown WITH elevation -> plain unknown, no misleading elevation advice' {
        Mock Get-StDiskKind { 'ssd' }
        Mock Get-StBitLockerState { 'unknown' }
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }
        Mock Test-StElevated { $true }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'could not determine status'
    }

    It 'i18n: ST_LANG=ru -> Russian substring' {
        $env:ST_LANG = 'ru'
        $script:ST_LOCALE = Get-StLocale
        Mock Get-StDiskKind { 'ssd' }
        Mock Get-StBitLockerState { 'on' }
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'ВКЛЮЧЕН'
        Remove-Item Env:\ST_LANG -ErrorAction SilentlyContinue
        $script:ST_LOCALE = 'en'
    }

    It 'i18n: ST_LANG=uk -> Ukrainian substring' {
        $env:ST_LANG = 'uk'
        $script:ST_LOCALE = Get-StLocale
        Mock Get-StDiskKind { 'ssd' }
        Mock Get-StBitLockerState { 'on' }
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'УВІМКНЕНО'
        Remove-Item Env:\ST_LANG -ErrorAction SilentlyContinue
        $script:ST_LOCALE = 'en'
    }

    It 'i18n: every en string has a ru and a uk twin' {
        # A missing key prints its own name to the user, so parity is checked here.
        $en = $script:Messages.Keys | Where-Object { $_ -like 'en:*' } | ForEach-Object { $_.Substring(3) }
        $en.Count | Should -BeGreaterThan 0
        $missing = foreach ($lang in 'ru', 'uk') {
            $en | Where-Object { -not $script:Messages.ContainsKey("${lang}:$_") } | ForEach-Object { "${lang}:$_" }
        }
        $missing | Should -BeNullOrEmpty
    }

    It 'i18n: pre-set ST_LOCALE is respected by the script itself (subprocess)' {
        $out = & pwsh -NoProfile -Command @"
`$env:ST_NO_MAIN='1'; `$env:ST_LOCALE='ru'; . '$script:ScriptPath'
Write-Output `$script:ST_LOCALE
"@ 2>&1
        ($out -join "`n").Trim() | Should -Be 'ru'
    }

    It 'unknown disk type -> honest "could not be determined", not an HDD claim' {
        Mock Get-StDiskKind { 'unknown' }
        Mock Get-StBitLockerState { 'on' }
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }

        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'could not be determined'
        $out | Should -Match 'NO guarantee'
        $out | Should -Not -Match 'Disk: HDD'
    }
}

Describe 'diskpart input validation (#3)' {

    BeforeEach { $script:ST_LOCALE = 'en' }

    It 'rejects a non-numeric size' {
        { Assert-StValidSize -Size '10; rm -rf' 6>$null } | Should -Throw
        { Assert-StValidSize -Size 'abc' 6>$null } | Should -Throw
    }

    It 'accepts a numeric size' {
        { Assert-StValidSize -Size '1024' } | Should -Not -Throw
    }

    It 'rejects a multi-char / non-letter drive letter' {
        { Assert-StValidDriveLetter -DriveLetter 'VV' 6>$null } | Should -Throw
        { Assert-StValidDriveLetter -DriveLetter '1' 6>$null } | Should -Throw
    }

    It 'accepts a single A-Z drive letter' {
        { Assert-StValidDriveLetter -DriveLetter 'V' } | Should -Not -Throw
    }

    It 'rejects a path containing CRLF or double-quote (diskpart injection)' {
        { Assert-StValidVaultPath -Path "C:\a`"`nattach vdisk" 6>$null } | Should -Throw
        { Assert-StValidVaultPath -Path "C:\a`r`nfoo" 6>$null } | Should -Throw
    }

    It 'accepts a normal path' {
        { Assert-StValidVaultPath -Path 'C:\Users\x\SecureVault.vhdx' } | Should -Not -Throw
    }

    It 'Invoke-StDiskpart throws on non-zero exit code' {
        # Replace diskpart with a function that sets $LASTEXITCODE != 0.
        Mock Set-Content { }
        function diskpart { $global:LASTEXITCODE = 1 }
        { Invoke-StDiskpart -Script 'noop' 6>$null } | Should -Throw
    }
}

Describe 'free drive letter (#3)' {

    It 'picks the first letter not already in use' {
        Mock Get-PSDrive {
            @(
                [pscustomobject]@{ Name = 'C' },
                [pscustomobject]@{ Name = 'D' },
                [pscustomobject]@{ Name = 'E' }
            )
        }
        Get-StFreeDriveLetter | Should -Be 'F'
    }
}

Describe 'vault create branching' {

    BeforeEach {
        $env:ST_ASSUME_YES = '1'
        $env:ST_VAULT_PASS = 'testpass123'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StFreeDriveLetter { 'W' }
        Mock Set-StPrivateAcl { }
        Mock Write-StVaultBackend { }
    }

    AfterEach {
        Remove-Item Env:\ST_VAULT_PASS -ErrorAction SilentlyContinue
    }

    It 'BitLocker capable -> native VHDX path invoked + backend recorded' {
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }
        Mock New-StBitLockerVault { }

        Invoke-StVault -VaultArgs @('create') 6>&1 | Out-Null
        Should -Invoke New-StBitLockerVault -Times 1 -Exactly
        Should -Invoke Write-StVaultBackend -Times 1 -Exactly -ParameterFilter { $Backend -eq 'bitlocker' }
    }

    It 'says how to get the disk: create leaves the vault closed' {
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }
        Mock New-StBitLockerVault { }

        $out = Get-StCombinedOutput { Invoke-StVault -VaultArgs @('create') }
        $out | Should -Match 'vault open'
    }

    It 'no BitLocker + VeraCrypt -> GUI-only message, NO automated create, NO password on argv' {
        Mock Get-StBitLockerCapable { $false }
        Mock Get-StVeraCryptPath { 'C:\Program Files\VeraCrypt\VeraCrypt.exe' }
        Mock New-StBitLockerVault { }

        # #2: automated VeraCrypt create is forbidden -> honest refusal (StExit) + GUI instructions.
        $out = ''
        $threw = $false
        try { $out = (Invoke-StVault -VaultArgs @('create') 6>&1) -join "`n" }
        catch [StExit] { $threw = $true; $out = $_.TargetObject }
        $threw | Should -BeTrue
        Should -Invoke New-StBitLockerVault -Times 0 -Exactly
    }

    It 'neither -> honest failure (StExit thrown), no BitLocker create' {
        Mock Get-StBitLockerCapable { $false }
        Mock Get-StVeraCryptPath { $null }
        Mock New-StBitLockerVault { }

        { Invoke-StVault -VaultArgs @('create') 6>$null } | Should -Throw
        Should -Invoke New-StBitLockerVault -Times 0 -Exactly
    }

    It 'neither -> non-zero exit + honest message through dispatcher (subprocess)' {
        $out = & pwsh -NoProfile -Command @"
`$env:ST_NO_MAIN='1'; `$env:ST_LANG='en'; `$env:ST_VAULT_PASS='x'; . '$script:ScriptPath'
function Get-StBitLockerCapable { `$false }
function Get-StVeraCryptPath { `$null }
function Get-StVaultPath { '/tmp/st_nonexistent_vault.vhdx' }
Invoke-Main -Argv @('vault','create')
"@ 2>&1
        $LASTEXITCODE | Should -Be 1
        ($out -join "`n") | Should -Match 'unavailable'
    }
}

Describe 'new vault password: length floor + confirmation' {

    BeforeEach {
        Remove-Item Env:\ST_VAULT_PASS -ErrorAction SilentlyContinue
        $script:ST_LOCALE = 'en'
    }

    It 'warns about a short password but takes it when the user says so' {
        # The length is a warning, not a rule: the vault is the user's, and a tool that
        # overrides its owner on their own secret is a tool that gets worked around.
        Mock Read-Host { ConvertTo-SecureString -String 'short' -AsPlainText -Force }
        Mock Confirm-StAction { $true }
        Mock Write-StWarn { }
        (Get-StVaultPasswordNewSecure).Length | Should -Be 5
        Should -Invoke Write-StWarn -Times 1 -Exactly -ParameterFilter { $Msg -match 'whole attack surface' }
    }

    It 'asks for the password again when the short one is declined — it does not abort' {
        # Aborting sent the user back through the UAC prompt, the size question and the menu,
        # for a slip made at the keyboard.
        $script:calls = 0
        Mock Read-Host {
            $script:calls++
            # 1st: too short and declined; 2nd and 3rd: a long one, entered and confirmed.
            $v = if ($script:calls -eq 1) { 'short' } else { 'correct-horse-battery' }
            ConvertTo-SecureString -String $v -AsPlainText -Force
        }
        Mock Confirm-StAction { $false }
        Mock Write-StWarn { }
        (Get-StVaultPasswordNewSecure).Length | Should -Be 21
        Should -Invoke Read-Host -Times 3 -Exactly
    }

    It 'asks again after a mismatched confirmation instead of aborting' {
        $script:calls = 0
        Mock Read-Host {
            $script:calls++
            # 1+2 mismatch; 3+4 match.
            $v = switch ($script:calls) {
                1 { 'correct-horse-battery' }
                2 { 'correct-horse-batteru' }
                default { 'correct-horse-battery' }
            }
            ConvertTo-SecureString -String $v -AsPlainText -Force
        }
        Mock Write-StWarn { }
        (Get-StVaultPasswordNewSecure).Length | Should -Be 21
        Should -Invoke Read-Host -Times 4 -Exactly
        Should -Invoke Write-StWarn -Times 1 -Exactly -ParameterFilter { $Msg -match 'do not match' }
    }

    It 'an empty password cancels — that is the way out of the loop' {
        Mock Read-Host { ConvertTo-SecureString -String '' -AsPlainText -Force }
        Mock Write-StWarn { }
        { Get-StVaultPasswordNewSecure } | Should -Throw
        Should -Invoke Read-Host -Times 1 -Exactly
    }

    It 'accepts a confirmed password of sufficient length' {
        Mock Read-Host { ConvertTo-SecureString -String 'correct-horse-battery' -AsPlainText -Force }
        $sec = Get-StVaultPasswordNewSecure
        $sec | Should -BeOfType [System.Security.SecureString]
        $sec.Length | Should -Be 21
    }

    It 'comparison is case-sensitive' {
        $script:calls = 0
        Mock Read-Host {
            $script:calls++
            # A case-only difference must count as a mismatch: 1+2 differ, 3+4 match.
            $v = switch ($script:calls) {
                1 { 'correct-horse-battery' }
                2 { 'Correct-horse-battery' }
                default { 'correct-horse-battery' }
            }
            ConvertTo-SecureString -String $v -AsPlainText -Force
        }
        Mock Write-StWarn { }
        (Get-StVaultPasswordNewSecure).Length | Should -Be 21
        Should -Invoke Write-StWarn -Times 1 -Exactly -ParameterFilter { $Msg -match 'do not match' }
    }

    It 'accepts a long password unchanged — the unmanaged compare is byte-exact' {
        # The comparison walks the two BSTRs directly instead of materialising managed copies;
        # a length or offset slip there would show up as a false mismatch on real passwords.
        $long = 'correct horse battery staple, и кириллица тоже'
        Mock Read-Host { ConvertTo-SecureString -String $long -AsPlainText -Force }
        (Get-StVaultPasswordNewSecure).Length | Should -Be $long.Length
    }

    It 'catches a difference in the LAST character' {
        # The compare breaks on the first mismatch; an off-by-one at the end would let this pass.
        $script:calls = 0
        Mock Read-Host {
            $script:calls++
            $v = switch ($script:calls) {
                1 { 'correct-horse-batterx' }
                2 { 'correct-horse-battery' }
                default { 'correct-horse-battery' }
            }
            ConvertTo-SecureString -String $v -AsPlainText -Force
        }
        Mock Write-StWarn { }
        Get-StVaultPasswordNewSecure | Out-Null
        Should -Invoke Write-StWarn -Times 1 -Exactly -ParameterFilter { $Msg -match 'do not match' }
    }

    It 'catches a confirmation that merely starts the same' {
        $script:calls = 0
        Mock Read-Host {
            $script:calls++
            $v = switch ($script:calls) {
                1 { 'correct-horse-battery' }
                2 { 'correct-horse-battery-plus' }
                default { 'correct-horse-battery' }
            }
            ConvertTo-SecureString -String $v -AsPlainText -Force
        }
        Mock Write-StWarn { }
        Get-StVaultPasswordNewSecure | Out-Null
        Should -Invoke Write-StWarn -Times 1 -Exactly -ParameterFilter { $Msg -match 'do not match' }
    }

    It 'the prompts say WHICH password, and rule out the Windows one' {
        # A live user hit "Enter BitLocker password to unlock the vault" and asked which
        # password that was. At a password prompt, naming the machinery underneath helps nobody.
        $script:ST_LOCALE = 'en'
        (T 'vault_pass')          | Should -Match 'vault'
        (T 'vault_pass')          | Should -Match 'not your Windows password'
        (T 'vault_unlock_prompt') | Should -Match 'when this vault was created'
        (T 'vault_unlock_prompt') | Should -Not -Match 'BitLocker'
    }

    It 'ST_VAULT_PASS bypasses both prompts (test-only hook)' {
        $env:ST_VAULT_PASS = 'x'
        Mock Read-Host { throw 'must not prompt' }
        (Get-StVaultPasswordNewSecure).Length | Should -Be 1
        Should -Invoke Read-Host -Times 0 -Exactly
        Remove-Item Env:\ST_VAULT_PASS -ErrorAction SilentlyContinue
    }
}

Describe 'VeraCrypt never receives a password on argv (#2)' {

    It 'New-StVeraCryptVault no longer exists (automated VeraCrypt removed)' {
        # The function that passed /password on argv was removed entirely.
        (Get-Command New-StVeraCryptVault -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
    }

    It 'script source contains no /password argv usage' {
        $src = Get-Content -LiteralPath $script:ScriptPath -Raw
        $src | Should -Not -Match '/password'
    }

    It 'VeraCrypt manual message points to the GUI and explains the argv leak' {
        $script:ST_LOCALE = 'en'
        $msg = T 'vault_vc_manual'
        $msg | Should -Match 'GUI'
        $msg | Should -Match 'command line'
    }
}

Describe 'vault open: BitLocker unlock + verify (#9, #10)' {

    BeforeEach {
        $env:ST_VAULT_PASS = 'testpass123'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'unmounted' }
        Mock Mount-StVaultNoLetter { '\\?\Volume{test}\' }
        Mock Add-StVaultDriveLetter { 'W' }
        Mock Invoke-StDiskpart { }
        Mock Show-StVaultInExplorer { }
    }

    AfterEach { Remove-Item Env:\ST_VAULT_PASS -ErrorAction SilentlyContinue }

    It 'attaches, unlocks BitLocker and prints mounted when unlock verified' {
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Unlock-StBitLockerVault { $true }

        $out = (Invoke-StVault -VaultArgs @('open') 6>&1) -join "`n"
        Should -Invoke Unlock-StBitLockerVault -Times 1 -Exactly
        $out | Should -Match 'Mounted'
    }

    It 'honest error (StExit) when BitLocker unlock not verified' {
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Unlock-StBitLockerVault { $false }

        { Invoke-StVault -VaultArgs @('open') 6>$null } | Should -Throw
        Should -Invoke Unlock-StBitLockerVault -Times 1 -Exactly
    }

    # s63 (Codex review of 61a7c4c): opening needs UNLOCK, not the ability to create. A legacy
    # container with no .backend sidecar, carried to a Home machine, must still open there.
    It 'legacy container without a sidecar opens on Home when BitLocker unlock is available' {
        Mock Read-StVaultBackend { '' }
        Mock Get-StWindowsEdition { 'Core' }
        Mock Get-Command { [pscustomobject]@{ Name = 'Unlock-BitLocker' } } -ParameterFilter { $Name -eq 'Unlock-BitLocker' }
        Mock Unlock-StBitLockerVault { $true }

        $out = (Invoke-StVault -VaultArgs @('open') 6>&1) -join "`n"
        Should -Invoke Unlock-StBitLockerVault -Times 1 -Exactly
        $out | Should -Match 'Mounted'
    }

    It 'legacy container without a sidecar and without BitLocker unlock -> unavailable, nothing attached' {
        Mock Read-StVaultBackend { '' }
        Mock Get-Command { $null } -ParameterFilter { $Name -eq 'Unlock-BitLocker' }
        Mock Unlock-StBitLockerVault { $true }

        { Invoke-StVault -VaultArgs @('open') 6>$null } | Should -Throw
        Should -Invoke Mount-StVaultNoLetter -Times 0 -Exactly
        Should -Invoke Unlock-StBitLockerVault -Times 0 -Exactly
    }

    It 'veracrypt backend -> GUI-only (StExit), never auto-mounts, never unlocks BitLocker' {
        Mock Read-StVaultBackend { 'veracrypt' }
        Mock Unlock-StBitLockerVault { $true }

        { Invoke-StVault -VaultArgs @('open') 6>$null } | Should -Throw
        Should -Invoke Unlock-StBitLockerVault -Times 0 -Exactly
    }

    # s48, live VM: diskpart's attach let Windows give the LOCKED volume its remembered letter at
    # once - Explorer's "Access is denied", BitLocker's "Unlock drive" toast, and a letter race that
    # printed "[x] diskpart failed" on a path that then succeeded. No letter until unlocked now.
    It 'unlocks by volume path BEFORE any drive letter exists, then takes one' {
        Mock Read-StVaultBackend { 'bitlocker' }
        $script:StOrder = @()
        Mock Unlock-StBitLockerVault { $script:StOrder += "unlock:$MountPoint"; $true }
        Mock Add-StVaultDriveLetter { $script:StOrder += 'letter'; 'W' }

        $out = (Invoke-StVault -VaultArgs @('open') 6>&1) -join "`n"
        $script:StOrder | Should -Be @('unlock:\\?\Volume{test}\', 'letter')
        $out | Should -Match 'Mounted: W:'
        Should -Invoke Invoke-StDiskpart -Times 0 -Exactly   # no diskpart attach/assign on open
    }

    It 'attach fails -> honest error with the reason, detached, never unlocks' {
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Unlock-StBitLockerVault { $true }
        Mock Dismount-StVault { }
        Mock Mount-StVaultNoLetter { throw 'The process cannot access the file' }

        $out = ''
        try { $out = Get-StCombinedOutput { Invoke-StVault -VaultArgs @('open') } } catch [StExit] { $out = $_.TargetObject }
        Should -Invoke Dismount-StVault -Times 1 -Exactly
        Should -Invoke Unlock-StBitLockerVault -Times 0 -Exactly
        { Invoke-StVault -VaultArgs @('open') 6>$null } | Should -Throw
    }

    It 'unlocked but no letter available -> locked, then detached, never left open without a letter' {
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Unlock-StBitLockerVault { $true }
        $script:StOrder = @()
        Mock Lock-StBitLockerVault { $script:StOrder += "lock:$MountPoint" }
        Mock Dismount-StVault { $script:StOrder += 'detach' }
        Mock Add-StVaultDriveLetter { throw 'no drive letter was assigned' }
        Mock Write-StVaultMount { }

        { Invoke-StVault -VaultArgs @('open') 6>$null } | Should -Throw
        $script:StOrder | Should -Be @('lock:\\?\Volume{test}\', 'detach')
        Should -Invoke Write-StVaultMount -Times 0 -Exactly
    }

    It 'detach failing after that is named, with the volume, not folded into "no free letter"' {
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Unlock-StBitLockerVault { $true }
        Mock Lock-StBitLockerVault { }
        Mock Dismount-StVault { throw 'diskpart failed' }
        Mock Add-StVaultDriveLetter { throw 'no drive letter was assigned' }

        $out = ''
        try { $out = Get-StCombinedOutput { Invoke-StVault -VaultArgs @('open') } } catch [StExit] { $out = $_.TargetObject }
        { Invoke-StVault -VaultArgs @('open') 6>$null } | Should -Throw
        (Get-StCombinedOutput { try { Invoke-StVault -VaultArgs @('open') } catch { } }) | Should -Match 'still attached \(\\\\\?\\Volume\{test\}\\\)'
    }
}

Describe 'Select-StVaultPartition — the one data partition, or a refusal (s48 review)' {
    It 'MBR container as diskpart makes it: the single IFS partition' {
        $p = Select-StVaultPartition -Partitions @([pscustomobject]@{ PartitionNumber = 1; Type = 'IFS' })
        $p.PartitionNumber | Should -Be 1
    }
    It 'GPT: skips EFI/MSR/recovery, takes Basic data' {
        $p = Select-StVaultPartition -Partitions @(
            [pscustomobject]@{ PartitionNumber = 1; Type = 'System' },
            [pscustomobject]@{ PartitionNumber = 2; Type = 'Reserved' },
            [pscustomobject]@{ PartitionNumber = 3; Type = 'Basic' },
            [pscustomobject]@{ PartitionNumber = 4; Type = 'Recovery' })
        $p.PartitionNumber | Should -Be 3
    }
    It 'two data partitions: not a container we made - refuse, never pick the first' {
        { Select-StVaultPartition -Partitions @([pscustomobject]@{ Type = 'IFS' }, [pscustomobject]@{ Type = 'IFS' }) } |
            Should -Throw '*2*'
    }
    It 'no data partition: refuse' {
        { Select-StVaultPartition -Partitions @([pscustomobject]@{ Type = 'Reserved' }) } | Should -Throw
    }
}

Describe 'vault lifecycle hooks (F1)' {

    BeforeEach {
        $env:ST_VAULT_PASS = 'testpass123'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'unmounted' }
        Mock Mount-StVaultNoLetter { '\\?\Volume{test}\' }
        Mock Add-StVaultDriveLetter { 'W' }
        Mock Invoke-StDiskpart { }
        Mock Write-StVaultMount { }
        Mock Read-StVaultMount { 'W:\' }
        Mock Remove-StVaultMount { }
        Mock Invoke-StVaultHook { }
        Mock Show-StVaultInExplorer { }
    }

    AfterEach { Remove-Item Env:\ST_VAULT_PASS -ErrorAction SilentlyContinue }

    It 'open: records the mount sidecar and fires post-open hook with the mount' {
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Unlock-StBitLockerVault { $true }

        Invoke-StVault -VaultArgs @('open') 6>&1 | Out-Null
        Should -Invoke Write-StVaultMount -Times 1 -Exactly -ParameterFilter { $Mount -eq 'W:\' }
        Should -Invoke Invoke-StVaultHook -Times 1 -Exactly -ParameterFilter { $Event -eq 'post-open' -and $Mount -eq 'W:\' }
    }

    It 'open: failed BitLocker unlock does NOT record mount nor fire post-open hook' {
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Unlock-StBitLockerVault { $false }

        { Invoke-StVault -VaultArgs @('open') 6>$null } | Should -Throw
        Should -Invoke Write-StVaultMount -Times 0 -Exactly
        Should -Invoke Invoke-StVaultHook -Times 0 -Exactly
    }

    It 'close: fires post-close hook with the recorded mount and clears the sidecar' {
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Get-StVaultState { 'mounted' }
        Mock Dismount-StVault { }

        Invoke-StVault -VaultArgs @('close') 6>&1 | Out-Null
        Should -Invoke Invoke-StVaultHook -Times 1 -Exactly -ParameterFilter { $Event -eq 'post-close' -and $Mount -eq 'W:\' }
        Should -Invoke Remove-StVaultMount -Times 1 -Exactly
    }

    It 'close: veracrypt backend never fires hooks (GUI-only, StExit)' {
        Mock Read-StVaultBackend { 'veracrypt' }
        Mock Dismount-StVault { }

        { Invoke-StVault -VaultArgs @('close') 6>$null } | Should -Throw
        Should -Invoke Invoke-StVaultHook -Times 0 -Exactly
    }
}

Describe 'vault status — bash parity (P2-8)' {

    BeforeEach {
        $script:ST_LOCALE = 'en'
        Mock Test-StAsidePresent { $false }
    }

    It 'reports OPEN with the real mount point when the container is attached' {
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { 'W:\' }

        $out = (Invoke-StVault -VaultArgs @('status') 6>&1) -join "`n"
        $out | Should -Match 'OPEN'
        $out | Should -Match 'W:'
    }

    It 'reports CLOSED when the container exists but is not attached' {
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'unmounted' }

        $out = (Invoke-StVault -VaultArgs @('status') 6>&1) -join "`n"
        $out | Should -Match 'CLOSED'
    }

    It 'says "could not be determined" instead of CLOSED when the state is unknown' {
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'unknown' }

        Mock Stop-StCommand { }   # the wording is what this test is about; the exit code has its own
        $out = Get-StCombinedOutput { Invoke-StVault -VaultArgs @('status') }
        $out | Should -Match 'NOT be determined'
        $out | Should -Not -Match 'is CLOSED \(not mounted\)'   # a false "closed" is exactly what must not appear here
    }

    It 'an undetermined state also exits non-zero, so a script is not told "closed" either' {
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'unknown' }

        { Invoke-StVault -VaultArgs @('status') 6>$null 3>$null } | Should -Throw
    }

    It 'fails with a non-zero exit when there is no container at all' {
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        { Invoke-StVault -VaultArgs @('status') 6>$null } | Should -Throw
    }

    It 'status never mounts, unmounts or destroys anything (read-only)' {
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'unmounted' }
        Mock Invoke-StDiskpart { }
        Mock Dismount-StVault { }
        Mock Remove-StVaultContainer { }

        Invoke-StVault -VaultArgs @('status') 6>&1 | Out-Null
        Should -Invoke Invoke-StDiskpart -Times 0 -Exactly
        Should -Invoke Dismount-StVault -Times 0 -Exactly
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
    }
}

# Found on real Windows hardware (2026-08-13), invisible to every mocked test until now:
# `vault create 50m` died inside Enable-BitLocker AFTER diskpart had created, attached and
# formatted the vhdx — and `vault status` then reported "[ok] Container is OPEN (mounted at
# E:\)" for a volume that Get-BitLockerVolume showed as FullyDecrypted / ProtectionStatus Off.
Describe 'vault: attached is not open, and a failed create leaves nothing behind' {

    BeforeEach {
        $script:ST_LOCALE = 'en'
        $env:ST_ASSUME_YES = '1'
        $env:ST_VAULT_PASS = 'testpass123'
        Mock Test-StAsidePresent { $false }
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }
        Mock Get-StFreeDriveLetter { 'W' }
        Mock Set-StPrivateAcl { }
        Mock Write-StVaultBackend { }
    }

    AfterEach {
        Remove-Item Env:\ST_VAULT_PASS -ErrorAction SilentlyContinue
        Remove-Item Env:\ST_ASSUME_YES -ErrorAction SilentlyContinue
    }

    It 'a locked volume is reported as LOCKED, never as OPEN' {
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { 'E:\' }
        Mock Get-StVaultProtection { 'locked' }

        $out = Get-StCombinedOutput { Invoke-StVault -VaultArgs @('status') }
        $out | Should -Match 'LOCKED'
        $out | Should -Not -Match 'is OPEN'
    }

    It 'an unencrypted volume is reported as NOT encrypted, never as OPEN' {
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { 'E:\' }
        Mock Get-StVaultProtection { 'unencrypted' }

        $out = Get-StCombinedOutput { Invoke-StVault -VaultArgs @('status') }
        $out | Should -Match 'NOT encrypted'
        $out | Should -Not -Match 'is OPEN'
    }

    # No letter to probe by (attached with -NoDriveLetter): the sidecar letter belongs to an
    # older mount and may now be somebody else's volume, so status probes the volume path.
    It 'a locked volume with no drive letter is still reported as LOCKED' {
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { $null }
        Mock Read-StVaultMount { 'Z:\' }
        Mock Get-StVaultVolumePath { '\\?\Volume{noletter}\' }
        Mock Get-StVaultProtection { 'locked' } -ParameterFilter { $MountRoot -eq '\\?\Volume{noletter}\' }

        $out = Get-StCombinedOutput { Invoke-StVault -VaultArgs @('status') }
        $out | Should -Match 'LOCKED'
        $out | Should -Not -Match 'is OPEN'
    }

    It 'a protected volume is still reported as OPEN' {
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { 'E:\' }
        Mock Get-StVaultProtection { 'protected' }

        $out = Get-StCombinedOutput { Invoke-StVault -VaultArgs @('status') }
        $out | Should -Match 'OPEN'
        $out | Should -Match 'E:'
    }

    It 'a create that dies inside Enable-BitLocker detaches and deletes the half-made container' {
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock New-StBitLockerVault { throw 'The drive is too small to be protected using BitLocker Drive Encryption. (0x8031006F)' }
        Mock Dismount-StVault { }
        Mock Remove-StVaultContainer { }

        { Invoke-StVault -VaultArgs @('create', '200m') 6>$null } | Should -Throw
        Should -Invoke Dismount-StVault -Times 1 -Exactly
        Should -Invoke Remove-StVaultContainer -Times 1 -Exactly
        # A failed create records no backend: a leftover sidecar would make `open` promise BitLocker.
        Should -Invoke Write-StVaultBackend -Times 0 -Exactly
    }

    # An interrupted reset leaves a .old container on disk. It belongs to the user's data and has
    # nothing to do with a plain create, so it must not suppress the cleanup above — otherwise the
    # unencrypted mounted volume survives exactly as it did before that cleanup existed.
    It 'still deletes the half-made container when an unrelated .old is on disk' {
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock New-StBitLockerVault { throw 'The drive is too small to be protected using BitLocker Drive Encryption. (0x8031006F)' }
        Mock Dismount-StVault { }
        Mock Remove-StVaultContainer { }
        Mock Test-StAsidePresent { $true }   # a leftover from an interrupted reset

        { Invoke-StVault -VaultArgs @('create', '200m') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 1 -Exactly
    }

    It 'a wrong password gives our message and leaves no attached volume behind' {
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'unmounted' }
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Mount-StVaultNoLetter { '\\?\Volume{test}\' }
        Mock Invoke-StDiskpart { }
        Mock Dismount-StVault { }
        # Unlock-BitLocker throws on a wrong key (0x80310027) instead of returning false.
        Mock Unlock-StBitLockerVault { throw 'The drive cannot be unlocked with the key provided. (0x80310027)' }

        $out = ''
        try { $out = Get-StCombinedOutput { Invoke-StVault -VaultArgs @('open') } } catch [StExit] { $out = $_.TargetObject }
        Should -Invoke Dismount-StVault -Times 1 -Exactly
    }

    # macOS parity: `hdiutil create` does not attach, so a freshly created vault is closed there.
    # On Windows diskpart leaves the vhdx attached and BitLocker returns it unlocked.
    It 'a successful create leaves the vault CLOSED, not sitting open' {
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock New-StBitLockerVault { }
        Mock Dismount-StVault { }

        Invoke-StVault -VaultArgs @('create', '200m') 6>&1 3>&1 | Out-Null
        Should -Invoke Dismount-StVault -Times 1 -Exactly
    }

    It 'a size below the BitLocker minimum is refused before diskpart touches the disk' {
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock New-StBitLockerVault { }

        { Invoke-StVault -VaultArgs @('create', '50m') 6>$null } | Should -Throw
        Should -Invoke New-StBitLockerVault -Times 0 -Exactly
    }
}

Describe 'vault open: Explorer reveal (Windows parity of macOS `open`)' {

    BeforeEach {
        $env:ST_VAULT_PASS = 'testpass123'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'unmounted' }
        Mock Mount-StVaultNoLetter { '\\?\Volume{test}\' }
        Mock Add-StVaultDriveLetter { 'W' }
        Mock Invoke-StDiskpart { }
        Mock Write-StVaultMount { }
        Mock Invoke-StVaultHook { }
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Unlock-StBitLockerVault { $true }
    }

    AfterEach {
        Remove-Item Env:\ST_VAULT_PASS -ErrorAction SilentlyContinue
        Remove-Item Env:\ST_VAULT_NO_REVEAL -ErrorAction SilentlyContinue
    }

    It 'open reveals the mounted volume in Explorer after a verified unlock' {
        Mock Show-StVaultInExplorer { }
        Invoke-StVault -VaultArgs @('open') 6>&1 | Out-Null
        Should -Invoke Show-StVaultInExplorer -Times 1 -Exactly -ParameterFilter { $Mount -eq 'W:\' }
    }

    It 'failed BitLocker unlock never reveals (volume not really mounted)' {
        Mock Unlock-StBitLockerVault { $false }
        Mock Show-StVaultInExplorer { }
        { Invoke-StVault -VaultArgs @('open') 6>$null } | Should -Throw
        Should -Invoke Show-StVaultInExplorer -Times 0 -Exactly
    }

    It 'Show-StVaultInExplorer launches explorer.exe with the mount' {
        Mock Start-Process { }
        Show-StVaultInExplorer -Mount 'W:\'
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq 'explorer.exe' -and $ArgumentList -eq 'W:\'
        }
    }

    It 'ST_VAULT_NO_REVEAL=1 opts out — Explorer is never launched' {
        $env:ST_VAULT_NO_REVEAL = '1'
        Mock Start-Process { }
        Show-StVaultInExplorer -Mount 'W:\'
        Should -Invoke Start-Process -Times 0 -Exactly
    }

    It 'reveal failure is best-effort — warns, does not throw (volume stays mounted)' {
        Mock Start-Process { throw 'no shell' }
        { Show-StVaultInExplorer -Mount 'W:\' 6>$null } | Should -Not -Throw
    }
}

Describe 'Invoke-StVaultHook (real)' {

    It 'is a no-op (no throw) when the hook file is absent' {
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*post-open.cmd' }
        { Invoke-StVaultHook -Event 'post-open' -Mount 'W:\' } | Should -Not -Throw
    }

    It 'honors ST_HOOK_DIR override for hook resolution' {
        $env:ST_HOOK_DIR = '/tmp/st_hooks_nonexistent'
        try {
            { Invoke-StVaultHook -Event 'post-open' -Mount 'W:\' } | Should -Not -Throw
        } finally {
            Remove-Item Env:\ST_HOOK_DIR -ErrorAction SilentlyContinue
        }
    }
}

Describe 'backend metadata routing (#10)' {

    It 'close on a veracrypt backend does not call diskpart dismount (StExit, GUI-only)' {
        $script:ST_LOCALE = 'en'
        Mock Read-StVaultBackend { 'veracrypt' }
        Mock Dismount-StVault { }

        { Invoke-StVault -VaultArgs @('close') 6>$null } | Should -Throw
        Should -Invoke Dismount-StVault -Times 0 -Exactly
    }

    It 'close on a bitlocker backend calls dismount' {
        $script:ST_LOCALE = 'en'
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Dismount-StVault { }

        Invoke-StVault -VaultArgs @('close') 6>&1 | Out-Null
        Should -Invoke Dismount-StVault -Times 1 -Exactly
    }

    It 'close on an already closed vault says so and skips diskpart (live run, s65)' {
        $script:ST_LOCALE = 'en'
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Get-StVaultState { 'unmounted' }
        Mock Dismount-StVault { throw 'diskpart must not run' }

        $out = Invoke-StVault -VaultArgs @('close') 6>&1 | Out-String
        $out | Should -Match 'Already closed'
        Should -Invoke Dismount-StVault -Times 0 -Exactly
    }
}

Describe 'vault destroy' {

    # The structural container check passes by default; the negative case mocks $false.
    BeforeEach { Mock Test-StVaultContainer { $true } }

    It 'refuses to destroy a path that is not our container (before confirm)' {
        $env:ST_ASSUME_YES = '1'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $false }
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Test-StVaultContainer { $false }
        Mock Remove-StVaultContainer { }
        { Invoke-StVault -VaultArgs @('destroy') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
    }

    It 'honors ST_ASSUME_YES and calls remove-container mock (bitlocker backend)' {
        $env:ST_ASSUME_YES = '1'
        $script:ST_LOCALE = 'en'
        # Pester 6: a call outside the ParameterFilters (e.g. *.vhdx.mount) no longer falls
        # through to the real Test-Path — an explicit default mock is needed.
        Mock Test-Path { $false }
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx.backend' }
        Mock Read-StVaultBackend { 'bitlocker' }
        # tri-state: mounted → dismount; the postcondition sees it unmounted.
        $script:vaultStates = [System.Collections.Queue]::new()
        $script:vaultStates.Enqueue('mounted'); $script:vaultStates.Enqueue('unmounted')
        Mock Get-StVaultState { if ($script:vaultStates.Count -gt 0) { $script:vaultStates.Dequeue() } else { 'unmounted' } }
        Mock Dismount-StVault { }
        Mock Remove-StVaultContainer { }

        Invoke-StVault -VaultArgs @('destroy') 6>&1 | Out-Null
        Should -Invoke Remove-StVaultContainer -Times 1 -Exactly
        Should -Invoke Dismount-StVault -Times 1 -Exactly
    }

    It 'fail-closed: refuses to delete when vault state is unknown (bitlocker)' {
        $env:ST_ASSUME_YES = '1'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx.backend' }
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Get-StVaultState { 'unknown' }
        Mock Dismount-StVault { }
        Mock Remove-StVaultContainer { }

        { Invoke-StVault -VaultArgs @('destroy') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
        Should -Invoke Dismount-StVault -Times 0 -Exactly
    }

    It 'fail-closed: refuses to delete when still mounted after dismount (bitlocker)' {
        $env:ST_ASSUME_YES = '1'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx.backend' }
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Get-StVaultState { 'mounted' }   # both before and after dismount — refuse
        Mock Dismount-StVault { }
        Mock Remove-StVaultContainer { }

        { Invoke-StVault -VaultArgs @('destroy') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
    }

    It 'destroy on veracrypt backend removes the file but does not diskpart-dismount' {
        $env:ST_ASSUME_YES = '1'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $false }   # Pester 6: default mock for calls outside the filters
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx.backend' }
        Mock Read-StVaultBackend { 'veracrypt' }
        Mock Dismount-StVault { }
        Mock Remove-StVaultContainer { }

        Invoke-StVault -VaultArgs @('destroy') 6>&1 | Out-Null
        Should -Invoke Remove-StVaultContainer -Times 1 -Exactly
        Should -Invoke Dismount-StVault -Times 0 -Exactly
    }

    It 'destroy prints honest (non-absolute) recovery wording' {
        $env:ST_ASSUME_YES = '1'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $false }   # Pester 6: default mock for calls outside the filters
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx.backend' }
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Get-StVaultState { 'unmounted' }
        Mock Dismount-StVault { }
        Mock Remove-StVaultContainer { }

        $out = (Invoke-StVault -VaultArgs @('destroy') 6>&1) -join "`n"
        $out | Should -Match 'crypto-shred'
        $out | Should -Match 'depends on password strength'
        $out | Should -Not -Match 'unrecoverable without the key'
    }
}

Describe 'vault reset (destroy + recreate, crypto-shred guarantee)' {

    BeforeEach {
        $env:ST_ASSUME_YES = '1'
        $env:ST_VAULT_PASS = 'testpass123'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $true }  -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx.backend' }
        Mock Test-StVaultContainer { $true }
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Dismount-StVault { }
        Mock Remove-StVaultContainer { }
        Mock Remove-StVaultMount { }
        # the create side (recreate)
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }
        Mock Get-StFreeDriveLetter { 'W' }
        Mock Set-StPrivateAcl { }
        Mock Write-StVaultBackend { }
        Mock New-StBitLockerVault { }
        # create-then-swap: the old container moves to .old and is shredded only after success
        Mock Move-StVaultAside { }
        Mock Restore-StVaultAside { }
        Mock Test-StAsidePresent { $false }   # by default no set-aside container exists
    }

    AfterEach {
        Remove-Item Env:\ST_ASSUME_YES -ErrorAction SilentlyContinue
        Remove-Item Env:\ST_VAULT_PASS -ErrorAction SilentlyContinue
    }

    It 'crypto-shreds the old container then recreates a fresh one (unmounted)' {
        Mock Get-StVaultState { 'unmounted' }
        Invoke-StVault -VaultArgs @('reset') 6>&1 | Out-Null
        Should -Invoke Remove-StVaultContainer -Times 1 -Exactly
        Should -Invoke New-StBitLockerVault -Times 1 -Exactly
    }

    It 'detaches first when mounted, then recreates' {
        $script:vaultStates = [System.Collections.Queue]::new()
        $script:vaultStates.Enqueue('mounted'); $script:vaultStates.Enqueue('unmounted')
        Mock Get-StVaultState { if ($script:vaultStates.Count -gt 0) { $script:vaultStates.Dequeue() } else { 'unmounted' } }
        Invoke-StVault -VaultArgs @('reset') 6>&1 | Out-Null
        # Twice, and both are wanted: the old container is detached before it is shredded, and
        # the freshly created one is detached so reset ends with a CLOSED vault, like macOS.
        Should -Invoke Dismount-StVault -Times 2 -Exactly
        Should -Invoke Remove-StVaultContainer -Times 1 -Exactly
        Should -Invoke New-StBitLockerVault -Times 1 -Exactly
    }

    It 'fail-closed: state unknown -> neither destroys NOR recreates' {
        Mock Get-StVaultState { 'unknown' }
        { Invoke-StVault -VaultArgs @('reset') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
        Should -Invoke New-StBitLockerVault -Times 0 -Exactly
    }

    It 'refuses when no container exists (recreates nothing)' {
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Get-StVaultState { 'unmounted' }
        { Invoke-StVault -VaultArgs @('reset') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
        Should -Invoke New-StBitLockerVault -Times 0 -Exactly
    }

    It 'passes a custom size to the recreate step' {
        Mock Get-StVaultState { 'unmounted' }
        Invoke-StVault -VaultArgs @('reset', '2048') 6>&1 | Out-Null
        Should -Invoke New-StBitLockerVault -Times 1 -Exactly -ParameterFilter { $Size -eq '2048' }
    }

    It 'prints honest, non-absolute recovery wording' {
        Mock Get-StVaultState { 'unmounted' }
        $out = (Invoke-StVault -VaultArgs @('reset') 6>&1) -join "`n"
        $out | Should -Match 'crypto-shred'
        $out | Should -Match 'fresh empty vault'
    }

    # AUDIT_2026-08-03 P0-1: опечатка в размере не должна успеть уничтожить сейф —
    # валидация идёт ДО destroy (зеркало bash AUDIT_2026-07-03 P2-2).
    It 'invalid size fails BEFORE destroy: old vault survives a typo' {
        Mock Get-StVaultState { 'unmounted' }
        { Invoke-StVault -VaultArgs @('reset', '10gb') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
        Should -Invoke New-StBitLockerVault -Times 0 -Exactly
    }

    It 'size 0 fails BEFORE destroy (recreate would die in diskpart)' {
        Mock Get-StVaultState { 'unmounted' }
        { Invoke-StVault -VaultArgs @('reset', '0') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
        Should -Invoke New-StBitLockerVault -Times 0 -Exactly
    }

    It 'refuses to reset a path that is not our container (no destroy)' {
        Mock Get-StVaultState { 'unmounted' }
        Mock Test-StVaultContainer { $false }
        { Invoke-StVault -VaultArgs @('reset') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
        Should -Invoke New-StBitLockerVault -Times 0 -Exactly
    }

    # Окно потери данных: падение create после destroy оставляло пользователя без сейфа.
    # Теперь старый контейнер отставлен в .old и возвращается на место при любом провале.
    It 'restores the old container when the recreate step fails' {
        Mock Get-StVaultState { 'unmounted' }
        Mock New-StBitLockerVault { throw 'diskpart exploded' }
        { Invoke-StVault -VaultArgs @('reset') 6>$null } | Should -Throw
        Should -Invoke Move-StVaultAside -Times 1 -Exactly
        Should -Invoke Restore-StVaultAside -Times 1 -Exactly
        # старый сейф НЕ уничтожен: crypto-shred идёт только после успешного create
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
    }

    # Отмена внутри create (Stop-StCommand → StExit) — не исключение общего вида,
    # и раньше её проглотил бы catch. finally обязан откатить и здесь.
    It 'rolls back when the recreate step aborts via Stop-StCommand' {
        Mock Get-StVaultState { 'unmounted' }
        Mock Get-StBitLockerCapable { $false }
        Mock Get-StVeraCryptPath { $null }          # → vault_unavailable → Stop-StCommand
        { Invoke-StVault -VaultArgs @('reset') 6>$null } | Should -Throw
        Should -Invoke Restore-StVaultAside -Times 1 -Exactly
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
    }

    It 'refuses when a .old container is already there (keeps it, creates nothing)' {
        Mock Get-StVaultState { 'unmounted' }
        Mock Test-StAsidePresent { $true }
        { Invoke-StVault -VaultArgs @('reset') 6>$null } | Should -Throw
        Should -Invoke Move-StVaultAside -Times 0 -Exactly
        Should -Invoke New-StBitLockerVault -Times 0 -Exactly
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
    }

    # Предупреждение печатается до switch, поэтому ловим сам факт вызова: у ps1-порта
    # ещё нет `vault status` (разрыв паритета P2-8), и любой другой сабкоманде
    # понадобились бы свои моки.
    It 'warns about a leftover .old so the user knows where the data is' {
        Mock Get-StVaultState { 'unmounted' }
        Mock Test-StAsidePresent { $true }
        Mock Write-StWarn { }
        { Invoke-StVault -VaultArgs @('reset') 6>$null } | Should -Throw
        Should -Invoke Write-StWarn -Times 1 -Exactly -ParameterFilter { $Msg -like '*.old.vhdx*' }
    }

    It 'sets the old container aside BEFORE creating the new one' {
        Mock Get-StVaultState { 'unmounted' }
        Invoke-StVault -VaultArgs @('reset') 6>&1 | Out-Null
        Should -Invoke Move-StVaultAside -Times 1 -Exactly
        Should -Invoke Restore-StVaultAside -Times 0 -Exactly
    }

    It 'crypto-shreds the aside copy, not the live path, on success' {
        Mock Get-StVaultState { 'unmounted' }
        Invoke-StVault -VaultArgs @('reset') 6>&1 | Out-Null
        Should -Invoke Remove-StVaultContainer -Times 1 -Exactly -ParameterFilter { $Path -like '*.old.vhdx' }
    }

    It 'fail-closed: unmounted state is asserted before the container is moved aside' {
        Mock Get-StVaultState { 'unknown' }
        { Invoke-StVault -VaultArgs @('reset') 6>$null } | Should -Throw
        Should -Invoke Move-StVaultAside -Times 0 -Exactly
        Should -Invoke New-StBitLockerVault -Times 0 -Exactly
    }
}

# Прямые тесты структурной проверки контейнера (реальная FS, без моков).
Describe 'Test-StVaultContainer (structure check, AUDIT_2026-08-03 P0-1)' {
    BeforeEach {
        $script:Dir = Join-Path ([System.IO.Path]::GetTempPath()) ("st_vc_" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:Dir -Force | Out-Null
    }
    AfterEach {
        Remove-Item -LiteralPath $script:Dir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'accepts a file with the VHDX magic' {
        $f = Join-Path $script:Dir 'v.vhdx'
        [System.IO.File]::WriteAllBytes($f, [System.Text.Encoding]::ASCII.GetBytes('vhdxfile-rest-of-header'))
        Test-StVaultContainer -Path $f | Should -BeTrue
    }

    It 'rejects an arbitrary file without the magic' {
        $f = Join-Path $script:Dir 'random.vhdx'
        Set-Content -LiteralPath $f -Value 'not a vault at all'
        Test-StVaultContainer -Path $f | Should -BeFalse
    }

    It 'rejects a directory' {
        Test-StVaultContainer -Path $script:Dir | Should -BeFalse
    }

    It 'rejects a truncated (<8 bytes) file' {
        $f = Join-Path $script:Dir 'tiny.vhdx'
        [System.IO.File]::WriteAllBytes($f, [System.Text.Encoding]::ASCII.GetBytes('vhdx'))
        Test-StVaultContainer -Path $f | Should -BeFalse
    }

    It 'accepts a veracrypt-backend file regardless of content (random bytes by design)' {
        $f = Join-Path $script:Dir 'vc.hc'
        Set-Content -LiteralPath $f -Value 'opaque-random-bytes'
        Set-Content -LiteralPath "$f.backend" -Value 'veracrypt' -NoNewline
        Test-StVaultContainer -Path $f | Should -BeTrue
    }

    It 'rejects a missing path' {
        Test-StVaultContainer -Path (Join-Path $script:Dir 'nope.vhdx') | Should -BeFalse
    }
}

Describe 'honest wording (#1, #11, #12)' {

    BeforeEach { $script:ST_LOCALE = 'en' }

    It 'hdd_note says best-effort and not a guarantee' {
        $note = T 'hdd_note'
        $note | Should -Match 'best-effort'
        $note | Should -Match 'NOT a guarantee'
    }

    It 'vault_preventive warns about mounted leak vectors' {
        $msg = T 'vault_preventive'
        $msg | Should -Match 'Windows Search'
        $msg | Should -Match 'pagefile'
        $msg | Should -Match 'VSS'
    }
}

Describe 'shred: LiteralPath + best-effort wipe (#1a, #7)' {

    # -Skip под Windows PowerShell 5.1 — расхождение платформ, не дыра в покрытии.
    # Тест берёт имя со звёздочкой, чтобы доказать: перечисляем через -LiteralPath и не
    # ловим лишнего. Но [System.IO.Path]::GetFullPath на .NET Framework (5.1) БРОСАЕТ на
    # `*`/`?`, а на .NET Core (7) — нет. Test-StProtectedPath ловит исключение и честно
    # закрывается (`return $true`), поэтому под 5.1 shred отказывает раньше Remove-Item.
    # Отказ безопасный, и в реальности недостижимый: NTFS запрещает `*` в имени файла.
    It 'shred enumerates with LiteralPath and calls cipher wipe' -Skip:($PSVersionTable.PSVersion.Major -lt 6) {
        $env:ST_ASSUME_YES = '1'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -eq 'C:\secret*.txt' }
        # Get-Item замокан: иначе Remove-StItemSafe видит $item=null (файла нет на раннере)
        # и выходит до Remove-Item. Отдаём обычный не-контейнерный, не-reparse элемент.
        Mock Get-Item { [pscustomobject]@{ Attributes = [System.IO.FileAttributes]::Normal; PSIsContainer = $false } } -ParameterFilter { $LiteralPath -eq 'C:\secret*.txt' }
        Mock Remove-Item { }
        Mock Invoke-StCipherWipe { }
        Mock Write-StHonestDiskNote { }

        Invoke-StShred -Paths @('C:\secret*.txt') 6>&1 | Out-Null
        # Имя с * не должно over-match: удаляем именно через LiteralPath.
        Should -Invoke Remove-Item -Times 1 -Exactly -ParameterFilter { $LiteralPath -eq 'C:\secret*.txt' }
        Should -Invoke Invoke-StCipherWipe -Times 1 -Exactly
    }
}

Describe 'shred: protected-path guard (#1)' {

    BeforeEach {
        $script:_oldDrive = $env:SystemDrive; $script:_oldRoot = $env:SystemRoot; $script:_oldProf = $env:USERPROFILE
        $env:SystemDrive = 'C:'; $env:SystemRoot = 'C:\Windows'; $env:USERPROFILE = 'C:\Users\me'
    }
    AfterEach {
        $env:SystemDrive = $script:_oldDrive; $env:SystemRoot = $script:_oldRoot; $env:USERPROFILE = $script:_oldProf
    }

    It 'flags drive roots and system trees as protected' {
        foreach ($p in @('C:\', 'D:\', 'C:\Windows', 'C:\Windows\System32',
                         'C:\Program Files', 'C:\Program Files (x86)\foo', 'C:\ProgramData',
                         'C:\Users', 'C:\Users\me', 'C:\Users\me\..\..\Windows')) {
            Test-StProtectedPath $p | Should -BeTrue -Because "$p must be protected"
        }
    }

    It 'allows files under a user profile and other normal paths' {
        foreach ($p in @('C:\Users\me\secret.txt', 'C:\Users\me\sub\f', 'C:\Users\other\f', 'C:\temp\x')) {
            Test-StProtectedPath $p | Should -BeFalse -Because "$p must be allowed"
        }
    }

    It 'shred refuses a protected path and deletes nothing' {
        $env:ST_ASSUME_YES = '1'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $true }
        Mock Remove-Item { }
        Mock Invoke-StCipherWipe { }
        Mock Write-StHonestDiskNote { }

        { Invoke-StShred -Paths @('C:\Windows') 6>$null } | Should -Throw
        Should -Invoke Remove-Item -Times 0 -Exactly
    }
}

Describe 'shred: reparse-point guard (junction/symlink)' {

    BeforeEach { $env:ST_ASSUME_YES = '1'; $script:ST_LOCALE = 'en' }

    It 'shred refuses when path is a junction/symlink (ReparsePoint attribute)' {
        Mock Test-Path { $true }
        Mock Test-StProtectedPath { $false }
        Mock Get-Item {
            $fake = [PSCustomObject]@{ Attributes = [System.IO.FileAttributes]::Directory -bor [System.IO.FileAttributes]::ReparsePoint }
            return $fake
        }
        Mock Remove-StItemSafe { }
        Mock Invoke-StCipherWipe { }
        Mock Write-StHonestDiskNote { }

        { Invoke-StShred -Paths @('C:\JunctionToTarget') 6>$null } | Should -Throw
        Should -Invoke Remove-StItemSafe -Times 0 -Exactly
    }

    It 'shred uses Remove-StItemSafe (not Remove-Item -Recurse) for normal paths' {
        Mock Test-Path { $true }
        Mock Test-StProtectedPath { $false }
        Mock Get-Item {
            $fake = [PSCustomObject]@{ Attributes = [System.IO.FileAttributes]::Directory }
            return $fake
        }
        Mock Remove-StItemSafe { }
        Mock Invoke-StCipherWipe { }
        Mock Write-StHonestDiskNote { }

        Invoke-StShred -Paths @('C:\Users\me\secret') 6>&1 | Out-Null
        Should -Invoke Remove-StItemSafe -Times 1 -Exactly -ParameterFilter { $Path -eq 'C:\Users\me\secret' }
    }
}

Describe '--yes flag (#14)' {

    It 'sets the assume-yes flag and strips it from args' {
        # Подменяем команду, чтобы зафиксировать состояние флага во время выполнения.
        Mock Invoke-StVersion { $script:CapturedYes = $script:ST_ASSUME_YES_FLAG }
        Remove-Item Env:\ST_ASSUME_YES -ErrorAction SilentlyContinue
        $script:CapturedYes = $false

        # exit внутри Invoke-Main ловится только для StExit; version не кидает StExit,
        # значит дойдём до конца без выхода процесса (Pester-safe).
        Invoke-Main -Argv @('--yes','version') 6>&1 | Out-Null
        $script:CapturedYes | Should -BeTrue
    }
}

Describe 'setup' {

    It 'creates the trash dir, sets private ACL, is idempotent' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("st_test_" + [Guid]::NewGuid().ToString('N'))
        $oldProfile = $env:USERPROFILE
        $env:USERPROFILE = $tmp
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        try {
            Mock Get-StBitLockerOn { $true }
            Mock Set-StPrivateAcl { }
            $script:ST_LOCALE = 'en'

            Invoke-StSetup 6>&1 | Out-Null
            $trash = Join-Path $tmp 'SecureTrash'
            Test-Path $trash | Should -BeTrue
            Should -Invoke Set-StPrivateAcl -Times 1 -Exactly

            # второй вызов не падает (идемпотентность)
            { Invoke-StSetup 6>&1 | Out-Null } | Should -Not -Throw
            Test-Path $trash | Should -BeTrue
        } finally {
            $env:USERPROFILE = $oldProfile
            Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# --- P2-5: vault open идемпотентен (уже смонтирован → не attach повторно) ---
# Bash имеет 'already open → exit 0'; Windows раньше всегда звал diskpart attach → двойной
# attach + новая буква (AUDIT_2026-07-03 P2-5).
Describe 'vault open idempotency (P2-5)' {
    BeforeEach {
        $env:ST_VAULT_PASS = 'testpass123'
        $script:ST_LOCALE = 'en'
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*SecureVault.vhdx' }
        Mock Read-StVaultBackend { 'bitlocker' }
        Mock Invoke-StDiskpart { }
        Mock Unlock-StBitLockerVault { $true }
        Mock Mount-StVaultNoLetter { '\\?\Volume{test}\' }
        Mock Add-StVaultDriveLetter { 'W' }
        Mock Write-StVaultMount { }
        Mock Invoke-StVaultHook { }
        Mock Show-StVaultInExplorer { }
        Mock Get-StVaultProtection { 'protected' }   # attached AND unlocked: the honest "already open"
    }
    AfterEach { Remove-Item Env:\ST_VAULT_PASS -ErrorAction SilentlyContinue }

    It 'open on an already-mounted vault does not attach again' {
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { 'D:\' }   # mounted, unlocked AND reachable: the real "already open"
        Invoke-StVault -VaultArgs @('open') 6>&1 | Out-Null
        Should -Invoke Mount-StVaultNoLetter -Times 0 -Exactly
    }

    # AUDIT_2026-08-03 P0-3 (Codex): legacy-vault, смонтированный до появления sidecar'а,
    # оставлял ghostdraft/paranoid без реальной буквы — already-mounted ветка освежает sidecar.
    It 'open on an already-mounted vault refreshes the mount sidecar' {
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { 'D:\' }
        Invoke-StVault -VaultArgs @('open') 6>&1 | Out-Null
        Should -Invoke Write-StVaultMount -Times 1 -Exactly -ParameterFilter { $Mount -eq 'D:\' }
    }

    # A letterless container is reopened, so the sidecar it ends with names the letter the new
    # mount actually got — never an empty mount, and never the stale one it came in with.
    It 'a reopened letterless container leaves a sidecar for the NEW letter' {
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { $null }
        Mock Dismount-StVault { }
        Invoke-StVault -VaultArgs @('open') 6>&1 | Out-Null
        Should -Invoke Write-StVaultMount -Times 1 -Exactly -ParameterFilter { $Mount -eq 'W:\' }
    }

    It 'open on an unmounted vault proceeds to attach' {
        Mock Get-StVaultState { 'unmounted' }
        Invoke-StVault -VaultArgs @('open') 6>&1 | Out-Null
        Should -Invoke Mount-StVaultNoLetter -Times 1 -Exactly
    }

    # Attached is not open: after a panic the volume is LOCKED and the container still attached
    # (live Windows run, s46-s48). "Already open" over ciphertext was a lie - detach, then open.
    It 'open on an attached-but-LOCKED vault detaches it and opens properly, never "Already open"' {
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { 'E:\' }
        Mock Get-StVaultProtection { 'locked' }
        Mock Dismount-StVault { }
        $out = (Invoke-StVault -VaultArgs @('open') 6>&1) -join "`n"
        Should -Invoke Dismount-StVault -Times 1 -Exactly
        Should -Invoke Mount-StVaultNoLetter -Times 1 -Exactly
        Should -Invoke Unlock-StBitLockerVault -Times 1 -Exactly
        $out | Should -Not -Match 'Already open'
    }

    It 'open on an attached-but-PLAINTEXT vault refuses instead of calling it open' {
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { 'E:\' }
        Mock Get-StVaultProtection { 'unencrypted' }
        { Invoke-StVault -VaultArgs @('open') 6>&1 | Out-Null } | Should -Throw
        Should -Invoke Mount-StVaultNoLetter -Times 0 -Exactly
        Should -Invoke Write-StVaultMount -Times 0 -Exactly
    }

    # A container attached with -NoDriveLetter (an open interrupted between attach and letter,
    # a panic in the same gap) is unreachable whatever BitLocker says about it — "Already open"
    # there sent the person to a volume nothing can address. Redone like locked: detach, reopen.
    It 'open on an attached vault with NO drive letter detaches it and opens properly' {
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { $null }
        Mock Dismount-StVault { }
        $out = (Invoke-StVault -VaultArgs @('open') 6>&1) -join "`n"
        Should -Invoke Dismount-StVault -Times 1 -Exactly
        Should -Invoke Mount-StVaultNoLetter -Times 1 -Exactly
        Should -Invoke Unlock-StBitLockerVault -Times 1 -Exactly
        $out | Should -Not -Match 'Already open'
    }

    # The sidecar letter is from an older mount and may now belong to another volume: a
    # letterless container must not be judged by it.
    It 'open on a letterless container never asks BitLocker about the sidecar letter' {
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { $null }
        Mock Read-StVaultMount { 'Z:\' }
        Mock Dismount-StVault { }
        Invoke-StVault -VaultArgs @('open') 6>&1 | Out-Null
        Should -Invoke Get-StVaultProtection -Times 0 -Exactly
    }

    It 'open on an attached vault whose protection is unknown keeps the old answer' {
        Mock Get-StVaultState { 'mounted' }
        Mock Get-StMountedVaultRoot { 'D:\' }
        Mock Get-StVaultProtection { 'unknown' }
        $out = (Invoke-StVault -VaultArgs @('open') 6>&1) -join "`n"
        Should -Invoke Mount-StVaultNoLetter -Times 0 -Exactly
        $out | Should -Match 'Already open'
    }
}

# Настоящие файловые операции, без Mock: моки скрывают именно те ошибки, ради
# которых эти функции существуют (Move-Item -Force в существующий КАТАЛОГ кладёт
# контейнер внутрь него и молчит).
Describe 'vault reset: aside/restore on a real filesystem' {

    BeforeEach {
        $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("st-aside-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:tmp | Out-Null
        $script:vault = Join-Path $script:tmp 'SecureVault.vhdx'
        Set-Content -LiteralPath $script:vault -Value 'REAL-VAULT-BYTES' -NoNewline
    }

    AfterEach {
        Remove-Item -LiteralPath $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'moves the container aside and leaves the live path empty' {
        Move-StVaultAside -VaultPath $script:vault
        Test-Path -LiteralPath $script:vault | Should -BeFalse
        (Get-Content -LiteralPath (Get-StAsidePath $script:vault) -Raw) | Should -Be 'REAL-VAULT-BYTES'
    }

    It 'refuses instead of nesting the vault inside an existing .old directory' {
        New-Item -ItemType Directory -Path (Get-StAsidePath $script:vault) | Out-Null
        { Move-StVaultAside -VaultPath $script:vault 6>$null } | Should -Throw
        # контейнер остался на месте и НЕ уехал внутрь каталога .old
        Test-Path -LiteralPath $script:vault | Should -BeTrue
        Test-Path -LiteralPath (Join-Path (Get-StAsidePath $script:vault) 'SecureVault.vhdx') | Should -BeFalse
    }

    It 'restores the container byte-for-byte, clearing a partially created new one' {
        Move-StVaultAside -VaultPath $script:vault
        Set-Content -LiteralPath $script:vault -Value 'HALF-BAKED' -NoNewline   # недоделанный новый
        Restore-StVaultAside -VaultPath $script:vault
        (Get-Content -LiteralPath $script:vault -Raw) | Should -Be 'REAL-VAULT-BYTES'
        Test-Path -LiteralPath (Get-StAsidePath $script:vault) | Should -BeFalse
    }

    It 'restore is a no-op when there is nothing set aside' {
        { Restore-StVaultAside -VaultPath $script:vault } | Should -Not -Throw
        (Get-Content -LiteralPath $script:vault -Raw) | Should -Be 'REAL-VAULT-BYTES'
    }
}

# Теневые копии VSS — Windows-аналог локальных снимков APFS: главный канал, по
# которому «стёртый» файл выживает. Инструмент обязан говорить о них сам.
Describe 'shadow copies (snapshot honesty)' {

    BeforeEach {
        $script:ST_LOCALE = 'en'
        Mock Get-StBitLockerState { 'on' }
        Mock Get-StBitLockerCapable { $true }
        Mock Get-StVeraCryptPath { $null }
        Mock Get-StDiskKind { 'ssd' }
        Mock Test-StElevated { $true }
    }

    It 'check reports shadow copies when they exist' {
        Mock Get-StSnapshotCount { 3 }
        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'Volume Shadow Copies: 3'
        $out | Should -Match 'FULL copy'
    }

    It 'check says none when there are no shadow copies' {
        Mock Get-StSnapshotCount { 0 }
        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'none right now'
    }

    It 'check stays honest when shadow copies cannot be read' {
        Mock Get-StSnapshotCount { 'unknown' }
        $out = Get-StCombinedOutput { Invoke-StCheck }
        $out | Should -Match 'Volume Shadow Copies: unknown'
    }

    # Без прав администратора VSS отдаёт пустой список, а не ошибку: посчитать это
    # за «копий нет» — соврать в самую опасную сторону.
    It 'reports unknown rather than zero when not elevated' {
        # Get-CimInstance нет на macOS-раннере, поэтому мокать его нельзя; проверяем,
        # что до него дело вообще не доходит — возвращается 'unknown'.
        Mock Test-StElevated { $false }
        Get-StSnapshotCount | Should -Be 'unknown'
    }

    It 'the post-shred note warns about shadow copies too' {
        Mock Get-StSnapshotCount { 2 }
        Mock Get-StBitLockerOn { $true }
        $out = Get-StCombinedOutput { Write-StHonestDiskNote }
        $out | Should -Match 'Volume Shadow Copies: 2'
    }
}

# destroy-old: убрать контейнер, отставленный прерванным reset. Отдельная цель,
# отдельное подтверждение — путать её с активным сейфом нельзя.
Describe 'vault destroy-old' {

    BeforeEach {
        $env:ST_ASSUME_YES = '1'
        $script:ST_LOCALE = 'en'
        Mock Test-StAsidePresent { $true }
        Mock Test-StVaultContainer { $true }
        Mock Get-StVaultState { 'unmounted' }
        Mock Remove-StVaultContainer { }
        Mock Read-StVaultBackend { 'bitlocker' }
    }

    AfterEach { Remove-Item Env:\ST_ASSUME_YES -ErrorAction SilentlyContinue }

    It 'crypto-shreds the set-aside container, not the live one' {
        Invoke-StVault -VaultArgs @('destroy-old') 6>&1 | Out-Null
        Should -Invoke Remove-StVaultContainer -Times 1 -Exactly -ParameterFilter { $Path -like '*.old.vhdx' }
    }

    It 'refuses when nothing is set aside' {
        Mock Test-StAsidePresent { $false }
        { Invoke-StVault -VaultArgs @('destroy-old') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
    }

    It 'refuses a path that is not our container' {
        Mock Test-StVaultContainer { $false }
        { Invoke-StVault -VaultArgs @('destroy-old') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
    }

    It 'fail-closed: refuses while the set-aside container looks mounted' {
        Mock Get-StVaultState { 'mounted' }
        { Invoke-StVault -VaultArgs @('destroy-old') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
    }

    It 're-checks the mounted state after the confirmation prompt' {
        # Между проверкой и удалением стоит интерактивный confirm — за это время
        # контейнер можно смонтировать; вторая проверка обязана это поймать.
        $script:oldStates = [System.Collections.Queue]::new()
        $script:oldStates.Enqueue('unmounted')   # до confirm
        $script:oldStates.Enqueue('mounted')     # после confirm
        Mock Get-StVaultState { if ($script:oldStates.Count -gt 0) { $script:oldStates.Dequeue() } else { 'mounted' } }
        { Invoke-StVault -VaultArgs @('destroy-old') 6>$null } | Should -Throw
        Should -Invoke Remove-StVaultContainer -Times 0 -Exactly
    }

    It 'puts .old before the extension so Get-DiskImage can still read it' {
        Get-StAsidePath 'C:\Users\x\SecureVault.vhdx' | Should -Be 'C:\Users\x\SecureVault.old.vhdx'
        Get-StAsidePath 'C:\Users\x\novault'          | Should -Be 'C:\Users\x\novault.old'
    }

    It 'the leftover notice names the command that removes it' {
        Mock Write-StWarn { }
        Invoke-StVault -VaultArgs @('destroy-old') 6>&1 | Out-Null
        Should -Invoke Write-StWarn -Times 1 -Exactly -ParameterFilter { $Msg -like '*destroy-old*' }
    }
}
