# Pester 5 — panic.ps1 logic (Windows port). Dot-sourced under ST_NO_MAIN=1: defines
# the functions without running the dispatcher. panic is pure side effects (lock/dismount/kill),
# so every system primitive is wrapped in its own function and MOCKED: the tests verify
# the orchestration (what got called and how many times, counters, the --hard gate) without
# touching real BitLocker/VeraCrypt/screen. The CLI level (version, exit codes) — via a fresh pwsh.

BeforeAll {
    $env:ST_NO_MAIN = '1'
    $script:ScriptPath = Join-Path $PSScriptRoot '..\panic.ps1'
    . $script:ScriptPath
    Remove-Item Env:\ST_NO_MAIN -ErrorAction SilentlyContinue
}

AfterAll {
    Remove-Item Env:\ST_NO_MAIN -ErrorAction SilentlyContinue
}

Describe 'panic now — orchestration' {
    BeforeEach {
        # Two unlocked BitLocker volumes + one VeraCrypt → expect a counter of 3.
        Mock Get-PnBitLockerUnlocked { @('D:', 'E:') }
        Mock Get-PnVeraCryptMounted  { @('F:') }
        Mock Invoke-PnLockBitLocker     { }
        Mock Invoke-PnDismountVeraCrypt { }
        Mock Invoke-PnClearClipboard    { $true }
        Mock Invoke-PnLockScreen        { $true }
        Mock Invoke-PnKillCloudDaemons  { }
        Mock Invoke-PnClearRecentItems  { }
        Mock Invoke-PnClearClipboardHistory { $true }   # never shell out to real WinRT in tests
        Mock Invoke-PnClearJumpLists    { }
        Mock Get-PnVirtualDisks         { @() }
        Mock Invoke-PnDetachDisk        { }
    }

    It 'locks each BitLocker volume, dismounts VeraCrypt, clears clipboard, locks screen' {
        $out = Invoke-PnNow -ArgList @()
        Should -Invoke Invoke-PnLockBitLocker -Times 2 -Exactly
        Should -Invoke Invoke-PnDismountVeraCrypt -Times 1 -Exactly
        Should -Invoke Invoke-PnClearClipboard -Times 1 -Exactly
        Should -Invoke Invoke-PnLockScreen -Times 1 -Exactly
        ($out -join "`n") | Should -Match '3'
    }

    It 'does not claim the clipboard was cleared when Set-Clipboard fails' {
        Mock Invoke-PnClearClipboard { $false }
        $out = (Invoke-PnNow -ArgList @()) -join "`n"
        $out | Should -Not -Match 'cleared clipboard'
        $out | Should -Match 'could NOT be cleared'
    }

    It 'does NOT kill cloud daemons or clear recent items without --hard' {
        Invoke-PnNow -ArgList @() | Out-Null
        Should -Invoke Invoke-PnKillCloudDaemons -Times 0 -Exactly
        Should -Invoke Invoke-PnClearRecentItems -Times 0 -Exactly
    }

    It '--hard kills cloud daemons and clears recent items' {
        Invoke-PnNow -ArgList @('--hard') | Out-Null
        Should -Invoke Invoke-PnKillCloudDaemons -Times 1 -Exactly
        Should -Invoke Invoke-PnClearRecentItems -Times 1 -Exactly
    }

    It 'reports 0 when nothing is mounted/unlocked' {
        Mock Get-PnBitLockerUnlocked { @() }
        Mock Get-PnVirtualDisks      { @() }
        Mock Get-PnVeraCryptMounted  { @() }
        $out = Invoke-PnNow -ArgList @()
        Should -Invoke Invoke-PnDismountVeraCrypt -Times 0 -Exactly
        ($out -join "`n") | Should -Match '\b0\b'
    }

    It 'still clears clipboard and locks screen even with no volumes' {
        Mock Get-PnBitLockerUnlocked { @() }
        Mock Get-PnVirtualDisks      { @() }
        Mock Get-PnVeraCryptMounted  { @() }
        Invoke-PnNow -ArgList @() | Out-Null
        Should -Invoke Invoke-PnClearClipboard -Times 1 -Exactly
        Should -Invoke Invoke-PnLockScreen -Times 1 -Exactly
    }

    It 'detaches every attached disk image after locking, and says how many (D3, s46)' {
        Mock Get-PnVirtualDisks { @('C:\v\SecureVault.vhdx', 'D:\other.vhd') }
        $out = (Invoke-PnNow -ArgList @()) -join "`n"
        Should -Invoke Invoke-PnDetachDisk -Times 2 -Exactly
        Should -Invoke Invoke-PnDetachDisk -Times 1 -Exactly -ParameterFilter { $Path -eq 'C:\v\SecureVault.vhdx' }
        $out | Should -Match 'detached 2 disk image'
    }

    It 'says nothing about images when none were attached' {
        $out = (Invoke-PnNow -ArgList @()) -join "`n"
        $out | Should -Not -Match 'disk image'
    }

    It 'a failed detach warns and does not abort the run (best-effort)' {
        Mock Get-PnVirtualDisks  { @('C:\v\SecureVault.vhdx') }
        Mock Invoke-PnDetachDisk { throw 'in use' }
        { Invoke-PnNow -ArgList @() } | Should -Not -Throw
        Should -Invoke Invoke-PnClearClipboard -Times 1 -Exactly
        Should -Invoke Invoke-PnLockScreen -Times 1 -Exactly
    }

    It 'a failed BitLocker lock does not abort the run (best-effort)' {
        Mock Invoke-PnLockBitLocker { throw 'access denied' }
        # Must not throw outward; clipboard+screen still run.
        { Invoke-PnNow -ArgList @() } | Should -Not -Throw
        Should -Invoke Invoke-PnClearClipboard -Times 1 -Exactly
        Should -Invoke Invoke-PnLockScreen -Times 1 -Exactly
    }

    It 'reports an accepted lock REQUEST on success, not a locked screen' {
        # LockWorkStation returns when the request is taken; Windows draws the screen a moment
        # later and never says when. The verb has to match what was actually observed (s45).
        $out = Invoke-PnNow -ArgList @()
        ($out -join "`n") | Should -Match 'accepted by Windows'
    }

    It 'does NOT claim a locked screen when the lock fails — and warns instead' {
        # Mirror of the bash regression: LockWorkStation failed → don't lie "locked", warn loudly.
        # The warning is mocked so the honest text itself is checked, with the lock_fail key.
        Mock Invoke-PnLockScreen { $false }
        Mock Write-PnWarn { }
        $out = Invoke-PnNow -ArgList @()
        ($out -join "`n") | Should -Not -Match 'accepted by Windows'
        Should -Invoke Write-PnWarn -Times 1 -Exactly -ParameterFilter { $Msg -match 'could NOT lock' }
    }
}

