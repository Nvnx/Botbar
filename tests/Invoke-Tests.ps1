<#
.SYNOPSIS
    Runs BotBar's tests with Pester and exits with the number of failures (0 = all passed).
    Works with Pester 5 (used by the release workflow) and the Pester 3.4 that ships with Windows.
    Run it in Windows PowerShell, which is what BotBar itself runs in.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1
#>
$ErrorActionPreference = 'Stop'
$pester = Get-Module -ListAvailable Pester | Sort-Object Version -Descending | Select-Object -First 1
if (-not $pester) { throw 'Pester is not installed: Install-Module Pester -Scope CurrentUser' }
Import-Module $pester -Force
Write-Host "Pester $($pester.Version), PowerShell $($PSVersionTable.PSVersion)"

if ($pester.Version.Major -ge 5) {
    $config = New-PesterConfiguration
    $config.Run.Path = $PSScriptRoot
    $config.Run.PassThru = $true
    $config.Output.Verbosity = 'Detailed'
    $result = Invoke-Pester -Configuration $config
    # A test file that can't load, or a failing BeforeAll, fails a container or block, not a test.
    $failed = $result.FailedCount + $result.FailedContainersCount + $result.FailedBlocksCount
    if ($failed -eq 0 -and $result.Result -ne 'Passed') { $failed = 1 }
} else {
    $result = Invoke-Pester -Script $PSScriptRoot -PassThru
    $failed = $result.FailedCount
}
exit $failed
