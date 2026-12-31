# Tests for BotBar.ps1. Run them with tests\Invoke-Tests.ps1.

Describe 'Scripts' {
    BeforeAll { . (Join-Path $PSScriptRoot 'TestHelpers.ps1') }

    It 'BotBar.ps1, CodexHook.ps1, GeminiHook.ps1, build-exe.ps1 and New-WingetManifest.ps1 parse without errors' {
        foreach ($f in 'BotBar.ps1', 'CodexHook.ps1', 'examples\GeminiHook.ps1', 'exe\build-exe.ps1', 'winget\New-WingetManifest.ps1') {
            $r = Get-ScriptAst (Join-Path $root $f)
            Assert-True (-not $r.Errors) "$f to parse, got: $($r.Errors | ForEach-Object { $_.Message })"
        }
    }

    It 'the Windows Terminal tab helper BotBar runs in a separate process parses without errors' {
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseInput((Get-BotBarString 'tabHelper'), [ref]$null, [ref]$errors)
        Assert-True (-not $errors) "the tab helper to parse, got: $($errors | ForEach-Object { $_.Message })"
    }

    It 'has a version that build-exe.ps1 and the launcher can read' {
        Assert-True ((Get-BotBarString 'version') -match '^\d+(\.\d+){1,3}$') 'a version like 1.2.3'
        $line = Select-String -Path $botbarPath -Pattern "^\`$version\s*=\s*'(\d+(\.\d+){1,3})'" | Select-Object -First 1
        Assert-Equal (Get-BotBarString 'version') $line.Matches[0].Groups[1].Value 'the version build-exe.ps1 reads'
    }
}

Describe 'Update check' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Test-Newer')))
    }

    It 'only treats a higher version as newer' {
        $version = '1.2.0'
        Assert-True (Test-Newer 'v1.2.1') 'v1.2.1 to be newer than 1.2.0'
        Assert-True (Test-Newer 'v1.10') 'v1.10 to be newer than 1.2.0 (compared as numbers, not text)'
        Assert-True (-not (Test-Newer 'v1.2.0')) 'the same version not to be newer'
        Assert-True (-not (Test-Newer 'v1.1.9')) 'an older version not to be newer'
        Assert-True (-not (Test-Newer 'nightly')) 'a tag that is not a version not to be newer'
    }
}