# --- P0-2: without administrator rights Lock-BitLocker cannot run and Get-BitLockerVolume
# throws — which the enumeration turns into an empty list. So `panic now` printed
# "locked/dismounted 0 encrypted volume(s)" over a vault standing wide open. ---
Describe 'panic without administrator rights says so (P0-2)' {

    BeforeAll {
        # Warnings are lines of the report and travel with it on stdout (D6): the whole
        # report is one string here.
        function global:Get-PnReport {
            param([scriptblock]$Body)
            return ((& $Body) -join "`n")
        }
    }

    BeforeEach {
        $script:PN_LOCALE = 'en'
        Mock Get-PnBitLockerUnlocked { @() }      # what an unelevated enumeration really returns
        Mock Get-PnVirtualDisks      { @() }
        Mock Get-PnVeraCryptMounted  { @() }
        Mock Invoke-PnClearClipboard { }
        Mock Invoke-PnClearClipboardHistory { $true }
        Mock Invoke-PnLockScreen     { $true }
        Mock Test-PnClipboardNonEmpty { $false }
        Mock Test-PnBitLockerOn       { $false }
        Mock Get-PnRunningCloudDaemons { @() }
        Mock Get-PnNotepadTabStateCount { 0 }
    }

    It 'warns that an open vault stays open, instead of reporting a silent zero' {
        Mock Test-PnElevated { $false }
        $err = Get-PnReport { Invoke-PnNow -ArgList @() }
        $err | Should -Match 'administrator'
        $err | Should -Match 'stays OPEN'
    }

    It 'still clears the clipboard and locks the screen — it does what it can' {
        Mock Test-PnElevated { $false }
        Get-PnReport { Invoke-PnNow -ArgList @() } | Out-Null
        Should -Invoke Invoke-PnClearClipboard -Times 1 -Exactly
        Should -Invoke Invoke-PnLockScreen -Times 1 -Exactly
    }

    It 'stays quiet about rights when the console has them' {
        Mock Test-PnElevated { $true }
        $err = Get-PnReport { Invoke-PnNow -ArgList @() }
        $err | Should -Not -Match 'stays OPEN'
    }

    It 'status answers whether locking would work at all' {
        Mock Test-PnElevated { $false }
        $err = Get-PnReport { Invoke-PnStatus }
        $err | Should -Match 'administrator: NO'
    }
}

