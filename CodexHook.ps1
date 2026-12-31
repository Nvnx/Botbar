# CodexHook.ps1 - lets BotBar follow Codex sessions.
# Claude Code keeps a status file per session; Codex doesn't, so BotBar registers this script as a
# Codex hook (~/.codex/hooks.json) and it writes one in the same shape to ~/.codex/botbar-sessions.
# Codex passes the event as JSON on stdin. The script never blocks or changes what Codex does.

$ErrorActionPreference = 'Stop'
$hook = $null
try {
    [Console]::InputEncoding = [Text.Encoding]::UTF8
    $hook = [Console]::In.ReadToEnd() | ConvertFrom-Json
} catch {}

# Stop and Interrupt hooks must print JSON when they exit 0; an empty object means "carry on".
function Exit-Hook { if ("$($hook.hook_event_name)" -in 'Stop', 'Interrupt') { '{}' }; exit 0 }

if (-not $hook -or -not ($hook.session_id -match '^[A-Za-z0-9_-]+$')) { Exit-Hook }

$dir  = Join-Path $env:USERPROFILE '.codex\botbar-sessions'
$path = Join-Path $dir "$($hook.session_id).json"
$now  = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()

try {
    if ($hook.hook_event_name -eq 'SessionEnd') {
        Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue
        Exit-Hook
    }

    $s = $null
    if (Test-Path -LiteralPath $path) { try { $s = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} }
    # Left behind by a Codex that was closed without ending the session, which is now resumed.
    if ($s -and $hook.hook_event_name -eq 'UserPromptSubmit') {
        $p = Get-Process -Id $s.pid -ErrorAction SilentlyContinue
        $same = try { $p -and "$($p.StartTime.ToFileTimeUtc())" -eq "$($s.procStart)" } catch { [bool]$p }
        if (-not $same) { $s = $null }
    }

    # Only a prompt you typed starts tracking a session, so subagents and threads Codex opens on
    # its own never show up.
    if (-not $s) {
        if ($hook.hook_event_name -ne 'UserPromptSubmit') { Exit-Hook }

        # The hook runs in a child of Codex (sometimes through a shell). BotBar watches the nearest
        # codex process so a session disappears when Codex is closed or crashes.
        $procs = @{}
        foreach ($p in Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name) { $procs[[int]$p.ProcessId] = $p }
        $owner = $null
        $id = [int]$procs[[int]$PID].ParentProcessId
        $parent = $id
        for ($hop = 0; $hop -lt 8 -and $id -and $procs[$id]; $hop++) {
            if ($procs[$id].Name -match '^codex') { $owner = $id; break }
            $id = [int]$procs[$id].ParentProcessId
        }
        if (-not $owner) { $owner = $parent }
        $started = try { (Get-Process -Id $owner).StartTime.ToFileTimeUtc() } catch { $null }

        $s = [pscustomobject]@{
            tool = 'codex'; sessionId = $hook.session_id; pid = $owner; procStart = $started
            cwd = $hook.cwd; name = $null; startedAt = $now
            status = 'idle'; waitingFor = $null; statusUpdatedAt = $now; turnId = $null; doneTurnId = $null
        }
    }

    $turn = "$($hook.turn_id)"
    switch ("$($hook.hook_event_name)") {
        'UserPromptSubmit' {
            # Name the session after its first prompt, the way Codex titles new threads.
            if (-not $s.name -and $hook.prompt) {
                $line = ("$($hook.prompt)" -replace '\s+', ' ').Trim()
                if ($line.Length -gt 48) { $line = $line.Substring(0, 47).TrimEnd() + [char]0x2026 }
                $s.name = $line
            }
            $s.status = 'busy'; $s.waitingFor = $null; $s.turnId = $turn
        }
        'PermissionRequest' {
            $s.status = 'waiting'
            $s.waitingFor = if ($hook.tool_name) { "approve $($hook.tool_name)" } else { 'approval' }
        }
        'PostToolUse' {
            # Runs in the background, so it can land after the turn already ended: ignore it then.
            if ($s.status -ne 'waiting' -or ($turn -and $turn -eq "$($s.doneTurnId)")) { Exit-Hook }
            $s.status = 'busy'; $s.waitingFor = $null
        }
        { $_ -in 'Stop', 'Interrupt' } {
            $s.status = 'idle'; $s.waitingFor = $null; $s.doneTurnId = $turn
        }
        default { Exit-Hook }
    }
    $s.statusUpdatedAt = $now

    # Write to a temp file and swap it in, so BotBar never reads half a file.
    New-Item -ItemType Directory -Force $dir | Out-Null
    $tmp = "$path.$PID.tmp"
    [IO.File]::WriteAllText($tmp, ($s | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding $false))
    Move-Item -Force -LiteralPath $tmp $path
} catch {}
Exit-Hook
