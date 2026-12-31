# Tests for Codex support: CodexHook.ps1 itself, and BotBar adding and removing its hooks.

Describe 'CodexHook.ps1' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        $fakeHome = New-TestFolder
        $statusFile = Join-Path $fakeHome '.codex\botbar-sessions\sess-1.json'
        $hookScript = Join-Path $root 'CodexHook.ps1'

        # Runs the hook the way Codex does: the event as JSON on stdin, with a fake profile folder.
        function Invoke-Hook([hashtable]$event) { Invoke-HookScript $hookScript $fakeHome $event }
        function Get-Status { Get-Content $statusFile -Raw -Encoding UTF8 | ConvertFrom-Json }
    }
    AfterAll { Remove-Item $fakeHome -Recurse -Force -ErrorAction SilentlyContinue }

    It 'ignores events before a prompt has been typed' {
        $r = Invoke-Hook @{ hook_event_name = 'Stop'; session_id = 'sess-1' }
        Assert-Equal 0 $r.Code 'exit code'
        Assert-Equal '{}' $r.Out 'output of a Stop hook'
        Assert-True (-not (Test-Path $statusFile)) 'no status file yet'
    }

    It 'starts tracking on a prompt, named after it' {
        $r = Invoke-Hook @{ hook_event_name = 'UserPromptSubmit'; session_id = 'sess-1'; cwd = 'C:\work\proj'; turn_id = 't1'; prompt = "Fix   the`nlogin bug" }
        Assert-Equal 0 $r.Code 'exit code'
        $s = Get-Status
        Assert-Equal 'busy' $s.status 'status'
        Assert-Equal 'Fix the login bug' $s.name 'name'
        Assert-Equal 'codex' $s.tool 'tool'
        Assert-True ($s.pid -gt 0) 'a process to watch'
    }

    It 'shortens a long first prompt' {
        $r = Invoke-Hook @{ hook_event_name = 'UserPromptSubmit'; session_id = 'sess-2'; prompt = ('word ' * 30) }
        $s = Get-Content (Join-Path $fakeHome '.codex\botbar-sessions\sess-2.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-True ($s.name.Length -le 48) "a name of at most 48 characters, got $($s.name.Length)"
        Assert-True ($s.name.EndsWith([string][char]0x2026)) 'an ellipsis at the end'
    }

    It 'waits on a permission request and goes back to busy after it' {
        [void](Invoke-Hook @{ hook_event_name = 'PermissionRequest'; session_id = 'sess-1'; tool_name = 'shell'; turn_id = 't1' })
        Assert-Equal 'waiting' (Get-Status).status 'status'
        Assert-Equal 'approve shell' (Get-Status).waitingFor 'reason'
        [void](Invoke-Hook @{ hook_event_name = 'PostToolUse'; session_id = 'sess-1'; turn_id = 't1' })
        Assert-Equal 'busy' (Get-Status).status 'status after the tool ran'
    }

    It 'finishes on Stop and ignores a late PostToolUse from that turn' {
        $r = Invoke-Hook @{ hook_event_name = 'Stop'; session_id = 'sess-1'; turn_id = 't1' }
        Assert-Equal '{}' $r.Out 'output of a Stop hook'
        Assert-Equal 'idle' (Get-Status).status 'status'
        [void](Invoke-Hook @{ hook_event_name = 'PostToolUse'; session_id = 'sess-1'; turn_id = 't1' })
        Assert-Equal 'idle' (Get-Status).status 'status after a late PostToolUse'
    }

    It 'follows the new process when a session is resumed after a crash' {
        $s = Get-Status; $s.pid = 4194300; $s.procStart = 133000000000000000
        [IO.File]::WriteAllText($statusFile, ($s | ConvertTo-Json))
        [void](Invoke-Hook @{ hook_event_name = 'UserPromptSubmit'; session_id = 'sess-1'; turn_id = 't2'; prompt = 'Go on' })
        Assert-True ((Get-Status).pid -ne 4194300) 'the new process to be watched'
        Assert-Equal 'busy' (Get-Status).status 'status'
    }

    It 'removes the status file when the session ends' {
        [void](Invoke-Hook @{ hook_event_name = 'SessionEnd'; session_id = 'sess-1' })
        Assert-True (-not (Test-Path $statusFile)) 'the status file to be gone'
    }

    It 'refuses a session id that could leave its folder' {
        [void](Invoke-Hook @{ hook_event_name = 'UserPromptSubmit'; session_id = '..\..\evil'; prompt = 'x' })
        Assert-True (-not (Test-Path (Join-Path $fakeHome 'evil.json'))) 'no file outside the sessions folder'
    }
}