# --- P1-1: Set-Clipboard replaces the current slot only. Every earlier copy of the secret sits
# in the Win+V history, and Cloud Clipboard may have pushed it to the account. "cleared the
# clipboard" was true and misleading at the same time. ---
Describe 'panic clears the clipboard HISTORY, not just the slot (P1-1)' {

    BeforeEach {
        $script:PN_LOCALE = 'en'
        Mock Get-PnBitLockerUnlocked { @() }
        Mock Get-PnVirtualDisks      { @() }
        Mock Get-PnVeraCryptMounted  { @() }
        Mock Invoke-PnClearClipboard { }
        Mock Invoke-PnLockScreen     { $true }
        Mock Test-PnElevated         { $true }
        Mock Invoke-PnKillCloudDaemons { }
        Mock Invoke-PnClearRecentItems { }
        Mock Invoke-PnClearJumpLists { }
        Mock Get-PnNotepadTabStateCount { 0 }
    }

    It 'clears the history on a plain `now`, not only under --hard' {
        Mock Invoke-PnClearClipboardHistory { $true }
        Invoke-PnNow -ArgList @() | Out-Null
        Should -Invoke Invoke-PnClearClipboardHistory -Times 1 -Exactly
    }

    It 'names what the API does not cover (pinned items, what already synced)' {
        Mock Invoke-PnClearClipboardHistory { $true }
        $out = (Invoke-PnNow -ArgList @()) -join "`n"
        $out | Should -Match 'clipboard history cleared'
        $out | Should -Match 'pinned'
        $out | Should -Match 'Cloud Clipboard'
    }

    It 'warns loudly when the history could NOT be cleared, instead of implying it was' {
        Mock Invoke-PnClearClipboardHistory { $false }
        Mock Write-PnWarn { }
        Invoke-PnNow -ArgList @() | Out-Null
        Should -Invoke Write-PnWarn -Times 1 -Exactly -ParameterFilter { $Msg -match 'could NOT clear the clipboard history' }
    }

    It '--hard also clears jump lists (trace metadata, not content)' {
        Mock Invoke-PnClearClipboardHistory { $true }
        Invoke-PnNow -ArgList @('--hard') | Out-Null
        Should -Invoke Invoke-PnClearJumpLists -Times 1 -Exactly
    }

    It 'leaves jump lists alone without --hard' {
        Mock Invoke-PnClearClipboardHistory { $true }
        Invoke-PnNow -ArgList @() | Out-Null
        Should -Invoke Invoke-PnClearJumpLists -Times 0 -Exactly
    }
}

# panic hides and locks; it does not destroy. Notepad's unsaved tabs are the user's own notes
# sitting on disk — a real leak, but deleting them would be destroying data, which is
# securetrash's job and never panic's. So: reported, never touched.
Describe 'panic reports Notepad tabs on disk and refuses to delete them (P1-1)' {

    BeforeAll {
        function global:Get-PnReport {
            param([scriptblock]$Body)
            return ((& $Body) -join "`n")
        }
    }

    BeforeEach {
        $script:PN_LOCALE = 'en'
        Mock Get-PnBitLockerUnlocked  { @() }
        Mock Get-PnVirtualDisks       { @() }
        Mock Get-PnVeraCryptMounted   { @() }
        Mock Test-PnClipboardNonEmpty { $false }
        Mock Test-PnBitLockerOn       { $true }
        Mock Get-PnRunningCloudDaemons { @() }
        Mock Test-PnElevated          { $true }
    }

    It 'names the count and says panic will not delete them' {
        Mock Get-PnNotepadTabStateCount { 3 }
        $err = Get-PnReport { Invoke-PnStatus }
        $err | Should -Match 'TabState'
        $err | Should -Match 'does NOT delete'
    }

    It 'stays silent when there are none' {
        Mock Get-PnNotepadTabStateCount { 0 }
        $err = Get-PnReport { Invoke-PnStatus }
        $err | Should -Not -Match 'TabState'
    }
}

