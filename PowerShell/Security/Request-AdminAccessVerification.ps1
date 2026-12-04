################################################
# Author: Luis Ramirez                         #
# Created: 5-27-2021                           #
# Updated: 12-4-2026                           #
################################################
<#
.SYNOPSIS
    User self-service request for temporary local admin rights, verified by the Service Desk.

.DESCRIPTION
    Shows the user a random code and the computer name. The Service Desk enters both in
    Grant-AdminAccessCode.ps1 and reads back a response code. A correct response adds the
    logged-on user to the local Administrators group; a SYSTEM scheduled task removes them
    at expiry and again at every startup until the grant has been revoked.

        response = first 8 digits of HMAC-SHA256(device_key, "<code>|<UTC yyyymmdd>")

    device_key is unique to this computer and is deployed by MDM to
    C:\ProgramData\TempAdmin\device.key (ACL: SYSTEM and Administrators only).
    The script never displays or logs the expected response.

.PARAMETER ServiceDeskContact
    How to reach the Service Desk (shown to the user).

.PARAMETER AccessTimeoutMinutes
    Minutes before access is removed (default: 15).

.EXAMPLE
    .\Request-AdminAccessVerification.ps1 -ServiceDeskContact "x5555"

.NOTES
    Author: Luis Ramirez
    Must run elevated in the user's session (e.g. from a self-service portal that
    launches it with admin rights) - adding group members requires administrator rights.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ServiceDeskContact,

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 240)]
    [int]$AccessTimeoutMinutes = 15
)

$stateDir = "$env:ProgramData\TempAdmin"
$keyFile = Join-Path $stateDir "device.key"
$logFile = Join-Path $stateDir "tempAdmin.log"
$maxAttempts = 3

function Write-AuditLog { param([string]$Message)
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message" | Add-Content -Path $logFile
}

function Get-HmacHex {
    param([string]$Key, [string]$Message)
    $hmac = [System.Security.Cryptography.HMACSHA256]::new([System.Text.Encoding]::UTF8.GetBytes($Key))
    try { -join ($hmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Message)) | ForEach-Object { $_.ToString('x2') }) }
    finally { $hmac.Dispose() }
}

function Get-ExpectedResponse {
    param([string]$DeviceKey, [string]$Code, [datetime]$UtcDate)
    $h = Get-HmacHex -Key $DeviceKey -Message ("{0}|{1}" -f $Code, $UtcDate.ToString('yyyyMMdd'))
    ([Convert]::ToInt64($h.Substring(0, 12), 16) % 100000000).ToString('00000000')
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName Microsoft.VisualBasic

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    [System.Windows.MessageBox]::Show("This tool must be launched with administrator rights (e.g. from the self-service portal).", 'Admin Access', 'OK', 'Error') | Out-Null
    exit 1
}

if (-not (Test-Path $keyFile)) {
    [System.Windows.MessageBox]::Show("Temporary admin access is not configured on this computer. Please contact $ServiceDeskContact.", 'Admin Access', 'OK', 'Error') | Out-Null
    exit 1
}
$deviceKey = (Get-Content -Path $keyFile -Raw).Trim()

# The interactive user (this process may be running under a different admin account)
$targetUser = (Get-CimInstance -ClassName Win32_ComputerSystem).UserName
if (-not $targetUser) {
    Write-Error "No interactive user is logged on"
    exit 1
}

$computer = $env:COMPUTERNAME.ToLowerInvariant()
# Cryptographic RNG (GetInt32 is .NET Core only, so use GetBytes for Windows PowerShell 5.1)
$rngBytes = New-Object byte[] 4
$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
$rng.GetBytes($rngBytes)
$rng.Dispose()
$code = (100000 + ([BitConverter]::ToUInt32($rngBytes, 0) % 900000)).ToString()
Write-AuditLog "Request from $targetUser - code $code"

$prompt = "Verification is required.`n`nContact the Service Desk ($ServiceDeskContact) and give them:`n`n    Computer: $computer`n    Code: $code`n`nClick OK when you have a response code."
if ([System.Windows.MessageBox]::Show($prompt, 'Admin Access Verification', 'OKCancel', 'Information') -ne 'OK') {
    Write-AuditLog "Request cancelled by $targetUser"
    exit 0
}

$valid = @(
    Get-ExpectedResponse -DeviceKey $deviceKey -Code $code -UtcDate ([datetime]::UtcNow)
    Get-ExpectedResponse -DeviceKey $deviceKey -Code $code -UtcDate ([datetime]::UtcNow.AddDays(-1))
)

$granted = $false
for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
    $entered = [Microsoft.VisualBasic.Interaction]::InputBox("Enter the response code from the Service Desk (attempt $attempt of $maxAttempts):", 'Admin Access Verification', '') -replace '\D', ''
    if (-not $entered) { break }
    if ($valid -contains $entered) { $granted = $true; break }
    Write-AuditLog "Wrong response from $targetUser (attempt $attempt)"
}

if (-not $granted) {
    [System.Windows.MessageBox]::Show("The response code was not accepted. Please run the request again.", 'Admin Access Verification', 'OK', 'Error') | Out-Null
    exit 1
}

# ---- Schedule revocation BEFORE granting so it cannot be skipped ----
$expiry = (Get-Date).AddMinutes($AccessTimeoutMinutes)
@{ User = $targetUser; Expiry = $expiry.ToString('o') } | ConvertTo-Json | Set-Content -Path (Join-Path $stateDir 'active.json')

$revokeScript = Join-Path $stateDir 'Revoke-TempAdmin.ps1'
@'
$state = Join-Path $env:ProgramData 'TempAdmin\active.json'
if (-not (Test-Path $state)) { Unregister-ScheduledTask -TaskName 'TempAdmin-Revoke' -Confirm:$false -ErrorAction SilentlyContinue; return }
$s = Get-Content $state -Raw | ConvertFrom-Json
if ([datetime]::Parse($s.Expiry, $null, [System.Globalization.DateTimeStyles]::RoundtripKind) -le (Get-Date)) {
    Remove-LocalGroupMember -SID 'S-1-5-32-544' -Member $s.User -ErrorAction SilentlyContinue
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') Revoked admin from $($s.User)" | Add-Content (Join-Path $env:ProgramData 'TempAdmin\tempAdmin.log')
    Remove-Item $state -Force
    Unregister-ScheduledTask -TaskName 'TempAdmin-Revoke' -Confirm:$false -ErrorAction SilentlyContinue
}
'@ | Set-Content -Path $revokeScript -Encoding UTF8

$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$revokeScript`""
$triggers = @(
    (New-ScheduledTaskTrigger -Once -At $expiry -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Days 1)),
    (New-ScheduledTaskTrigger -AtStartup)
)
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName 'TempAdmin-Revoke' -Action $action -Trigger $triggers -Principal $principal -Force | Out-Null

# S-1-5-32-544 = BUILTIN\Administrators (works on non-English Windows)
Add-LocalGroupMember -SID 'S-1-5-32-544' -Member $targetUser -ErrorAction Stop
Write-AuditLog "Admin granted to $targetUser until $($expiry.ToString('yyyy-MM-dd HH:mm:ss'))"

[System.Windows.MessageBox]::Show("Administrator access granted for $AccessTimeoutMinutes minutes.`n`nSign out and back in (or use 'Run as administrator') for it to take effect. All administrative activity is logged.", 'Admin Access Verification', 'OK', 'Warning') | Out-Null
