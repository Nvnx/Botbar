# Tests for other agents: the status format in docs/other-agents.md, and the example Gemini CLI hook.

Describe 'Status files from other agents' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Read-SessionFile', 'Test-SessionAlive', 'Get-Line', 'ConvertFrom-AgentStatus', 'ConvertTo-Session', 'Get-Sessions')))
        $agentSessionDir = New-TestFolder
        $sessionDir = Join-Path $agentSessionDir 'none'
        $codexSessionDir = $sessionDir
        $settings = @{ Claude = $true; Wsl = $false }
        $aliveSeconds = 7
        Set-BotBarState files @{}; Set-BotBarState alive @{}; Set-BotBarState wslFiles @()
        $myStart = (Get-Process -Id $PID).StartTime.ToFileTimeUtc()

        # Writes one file, alone in the folder, and gives the sessions BotBar lists for it.
        function Read-Agent([string]$json) {
            Remove-Item (Join-Path $agentSessionDir '*.json')
            [IO.File]::WriteAllText((Join-Path $agentSessionDir 'file-1.json'), $json)
            @(Get-Sessions)
        }
    }
    AfterAll { Remove-Item $agentSessionDir -Recurse -Force -ErrorAction SilentlyContinue }

    It 'reads the example in docs/other-agents.md' {
        $readme = [IO.File]::ReadAllText((Join-Path $root 'docs\other-agents.md'))
        $example = [regex]::Match($readme, '(?s)## Status format\s+```json\s+(.*?)```').Groups[1].Value | ConvertFrom-Json
        $example.pid = $PID
        $example.procStart = "$myStart"
        $s = @(Read-Agent ($example | ConvertTo-Json))
        Assert-Equal 1 $s.Count 'sessions'
        Assert-Equal 'Gemini CLI' $s[0].Tool 'the tool'
        Assert-Equal 'waiting' $s[0].State 'the state'
        Assert-Equal 'approval' $s[0].Reason 'the reason'
        Assert-Equal 'Fix the login bug' $s[0].Name 'the name'
        Assert-Equal 'shop' $s[0].Folder 'the folder'
        Assert-Equal 1767225600000 $s[0].Since 'the time of the change'
    }

    It 'needs only a tool, a pid and a status' {
        $s = @(Read-Agent "{`"tool`":`"Aider`",`"pid`":$PID,`"status`":`"busy`"}")
        Assert-Equal 1 $s.Count 'sessions'
        Assert-Equal 'busy' $s[0].State 'the state'
        Assert-Equal "Aiderfile-1:$PID" $s[0].Id 'an id from the file name'
        Assert-Equal 'now' $s[0].Age 'the age, from when the file was written'
    }

    It 'skips files it cannot use' {
        foreach ($bad in "{`"pid`":$PID,`"status`":`"busy`"}", '{"tool":"X","status":"busy"}', '{"tool":"X","pid":"abc"}',
                         '{"tool":"X","pid":-1}', '{"tool":"X","pid":99999999999}', '[]', '5', '"text"', '{"tool":') {
            Assert-Equal 0 @(Read-Agent $bad).Count "sessions from $bad"
        }
    }

    It 'survives wrong values in the other fields' {
        $s = @(Read-Agent "{`"tool`":`"X`",`"pid`":$PID,`"status`":7,`"statusUpdatedAt`":`"yesterday`",`"waitingFor`":{`"a`":1},`"name`":[1,2],`"cwd`":5}")
        Assert-Equal 1 $s.Count 'sessions'
        Assert-Equal 'done' $s[0].State 'an unknown status'
        Assert-Equal 'now' $s[0].Age 'the age, from when the file was written'
        Assert-True ($s[0].Reason -is [string]) 'the reason to be text'
        # Seconds instead of milliseconds
        Assert-Equal 'now' @(Read-Agent "{`"tool`":`"X`",`"pid`":$PID,`"statusUpdatedAt`":1767225600}")[0].Age 'the age for a time in seconds'
    }

    It 'drops a session whose pid now belongs to another program' {
        Assert-Equal 0 @(Read-Agent "{`"tool`":`"X`",`"pid`":$PID,`"procStart`":`"133000000000000000`",`"status`":`"busy`"}").Count 'sessions'
    }
}

Describe 'GeminiHook.ps1' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        $fakeHome = New-TestFolder
        $statusFile = Join-Path $fakeHome '.botbar\sessions\gemini-sess-1.json'
        $hookScript = Join-Path $root 'examples\GeminiHook.ps1'

        # Runs the hook the way Gemini CLI does: the event as JSON on stdin, with a fake profile folder.
        function Invoke-Hook([hashtable]$event) {
            $r = Invoke-HookScript $hookScript $fakeHome $event
            Assert-Equal 0 $r.Code 'exit code'
            Assert-Equal '{}' $r.Out 'output, which must be JSON and nothing else'
        }
        function Get-Status { Get-Content $statusFile -Raw -Encoding UTF8 | ConvertFrom-Json }
    }
    AfterAll { Remove-Item $fakeHome -Recurse -Force -ErrorAction SilentlyContinue }

    It 'ignores events before a prompt, and ids that could leave its folder' {
        Invoke-Hook @{ hook_event_name = 'AfterAgent'; session_id = 'sess-1' }
        Invoke-Hook @{ hook_event_name = 'BeforeAgent'; session_id = '..\..\evil'; prompt = 'x' }
        Assert-Equal 0 @(Get-ChildItem $fakeHome -Recurse -Filter *.json).Count 'files written'
    }

    It 'starts tracking on a prompt, in the documented format' {
        Invoke-Hook @{ hook_event_name = 'BeforeAgent'; session_id = 'sess-1'; cwd = 'C:\work\proj'; prompt = "Fix   the`nlogin bug" }
        $s = Get-Status
        Assert-Equal 'Gemini CLI' $s.tool 'tool'
        Assert-Equal 'busy' $s.status 'status'
        Assert-Equal 'Fix the login bug' $s.name 'name'
        Assert-Equal 'C:\work\proj' $s.cwd 'folder'
        Assert-True ($s.pid -gt 0) 'a process to watch'
        Assert-True ($s.procStart -is [string]) 'procStart to be text'
    }

    It 'waits on a permission request, then goes back to busy and finishes' {
        Invoke-Hook @{ hook_event_name = 'Notification'; session_id = 'sess-1'; notification_type = 'ToolPermission'; message = 'm' }
        Assert-Equal 'waiting' (Get-Status).status 'status'
        Assert-Equal 'approval' (Get-Status).waitingFor 'reason'
        Invoke-Hook @{ hook_event_name = 'AfterTool'; session_id = 'sess-1'; tool_name = 'run_shell_command' }
        Assert-Equal 'busy' (Get-Status).status 'status after the tool ran'
        Assert-True (-not (Get-Status).waitingFor) 'the reason to be cleared'
        Invoke-Hook @{ hook_event_name = 'AfterAgent'; session_id = 'sess-1' }
        Assert-Equal 'idle' (Get-Status).status 'status after the turn'
    }

    It 'follows the new process when a session is resumed after a crash' {
        $s = Get-Status; $s.pid = 4194300; $s.procStart = '133000000000000000'
        [IO.File]::WriteAllText($statusFile, ($s | ConvertTo-Json))
        Invoke-Hook @{ hook_event_name = 'BeforeAgent'; session_id = 'sess-1'; prompt = 'Go on' }
        Assert-True ((Get-Status).pid -ne 4194300) 'the new process to be watched'
    }

    It 'removes the status file when the session ends' {
        Invoke-Hook @{ hook_event_name = 'SessionEnd'; session_id = 'sess-1'; reason = 'exit' }
        Assert-Equal 0 @(Get-ChildItem (Split-Path $statusFile)).Count 'files left'
    }
}
