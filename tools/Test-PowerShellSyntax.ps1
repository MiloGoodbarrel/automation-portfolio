<#
.SYNOPSIS
    Parses every .ps1 file in the repository and fails if any has syntax errors.

.DESCRIPTION
    Run under BOTH Windows PowerShell 5.1 (powershell.exe) and PowerShell 7 (pwsh).
    Windows PowerShell 5.1 reads BOM-less files as the system ANSI code page, so a UTF-8
    file containing characters such as a check mark can parse in pwsh but fail in 5.1.
    The script also flags non-ASCII files saved without a UTF-8 BOM for that reason.

.EXAMPLE
    powershell.exe -NoProfile -File tools/Test-PowerShellSyntax.ps1
    pwsh -NoProfile -File tools/Test-PowerShellSyntax.ps1
#>
[CmdletBinding()]
param(
    [string]$Path
)

# $PSScriptRoot is not available in param defaults on Windows PowerShell 5.1
if (-not $Path) { $Path = Split-Path -Parent $PSScriptRoot }
$Path = (Resolve-Path $Path).ProviderPath

$failures = 0
$files = Get-ChildItem -Path $Path -Recurse -Filter *.ps1 -File | Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' }

foreach ($file in $files) {
    $relative = $file.FullName.Substring($Path.Length).TrimStart('\', '/')

    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
    foreach ($e in $errors) {
        Write-Host ("::error file={0},line={1}::{2}" -f $relative, $e.Extent.StartLineNumber, $e.Message)
        $failures++
    }

    $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
    $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    if (-not $hasBom -and ($bytes | Where-Object { $_ -gt 0x7F } | Select-Object -First 1)) {
        Write-Host ("::error file={0}::Non-ASCII content without a UTF-8 BOM (breaks Windows PowerShell 5.1)" -f $relative)
        $failures++
    }
}

Write-Host ("Checked {0} file(s) with PowerShell {1}: {2} problem(s)" -f $files.Count, $PSVersionTable.PSVersion, $failures)
if ($failures -gt 0) { exit 1 }