Describe 'Reading a session' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Get-Line', 'ConvertTo-Session')))
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        function New-Json([hashtable]$fields) {
            $j = @{ pid = 100; sessionId = 's1'; cwd = 'C:\work\proj'; startedAt = $now; statusUpdatedAt = $now; status = 'busy' }
            foreach ($k in $fields.Keys) { $j[$k] = $fields[$k] }
            ($j | ConvertTo-Json) | ConvertFrom-Json
        }
    }

    It 'maps Claude Code statuses to busy, waiting and done' {
        foreach ($case in @(@('busy', 'busy'), @('shell', 'busy'), @('waiting', 'waiting'), @('idle', 'done'), @('', 'done'))) {
            Assert-Equal $case[1] (ConvertTo-Session (New-Json @{ status = $case[0] }) $now).State "state for status '$($case[0])'"
        }
    }

    It 'names an unnamed session after its folder, for Windows and Linux paths' {
        Assert-Equal 'proj' (ConvertTo-Session (New-Json @{}) $now).Name 'name from a Windows path'
        Assert-Equal 'linux-proj' (ConvertTo-Session (New-Json @{ cwd = '/home/me/linux-proj/' }) $now 'Ubuntu').Folder 'folder from a Linux path'
        Assert-Equal 'given' (ConvertTo-Session (New-Json @{ name = 'given' }) $now).Name 'an explicit name'
    }

    It 'shows how long ago the status changed' {
        Assert-Equal 'now' (ConvertTo-Session (New-Json @{}) $now).Age 'age of a fresh status'
        Assert-Equal '5m' (ConvertTo-Session (New-Json @{ statusUpdatedAt = $now - 5 * 60000 }) $now).Age 'age after 5 minutes'
        Assert-Equal '3h' (ConvertTo-Session (New-Json @{ statusUpdatedAt = $now - 3 * 3600000 }) $now).Age 'age after 3 hours'
        Assert-Equal '2d' (ConvertTo-Session (New-Json @{ statusUpdatedAt = $now - 2 * 86400000 }) $now).Age 'age after 2 days'
    }

    It 'only builds a desktop-app link from a well-formed session id' {
        Assert-Equal 'claude://claude.ai/epitaxy/local_ab-12' (ConvertTo-Session (New-Json @{ hostSessionId = 'local_ab-12' }) $now).Url 'link for a desktop session'
        foreach ($bad in 'local_a b', 'local_x&calc', 'remote_1', 'local_x/../y') {
            Assert-True ($null -eq (ConvertTo-Session (New-Json @{ hostSessionId = $bad }) $now).Url) "no link for '$bad'"
        }
    }

    It 'keeps two processes on the same session apart' {
        $a = ConvertTo-Session (New-Json @{ pid = 100 }) $now; $b = ConvertTo-Session (New-Json @{ pid = 101 }) $now
        Assert-True ($a.Id -ne $b.Id) 'different ids, or each would seem to change state on every refresh'
    }

    It 'copes with wrong values' {
        foreach ($time in 'soon', 9e30, -5, ($now + 90000000), $null, @(1, 2)) {
            $s = ConvertTo-Session (New-Json @{ statusUpdatedAt = $time; startedAt = $null }) $now
            Assert-Equal $now $s.Since "the time for '$time'"
            Assert-Equal 'now' $s.Age "the age for '$time'"
        }
        $s = ConvertTo-Session (New-Json @{ name = "one`ntwo" + ('x' * 5000); waitingFor = 7; status = 'waiting' }) $now
        Assert-True ($s.Name.Length -eq 260 -and $s.Name.StartsWith('one twox')) 'one short line for the name'
        Assert-True ($s.Reason -is [string]) 'the reason to be text'
    }

    It 'keeps WSL sessions apart from Windows ones with the same id' {
        $win = ConvertTo-Session (New-Json @{}) $now
        $wsl = ConvertTo-Session (New-Json @{}) $now 'Ubuntu'
        Assert-True ($win.Id -ne $wsl.Id) 'different ids'
        Assert-Equal 'Ubuntu' $wsl.Distro 'the distro'
        Assert-Equal 'Claude Code in WSL (Ubuntu)' $wsl.Tool 'the tool label'
        Assert-Equal 'Codex' (ConvertTo-Session (New-Json @{ tool = 'codex' }) $now).Tool 'the Codex label'
    }
}

