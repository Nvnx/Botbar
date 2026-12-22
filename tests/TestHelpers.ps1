# Shared by the test files. BotBar.ps1 opens its window as soon as it runs, so the tests never run
# it: they parse it and load only the functions (and script blocks) under test.
# The tests use plain checks that throw, not Should, so they run under the Pester 3.4 that ships
# with Windows as well as Pester 5 (which the release workflow uses).

# Dot-sourced in each BeforeAll, so these land where the tests (It blocks) can see them.
$root = Split-Path $PSScriptRoot -Parent
$botbarPath = Join-Path $root 'BotBar.ps1'

function Get-ScriptAst([string]$path) {
    $tokens = $null; $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
    [pscustomobject]@{ Ast = $ast; Errors = @($errors) }
}

# The source of the named functions and of the named top-level variable assignments in BotBar.ps1,
# plus helpers that read and write BotBar's $script: state from the same scope those functions use.
function Get-BotBarCode([string[]]$Function, [string[]]$Variable) {
    $ast = (Get-ScriptAst $botbarPath).Ast
    $found = @($ast.FindAll({ param($n)
        ($n -is [Management.Automation.Language.FunctionDefinitionAst] -and $Function -contains $n.Name) -or
        ($n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Parent.Parent -eq $ast -and
         $Variable -contains ($n.Left.Extent.Text -replace '^\$'))
    }, $true))
    $names = @($found | ForEach-Object { if ($_ -is [Management.Automation.Language.FunctionDefinitionAst]) { $_.Name } else { $_.Left.Extent.Text -replace '^\$' } })
    $missing = @(@($Function) + @($Variable) | Where-Object { $_ -and $names -notcontains $_ })
    if ($missing) { throw "Not found in BotBar.ps1: $($missing -join ', ')" }
    $state = @'
function Get-BotBarState([string]$Name) { Get-Variable -Name $Name -Scope Script -ValueOnly }
function Set-BotBarState([string]$Name, $Value) { Set-Variable -Name $Name -Value $Value -Scope Script }
function Write-ErrorLog([string]$text) { $script:logged = @($script:logged) + $text }
'@
    (@($found | ForEach-Object { $_.Extent.Text }) + $state) -join "`n`n"
}

# The value of a top-level single-quoted string assignment, such as $version = '1.2.3'.
function Get-BotBarString([string]$Variable) {
    $ast = (Get-ScriptAst $botbarPath).Ast
    $a = $ast.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Parent.Parent -eq $ast -and $n.Left.Extent.Text -eq "`$$Variable" }, $true)
    if (-not $a) { throw "No `$$Variable in BotBar.ps1" }
    $a.Right.Expression.Value
}

function Assert-True($condition, [string]$message) { if (-not $condition) { throw "Expected: $message" } }
function Assert-Equal($expected, $actual, [string]$message) {
    if ("$expected" -cne "$actual") { throw "Expected ${message}: '$expected', got '$actual'" }
}

function New-TestFolder {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("botbar-tests-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $dir | Out-Null
    $dir
}

# A session file in the shape Claude Code writes.
function Write-SessionFile([string]$dir, [string]$id, [int]$procId, $procStart, [string]$status, [hashtable]$extra = @{}) {
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $j = [ordered]@{ pid = $procId; sessionId = $id; cwd = "C:\work\$id"; startedAt = $now; status = $status; statusUpdatedAt = $now; name = $id }
    if ($procStart) { $j.procStart = "$procStart" }
    foreach ($k in $extra.Keys) { $j[$k] = $extra[$k] }
    [IO.File]::WriteAllText((Join-Path $dir "$id.json"), ($j | ConvertTo-Json -Compress))
}

# Runs a hook script in its own PowerShell, with the event as JSON on stdin and a fake profile folder.
function Invoke-HookScript([string]$script, [string]$profileDir, [hashtable]$event) {
    $si = New-Object Diagnostics.ProcessStartInfo "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe",
        "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`""
    $si.UseShellExecute = $false
    $si.CreateNoWindow = $true
    $si.RedirectStandardInput = $true
    $si.RedirectStandardOutput = $true
    $si.EnvironmentVariables['USERPROFILE'] = $profileDir
    $p = [Diagnostics.Process]::Start($si)
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($event | ConvertTo-Json -Compress))
    $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $p.StandardInput.BaseStream.Close()
    $out = $p.StandardOutput.ReadToEnd()
    [void]$p.WaitForExit(30000)
    [pscustomobject]@{ Code = $p.ExitCode; Out = $out.Trim() }
}