Describe 'panic status — read-only preflight' {
    BeforeEach { Mock Get-PnNotepadTabStateCount { 0 } }

    It 'lists unlocked volumes and a non-empty clipboard' {
        Mock Get-PnBitLockerUnlocked  { @('D:') }
        Mock Get-PnVeraCryptMounted   { @('F:') }
        Mock Test-PnClipboardNonEmpty { $true }
        Mock Test-PnBitLockerOn       { $true }
        Mock Get-PnRunningCloudDaemons { @('OneDrive') }
        Mock Get-PnVirtualDisks       { @('C:\v\SecureVault.vhdx') }
        $out = (Invoke-PnStatus) -join "`n"
        $out | Should -Match '2'           # volume counter
        $out | Should -Match 'D:'
        $out | Should -Match 'F:'
        $out | Should -Match 'OneDrive'
        $out | Should -Match 'SecureVault\.vhdx'
    }

    It 'makes no changes (never calls a mutating primitive)' {
        Mock Get-PnBitLockerUnlocked  { @() }
        Mock Get-PnVirtualDisks       { @() }
        Mock Get-PnVeraCryptMounted   { @() }
        Mock Test-PnClipboardNonEmpty { $false }
        Mock Test-PnBitLockerOn       { $false }
        Mock Get-PnRunningCloudDaemons { @() }
        Mock Get-PnVirtualDisks         { @('C:\v\SecureVault.vhdx') }
        Mock Invoke-PnLockBitLocker     { }
        Mock Invoke-PnDismountVeraCrypt { }
        Mock Invoke-PnDetachDisk        { }
        Mock Invoke-PnClearClipboard    { $true }
        Mock Invoke-PnLockScreen        { }
        Invoke-PnStatus | Out-Null
        Should -Invoke Invoke-PnLockBitLocker -Times 0 -Exactly
        Should -Invoke Invoke-PnDetachDisk -Times 0 -Exactly
        Should -Invoke Invoke-PnDismountVeraCrypt -Times 0 -Exactly
        Should -Invoke Invoke-PnClearClipboard -Times 0 -Exactly
        Should -Invoke Invoke-PnLockScreen -Times 0 -Exactly
    }
}