Describe 'Session files and process checks' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Read-SessionFile', 'Test-SessionAlive', 'Get-Line', 'ConvertTo-Session', 'Get-Sessions')))
        $sessionDir = New-TestFolder
        $codexSessionDir = New-TestFolder
        $agentSessionDir = Join-Path $codexSessionDir 'none'   # tested in Agents.Tests.ps1
        $settings = @{ Claude = $true; Wsl = $false }
        $aliveSeconds = 7
        Set-BotBarState files @{}; Set-BotBarState alive @{}; Set-BotBarState wslFiles @()

        # This test process is the live session; a process that has exited gives a dead PID.
        $me = Get-Process -Id $PID
        $myStart = $me.StartTime.ToFileTimeUtc()
        $gone = Start-Process cmd -ArgumentList '/c', 'exit 0' -WindowStyle Hidden -PassThru
        $gone.WaitForExit()
        $deadPid = $gone.Id
        $myKey = "$PID|$myStart"
    }
    AfterAll { Remove-Item $sessionDir, $codexSessionDir -Recurse -Force -ErrorAction SilentlyContinue }

    It 'lists sessions whose process is running and skips the rest' {
        Write-SessionFile $sessionDir 'live' $PID $myStart 'busy'
        Write-SessionFile $sessionDir 'dead' $deadPid $null 'busy'
        Write-SessionFile $sessionDir 'reused' $PID '133000000000000000' 'busy'   # the PID now belongs to someone else
        [IO.File]::WriteAllText((Join-Path $sessionDir 'broken.json'), '{"pid":')
        $names = @(Get-Sessions | ForEach-Object { $_.Name })
        Assert-Equal 'live' ($names -join ',') 'only the live session'
    }

    It 'reads Codex status files too' {
        Write-SessionFile $codexSessionDir 'codex1' $PID $myStart 'waiting' @{ tool = 'codex'; waitingFor = 'approve shell' }
        $c = @(Get-Sessions | Where-Object Name -eq 'codex1')
        Assert-Equal 'Codex' $c[0].Tool 'the tool'
        Assert-Equal 'approve shell' $c[0].Reason 'the waiting reason'
        Remove-Item (Join-Path $codexSessionDir 'codex1.json')
    }

    It 'leaves out Claude Code but not Codex with Claude Code tracking off' {
        Write-SessionFile $codexSessionDir 'codex1' $PID $myStart 'busy' @{ tool = 'codex' }
        $settings.Claude = $false
        try { Assert-Equal 'codex1' (@(Get-Sessions | ForEach-Object { $_.Name }) -join ',') 'only the Codex session' }
        finally { $settings.Claude = $true; Remove-Item (Join-Path $codexSessionDir 'codex1.json') }
        Assert-Equal 'live' (@(Get-Sessions | ForEach-Object { $_.Name }) -join ',') 'the Claude Code session once it is back on'
    }

    It 'parses a file again only when it changes' {
        $null = @(Get-Sessions)
        $path = Join-Path $sessionDir 'live.json'
        $first = (Get-BotBarState files)[$path].Json
        $null = @(Get-Sessions)
        Assert-True ([object]::ReferenceEquals($first, (Get-BotBarState files)[$path].Json)) 'the cached parse to be reused'
        Write-SessionFile $sessionDir 'live' $PID $myStart 'waiting' @{ waitingFor = 'permission' }
        Assert-Equal 'waiting' (@(Get-Sessions | Where-Object Name -eq 'live'))[0].State 'the new status after a change'
    }

    It 'notices a rewrite of the same length' {
        $path = Join-Path $sessionDir 'live.json'
        Write-SessionFile $sessionDir 'live' $PID $myStart 'busy'
        $null = @(Get-Sessions)
        Start-Sleep -Milliseconds 20
        [IO.File]::WriteAllText($path, ([IO.File]::ReadAllText($path) -replace '"busy"', '"idle"'))
        Assert-Equal 'done' (@(Get-Sessions | Where-Object Name -eq 'live'))[0].State 'busy -> idle (same length)'
    }

    It 'keeps the last good contents of a file caught half-written' {
        Write-SessionFile $sessionDir 'live' $PID $myStart 'busy'
        $null = @(Get-Sessions)
        [IO.File]::WriteAllText((Join-Path $sessionDir 'live.json'), '{"pid":' + $PID)
        Assert-Equal 'busy' (@(Get-Sessions | Where-Object Name -eq 'live'))[0].State 'the last good status'
        Write-SessionFile $sessionDir 'live' $PID $myStart 'busy'
    }

    It 'checks each process at most every aliveSeconds' {
        $null = @(Get-Sessions)
        $at = (Get-BotBarState alive)[$myKey].At.Ticks
        Start-Sleep -Milliseconds 50
        $null = @(Get-Sessions)
        Assert-Equal $at (Get-BotBarState alive)[$myKey].At.Ticks 'the time of the last check, unchanged'
    }

    It 'takes an unusable pid for a process that is gone' {
        foreach ($bad in 'abc', 99999999999, -1, @(1, 2)) {
            Assert-True (-not (Test-SessionAlive ([pscustomobject]@{ pid = $bad }) "bad $bad")) "no process for '$bad'"
        }
    }

    It 'drops a session at the next check once its process is gone' {
        # Pretend this process's last check found it alive 8 seconds ago, but give its file a dead PID.
        Write-SessionFile $sessionDir 'live' $deadPid $null 'busy'
        $null = @(Get-Sessions)
        $key = "$deadPid|"
        (Get-BotBarState alive)[$key] = @{ Alive = $true; At = [datetime]::UtcNow }
        Assert-True (@(Get-Sessions | Where-Object Name -eq 'live')) 'still listed while the check is fresh'
        (Get-BotBarState alive)[$key].At = [datetime]::UtcNow.AddSeconds(-8)
        Assert-True (-not @(Get-Sessions | Where-Object Name -eq 'live')) 'gone after the next check'
    }

    It 'forgets deleted files and processes no file mentions' {
        Remove-Item (Join-Path $sessionDir '*.json')
        $null = @(Get-Sessions)
        Assert-Equal 0 (Get-BotBarState files).Count 'cached files'
        Assert-Equal 0 (Get-BotBarState alive).Count 'cached process checks'
    }
}

