################################################
# Author: Luis Ramirez                         #
# Created: 5-27-2021                           #
# Updated: 12-4-2026                           #
################################################
<#
.SYNOPSIS
    Service Desk tool: produce the response code for a temporary admin access request.

.DESCRIPTION
    Counterpart to Request-AdminAccessVerification.ps1 (Windows) and
    request-temp-admin-access.sh (macOS). The technician enters the computer name and
    the code shown on the user's screen and reads back the response code.

        device_key = HMAC-SHA256(master secret, lowercase(computer name))      (hex)
        response   = first 8 digits of HMAC-SHA256(device_key, "<code>|<UTC yyyymmdd>")

    The previous version used fixed arithmetic ((code*10+25)/4) that anyone could
    reproduce from the public source. Responses now require the master secret, and each
    device only ever holds its own derived key.

.PARAMETER DeviceKeyFor
    Print the device key for this computer name (for deployment by MDM to
    C:\ProgramData\TempAdmin\device.key or /Library/Application Support/TempAdmin/device.key)
    instead of opening the GUI.

.PARAMETER SecretName
    SecretManagement secret holding the master secret (default: TempAdminMaster).
    If SecretManagement or the secret is unavailable you are prompted (hidden input).

.EXAMPLE
    .\Grant-AdminAccessCode.ps1

.EXAMPLE
    .\Grant-AdminAccessCode.ps1 -DeviceKeyFor "LAPTOP-0042"

.NOTES
    Author: Luis Ramirez
    One-time setup (Microsoft.PowerShell.SecretManagement + a vault):
        Set-Secret -Name TempAdminMaster -Secret (Read-Host -AsSecureString)
#>
[CmdletBinding()]
param(
    [string]$DeviceKeyFor,
    [string]$SecretName = "TempAdminMaster",
    [string]$LogPath = "$env:LOCALAPPDATA\TempAdmin\grantAccess.log"
)

function Get-HmacHex {
    param([string]$Key, [string]$Message)
    $hmac = [System.Security.Cryptography.HMACSHA256]::new([System.Text.Encoding]::UTF8.GetBytes($Key))
    try {
        $hash = $hmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Message))
        return -join ($hash | ForEach-Object { $_.ToString('x2') })
    }
    finally { $hmac.Dispose() }
}

function Get-MasterSecret {
    if (Get-Command Get-Secret -ErrorAction SilentlyContinue) {
        try { return Get-Secret -Name $SecretName -AsPlainText -ErrorAction Stop } catch { }
    }
    $secure = Read-Host -Prompt "Master secret" -AsSecureString
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

function Get-ResponseCode {
    param([string]$Master, [string]$ComputerName, [string]$Code, [datetime]$UtcDate)
    $deviceKey = Get-HmacHex -Key $Master -Message $ComputerName.Trim().ToLowerInvariant()
    $h = Get-HmacHex -Key $deviceKey -Message ("{0}|{1}" -f $Code, $UtcDate.ToString('yyyyMMdd'))
    $value = [Convert]::ToInt64($h.Substring(0, 12), 16) % 100000000
    return $value.ToString('00000000')
}

$master = Get-MasterSecret
if ([string]::IsNullOrEmpty($master)) {
    Write-Error "No master secret available"
    exit 1
}

if ($DeviceKeyFor) {
    Get-HmacHex -Key $master -Message $DeviceKeyFor.Trim().ToLowerInvariant()
    exit 0
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName PresentationFramework   # required for [System.Windows.MessageBox]

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Service Desk - Admin Access Response'
$form.Size = New-Object System.Drawing.Size(320, 230)
$form.StartPosition = 'CenterScreen'
$form.Topmost = $true

$labels = @('Computer name (from user''s screen):', 'Verification code:')
$boxes = @()
for ($i = 0; $i -lt 2; $i++) {
    $label = New-Object System.Windows.Forms.Label
    $label.Location = New-Object System.Drawing.Point(10, (15 + $i * 55))
    $label.Size = New-Object System.Drawing.Size(290, 20)
    $label.Text = $labels[$i]
    $form.Controls.Add($label)

    $box = New-Object System.Windows.Forms.TextBox
    $box.Location = New-Object System.Drawing.Point(10, (35 + $i * 55))
    $box.Size = New-Object System.Drawing.Size(280, 20)
    $form.Controls.Add($box)
    $boxes += $box
}

$ok = New-Object System.Windows.Forms.Button
$ok.Location = New-Object System.Drawing.Point(75, 145)
$ok.Size = New-Object System.Drawing.Size(75, 23)
$ok.Text = 'OK'
$ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
$form.AcceptButton = $ok
$form.Controls.Add($ok)

$cancel = New-Object System.Windows.Forms.Button
$cancel.Location = New-Object System.Drawing.Point(160, 145)
$cancel.Size = New-Object System.Drawing.Size(75, 23)
$cancel.Text = 'Cancel'
$cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
$form.CancelButton = $cancel
$form.Controls.Add($cancel)
$form.Add_Shown({ $boxes[0].Select() })

if ($form.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
    Write-Host "Operation cancelled" -ForegroundColor Yellow
    exit 0
}

$computer = $boxes[0].Text.Trim()
$code = ($boxes[1].Text -replace '\D', '')
if (-not $computer -or -not $code) {
    [System.Windows.MessageBox]::Show("Computer name and numeric code are both required.", 'Error', 'OK', 'Error') | Out-Null
    exit 1
}

$response = Get-ResponseCode -Master $master -ComputerName $computer -Code $code -UtcDate ([datetime]::UtcNow)
[System.Windows.MessageBox]::Show("Read this response code to the user:`n`n    $response", 'Admin Access Response', 'OK', 'Information') | Out-Null

$logDir = Split-Path $LogPath
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') - Response issued for $computer (code $code) by $env:USERNAME" | Add-Content -Path $LogPath
