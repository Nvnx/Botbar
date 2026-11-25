<#
.SYNOPSIS
    Builds dist\BotBar.exe: one file that unpacks and starts BotBar.
    Uses the C# compiler built into Windows (.NET Framework 4), so nothing
    needs installing. Rebuild whenever BotBar.ps1 or BotBar.vbs changes.

.EXAMPLE
    .\exe\build-exe.ps1
#>
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$csc  = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path $csc)) { throw "C# compiler not found at $csc" }

$dist = Join-Path $root "dist"
New-Item -ItemType Directory -Force $dist | Out-Null
$out = Join-Path $dist "BotBar.exe"

& $csc /nologo /target:winexe /optimize+ /platform:anycpu `
    "/out:$out" `
    "/win32icon:$PSScriptRoot\BotBar.ico" `
    /reference:System.Windows.Forms.dll `
    "/resource:$root\BotBar.ps1,BotBar.ps1" `
    "/resource:$root\BotBar.vbs,BotBar.vbs" `
    "$PSScriptRoot\Launcher.cs"
if ($LASTEXITCODE -ne 0) { throw "csc failed" }
Write-Host "Built $out"