Describe 'i18n' {
    It 'returns English status header by default' {
        $script:PN_LOCALE = 'en'
        (T 'status_header') | Should -Match 'read-only preflight'
    }
    It 'returns Russian status header under ru locale' {
        $script:PN_LOCALE = 'ru'
        (T 'status_header') | Should -Match 'только чтение'
    }
    It 'returns Ukrainian strings and usage under uk locale (ST_LANG=uk-UA)' {
        $prev = $env:ST_LANG
        try {
            $env:ST_LANG = 'uk-UA'
            $script:PN_LOCALE = Get-PnLocale
            $script:PN_LOCALE | Should -Be 'uk'
            (T 'unknown_cmd' 'X') | Should -Match 'Невідома команда: X'
            Get-PnUsage | Should -Match 'Сховати й заблокувати'
        } finally {
            if ($null -eq $prev) { Remove-Item Env:\ST_LANG -ErrorAction SilentlyContinue } else { $env:ST_LANG = $prev }
            $script:PN_LOCALE = 'en'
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
    It 'falls back to the key for an unknown id' {
        (T 'no_such_key') | Should -Be 'no_such_key'
    }
}

Describe 'CLI surface (child pwsh)' {
    It 'prints the version' {
        # Version-agnostic: don't hardcode the number so a version bump doesn't break the test.
        $out = & pwsh -NoProfile -File $script:ScriptPath version
        ($out -join "`n") | Should -Match 'panic \d+\.\d+\.\d+'
    }
    It 'exits non-zero on an unknown command' {
        & pwsh -NoProfile -File $script:ScriptPath bogus *> $null
        $LASTEXITCODE | Should -Not -Be 0
    }
    It 'names the missing hotkey instead of calling it an unknown command' {
        # The README documents `panic hotkey`, but the Windows port doesn't ship it. "Unknown command"
        # here reads like a broken install; the user should get the reason and a working
        # workaround using the OS itself.
        $err = (& pwsh -NoProfile -File $script:ScriptPath hotkey 2>&1 | Out-String)
        $LASTEXITCODE | Should -Not -Be 0
        $err | Should -Not -Match 'Unknown command'
        $err | Should -Match 'macOS-only'
        $err | Should -Match 'Ctrl\+Alt\+P'
    }
    It 'exits non-zero with no command (prints usage)' {
        & pwsh -NoProfile -File $script:ScriptPath *> $null
        $LASTEXITCODE | Should -Not -Be 0
    }
}

# --- s45: the stopwatch inside `now` starts after pwsh started, after the script was parsed and
# after any UAC prompt - our own tail of the path, and the flattering half of it. Two more
# numbers are reported: this process's startup, and the delta to the moment the person actually
# pressed the key, handed over by the caller (audit 2026-09-07, §16.4). ---
Describe 'panic now — honest timing (s45)' {
    BeforeEach {
        $script:PnLines = @()
        Mock Get-PnBitLockerUnlocked { @() }
        Mock Get-PnVirtualDisks      { @() }
        Mock Get-PnVeraCryptMounted  { @() }
        Mock Invoke-PnClearClipboard { }
        Mock Invoke-PnClearClipboardHistory { $true }
        Mock Invoke-PnLockScreen { $true }
        Mock Test-PnElevated { $true }
        Mock Write-PnInfo { $script:PnLines += $Msg }
        Mock Write-PnWarn { $script:PnLines += $Msg }
        $script:PN_LOCALE = 'en'
        Remove-Item Env:\PANIC_TRIGGER_MS -ErrorAction SilentlyContinue
    }
    AfterEach { Remove-Item Env:\PANIC_TRIGGER_MS -ErrorAction SilentlyContinue }

    It 'reports the delta to a --trigger-ms handed over by the caller' {
        $ms = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - 2000
        Invoke-PnNow -ArgList @('--trigger-ms', "$ms") | Out-Null
        ($script:PnLines -join ' ') | Should -Match 'from the trigger'
    }

    # s46: 6.44 s from the trigger, 1.53 s of it inside the run - and no line saying where the
    # other five went. The acceptance ceiling is about our latency, so the wait that happened
    # before this process existed (UAC and the click on it) gets named separately.
    It 'names the wait that happened before this process existed' {
        Mock Get-PnSecondsSinceProcessStart { 0.30 }
        $ms = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - 2000
        Invoke-PnNow -ArgList @('--trigger-ms', "$ms") | Out-Null
        ($script:PnLines -join ' ') | Should -Match 'BEFORE this process existed'
    }

    It 'drops that line when the arithmetic goes negative instead of printing a nonsense wait' {
        Mock Get-PnSecondsSinceProcessStart { 99.0 }
        $ms = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - 2000
        Invoke-PnNow -ArgList @('--trigger-ms', "$ms") | Out-Null
        ($script:PnLines -join ' ') | Should -Not -Match 'BEFORE this process existed'
    }

    It 'says nothing about it when nobody handed over a trigger' {
        Invoke-PnNow -ArgList @() | Out-Null
        ($script:PnLines -join ' ') | Should -Not -Match 'BEFORE this process existed'
    }

    It 'takes the same moment from PANIC_TRIGGER_MS when no flag was passed' {
        $env:PANIC_TRIGGER_MS = [string]([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - 1500)
        Invoke-PnNow -ArgList @() | Out-Null
        ($script:PnLines -join ' ') | Should -Match 'from the trigger'
    }

    It 'prints no trigger line at all when nobody passed one - a missing number beats an invented one' {
        Invoke-PnNow -ArgList @() | Out-Null
        ($script:PnLines -join ' ') | Should -Not -Match 'from the trigger'
    }

    It 'drops a trigger from a jumped clock instead of printing nonsense' {
        $ms = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + 600000
        Invoke-PnNow -ArgList @('--trigger-ms', "$ms") | Out-Null
        ($script:PnLines -join ' ') | Should -Not -Match 'from the trigger'
    }

    It 'drops a non-numeric trigger' {
        Invoke-PnNow -ArgList @('--trigger-ms', 'soon') | Out-Null
        ($script:PnLines -join ' ') | Should -Not -Match 'from the trigger'
    }

    It 'always reports how long this process took to reach the first action' {
        Invoke-PnNow -ArgList @() | Out-Null
        ($script:PnLines -join ' ') | Should -Match 'process start to first action'
    }

    It 'claims a lock REQUEST, not a locked screen - LockWorkStation returns before the screen is drawn' {
        Invoke-PnNow -ArgList @() | Out-Null
        ($script:PnLines -join ' ') | Should -Match 'accepted by Windows'
        ($script:PnLines -join ' ') | Should -Match 'not a measurement'
    }

    It 'still honours --hard when a trigger flag sits in the same argument list' {
        Mock Invoke-PnKillCloudDaemons { }
        Mock Invoke-PnClearRecentItems { }
        Mock Invoke-PnClearJumpLists { }
        $ms = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        Invoke-PnNow -ArgList @('--trigger-ms', "$ms", '--hard') | Out-Null
        Should -Invoke Invoke-PnKillCloudDaemons -Times 1 -Exactly
    }
}

# --- s46 (live Windows run): an unelevated `panic now` spent 5.29 s "closing" zero volumes.
# Get-BitLockerVolume reaches the BitLocker WMI namespace, which takes ~5.2 s on a cold session
# before refusing without rights - five seconds of a kill-switch buying an answer we already
# have, and the run came to 8.84 s against an acceptance ceiling of 5 s. ---
Describe 'unelevated enumeration does not pay the BitLocker WMI toll (s46)' {

    BeforeAll {
        # The cmdlet ships with Windows' BitLocker module only; on a run without it a stub
        # gives Mock something to attach to (same trick as the securetrash suite).
        if (-not (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue)) {
            function script:Get-BitLockerVolume { [CmdletBinding()] param($MountPoint) }
        }
    }

    It 'returns nothing without asking BitLocker at all' {
        Mock Test-PnElevated { $false }
        Mock Get-BitLockerVolume { throw 'Access denied' }
        @(Get-PnBitLockerUnlocked).Count | Should -Be 0
        Should -Invoke Get-BitLockerVolume -Times 0 -Exactly
    }

    It 'still asks when the console has the rights to act on the answer' {
        Mock Test-PnElevated { $true }
        Mock Get-BitLockerVolume { @() }
        Get-PnBitLockerUnlocked | Out-Null
        Should -Invoke Get-BitLockerVolume -Times 1 -Exactly
    }
}

Describe 'attached disk images are found the same way (D3, s46)' {

    BeforeAll {
        if (-not (Get-Command Get-Disk -ErrorAction SilentlyContinue)) {
            function script:Get-Disk { [CmdletBinding()] param() }
        }
    }

    It 'returns nothing without rights and never asks the Storage stack' {
        Mock Test-PnElevated { $false }
        Mock Get-Disk { throw 'Access denied' }
        @(Get-PnVirtualDisks).Count | Should -Be 0
        Should -Invoke Get-Disk -Times 0 -Exactly
    }

    It 'returns the container paths of file-backed disks only, with rights' {
        Mock Test-PnElevated { $true }
        Mock Get-Disk {
            [pscustomobject]@{ BusType = 'NVMe';                Location = 'PCI bus 1' }
            [pscustomobject]@{ BusType = 'File Backed Virtual'; Location = 'C:\v\SecureVault.vhdx' }
        }
        @(Get-PnVirtualDisks) | Should -Be @('C:\v\SecureVault.vhdx')
    }
}