Describe 'Codex hooks in hooks.json' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Test-OurHandler', 'Read-CodexHooks', 'Test-CodexHooks', 'Remove-OurHandlers',
            'Save-CodexHooks', 'Install-CodexHooks', 'Uninstall-CodexHooks', 'Test-CodexHooksUnsafe' -Variable 'codexEvents')))
        $codexHome = New-TestFolder
        $codexHooksFile = Join-Path $codexHome 'hooks.json'
        $codexHookScript = Join-Path $codexHome 'botbar\codex-hook.ps1'
        $codexSessionDir = Join-Path $codexHome 'botbar-sessions'
        # Copying the hook script needs BotBar's own folder; here a placeholder file is enough.
        function Copy-CodexHookScript { New-Item -ItemType Directory -Force (Split-Path $codexHookScript) | Out-Null; Set-Content $codexHookScript '# hook' }

        $mine = '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"notify-me.exe"}]}],"PreToolUse":[{"matcher":"shell","hooks":[{"type":"command","command":"guard.exe"}]}]}}'
        [IO.File]::WriteAllText($codexHooksFile, $mine)
    }
    AfterAll { Remove-Item $codexHome -Recurse -Force -ErrorAction SilentlyContinue }

    It 'adds a BotBar handler for every event and keeps your hooks' {
        Install-CodexHooks
        Assert-True (Test-CodexHooks) 'BotBar hooks to be installed'
        $cfg = Get-Content $codexHooksFile -Raw | ConvertFrom-Json
        $commands = @($cfg.hooks.PSObject.Properties | ForEach-Object { $_.Value } | ForEach-Object { $_.hooks } | ForEach-Object { $_.command })
        Assert-True ($commands -contains 'notify-me.exe') 'your Stop hook to be kept'
        Assert-True ($commands -contains 'guard.exe') 'your PreToolUse hook to be kept'
        Assert-Equal 'shell' $cfg.hooks.PreToolUse[0].matcher 'the matcher on your hook'
        Assert-True (@($cfg.hooks.PostToolUse.hooks | Where-Object { $_.async }).Count -eq 1) 'PostToolUse to run in the background'
        Assert-Equal $mine (Get-Content "$codexHooksFile.botbar-backup" -Raw) 'the backup of your original file'
    }

    It 'does not add a second set when installed again' {
        Install-CodexHooks
        $cfg = Get-Content $codexHooksFile -Raw | ConvertFrom-Json
        Assert-Equal 1 @($cfg.hooks.UserPromptSubmit.hooks | Where-Object { Test-OurHandler $_ }).Count 'BotBar handlers for UserPromptSubmit'
    }

    It 'runs PowerShell by its full path, and spots hooks from older versions that do not' {
        Assert-True (-not (Test-CodexHooksUnsafe)) 'new hooks to be safe'
        foreach ($h in (Get-Content $codexHooksFile -Raw | ConvertFrom-Json).hooks.Stop.hooks | Where-Object { Test-OurHandler $_ }) {
            Assert-True ($h.command -like "$env:windir\System32\*") "a full path, got: $($h.command)"
        }
        $safe = [IO.File]::ReadAllText($codexHooksFile)
        $old = $safe -replace ([regex]::Escape(("$env:windir\System32\WindowsPowerShell\v1.0\" -replace '\\', '\\'))), ''
        Assert-True ($old -ne $safe) 'the path to be found in the file'
        [IO.File]::WriteAllText($codexHooksFile, $old)
        Assert-True (Test-CodexHooksUnsafe) 'old hooks to be spotted'
        Install-CodexHooks
        Assert-True (-not (Test-CodexHooksUnsafe)) 'them to be replaced'
        Assert-True ([IO.File]::ReadAllText($codexHooksFile) -like '*notify-me.exe*') 'your hooks to be kept'
    }

    It 'takes only its own handlers out again' {
        New-Item -ItemType Directory -Force $codexSessionDir | Out-Null
        Uninstall-CodexHooks
        Assert-True (-not (Test-CodexHooks)) 'BotBar hooks to be gone'
        $cfg = Get-Content $codexHooksFile -Raw | ConvertFrom-Json
        Assert-Equal 'PreToolUse,Stop' ((@($cfg.hooks.PSObject.Properties | ForEach-Object { $_.Name }) | Sort-Object) -join ',') 'events left'
        Assert-True (-not (Test-Path $codexSessionDir)) 'the Codex status folder to be removed'
    }

    It 'leaves a broken hooks.json alone' {
        [IO.File]::WriteAllText($codexHooksFile, '{ not json')
        $threw = $false
        try { Install-CodexHooks } catch { $threw = $true }
        Assert-True $threw 'installing to fail'
        Assert-Equal '{ not json' (Get-Content $codexHooksFile -Raw) 'the file, unchanged'
    }
}
