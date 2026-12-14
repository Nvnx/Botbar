<#
.SYNOPSIS
    Writes the three winget manifest files for one BotBar release, laid out the way the
    winget-pkgs repository expects: <OutDir>\n\Nvnx\BotBar\<version>\. It only writes files;
    submitting them to winget-pkgs is a separate, manual step (see winget\README.md).

.PARAMETER Version
    The release version, without the v (1.2.0).
.PARAMETER Sha256
    The SHA-256 of that release's BotBar-Setup.exe. Or pass -InstallerPath to work it out.
.PARAMETER InstallerPath
    A local copy of that release's BotBar-Setup.exe, to take the SHA-256 from.

.EXAMPLE
    .\winget\New-WingetManifest.ps1 -Version 1.2.0 -InstallerPath dist\BotBar-Setup.exe
#>
param(
    [Parameter(Mandatory)] [ValidatePattern('^\d+(\.\d+){1,3}$')] [string]$Version,
    [ValidatePattern('^[0-9A-Fa-f]{64}$')] [string]$Sha256,
    [string]$InstallerPath,
    [string]$OutDir
)
$ErrorActionPreference = 'Stop'
# Windows PowerShell has no $PSScriptRoot yet while parameter defaults are worked out.
if (-not $OutDir) { $OutDir = Join-Path $PSScriptRoot 'manifests' }
if ($InstallerPath) { $Sha256 = (Get-FileHash $InstallerPath -Algorithm SHA256).Hash }
if (-not $Sha256) { throw 'Pass -Sha256 or -InstallerPath' }

$id = 'Nvnx.BotBar'
$manifestVersion = '1.6.0'
$dir = Join-Path $OutDir "n\Nvnx\BotBar\$Version"
New-Item -ItemType Directory -Force $dir | Out-Null

$files = [ordered]@{
    "$id.yaml" = @"
# yaml-language-server: `$schema=https://aka.ms/winget-manifest.version.$manifestVersion.schema.json
PackageIdentifier: $id
PackageVersion: $Version
DefaultLocale: en-US
ManifestType: version
ManifestVersion: $manifestVersion
"@
    "$id.installer.yaml" = @"
# yaml-language-server: `$schema=https://aka.ms/winget-manifest.installer.$manifestVersion.schema.json
PackageIdentifier: $id
PackageVersion: $Version
Platform:
- Windows.Desktop
MinimumOSVersion: 10.0.17763.0
InstallerType: inno
Scope: user
InstallModes:
- interactive
- silent
UpgradeBehavior: install
# The AppId in installer.iss, as Windows lists it under Apps
ProductCode: '{9001FDD2-EF27-4DB2-8A21-E21E4DD76925}_is1'
Installers:
- Architecture: neutral
  InstallerUrl: https://github.com/Nvnx/Botbar/releases/download/v$Version/BotBar-Setup.exe
  InstallerSha256: $($Sha256.ToUpper())
ManifestType: installer
ManifestVersion: $manifestVersion
"@
    "$id.locale.en-US.yaml" = @"
# yaml-language-server: `$schema=https://aka.ms/winget-manifest.defaultLocale.$manifestVersion.schema.json
PackageIdentifier: $id
PackageVersion: $Version
PackageLocale: en-US
Publisher: Nvnx
PublisherUrl: https://github.com/Nvnx
PublisherSupportUrl: https://github.com/Nvnx/Botbar/issues
PackageName: BotBar
PackageUrl: https://github.com/Nvnx/Botbar
# The repository has no license file, so no rights are granted beyond using it. Change this if you add one.
License: Proprietary
ShortDescription: A small notch at the top of the screen that shows what every Claude Code session is doing.
Description: |-
  BotBar puts every Claude Code session, from the Claude desktop app, the CLI and WSL, in one notch at the
  top of the screen: which ones are working, which finished, and which are waiting on you. It drops down
  with a chime when something changes, and clicking a session jumps to it. It can follow Codex sessions too.
Moniker: botbar
Tags:
- claude
- claude-code
- codex
- notifications
- productivity
ReleaseNotesUrl: https://github.com/Nvnx/Botbar/releases/tag/v$Version
ManifestType: defaultLocale
ManifestVersion: $manifestVersion
"@
}
foreach ($name in $files.Keys) {
    [IO.File]::WriteAllText((Join-Path $dir $name), ($files[$name] -replace "`r`n", "`n") + "`n", (New-Object Text.UTF8Encoding $false))
}
Write-Host "Wrote the winget manifests for BotBar $Version to $dir"
$dir
