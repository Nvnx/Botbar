# GeminiHook.ps1 - an example hook that shows Gemini CLI sessions in BotBar.
# It keeps one status file per session in ~/.botbar/sessions, in the format described in BotBar's
# docs/other-agents.md, which also says how to add it to Gemini CLI's settings.json.
# To adapt it to another agent, change the event names in the switch and the process name below.
# Gemini CLI passes the event as JSON on stdin and expects JSON back; {} means "carry on".

$ErrorActionPreference = 'Stop'
function Exit-Hook { '{}'; exit 0 }

$hook = $null
try {
    [Console]::InputEncoding = [Text.Encoding]::UTF8
    $hook = [Console]::In.ReadToEnd() | ConvertFrom-Json
} catch {}
# The id becomes a file name, so only accept one that can't point anywhere else.
if (-not $hook -or -not ($hook.session_id -match '^[A-Za-z0-9_-]+$')) { Exit-Hook }

$dir  = Join-Path $env:USERPROFILE '.botbar\sessions'
$path = Join-Path $dir "gemini-$($hook.session_id).json"
$now  = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()

try {
    $s = $null
    if (Test-Path -LiteralPath $path) { try { $s = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} }
    # Left behind by a Gemini CLI that was closed without ending the session, which is now resumed.
    if ($s -and $hook.hook_event_name -eq 'BeforeAgent') {
        $p = Get-Process -Id $s.pid -ErrorAction SilentlyContinue
        $same = try { $p -and "$($p.StartTime.ToFileTimeUtc())" -eq "$($s.procStart)" } catch { [bool]$p }
        if (-not $same) { $s = $null }
    }

    # 1. Turn the agent's event into a status: busy, waiting or idle.
    $status = $null; $waitingFor = $null
    switch ("$($hook.hook_event_name)") {
        'BeforeAgent'  { $status = 'busy' }                       # you sent a prompt
        'Notification' { if ($hook.notification_type -eq 'ToolPermission') { $status = 'waiting'; $waitingFor = 'approval' } }
        'AfterTool'    { if ($s.status -eq 'waiting') { $status = 'busy' } }   # you approved it
        'AfterAgent'   { $status = 'idle' }                       # the turn is over
        'SessionEnd'   { Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue }
    }
    if (-not $status) { Exit-Hook }

    # 2. The first prompt starts the file.
    if (-not $s) {
        if ($hook.hook_event_name -ne 'BeforeAgent') { Exit-Hook }

        # BotBar watches this process, so the session disappears when the agent closes or crashes.
        # The hook runs in a shell started by Gemini CLI, which is a node process: walk up to it.
        $procs = @{}
        foreach ($p in Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name) { $procs[[int]$p.ProcessId] = $p }
        $parent = $id = [int]$procs[[int]$PID].ParentProcessId
        $owner = $null
        for ($hop = 0; $hop -lt 8 -and $id -and $procs[$id]; $hop++) {
            if ($procs[$id].Name -match '^(node|gemini)') { $owner = $id; break }
            $id = [int]$procs[$id].ParentProcessId
        }
        if (-not $owner) { $owner = $parent }

        $name = ("$($hook.prompt)" -replace '\s+', ' ').Trim()
        if ($name.Length -gt 48) { $name = $name.Substring(0, 47).TrimEnd() + [char]0x2026 }
        $s = [pscustomobject]@{
            tool = 'Gemini CLI'; sessionId = $hook.session_id; pid = $owner
            procStart = $(try { "$((Get-Process -Id $owner).StartTime.ToFileTimeUtc())" } catch { $null })
            cwd = $hook.cwd; name = $name; status = $null; waitingFor = $null; statusUpdatedAt = $null
        }
    }
    $s.status = $status; $s.waitingFor = $waitingFor; $s.statusUpdatedAt = $now

    # 3. Write to a temp file and swap it in, so BotBar never reads half a file.
    New-Item -ItemType Directory -Force $dir | Out-Null
    $tmp = "$path.$PID.tmp"
    [IO.File]::WriteAllText($tmp, ($s | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding $false))
    Move-Item -Force -LiteralPath $tmp $path
} catch {}
Exit-Hook
