################################################
# Author: Luis Ramirez                         #
# Updated 12-4-2026                            #
#                                              #
# Modified from Workplace Join By Kyle Pearson #
################################################
<#
.SYNOPSIS
    Pins Windows to its current feature release (blocks OS upgrades) while still
    allowing monthly security and quality updates.

.DESCRIPTION
    Earlier versions of this script set NoAutoUpdate=1, which disables ALL automatic
    updates (including security patches) - and wrote it to the wrong key, so it had no
    effect anyway. GWX (the Windows 7/8 "Get Windows 10" prompt) is obsolete.

    This version uses the supported Windows Update for Business policy:
        HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate
            TargetReleaseVersion     (DWORD)  = 1
            ProductVersion           (String) = "Windows 10" | "Windows 11"
            TargetReleaseVersionInfo (String) = e.g. "24H2"
    Prefer configuring this through Group Policy / Intune where available.

.PARAMETER ProductVersion
    "Windows 10" or "Windows 11". Defaults to the running OS.

.PARAMETER TargetRelease
    Feature release to stay on (e.g. "24H2"). Defaults to the running release.

.EXAMPLE
    & '.\Disable OS Upgrade.ps1'
    Pin this machine to the Windows version and release it is running now.

.EXAMPLE
    & '.\Disable OS Upgrade.ps1' -ProductVersion "Windows 11" -TargetRelease "24H2"

.NOTES
    Author: Luis Ramirez
    Must run elevated.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet("Windows 10", "Windows 11")]
    [string]$ProductVersion,

    [ValidatePattern('^\d{2}H\d$')]
    [string]$TargetRelease
)

$ntKey = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
if (-not $ProductVersion) {
    $ProductVersion = if ([int]$ntKey.CurrentBuild -ge 22000) { "Windows 11" } else { "Windows 10" }
}
if (-not $TargetRelease) {
    $TargetRelease = $ntKey.DisplayVersion
}
if (-not $TargetRelease) {
    Write-Error "Could not determine the current feature release; pass -TargetRelease (e.g. 24H2)."
    exit 1
}

$key = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'

if ($PSCmdlet.ShouldProcess($key, "Pin to $ProductVersion $TargetRelease")) {
    if (-not (Test-Path $key)) {
        New-Item -Path $key -Force | Out-Null
    }
    New-ItemProperty -Path $key -Name TargetReleaseVersion -PropertyType DWord -Value 1 -Force | Out-Null
    New-ItemProperty -Path $key -Name ProductVersion -PropertyType String -Value $ProductVersion -Force | Out-Null
    New-ItemProperty -Path $key -Name TargetReleaseVersionInfo -PropertyType String -Value $TargetRelease -Force | Out-Null

    # Clean up the value earlier versions of this script wrote (it never belonged here)
    Remove-ItemProperty -Path $key -Name NoAutoUpdate -ErrorAction SilentlyContinue

    Write-Host "Feature upgrades blocked: pinned to $ProductVersion $TargetRelease (security updates still apply)" -ForegroundColor Green
}