Describe 'WSL sessions' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Read-SessionFile', 'Test-SessionAlive', 'Get-Line', 'ConvertTo-Session', 'Get-Sessions', 'Receive-WslPoll' -Variable 'wslPoll')))
        $sessionDir = New-TestFolder
        $codexSessionDir = $sessionDir
        $agentSessionDir = $sessionDir
        $settings = @{ Claude = $true; Wsl = $true }
        $wslSeconds = 3
        Set-BotBarState files @{}; Set-BotBarState alive @{}; Set-BotBarState wslFiles @(); Set-BotBarState wslText @{}
        Set-BotBarState wslError $null; Set-BotBarState logged @()

        # Hands Receive-WslPoll a finished background poll with this result, as the real one would.
        function Complete-Poll($result) {
            $ps = [powershell]::Create()
            [void]$ps.AddScript({ param($r) $r }).AddArgument($result)
            $handle = $ps.BeginInvoke()
            [void]$handle.AsyncWaitHandle.WaitOne(10000)
            Set-BotBarState wslJob @{ Ps = $ps; Handle = $handle }
            Receive-WslPoll
        }
        function New-Record($distro, $file, $json) { @{ Distro = $distro; File = $file; Text = $json } }
        $a = '{"pid":42,"sessionId":"a","cwd":"/home/me/proj-a","status":"busy","startedAt":1,"name":"wsl-a"}'
        $b = '{"pid":43,"sessionId":"b","cwd":"/home/me/proj-b","status":"waiting","startedAt":1}'
    }
    AfterAll { Remove-Item $sessionDir -Recurse -Force -ErrorAction SilentlyContinue }

    It 'loads the WSL poll script' {
        Assert-True ($wslPoll -is [scriptblock]) 'the WSL poll to be a script block'
    }

    It 'lists the sessions a poll reports' {
        Complete-Poll @{ Records = @((New-Record 'Ubuntu' 'a.json' $a), (New-Record 'Debian' 'b.json' $b)); Failed = @() }
        $s = @(Get-Sessions)
        Assert-Equal 2 $s.Count 'sessions'
        Assert-Equal 'Ubuntu' ($s | Where-Object Name -eq 'wsl-a').Distro 'the distro of wsl-a'
        Assert-Equal 'waiting' ($s | Where-Object Name -eq 'proj-b').State 'the state of the unnamed session'
    }

    It 'reuses the parse of an unchanged file' {
        $before = (Get-BotBarState wslText)['Ubuntu/a.json'].Json
        Complete-Poll @{ Records = @((New-Record 'Ubuntu' 'a.json' $a), (New-Record 'Debian' 'b.json' $b)); Failed = @() }
        Assert-True ([object]::ReferenceEquals($before, (Get-BotBarState wslText)['Ubuntu/a.json'].Json)) 'the cached parse to be reused'
    }

    It 'keeps the sessions of a distro that did not answer, and logs that once' {
        $failed = @{ Records = @((New-Record 'Debian' 'b.json' $b)); Failed = @(@{ Distro = 'Ubuntu'; Error = 'timed out' }) }
        Complete-Poll $failed
        Complete-Poll $failed
        Assert-Equal 2 @(Get-Sessions).Count 'sessions, including the one from the distro that did not answer'
        Assert-Equal 1 (Get-BotBarState logged).Count 'log lines for the same failure twice'
    }

    It 'drops sessions a poll no longer reports, and skips bad JSON' {
        Complete-Poll @{ Records = @((New-Record 'Debian' 'b.json' $b), (New-Record 'Debian' 'c.json' '{"pid":')); Failed = @() }
        $s = @(Get-Sessions)
        Assert-Equal 1 $s.Count 'sessions'
        Assert-True (-not (Get-BotBarState wslText).ContainsKey('Ubuntu/a.json')) 'the dropped file to be forgotten'
    }

    It 'shows no WSL sessions while tracking is off' {
        $settings.Wsl = $false
        Assert-Equal 0 @(Get-Sessions).Count 'sessions'
        Complete-Poll @{ Records = @((New-Record 'Ubuntu' 'a.json' $a)); Failed = @() }
        Assert-Equal 0 (Get-BotBarState wslFiles).Count 'WSL files kept while off'
        $settings.Wsl = $true
    }
}

