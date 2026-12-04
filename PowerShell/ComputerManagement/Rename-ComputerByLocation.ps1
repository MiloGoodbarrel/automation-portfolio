################################################
# Author: Luis Ramirez                         #
# Created: 5-27-2021                           #
# Updated: 12-4-2026                           #
################################################
<#
.SYNOPSIS
    Renames a computer from a naming template built from location, hardware type and serial.

.DESCRIPTION
    Builds a name such as "NYCLT4F2K9" from:
      {Location}   - location code from the subnet map (longest/most specific match wins)
      {HW}         - hardware code from -HardwareMap model patterns, then chassis type
                     (laptop vs desktop), then -DefaultHardware
      {Serial5}    - last 5 characters of the BIOS serial number
      {SerialFull} - full serial number
      {Model}      - model with spaces removed
    The result is sanitised (letters, digits, hyphen), validated against the 15-character
    NetBIOS limit and checked so it is not purely numeric.

.PARAMETER ConfigFile
    CSV with columns Subnet (CIDR, e.g. 10.20.0.0/16) and LocationCode.

.PARAMETER NamingTemplate
    Name pattern (default "{Location}{HW}{Serial5}").

.PARAMETER HardwareMap
    Ordered hashtable of model wildcard -> code. First match wins.

.PARAMETER Domain
    Prompt for domain credentials (needed to rename domain-joined computers in AD).

.PARAMETER Force
    Skip the interactive confirmation (for unattended deployment).

.PARAMETER Restart
    Restart automatically after a successful rename.

.EXAMPLE
    .\Rename-ComputerByLocation.ps1 -ConfigFile .\subnets.csv -WhatIf

.EXAMPLE
    .\Rename-ComputerByLocation.ps1 -NamingTemplate "{HW}-{Serial5}" -Force -Restart

.NOTES
    Author: Luis Ramirez
    Must run elevated.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $false)]
    [string]$ConfigFile,

    [Parameter(Mandatory = $false)]
    [string]$NamingTemplate = "{Location}{HW}{Serial5}",

    [Parameter(Mandatory = $false)]
    [System.Collections.IDictionary]$HardwareMap,

    [Parameter(Mandatory = $false)]
    [string]$DefaultLocation = "SITE",

    [Parameter(Mandatory = $false)]
    [string]$DefaultHardware = "PC",

    [Parameter(Mandatory = $false)]
    [string]$Domain,

    [Parameter(Mandatory = $false)]
    [Alias("DryRun")]
    [switch]$Preview,

    [Parameter(Mandatory = $false)]
    [switch]$Force,

    [Parameter(Mandatory = $false)]
    [switch]$Restart
)

function Test-IPInSubnet {
    param([string]$IPAddress, [string]$Subnet)

    $parts = $Subnet.Split('/')
    $prefix = [int]$parts[1]
    $ipBytes = ([System.Net.IPAddress]::Parse($IPAddress)).GetAddressBytes()
    $netBytes = ([System.Net.IPAddress]::Parse($parts[0])).GetAddressBytes()

    for ($i = 0; $i -lt 4; $i++) {
        $bits = [math]::Max(0, [math]::Min(8, $prefix - 8 * $i))
        $mask = if ($bits -eq 0) { 0 } else { (0xFF -shl (8 - $bits)) -band 0xFF }
        if (($ipBytes[$i] -band $mask) -ne ($netBytes[$i] -band $mask)) { return $false }
    }
    return $true
}

#region Gather system information

Write-Host "`n========== Computer Rename Utility ==========" -ForegroundColor Cyan

$currentName = $env:COMPUTERNAME
$computerSystem = Get-CimInstance -ClassName Win32_ComputerSystem
$model = "$($computerSystem.Model)".Trim()
$serialFull = ("$((Get-CimInstance -ClassName Win32_BIOS).SerialNumber)".Trim()) -replace '[^A-Za-z0-9]', ''
$serialLast5 = if ($serialFull.Length -gt 5) { $serialFull.Substring($serialFull.Length - 5) } else { $serialFull }

# IPv4 address of the interface that holds the default route
$defaultRoute = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
    Sort-Object RouteMetric | Select-Object -First 1
$IP = if ($defaultRoute) {
    (Get-NetIPAddress -InterfaceIndex $defaultRoute.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Select-Object -First 1).IPAddress
}

Write-Host "Current name: $currentName"
Write-Host "Model:        $model"
Write-Host "Serial:       $serialFull (last 5: $serialLast5)"
Write-Host "IP address:   $(if ($IP) { $IP } else { 'none (no default route)' })"

if (-not $serialFull) {
    Write-Error "No usable BIOS serial number found - cannot build a unique name"
    exit 1
}

#endregion

#region Location from subnet map

