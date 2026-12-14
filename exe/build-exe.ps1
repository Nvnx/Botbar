<#
.SYNOPSIS
    Builds BotBar's downloads into dist:
      dist\BotBar-Setup.exe     installs BotBar for this account, with a Start Menu entry
                              and an uninstaller (made with Inno Setup 6 from installer.iss)
      dist\BotBar-Portable.exe  keeps everything in a BotBar-data folder next to itself
    and dist\BotBar.exe, the launcher the setup installs. The exes use the C# compiler
    built into Windows (.NET Framework 4); the setup needs Inno Setup 6
    (winget install JRSoftware.InnoSetup). Rebuild whenever BotBar.ps1, BotBar.vbs or
    CodexHook.ps1 changes.

    Releases are built by .github\workflows\release.yml when a v<version> tag is
    pushed (see Releasing in the README); it runs this script after the tests pass.
    Run it yourself to try a build locally. A release needs BotBar-Setup.exe and
    BotBar-Portable.exe attached under those same names: that is what BotBar's
    update checker looks for.

.EXAMPLE
    .\exe\build-exe.ps1
#>
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$csc  = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path $csc)) { throw "C# compiler not found at $csc" }

$dist = Join-Path $root "dist"
New-Item -ItemType Directory -Force $dist | Out-Null

# The exes carry the same version as the script, so the update checker and Explorer agree.
$match = Select-String -Path "$root\BotBar.ps1" -Pattern "^\`$version\s*=\s*'(\d+(\.\d+){1,3})'" | Select-Object -First 1
if (-not $match) { throw "No `$version line found in BotBar.ps1" }
$version = $match.Matches[0].Groups[1].Value
$info = Join-Path ([IO.Path]::GetTempPath()) "BotBar.AssemblyVersion.cs"
Set-Content $info -Encoding UTF8 -Value @(
    'using System.Reflection;'
    "[assembly: AssemblyVersion(`"$version`")]"
    "[assembly: AssemblyFileVersion(`"$version`")]"
    "[assembly: AssemblyInformationalVersion(`"$version`")]"
)

foreach ($build in @{ Name = 'BotBar.exe'; Define = $null }, @{ Name = 'BotBar-Portable.exe'; Define = 'PORTABLE' }) {
    $out = Join-Path $dist $build.Name
    $options = @('/nologo', '/target:winexe', '/optimize+', '/platform:anycpu')
    if ($build.Define) { $options += "/define:$($build.Define)" }
    & $csc @options `
        "/out:$out" `
        "/win32icon:$PSScriptRoot\BotBar.ico" `
        /reference:System.Windows.Forms.dll `
        "/resource:$root\BotBar.ps1,BotBar.ps1" `
        "/resource:$root\BotBar.vbs,BotBar.vbs" `
        "/resource:$root\CodexHook.ps1,CodexHook.ps1" `
        "$PSScriptRoot\Launcher.cs" $info
    if ($LASTEXITCODE -ne 0) { Remove-Item $info; throw "csc failed building $($build.Name)" }
    Write-Host "Built $out (version $version)"
}
Remove-Item $info

# The setup, from installer.iss, carrying the launcher just built
$iscc = @("$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
          "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
          "$env:ProgramFiles\Inno Setup 6\ISCC.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw "Inno Setup 6 is needed for BotBar-Setup.exe: winget install JRSoftware.InnoSetup" }
& $iscc /Q "/DAppVersion=$version" "$root\installer.iss"
if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed" }
Write-Host "Built $dist\BotBar-Setup.exe (version $version)"