Describe 'Windows Terminal tab helper' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        # Get-Plain lives inside the helper's source; load just that function from it.
        $helper = [Management.Automation.Language.Parser]::ParseInput((Get-BotBarString 'tabHelper'), [ref]$null, [ref]$null)
        . ([scriptblock]::Create($helper.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-Plain' }, $true).Extent.Text))
    }

    It 'matches tab titles whatever spinner glyph is in front' {
        $plain = Get-Plain "$([char]0x2733) Fix the login bug"
        Assert-Equal $plain (Get-Plain "$([char]0x2736) Fix the login bug") 'the title with another spinner glyph'
        Assert-Equal 'Fix the login bug' $plain 'the title without its glyph'
        Assert-Equal 'Claude Code' (Get-Plain '  Claude Code ') 'a title with spaces around it'
        Assert-Equal '' (Get-Plain "$([char]0x2733)") 'a title that is only a glyph'
    }
}

Describe 'Bug reports' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Hide-Names')))
    }

    It 'leaves no profile path, user name or computer name in the log it sends' {
        $profileDir = $env:USERPROFILE
        $text = @(
            "Couldn't read $profileDir\.claude\sessions\1.json"
            "JSON path: $($profileDir -replace '\\', '\\')\\x"
            "Forward: $($profileDir -replace '\\', '/')/x"
            "Short form: C:\Users\ABCDEF~1\AppData"
            "User $env:USERNAME on $env:COMPUTERNAME"
        ) -join "`n"
        $out = Hide-Names $text
        foreach ($secret in @($env:USERNAME, $env:COMPUTERNAME, 'ABCDEF~1') | Where-Object { "$_".Length -gt 1 }) {
            Assert-True ($out -notmatch [regex]::Escape($secret)) "'$secret' to be hidden in: $out"
        }
        Assert-True ($out -match '<profile>') 'the profile folder to be replaced with <profile>'
    }
}

Describe 'Settings file' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Import-Settings', 'Save-Settings')))
        $base = New-TestFolder
        $folder = Join-Path $base 'Tools [new]'   # brackets are wildcards to PowerShell
        [void][IO.Directory]::CreateDirectory($folder)
        $settingsPath = Join-Path $folder 'BotBar.settings.json'
    }
    AfterAll { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }

    It 'takes over good values and leaves out those of the wrong kind' {
        $settings = @{ Offset = 0.5; Snap = $false; Edge = 'Top'; Volume = 50; HideAfterMinutes = 5; Sound = $true }
        Import-Settings ('{"Offset":1,"Snap":"no","Edge":7,"Volume":true,"HideAfterMinutes":"soon","Sound":false,"Other":1}' | ConvertFrom-Json)
        Assert-Equal 1 $settings.Offset 'a whole number for a decimal'
        Assert-Equal $false $settings.Snap 'a switch given text'
        Assert-Equal 'Top' $settings.Edge 'text given a number'
        Assert-Equal 50 $settings.Volume 'a number given true'
        Assert-Equal 5 $settings.HideAfterMinutes 'a number given text'
        Assert-Equal $false $settings.Sound 'a switch'
        Assert-True (-not $settings.ContainsKey('Other')) 'unknown settings to be left out'
        Import-Settings $null
        Assert-Equal 1 $settings.Offset 'the value after an empty file'
    }

    It 'saves in any folder, over an earlier file, and reads back the same' {
        $settings = @{ Volume = 30; Edge = 'Left' }
        Save-Settings
        $settings.Volume = 80
        Save-Settings
        $settings.Volume = 0
        Import-Settings (Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json)
        Assert-Equal 80 $settings.Volume 'the saved volume'
        Assert-Equal 1 @([IO.Directory]::GetFiles($folder)).Count 'files left in the folder'
    }
}