$locationCode = $DefaultLocation
if ($ConfigFile) {
    if (-not (Test-Path $ConfigFile)) {
        Write-Error "Config file not found: $ConfigFile"
        exit 1
    }
    $subnets = @(Import-Csv -Path $ConfigFile | Where-Object { $_.Subnet -match '^\d+\.\d+\.\d+\.\d+/\d{1,2}$' -and $_.LocationCode })
    Write-Host "Loaded $($subnets.Count) subnet mapping(s)"

    if ($IP) {
        # Most specific (longest prefix) match wins
        $match = $subnets |
            Where-Object { Test-IPInSubnet -IPAddress $IP -Subnet $_.Subnet } |
            Sort-Object { [int]($_.Subnet.Split('/')[1]) } -Descending |
            Select-Object -First 1
        if ($match) {
            $locationCode = $match.LocationCode
            Write-Host "Location:     $locationCode (subnet $($match.Subnet))" -ForegroundColor Green
        }
        else {
            Write-Warning "IP $IP matched no subnet - using default location '$DefaultLocation'"
        }
    }
}
else {
    Write-Host "Location:     $locationCode (default - no subnet map)" -ForegroundColor Yellow
}

#endregion

#region Hardware type

if (-not $HardwareMap) {
    $HardwareMap = [ordered]@{
        "*Virtual*"     = "VM"
        "*VMware*"      = "VM"
        "*Precision*"   = "WS"
        "*Workstation*" = "WS"
        "*Latitude*"    = "LT"
        "*ThinkPad*"    = "LT"
        "*EliteBook*"   = "LT"
        "*ProBook*"     = "LT"
        "*Surface*"     = "LT"
        "*OptiPlex*"    = "DT"
        "*ThinkCentre*" = "DT"
    }
}

$hardwareCode = $null
foreach ($pattern in $HardwareMap.Keys) {
    if ($model -like $pattern) {
        $hardwareCode = $HardwareMap[$pattern]
        Write-Host "Hardware:     $hardwareCode (model matches '$pattern')" -ForegroundColor Green
        break
    }
}
if (-not $hardwareCode) {
    # SMBIOS chassis types: portable/laptop/notebook/sub-notebook/tablet/convertible/detachable
    $laptopChassis = 8, 9, 10, 14, 30, 31, 32
    $chassis = @((Get-CimInstance -ClassName Win32_SystemEnclosure).ChassisTypes)
    if ($chassis | Where-Object { $laptopChassis -contains $_ }) { $hardwareCode = "LT" }
    elseif ($chassis.Count -gt 0 -and $chassis[0] -notin 1, 2) { $hardwareCode = "DT" }
    else { $hardwareCode = $DefaultHardware }
    Write-Host "Hardware:     $hardwareCode (from chassis type $($chassis -join ','))" -ForegroundColor Yellow
}

#endregion

#region Build and validate name

$newName = $NamingTemplate `
    -replace '\{Location\}', $locationCode `
    -replace '\{HW\}', $hardwareCode `
    -replace '\{Serial5\}', $serialLast5 `
    -replace '\{SerialFull\}', $serialFull `
    -replace '\{Model\}', ($model -replace '\s+', '')
$newName = ($newName -replace '[^A-Za-z0-9-]', '').Trim('-').ToUpperInvariant()

Write-Host "`nTemplate:      $NamingTemplate"
Write-Host "Proposed name: $newName" -ForegroundColor Cyan

if (-not $newName) {
    Write-Error "Template produced an empty name"
    exit 1
}
if ($newName.Length -gt 15) {
    Write-Error "Computer name '$newName' exceeds the 15 character NetBIOS limit ($($newName.Length) chars)"
    exit 1
}
if ($newName -match '^\d+$') {
    Write-Error "Computer name '$newName' cannot be purely numeric"
    exit 1
}
if ($currentName -eq $newName) {
    Write-Host "`nComputer is already named correctly." -ForegroundColor Green
    exit 0
}

#endregion

#region Rename

if ($Preview) {
    Write-Host "`n[PREVIEW] Would rename '$currentName' to '$newName'" -ForegroundColor Yellow
    exit 0
}

if (-not $Force -and -not $WhatIfPreference) {
    Write-Host "`nWARNING: This renames the computer and requires a restart." -ForegroundColor Red
    if ((Read-Host "Continue? (yes/no)") -ne "yes") {
        Write-Host "Operation cancelled" -ForegroundColor Yellow
        exit 0
    }
}

try {
    if ($PSCmdlet.ShouldProcess($currentName, "Rename computer to $newName")) {
        $renameParams = @{ NewName = $newName; Force = $true; ErrorAction = 'Stop' }
        if ($Domain) {
            $renameParams.DomainCredential = Get-Credential -Message "Domain credentials for $Domain"
        }
        Rename-Computer @renameParams
        Write-Host "`nComputer renamed to $newName - restart required." -ForegroundColor Green

        if ($Restart) {
            Write-Host "Restarting in 10 seconds..." -ForegroundColor Yellow
            Start-Sleep -Seconds 10
            Restart-Computer -Force
        }
    }
}
catch {
    Write-Error "Failed to rename computer: $_"
    exit 1
}

#endregion
