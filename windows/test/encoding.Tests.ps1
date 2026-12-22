# Pester 5: every .ps1 with non-ASCII bytes must start with a UTF-8 BOM.
#
# Windows PowerShell 5.1 — the stock Windows shell — reads a BOM-less .ps1 in the system
# ANSI codepage (CP1251 on Russian Windows). Cyrillic in the source turns into
# mojibake, quotes and brackets inside strings break apart, and the script dies with a
# ParserError before the first command even runs. PowerShell 7 reads UTF-8 by default and
# therefore never sees the problem — CI stayed green until a live user ran
# `securetrash check` on their machine and got "Unexpected token 'РїРѕРґ'" instead of a working tool.
#
# Both hosts read the BOM, so a single check covers every file in the repository.

Describe 'ps1 encoding' {
    It 'every .ps1 with non-ASCII bytes starts with a UTF-8 BOM' {
        # Join-Path with three arguments is PS7-only; in Windows PowerShell 5.1 it has
        # exactly two positional parameters, and the third kills the test with a ParameterBindingException.
        $root = Resolve-Path (Join-Path (Join-Path $PSScriptRoot '..') '..')
        $bad = @()
        # foreach, not ForEach-Object: the latter executes in a child scope,
        # and `$bad +=` inside it would be lost along with the test result.
        foreach ($file in (Get-ChildItem -LiteralPath $root -Recurse -Filter '*.ps1' -File)) {
            $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
            $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
            if ($hasBom) { continue }
            foreach ($b in $bytes) {
                if ($b -gt 0x7F) { $bad += $file.FullName; break }
            }
        }
        ($bad -join "`n") | Should -BeExactly ''
    }
}

# A console prints in its OEM codepage, and cp866 - a Ukrainian console - has no "і": the whole
# Ukrainian interface lost that letter to "?" (live Windows run, s76). Each entry script
# switches the console to UTF-8 while it writes to the screen and leaves a redirected stdout
# or stderr alone. A real console cannot be had in CI, so this only keeps the switch from being dropped;
# what it does on screen was checked by eye in a cp866 and a cp437 console.
Describe 'console encoding' {
    It 'every entry script switches an interactive console to UTF-8 and restores it' {
        $root = Resolve-Path (Join-Path (Join-Path $PSScriptRoot '..') '..')
        $bad = @()
        foreach ($rel in 'windows/paranoid.ps1', 'panic/windows/panic.ps1', 'seedsplit/windows/seedsplit.ps1',
                         'vaultwatch/windows/vaultwatch.ps1', 'securetrash/windows/securetrash.ps1',
                         'ghostdraft/windows/ghostdraft.ps1') {
            $text = [System.IO.File]::ReadAllText((Join-Path $root $rel))
            # Everything after the dot-source guard: the switch belongs to the run, not to Pester.
            $at = $text.LastIndexOf('$MyInvocation.InvocationName -ne')
            $tail = if ($at -ge 0) { $text.Substring($at) } else { '' }
            # (?m)^\s+ : the statement itself, not a commented-out copy of it.
            $ok = $tail -match '(?m)^\s+if \(-not \[Console\]::IsOutputRedirected -and -not \[Console\]::IsErrorRedirected\) \{\r?$' -and
                  $tail -match '(?m)^\s+\[Console\]::OutputEncoding = \[System\.Text\.UTF8Encoding\]::new\(\$false\)\r?$' -and
                  $tail -match '(?m)^\s+try \{ Invoke-\w+ -Argv \$args \}\r?\n\s+finally \{ if \(\$enc0\) \{ try \{ \[Console\]::OutputEncoding = \$enc0 \}'
            if (-not $ok) { $bad += $rel }
        }
        ($bad -join "`n") | Should -BeExactly ''
    }
}
