# BotBar - a notch at the top of the screen showing the status of every Claude Code (and Codex) session.
# Reads the per-session status files Claude Code keeps in ~/.claude/sessions (no hooks needed), plus
# the ones CodexHook.ps1 writes for Codex once "Track Codex sessions" is ticked, plus any that other
# agents' hooks put in ~/.botbar/sessions (the format is in docs/other-agents.md).
# Hover to expand, click a session to open it (desktop app) or focus its terminal (CLI), drag to move, right-click for settings.

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
namespace BotBar {
    public static class Native {
        [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
        [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
        [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
        [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, StringBuilder name, int max);
        [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
        [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
        [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
        [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
        [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hWnd, int attr, ref int value, int size);
        [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);

        delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
        [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr lParam);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr hWnd);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out int pid);
        [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr hWnd, int attr, out int value, int size);

        public class WindowInfo {
            public string Class;
            public int Left, Top, Right, Bottom;
            public bool Foreground, Topmost, Maximized, Overlay;
        }

        // Every window on show, front to back, leaving out those of one process (BotBar's own).
        public static WindowInfo[] GetWindows(int exceptPid) {
            var list = new System.Collections.Generic.List<WindowInfo>();
            IntPtr front = GetForegroundWindow();
            EnumWindows((h, l) => {
                int pid, cloaked; RECT r;
                if (!IsWindowVisible(h) || IsIconic(h)) return true;
                GetWindowThreadProcessId(h, out pid);
                if (pid == exceptPid) return true;
                // Cloaked: on another virtual desktop, or a suspended Store app
                if (DwmGetWindowAttribute(h, 14, out cloaked, 4) == 0 && cloaked != 0) return true;
                if (!GetWindowRect(h, out r)) return true;
                int style = GetWindowLong(h, -16), ex = GetWindowLong(h, -20);
                var name = new StringBuilder(64);
                GetClassName(h, name, 64);
                list.Add(new WindowInfo {
                    Class = name.ToString(), Left = r.Left, Top = r.Top, Right = r.Right, Bottom = r.Bottom,
                    Foreground = h == front,
                    Topmost = (ex & 0x8) != 0,
                    Maximized = IsZoomed(h) && (style & 0xC00000) == 0xC00000,   // with a title bar
                    // Click-through, never activated, or a layered tool window: something drawn over
                    // the screen, such as a game overlay, rather than an app
                    Overlay = (ex & 0x20) != 0 || (ex & 0x8000000) != 0 || (ex & 0x80080) == 0x80080
                });
                return true;
            }, IntPtr.Zero);
            return list.ToArray();
        }
    }

    public static class Synth {
        // A soft bell chime as an in-memory WAV: each note starts at its own time and rings out.
        public static MemoryStream Chime(double[] notes, double[] starts, double ring, double seconds, double volume) {
            const int rate = 44100;
            int n = (int)(rate * seconds);
            var mix = new double[n];
            for (int k = 0; k < notes.Length; k++) {
                int first = (int)(starts[k] * rate);
                for (int i = first; i < n; i++) {
                    double t = (i - first) / (double)rate;
                    double attack = Math.Min(1.0, t / 0.006);
                    double w = 2 * Math.PI * notes[k] * t;
                    mix[i] += attack * (Math.Exp(-t / ring) * Math.Sin(w)
                                      + 0.30 * Math.Exp(-t / (ring * 0.45)) * Math.Sin(2 * w)
                                      + 0.10 * Math.Exp(-t / (ring * 0.25)) * Math.Sin(3.01 * w));
                }
            }
            var ms = new MemoryStream();
            var bw = new BinaryWriter(ms);
            bw.Write(Encoding.ASCII.GetBytes("RIFF")); bw.Write(36 + n * 2); bw.Write(Encoding.ASCII.GetBytes("WAVEfmt "));
            bw.Write(16); bw.Write((short)1); bw.Write((short)1); bw.Write(rate); bw.Write(rate * 2); bw.Write((short)2); bw.Write((short)16);
            bw.Write(Encoding.ASCII.GetBytes("data")); bw.Write(n * 2);
            int tail = rate / 20;
            for (int i = 0; i < n; i++) {
                double fade = i > n - tail ? (n - i) / (double)tail : 1.0;
                double v = Math.Max(-1.0, Math.Min(1.0, mix[i] * volume * fade));
                bw.Write((short)(v * 32767));
            }
            bw.Flush();
            ms.Position = 0;
            return ms;
        }
    }
}
'@

# The release version. build-exe.ps1 stamps it on the exe; tag GitHub releases to match (v1.2.0).
$version = '1.2.0'

$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'BotBar.SingleInstance', [ref]$createdNew)
if (-not $createdNew) { exit }

# BOTBAR_SESSIONS, BOTBAR_CODEX_SESSIONS and BOTBAR_AGENT_SESSIONS point the bar at other folders, for
# testing with fake session files.
$sessionDir = if ($env:BOTBAR_SESSIONS) { $env:BOTBAR_SESSIONS } else { Join-Path $env:USERPROFILE '.claude\sessions' }
# Codex keeps no status files of its own; CodexHook.ps1 writes them here once its hooks are installed.
$codexHome       = Join-Path $env:USERPROFILE '.codex'
$codexSessionDir = if ($env:BOTBAR_CODEX_SESSIONS) { $env:BOTBAR_CODEX_SESSIONS } else { Join-Path $codexHome 'botbar-sessions' }
# Any other agent can show up by keeping status files here; docs/other-agents.md describes the format.
$agentSessionDir = if ($env:BOTBAR_AGENT_SESSIONS) { $env:BOTBAR_AGENT_SESSIONS } else { Join-Path $env:USERPROFILE '.botbar\sessions' }
$codexHooksFile  = Join-Path $codexHome 'hooks.json'
$codexHookScript = Join-Path $codexHome 'botbar\codex-hook.ps1'
# Sysnative reaches the real 64-bit wsl.exe should BotBar ever run in 32-bit PowerShell.
$wslExe = @("$env:windir\Sysnative\wsl.exe", "$env:windir\System32\wsl.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
$aliveSeconds = 7     # how often each session's process is checked to see whether it is still running
$wslSeconds   = 3     # how often running WSL distros are polled for session files
$order  = 'waiting', 'busy', 'done'
$colors = @{ waiting = '#FFB020'; busy = '#4DA3FF'; done = '#3DDC84'; seen = '#5E9C7A' }
$alertSeconds = 6
$maxDots = 8          # above this many sessions the notch shows counts instead of one dot each
$windowWidth = 520

# Finished: three rising notes. Needs you: a two-note doorbell.
$players = @{
    done    = New-Object System.Media.SoundPlayer ([BotBar.Synth]::Chime([double[]](880, 1108.73, 1318.51), [double[]](0, 0.09, 0.18), 0.30, 1.2, 0.05))
    waiting = New-Object System.Media.SoundPlayer ([BotBar.Synth]::Chime([double[]](1318.51, 1046.50), [double[]](0, 0.24), 0.42, 1.4, 0.055))
}
foreach ($p in $players.Values) { try { $p.Load() } catch {} }

# --- Settings (changed from the right-click menu, saved next to the script) ---
$settingsPath = Join-Path $PSScriptRoot 'BotBar.settings.json'
$startupLink  = Join-Path ([Environment]::GetFolderPath('Startup')) 'BotBar.lnk'
$settings = @{
    Monitor = ''; Position = 'Center'; Offset = 0.5; Locked = $false
    ShowDone = $true; Sound = $true; FadeIdle = $true; HideFullscreen = $true; TwoLine = $true
    HideAfterMinutes = 5    # slide away after this long with no session activity; 0 = never
    UpdateMode = 'Notify'   # Auto = install new releases by itself, Notify = just say so, Off = never check
    LastUpdateCheck = ''
    Wsl = $true             # also show Claude Code sessions running inside WSL distros
}
if (Test-Path $settingsPath) {
    try {
        $saved = Get-Content $settingsPath -Raw | ConvertFrom-Json
        foreach ($k in @($settings.Keys)) { if ($null -ne $saved.$k) { $settings[$k] = $saved.$k } }
    } catch {}
}
function Save-Settings { $settings | ConvertTo-Json | Set-Content $settingsPath -Encoding utf8 }

# Errors BotBar runs into go in BotBar.log, next to the settings. A bug report sends the end of it.
$errorLogPath = Join-Path $PSScriptRoot 'BotBar.log'
function Write-ErrorLog([string]$text) {
    try {
        # Kept small: past 256 KB only the newest part is kept
        if ((Test-Path $errorLogPath) -and (Get-Item $errorLogPath).Length -gt 256KB) {
            $old = [IO.File]::ReadAllText($errorLogPath)
            [IO.File]::WriteAllText($errorLogPath, $old.Substring([math]::Max(0, $old.Length - 64000)))
        }
        [IO.File]::AppendAllText($errorLogPath, "$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))  BotBar $version  $text`r`n")
    } catch {}
}

# The window is a fixed, fully transparent strip; only the pill inside it is drawn and clickable.
# The two star columns either side of the pill decide where it sits and which way it grows.
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        Title="BotBar" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize"
        Width="520" Height="900" Top="0" FontFamily="Segoe UI" FontSize="12">
  <Grid VerticalAlignment="Top">
    <Grid.ColumnDefinitions>
      <ColumnDefinition Name="PadLeft" Width="*"/>
      <ColumnDefinition Width="Auto"/>
      <ColumnDefinition Name="PadRight" Width="*"/>
    </Grid.ColumnDefinitions>
    <Border Name="Slot" Grid.Column="1" VerticalAlignment="Top">
      <Border Name="Pill" Background="#F2000000" CornerRadius="0,0,24,24" Padding="18,5,18,7">
        <Border.ContextMenu>
          <ContextMenu Name="Menu"/>
        </Border.ContextMenu>
        <StackPanel>
          <StackPanel Name="Summary" Orientation="Horizontal" HorizontalAlignment="Center"/>
          <Border ClipToBounds="True" Width="0" Height="0" Margin="-8,0,-8,0">
            <Canvas Width="0" Height="0" HorizontalAlignment="Center" VerticalAlignment="Top">
              <StackPanel Name="Alerts" Margin="0,6,0,0"/>
            </Canvas>
          </Border>
          <Border ClipToBounds="True" Width="0" Height="0" Margin="-8,0,-8,0">
            <Canvas Width="0" Height="0" HorizontalAlignment="Center" VerticalAlignment="Top">
              <StackPanel Name="Details" Margin="0,8,0,2"/>
            </Canvas>
          </Border>
        </StackPanel>
      </Border>
    </Border>
  </Grid>
</Window>
'@
$window  = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$padLeft  = $window.FindName('PadLeft')
$padRight = $window.FindName('PadRight')
$slot    = $window.FindName('Slot')
$pill    = $window.FindName('Pill')
$summary = $window.FindName('Summary')
$alertsPanel = $window.FindName('Alerts')
$details = $window.FindName('Details')
$detailsBox = $details.Parent.Parent
$menu    = $window.FindName('Menu')
$brushes = New-Object Windows.Media.BrushConverter

function Format-Span($ms) {
    $secs = [math]::Max(0, [math]::Floor($ms / 1000))
    if ($secs -lt 60) { "${secs}s" }
    elseif ($secs -lt 3600) { '{0}m' -f [math]::Floor($secs / 60) }
    else { '{0}h {1}m' -f [math]::Floor($secs / 3600), [math]::Floor(($secs % 3600) / 60) }
}

$script:files    = @{}   # session file path -> @{ Stamp; Json }: parsed again only when the file changes
$script:alive    = @{}   # "pid|procStart" -> @{ Alive; At }: each process is checked every $aliveSeconds
$script:wslFiles = @()   # @{ Distro; Json } for live WSL sessions, from the last WSL poll
$script:wslText  = @{}   # "distro/file" -> @{ Text; Json }, so unchanged WSL files aren't parsed again
$script:wslJob   = $null
$script:wslNext  = [datetime]::MinValue
$script:wslError = $null

# A session file's contents, parsed only when its size or write time has changed. A file caught
# half-written keeps its last good contents instead of dropping the session for a tick.
function Read-SessionFile($f) {
    $stamp = "$($f.LastWriteTimeUtc.Ticks)|$($f.Length)"
    $cached = $script:files[$f.FullName]
    if ($cached -and $cached.Stamp -eq $stamp) { return $cached.Json }
    try { $j = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json }
    catch { if ($cached) { return $cached.Json } else { return $null } }
    $script:files[$f.FullName] = @{ Stamp = $stamp; Json = $j }
    $j
}

# Whether the process that owns a session file is still running. Looked up at most every
# $aliveSeconds per process, so a closed session can linger that long before it disappears.
function Test-SessionAlive($j, $key) {
    $now = Get-Date
    $cached = $script:alive[$key]
    if ($cached -and ($now - $cached.At).TotalSeconds -lt $aliveSeconds) { return $cached.Alive }
    $ok = $false
    $proc = Get-Process -Id $j.pid -ErrorAction SilentlyContinue
    if ($proc) {
        $ok = $true
        # A crashed session can leave its file behind, and Windows may hand its PID to another
        # program later. procStart is the process start time (UTC FILETIME), so a mismatch means
        # the PID now belongs to someone else. If the start time can't be read (an elevated
        # process), trust the PID.
        if ($j.procStart) {
            $started = try { $proc.StartTime.ToFileTimeUtc() } catch { $null }
            if ($null -ne $started -and "$started" -ne "$($j.procStart)") { $ok = $false }
        }
    }
    $script:alive[$key] = @{ Alive = $ok; At = $now }
    $ok
}

# A status file from ~/.botbar/sessions, checked and tidied into the fields BotBar uses, or nothing if
# it can't be shown. Anyone's hook can write these, so a wrong value must never break the notch.
function ConvertFrom-AgentStatus($j, $file, $now) {
    $procId = 0
    if (-not [int]::TryParse("$($j.pid)", [ref]$procId) -or $procId -le 0) { return }
    $text = @{}
    foreach ($k in 'tool', 'sessionId', 'status', 'waitingFor', 'name', 'cwd', 'procStart') {
        $t = ("$($j.$k)" -replace '[\s\x00-\x1F]+', ' ').Trim()
        $text[$k] = if ($t) { $t.Substring(0, [math]::Min(260, $t.Length)) } else { $null }
    }
    if (-not $text.tool) { return }
    # Without a usable time (missing, not milliseconds, or in the future) the file's own is used.
    $changed = [long]0
    if (-not [long]::TryParse("$($j.statusUpdatedAt)", [ref]$changed) -or $changed -lt 100000000000 -or $changed -gt $now + 60000) {
        $changed = ([DateTimeOffset]$file.LastWriteTimeUtc).ToUnixTimeMilliseconds()
    }
    [pscustomobject]@{
        tool = $text.tool; sessionId = $(if ($text.sessionId) { $text.sessionId } else { $file.BaseName })
        pid = $procId; procStart = $text.procStart; cwd = $text.cwd; name = $text.name
        status = $text.status; waitingFor = $text.waitingFor; statusUpdatedAt = $changed
    }
}

# One session from its status file. $distro is set for sessions running inside WSL.
function ConvertTo-Session($j, $now, $distro) {
    # Claude Code writes busy / shell while working, waiting (with a waitingFor reason)
    # when it is blocked on the user, and idle once the turn is over. CodexHook.ps1 uses the same words.
    $state = switch ("$($j.status)") {
        'busy'    { 'busy' }
        'shell'   { 'busy' }
        'waiting' { 'waiting' }
        default   { 'done' }
    }

    $since = if ($j.statusUpdatedAt) { $j.statusUpdatedAt } else { $j.startedAt }
    $mins  = [math]::Max(0, [math]::Floor(($now - $since) / 60000))
    $age   = if ($mins -lt 1) { 'now' } elseif ($mins -lt 60) { "${mins}m" }
             elseif ($mins -lt 1440) { '{0}h' -f [math]::Floor($mins / 60) }
             else { '{0}d' -f [math]::Floor($mins / 1440) }

    # Split on either slash: WSL sessions have Linux paths.
    $folder = if ($j.cwd) { @("$($j.cwd)".TrimEnd('\', '/') -split '[\\/]')[-1] } else { '' }
    $id = if ($j.sessionId) { "$($j.tool)$($j.sessionId)" } else { "$($j.pid)" }
    [pscustomobject]@{
        Id     = if ($distro) { "wsl:${distro}:$id" } else { $id }
        Tool   = if ($j.tool -eq 'codex') { 'Codex' } elseif ($distro) { "Claude Code in WSL ($distro)" }
                 elseif ($j.tool) { "$($j.tool)" } else { 'Claude Code' }
        State  = $state
        Reason = $j.waitingFor
        Name   = if ($j.name) { $j.name } else { $folder }
        Folder = $folder
        Age    = $age
        Since  = $since
        Unseen = $false    # finished since you last looked at it
        Took   = $null     # how long the turn that just finished ran
        # Desktop-app sessions can be opened with a deep link; terminal sessions cannot.
        Url    = if ($j.hostSessionId -match '^local_[A-Za-z0-9-]+$') { "claude://claude.ai/epitaxy/$($j.hostSessionId)" } else { $null }
        Pid    = [int]$j.pid
        Distro = $distro   # the WSL distro it runs in; its Pid is then a Linux one
    }
}

function Get-Sessions {
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $seenFiles = @{}; $seenProcs = @{}
    foreach ($dir in $sessionDir, $codexSessionDir, $agentSessionDir) {
        foreach ($f in Get-ChildItem $dir -Filter *.json -ErrorAction SilentlyContinue) {
            $seenFiles[$f.FullName] = $true
            $j = Read-SessionFile $f
            if ($j -and $dir -eq $agentSessionDir) { $j = ConvertFrom-AgentStatus $j $f $now }
            if (-not $j -or -not $j.pid) { continue }
            $key = "$($j.pid)|$($j.procStart)"
            $seenProcs[$key] = $true
            if (-not (Test-SessionAlive $j $key)) { continue }
            ConvertTo-Session $j $now
        }
    }
    # Forget files that have been deleted and processes no file mentions any more.
    foreach ($k in @($script:files.Keys)) { if (-not $seenFiles[$k]) { $script:files.Remove($k) } }
    foreach ($k in @($script:alive.Keys)) { if (-not $seenProcs[$k]) { $script:alive.Remove($k) } }

    if ($settings.Wsl) { foreach ($w in $script:wslFiles) { ConvertTo-Session $w.Json $now $w.Distro } }
}

# --- WSL: Claude Code inside a distro keeps its status files in the distro's own ~/.claude/sessions ---
# Only distros that are already running are looked at: opening \\wsl$ paths or running a command in
# a stopped distro would start it. Everything runs on a background runspace through wsl.exe, one
# call per running distro every $wslSeconds, and that call also reports which sessions are still alive.

# Distros that have been set up for this user, read from the registry so that machines without WSL
# never run wsl.exe at all (Windows 11 ships a wsl.exe that only offers to install it).
function Test-WslInstalled {
    if (-not $wslExe) { return $false }
    [bool](Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue)
}

$wslPoll = {
    param($exe, $dirOverride)
    $ErrorActionPreference = 'Stop'
    function Invoke-Wsl($arguments) {
        $si = New-Object Diagnostics.ProcessStartInfo $exe, $arguments
        $si.UseShellExecute = $false
        $si.CreateNoWindow = $true
        $si.RedirectStandardOutput = $true
        $si.RedirectStandardError = $true
        $si.EnvironmentVariables['WSL_UTF8'] = '1'   # newer wsl.exe; older ones answer in UTF-16 regardless
        $p = [Diagnostics.Process]::Start($si)
        try {
            $buffer = New-Object IO.MemoryStream
            $copy = $p.StandardOutput.BaseStream.CopyToAsync($buffer)
            [void]$p.StandardError.ReadToEndAsync()
            if (-not $p.WaitForExit(8000)) { try { $p.Kill() } catch {}; throw "wsl.exe $arguments took too long" }
            [void]$copy.Wait(2000)
            $bytes = $buffer.ToArray()
            $text = if ([Array]::IndexOf($bytes, [byte]0) -ge 0) { [Text.Encoding]::Unicode.GetString($bytes) } else { [Text.Encoding]::UTF8.GetString($bytes) }
            @{ Code = $p.ExitCode; Text = $text.TrimStart([char]0xFEFF) }
        } finally { $p.Dispose() }
    }

    # Prints each session file whose process is alive and is Claude Code: a marker line with the file
    # name, then the JSON on one line. The cmdline check catches a leftover file whose PID was reused.
    $dir = if ($dirOverride) { "'" + ($dirOverride -replace "'", "'\''") + "'" } else { '"$HOME/.claude/sessions"' }
    $sh = @"
d=$dir
[ -d "`$d" ] || exit 0
for f in "`$d"/*.json; do
  [ -f "`$f" ] || continue
  pid=`$(sed -n 's/.*"pid"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "`$f" | head -n 1)
  [ -n "`$pid" ] && [ -r "/proc/`$pid/cmdline" ] || continue
  tr '\000' ' ' < "/proc/`$pid/cmdline" | grep -q claude || continue
  printf '@@BOTBAR %s\n' "`${f##*/}"
  tr -d '\r\n' < "`$f"; echo
done
"@ -replace "`r", ''
    # Sent as base64 so no quoting or stdin encoding (Windows PowerShell adds a byte-order mark) gets in the way.
    $encoded = [Convert]::ToBase64String([Text.UTF8Encoding]::new($false).GetBytes($sh))

    $list = Invoke-Wsl '--list --running --quiet'
    # "No running distributions" is reported with a non-zero exit code.
    $distros = if ($list.Code -eq 0) {
        @($list.Text -split "`r?`n" | ForEach-Object { $_.Trim() } |
          Where-Object { $_ -and $_ -notmatch '^(docker-desktop|rancher-desktop)' })
    } else { @() }

    $records = New-Object Collections.ArrayList
    $failed = New-Object Collections.ArrayList
    foreach ($d in $distros) {
        try {
            # wsl.exe reads its own command line and keeps quotes around a distro name, so the name
            # goes unquoted; WSL only allows letters, digits, '.', '-' and '_' in one anyway.
            if ($d -notmatch '^[A-Za-z0-9._-]+$') { continue }
            $r = Invoke-Wsl "-d $d -e sh -c `"echo $encoded | base64 -d | sh`""
            if ($r.Code -ne 0) { throw "wsl.exe exited with code $($r.Code): $("$($r.Text)".Trim())" }
            $lines = $r.Text -split "`n"
            for ($i = 0; $i -lt $lines.Count - 1; $i++) {
                if ($lines[$i] -like '@@BOTBAR *') {
                    [void]$records.Add(@{ Distro = $d; File = $lines[$i].Substring(9).Trim(); Text = $lines[$i + 1].Trim() })
                    $i++
                }
            }
        } catch { [void]$failed.Add(@{ Distro = $d; Error = $_.Exception.Message }) }
    }
    @{ Records = @($records); Failed = @($failed) }
}

function Start-WslPoll {
    if ($script:wslJob -or -not $settings.Wsl -or (Get-Date) -lt $script:wslNext) { return }
    if (-not (Test-WslInstalled)) { $script:wslFiles = @(); $script:wslNext = (Get-Date).AddMinutes(1); return }
    $ps = [powershell]::Create()
    [void]$ps.AddScript($wslPoll).AddArgument($wslExe).AddArgument($env:BOTBAR_WSL_SESSIONS)
    $script:wslJob = @{ Ps = $ps; Handle = $ps.BeginInvoke() }
}

function Receive-WslPoll {
    $j = $script:wslJob
    if (-not $j -or -not $j.Handle.IsCompleted) { return }
    $script:wslJob = $null
    $script:wslNext = (Get-Date).AddSeconds($wslSeconds)
    $result = $null
    try { $result = @($j.Ps.EndInvoke($j.Handle))[0] }
    catch {
        $why = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message }
        # Logged once, not every few seconds while it keeps failing.
        if ($why -ne $script:wslError) { Write-ErrorLog "WSL check failed: $why" }
        $script:wslError = $why
        return
    } finally { $j.Ps.Dispose() }
    if (-not $settings.Wsl) { $script:wslFiles = @(); return }

    $problems = @($result.Failed | ForEach-Object { "$($_.Distro): $($_.Error)" }) -join '; '
    if ($problems -and $problems -ne $script:wslError) { Write-ErrorLog "WSL check failed for $problems" }
    $script:wslError = $problems

    # A distro that didn't answer this time keeps the sessions it had.
    $failedDistros = @($result.Failed | ForEach-Object { $_.Distro })
    $files = @($script:wslFiles | Where-Object { $failedDistros -contains $_.Distro })
    $seen = @{}
    foreach ($r in $result.Records) {
        $key = "$($r.Distro)/$($r.File)"
        $seen[$key] = $true
        $cached = $script:wslText[$key]
        if ($cached -and $cached.Text -eq $r.Text) { $json = $cached.Json }
        else {
            $json = try { $r.Text | ConvertFrom-Json } catch { if ($cached) { $cached.Json } }
            if (-not $json) { continue }
            $script:wslText[$key] = @{ Text = $r.Text; Json = $json }
        }
        if ($json.pid) { $files += @{ Distro = $r.Distro; Json = $json } }
    }
    foreach ($k in @($script:wslText.Keys)) {
        if (-not $seen[$k] -and $failedDistros -notcontains ($k -split '/', 2)[0]) { $script:wslText.Remove($k) }
    }
    $script:wslFiles = $files
}

# Colour for a session: finished-and-already-seen sessions are dimmed.
function Get-Tone($s) { if ($s.State -eq 'done' -and -not $s.Unseen) { 'seen' } else { $s.State } }

function Get-Status($s) {
    switch ($s.State) {
        'busy'    { "In progress $([char]0xB7) $($s.Age)" }
        'waiting' {
            $why = if ($s.Reason) { $s.Reason.Substring(0, 1).ToUpper() + $s.Reason.Substring(1) } else { 'Waiting for you' }
            "$why $([char]0xB7) $($s.Age)"
        }
        default   { "$(if ($s.Unseen) { 'Finished' } else { 'Done' }) $([char]0xB7) $($s.Age)" }
    }
}

function Get-AlertStatus($s) {
    if ($s.State -eq 'waiting') { 'Needs you' + $(if ($s.Reason) { " $([char]0xB7) $($s.Reason)" }) }
    else { 'Finished' + $(if ($s.Took) { " in $($s.Took)" }) }
}

function New-Dot($tone) {
    $dot = New-Object Windows.Shapes.Ellipse
    $dot.Width = 8; $dot.Height = 8
    $dot.VerticalAlignment = 'Center'
    $dot.Fill = $brushes.ConvertFromString($(if ($colors[$tone]) { $colors[$tone] } else { '#555555' }))
    if ($tone -eq 'seen') { $dot.Fill = $brushes.ConvertFromString($colors.done); $dot.Opacity = 0.35 }
    if ($tone -in 'waiting', 'busy') {
        $pulse = New-Object Windows.Media.Animation.DoubleAnimation(1.0, 0.25, [TimeSpan]::FromMilliseconds(700))
        $pulse.AutoReverse = $true
        $pulse.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
        $dot.BeginAnimation([Windows.UIElement]::OpacityProperty, $pulse)
    }
    $dot
}

function New-Text($text, $color, $margin) {
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $text
    $t.Foreground = $brushes.ConvertFromString($color)
    $t.Margin = $margin
    $t.VerticalAlignment = 'Center'
    $t
}

# One session entry. Two-line: name, then project and status underneath. One-line: all in a row.
# Clicking it marks the session as seen and opens it in the Claude desktop app.
function New-Row($s, $status) {
    $tone = Get-Tone $s
    $dot  = New-Dot $tone
    $name = New-Text $s.Name $(if ($tone -eq 'seen') { '#B8B8B8' } else { '#FFFFFF' }) '0'
    $name.TextTrimming = 'CharacterEllipsis'
    $row = New-Object Windows.Controls.DockPanel
    [Windows.Controls.DockPanel]::SetDock($dot, 'Left')

    if ($settings.TwoLine) {
        $row.Width = 340
        $dot.VerticalAlignment = 'Top'
        $dot.Margin = '0,5,0,0'
        [void]$row.Children.Add($dot)

        $sub = New-Object Windows.Controls.TextBlock
        $sub.FontSize = 11
        $sub.Margin = '0,1,0,0'
        $sub.TextTrimming = 'CharacterEllipsis'
        $project = New-Object Windows.Documents.Run "$($s.Folder)  $([char]0xB7)  "
        $project.Foreground = $brushes.ConvertFromString('#8A8A8A')
        $state = New-Object Windows.Documents.Run $status
        $state.Foreground = $brushes.ConvertFromString($colors[$tone])
        [void]$sub.Inlines.Add($project)
        [void]$sub.Inlines.Add($state)

        $text = New-Object Windows.Controls.StackPanel
        $text.Margin = '10,0,0,0'
        [void]$text.Children.Add($name)
        [void]$text.Children.Add($sub)
        [void]$row.Children.Add($text)
    } else {
        $row.Width = 420
        $right = New-Text $status $colors[$tone] '12,0,0,0'
        [Windows.Controls.DockPanel]::SetDock($right, 'Right')
        [void]$row.Children.Add($right)
        [void]$row.Children.Add($dot)
        $project = New-Text $s.Folder '#8A8A8A' '10,0,0,0'
        $project.MaxWidth = 120
        $project.TextTrimming = 'CharacterEllipsis'
        [Windows.Controls.DockPanel]::SetDock($project, 'Right')
        [void]$row.Children.Add($project)
        $name.Margin = '8,0,0,0'
        [void]$row.Children.Add($name)
    }

    $item = New-Object Windows.Controls.Border
    $item.Child = $row
    $item.Padding = '8,4,8,4'
    $item.CornerRadius = 10
    $item.Background = [Windows.Media.Brushes]::Transparent
    $item.ToolTip = "$($s.Name)  ($($s.Folder), $($s.Tool))"
    $item.Tag = $s
    $item.Cursor = [Windows.Input.Cursors]::Hand
    $item.Add_MouseEnter({ $this.Background = $brushes.ConvertFromString('#2A2A2A') })
    $item.Add_MouseLeave({ $this.Background = [Windows.Media.Brushes]::Transparent })
    $item.Add_MouseLeftButtonUp({
        $seen = $script:info[$this.Tag.Id]
        if ($seen) { $seen.Unseen = $false }
        $script:lastSignature = $null
        if ($this.Tag.Url) { Start-Process $this.Tag.Url }
        elseif ($this.Tag.Distro) { Start-TabFocus (Show-WslTerminal $this.Tag.Distro) }
        else { [void](Show-Terminal $this.Tag.Pid); Start-TabFocus $this.Tag.Pid }
    })
    $item
}

# --- Codex support: BotBar's handlers in ~/.codex/hooks.json, next to any hooks you already have ---
$codexEvents = 'UserPromptSubmit', 'PermissionRequest', 'PostToolUse', 'Stop', 'Interrupt', 'SessionEnd'

function Test-OurHandler($h) { "$($h.command)" -like '*botbar\codex-hook.ps1*' }

function Read-CodexHooks {
    if (-not (Test-Path $codexHooksFile)) { return [pscustomobject]@{ hooks = [pscustomobject]@{} } }
    $cfg = Get-Content $codexHooksFile -Raw -Encoding UTF8 | ConvertFrom-Json   # throws on a broken file: leave it alone
    if (-not $cfg) { $cfg = [pscustomobject]@{} }
    if (-not $cfg.hooks) { $cfg | Add-Member -Force hooks ([pscustomobject]@{}) }
    $cfg
}

function Test-CodexHooks {
    try {
        $cfg = Read-CodexHooks
        foreach ($e in $codexEvents) { if (-not @($cfg.hooks.$e | ForEach-Object { $_.hooks } | Where-Object { Test-OurHandler $_ })) { return $false } }
        (Test-Path $codexHookScript)
    } catch { $false }
}

# Strips BotBar's handlers from every event, dropping groups and events left empty.
function Remove-OurHandlers($cfg) {
    foreach ($e in @($cfg.hooks.PSObject.Properties | ForEach-Object { $_.Name })) {
        $groups = @(foreach ($g in @($cfg.hooks.$e)) {
            $keep = @($g.hooks | Where-Object { -not (Test-OurHandler $_) })
            if ($keep.Count) { $g.hooks = $keep; $g }
        })
        if ($groups.Count) { $cfg.hooks.$e = $groups } else { $cfg.hooks.PSObject.Properties.Remove($e) }
    }
}

function Save-CodexHooks($cfg) {
    New-Item -ItemType Directory -Force $codexHome | Out-Null
    $backup = "$codexHooksFile.botbar-backup"
    if ((Test-Path $codexHooksFile) -and -not (Test-Path $backup)) { Copy-Item $codexHooksFile $backup }
    [IO.File]::WriteAllText($codexHooksFile, ($cfg | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding $false))
}

# Copies the hook script to a fixed place under ~/.codex, so hooks.json keeps working wherever
# BotBar itself runs from. Only rewrites it when it changed.
function Copy-CodexHookScript {
    $src = Join-Path $PSScriptRoot 'CodexHook.ps1'
    if (-not (Test-Path $src)) { return }
    $new = [IO.File]::ReadAllText($src)
    if ((Test-Path $codexHookScript) -and [IO.File]::ReadAllText($codexHookScript) -eq $new) { return }
    New-Item -ItemType Directory -Force (Split-Path $codexHookScript) | Out-Null
    [IO.File]::WriteAllText($codexHookScript, $new, (New-Object Text.UTF8Encoding $true))
}

function Install-CodexHooks {
    Copy-CodexHookScript
    $cfg = Read-CodexHooks
    Remove-OurHandlers $cfg
    $command = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f $codexHookScript
    foreach ($e in $codexEvents) {
        $handler = [ordered]@{ type = 'command'; command = $command; timeout = $(if ($e -in 'SessionEnd', 'Interrupt') { 3 } else { 10 }) }
        # After an approval the session goes back to busy; that runs in the background so tool calls aren't slowed.
        if ($e -eq 'PostToolUse') { $handler.async = $true }
        $group = [pscustomobject]@{ hooks = @([pscustomobject]$handler) }
        $cfg.hooks | Add-Member -Force $e (@(@($cfg.hooks.$e) | Where-Object { $_ }) + $group)
    }
    Save-CodexHooks $cfg
}

function Uninstall-CodexHooks {
    $cfg = Read-CodexHooks
    Remove-OurHandlers $cfg
    Save-CodexHooks $cfg
    Remove-Item $codexSessionDir -Recurse -Force -ErrorAction SilentlyContinue
}

# BotBar's uninstaller runs "BotBar.ps1 -Uninstall": take BotBar's hooks back out of Codex and stop.
if ($args -contains '-Uninstall') {
    try {
        $cfg = Read-CodexHooks
        $ours = @($cfg.hooks.PSObject.Properties | ForEach-Object { $_.Value } | ForEach-Object { $_.hooks } | Where-Object { Test-OurHandler $_ })
        if ($ours) { Uninstall-CodexHooks }
    } catch {}
    Remove-Item (Split-Path $codexHookScript) -Recurse -Force -ErrorAction SilentlyContinue
    $mutex.ReleaseMutex()
    exit
}

# Keep the installed copy of the hook script current when a newer BotBar runs.
if (Test-CodexHooks) { try { Copy-CodexHookScript } catch {} }

# --- Updates: compares against the latest GitHub release and can install it ---
# BOTBAR_RELEASE_API points the checker somewhere else, for testing with a fake release.
$releaseApi  = if ($env:BOTBAR_RELEASE_API) { $env:BOTBAR_RELEASE_API } else { 'https://api.github.com/repos/Nvnx/Botbar/releases/latest' }
$releasePage = 'https://github.com/Nvnx/Botbar/releases/latest'
$installDir  = Join-Path $env:LOCALAPPDATA 'Programs\BotBar'
# BotBar-Portable.exe says where it is. Clear it so programs BotBar opens don't inherit it.
$portableExe = $env:BOTBAR_PORTABLE_EXE
$env:BOTBAR_PORTABLE_EXE = $null
$portable    = [bool]($portableExe -and (Test-Path $portableExe) -and $PSScriptRoot -eq (Join-Path (Split-Path $portableExe) 'BotBar-data'))
# What updates this copy: the portable exe replaces itself, and a copy BotBar-Setup.exe installed
# (it leaves its uninstaller there) runs the new setup. A git clone or unzipped folder has
# neither, so you update it yourself.
$setupInstall = (-not $portable) -and $PSScriptRoot -eq $installDir -and (Test-Path (Join-Path $installDir 'unins000.exe'))
$selfExe     = if ($portable) { $portableExe } else { $null }
$exeInstall  = $portable -or $setupInstall
$assetName   = if ($portable) { 'BotBar-Portable.exe' } else { 'BotBar-Setup.exe' }
$updateTemp  = Join-Path ([IO.Path]::GetTempPath()) 'BotBar-update'   # where a downloaded setup waits
$script:update     = $null    # @{ Version; Url; Digest; Page } once a newer release is known
$script:job        = $null    # the check or download running in the background
$script:installing = $false
$script:download   = $null    # the file being downloaded
$script:restartWith = $null   # the new exe (or the setup) to start once this copy has exited
$script:restartArgs = @()

# A setup from an earlier update has finished by the time the new version runs.
if ($setupInstall) { Remove-Item $updateTemp -Recurse -Force -ErrorAction SilentlyContinue }

function Test-Newer($tag) { try { [version]("$tag" -replace '^v') -gt [version]$version } catch { $false } }

function Show-Message($text, $icon = 'Information') { [void][Windows.MessageBox]::Show($text, 'BotBar', 'OK', $icon) }

# Web requests run on a background runspace so the notch never freezes; the 1-second timer
# collects the result through Receive-Job.
function Start-Background($kind, $asked, [scriptblock]$work, $arguments) {
    $ps = [powershell]::Create()
    [void]$ps.AddScript($work)
    foreach ($a in $arguments) { [void]$ps.AddArgument($a) }
    $script:job = @{ Kind = $kind; Asked = $asked; Ps = $ps; Handle = $ps.BeginInvoke() }
}

function Start-UpdateCheck([switch]$Asked) {
    if ($script:job) { if ($Asked) { Show-Message 'BotBar is already checking for updates.' }; return }
    Start-Background 'check' ([bool]$Asked) {
        param($api, $agent)
        $ErrorActionPreference = 'Stop'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        try { Invoke-RestMethod $api -UseBasicParsing -TimeoutSec 20 -Headers @{ 'User-Agent' = $agent; Accept = 'application/vnd.github+json' } }
        catch {
            # 404 = nothing published yet, which just means there's nothing newer.
            if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) { [pscustomobject]@{ assets = @() } } else { throw }
        }
    } @($releaseApi, "BotBar/$version")
}

function Install-Update {
    $u = $script:update
    if (-not $u -or $script:installing -or $script:job) { return }
    # Without a published checksum the download can't be checked, so only offer the page.
    if (-not $exeInstall -or $u.Digest -notmatch '^sha256:[0-9a-fA-F]{64}$') { Start-Process $u.Page; return }
    $script:installing = $true
    $script:lastSignature = $null
    if ($portable) { $script:download = "$selfExe.download" }
    else {
        Remove-Item $updateTemp -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force $updateTemp | Out-Null
        $script:download = Join-Path $updateTemp 'BotBar-Setup.exe'
    }
    Start-Background 'download' $false {
        param($url, $out, $agent)
        $ErrorActionPreference = 'Stop'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest $url -OutFile $out -UseBasicParsing -TimeoutSec 120 -Headers @{ 'User-Agent' = $agent }
    } @($u.Url, $script:download, "BotBar/$version")
}

function Receive-Background {
    $j = $script:job
    if (-not $j -or -not $j.Handle.IsCompleted) { return }
    $script:job = $null
    $result = $null; $failure = $null
    try { $result = @($j.Ps.EndInvoke($j.Handle))[0] }
    catch { $failure = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message } }
    finally { $j.Ps.Dispose() }
    $script:lastSignature = $null
    if ($j.Kind -eq 'check') { Complete-Check $result $failure $j.Asked } else { Complete-Download $failure }
}

function Complete-Check($r, $failure, $asked) {
    $now = Get-Date
    if ($failure) {
        # Offline or GitHub unreachable: try again in an hour rather than tomorrow.
        $settings.LastUpdateCheck = $now.AddHours(-23).ToString('o'); Save-Settings
        Write-ErrorLog "Update check failed: $failure"
        if ($asked) { Show-Message "Couldn't check for updates.`n`n$failure" 'Warning' }
        return
    }
    $settings.LastUpdateCheck = $now.ToString('o'); Save-Settings
    # Only a release carrying this kind of exe (installed or portable), from this repo's own downloads, counts.
    $asset = @($r.assets | Where-Object { $_.name -eq $assetName -and "$($_.browser_download_url)" -like 'https://github.com/Nvnx/Botbar/releases/download/*' })[0]
    if ($r -and (Test-Newer $r.tag_name) -and $asset) {
        $script:update = @{
            Version = "$($r.tag_name)" -replace '^v'
            Url     = $asset.browser_download_url
            Digest  = "$($asset.digest)"
            Page    = if ("$($r.html_url)" -like 'https://github.com/Nvnx/Botbar/releases/*') { $r.html_url } else { $releasePage }
        }
        if ($asked) {
            $what = if ($exeInstall) { 'Install it now? BotBar restarts by itself.' } else { 'Open the download page?' }
            $answer = [Windows.MessageBox]::Show("BotBar $($script:update.Version) is available (you have $version).`n`n$what", 'BotBar', 'YesNo', 'Information')
            if ($answer -eq 'Yes') { Install-Update }
        }
    } else {
        $script:update = $null
        if ($asked) { Show-Message "BotBar is up to date (version $version)." }
    }
}

function Complete-Download($failure) {
    $file = $script:download
    $problem = $failure
    if (-not $problem) {
        # Must be a Windows program, and match the checksum GitHub publishes for the file.
        $head = [byte[]]::new(2)
        try { $fs = [IO.File]::OpenRead($file); [void]$fs.Read($head, 0, 2); $fs.Close() } catch {}
        if ([Text.Encoding]::ASCII.GetString($head) -ne 'MZ') { $problem = "the download isn't a program" }
        elseif ($script:update.Digest -notmatch '^sha256:([0-9a-fA-F]{64})$') {
            $problem = "the release has no published checksum to check it against"
        }
        elseif ((Get-FileHash $file -Algorithm SHA256).Hash -ne $Matches[1].ToUpper()) {
            $problem = "the download doesn't match its published checksum"
        }
    }
    if ($problem) {
        Remove-Item $file -ErrorAction SilentlyContinue
        $script:installing = $false
        $script:update.Failed = $true     # don't keep retrying an automatic install of a bad release
        Write-ErrorLog "Update to $($script:update.Version) failed: $problem"
        Show-Message "BotBar couldn't install the update: $problem.`n`nYou can download it from $releasePage" 'Warning'
        return
    }
    if ($setupInstall) {
        # The setup installs over this copy once it has quit, then starts the new version.
        $script:restartWith = $file
        $script:restartArgs = '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'
        $window.Close()
        return
    }
    try { Move-Item -Force $file $selfExe }
    catch {
        Remove-Item $file -ErrorAction SilentlyContinue
        $script:installing = $false
        $script:update.Failed = $true
        Write-ErrorLog "Update to $($script:update.Version) couldn't replace the exe: $($_.Exception.Message)"
        Show-Message "BotBar couldn't replace $selfExe.`n`n$($_.Exception.Message)" 'Warning'
        return
    }
    # The new exe unpacks the new scripts and starts them once this copy has let go of the single-instance lock.
    $script:restartWith = $selfExe
    $window.Close()
}

# Called every second: runs the daily check and, in Auto mode, installs once nothing is running.
function Update-Updates {
    Receive-Background
    if ($settings.UpdateMode -eq 'Off') { return }
    $last = try { [datetime]::Parse($settings.LastUpdateCheck) } catch { [datetime]::MinValue }
    if (-not $script:job -and ((Get-Date) - $last).TotalHours -ge 24) { Start-UpdateCheck }
    if ($settings.UpdateMode -eq 'Auto' -and $exeInstall -and $script:update -and -not $script:update.Failed -and
        $script:update.Digest -match '^sha256:[0-9a-fA-F]{64}$' -and
        $script:active -eq 0 -and -not $script:alerts -and -not $menu.IsOpen) { Install-Update }
}

# The line at the foot of the open list when a new version is out. Clicking it installs.
function New-UpdateRow {
    $label = if ($script:installing) { "Updating to BotBar $($script:update.Version)$([char]0x2026)" }
             elseif ($exeInstall) { "BotBar $($script:update.Version) is available $([char]0xB7) click to update" }
             else { "BotBar $($script:update.Version) is available $([char]0xB7) click to download" }
    $item = New-Object Windows.Controls.Border
    $item.Child = New-Text $label $colors.busy '0'
    $item.Padding = '8,4,8,4'
    $item.Margin = '0,4,0,0'
    $item.CornerRadius = 10
    $item.Background = [Windows.Media.Brushes]::Transparent
    $item.Cursor = [Windows.Input.Cursors]::Hand
    $item.Add_MouseEnter({ $this.Background = $brushes.ConvertFromString('#2A2A2A') })
    $item.Add_MouseLeave({ $this.Background = [Windows.Media.Brushes]::Transparent })
    $item.Add_MouseLeftButtonUp({ Install-Update })
    $item
}

# Brings a CLI session's terminal to the front: walks up from the claude process to the first
# ancestor that owns a window (Windows Terminal, the console host, VS Code, ...). Picking the
# right Windows Terminal tab is Start-TabFocus's job.
function Show-Terminal($procId, $procs) {
    if (-not $procs) { $procs = Get-ProcessTable }
    $id = $procId
    for ($hop = 0; $hop -lt 8 -and $id -and $procs[$id]; $hop++) {
        $hwnd = try { (Get-Process -Id $id -ErrorAction Stop).MainWindowHandle } catch { [IntPtr]::Zero }
        if ($hwnd -ne [IntPtr]::Zero) {
            if ([BotBar.Native]::IsIconic($hwnd)) { [void][BotBar.Native]::ShowWindow($hwnd, 9) }   # SW_RESTORE
            [void][BotBar.Native]::SetForegroundWindow($hwnd)
            return $true
        }
        $id = [int]$procs[$id].ParentProcessId
    }
    $false
}

# --- Windows Terminal tabs ---
# Run in a separate, hidden PowerShell: it detaches from its own console and attaches to the
# session's, which BotBar can't do to itself without losing its own console. It reads the console's
# title (what Windows Terminal shows on the tab) and selects the one tab with that title through
# UI Automation. If no tab or several tabs carry it, the console gets a unique title for a moment
# so the tab can be told apart, and the old title goes back unless the program has set a newer one.
# Exit codes: 0 tab selected, 2 Windows Terminal not running, 3 can't attach to the session's
# console, 4 no matching tab (a classic console window, VS Code, a renamed tab, ...), 5 error.
$tabHelper = @'
param([int]$TargetPid)
$ErrorActionPreference = 'Stop'
try {
    if (-not (Get-Process WindowsTerminal -ErrorAction SilentlyContinue)) { exit 2 }
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    Add-Type -Namespace BotBarTab -Name Native -MemberDefinition @"
[DllImport("kernel32.dll")] public static extern bool FreeConsole();
[DllImport("kernel32.dll")] public static extern bool AttachConsole(uint pid);
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern int GetConsoleTitleW(System.Text.StringBuilder title, int size);
[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool SetConsoleTitleW(string title);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, System.Text.StringBuilder name, int max);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
"@
    $N = [BotBarTab.Native]
    $A = [Windows.Automation.AutomationElement]
    $windows = New-Object Windows.Automation.PropertyCondition ($A::ClassNameProperty), 'CASCADIA_HOSTING_WINDOW_CLASS'
    $tabItems = New-Object Windows.Automation.PropertyCondition ($A::ControlTypeProperty), ([Windows.Automation.ControlType]::TabItem)
    function Get-Tabs {
        foreach ($w in $A::RootElement.FindAll('Children', $windows)) {
            foreach ($t in $w.FindAll('Descendants', $tabItems)) { [pscustomobject]@{ Window = $w; Tab = $t; Name = $t.Current.Name } }
        }
    }
    # Spinner glyphs and other decoration at the start of a title come and go; compare what follows.
    function Get-Plain([string]$s) { ($s -replace '^[^\p{L}\p{N}]+', '').Trim() }
    function Get-Title { $sb = New-Object Text.StringBuilder 1024; [void]$N::GetConsoleTitleW($sb, $sb.Capacity); $sb.ToString() }
    function Select-Tab($m) {
        $m.Tab.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        $hwnd = [IntPtr]$m.Window.Current.NativeWindowHandle
        if ($N::IsIconic($hwnd)) { [void]$N::ShowWindow($hwnd, 9) }
        [void]$N::SetForegroundWindow($hwnd)
    }

    [void]$N::FreeConsole()
    if (-not $N::AttachConsole([uint32]$TargetPid)) { exit 3 }
    # A classic console window has no tabs. Terminals (Windows Terminal, VS Code) show a PseudoConsoleWindow.
    $class = New-Object Text.StringBuilder 256
    [void]$N::GetClassName($N::GetConsoleWindow(), $class, $class.Capacity)
    if ($class.ToString() -eq 'ConsoleWindowClass') { exit 4 }
    $title = Get-Title
    $plain = Get-Plain $title
    $hits = @(Get-Tabs | Where-Object { $plain -and (Get-Plain $_.Name) -eq $plain })
    if ($hits.Count -eq 1) { Select-Tab $hits[0]; exit 0 }

    $marker = 'BotBar-' + [guid]::NewGuid().ToString('N')
    [void]$N::SetConsoleTitleW($marker)
    try {
        $deadline = (Get-Date).AddMilliseconds(1000)
        while ((Get-Date) -lt $deadline) {
            $hit = @(Get-Tabs | Where-Object Name -eq $marker)
            if ($hit) { Select-Tab $hit[0]; exit 0 }
            Start-Sleep -Milliseconds 60
        }
    } finally {
        if ((Get-Title) -eq $marker) { [void]$N::SetConsoleTitleW($title) }
    }
    exit 4
} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 5 }
'@
$script:tabFocus = @()   # helpers still looking for a tab

# Selects the Windows Terminal tab holding this process's console, after the window has already been
# brought up the usual way (which stays as it is when no tab matches). Runs in the background.
function Start-TabFocus($procId) {
    if (-not $procId -or -not (Get-Process WindowsTerminal -ErrorAction SilentlyContinue)) { return }
    # An earlier helper still looking is left to finish (it gives back a title it changed): stopping
    # it part way could leave the tab named BotBar-... It gives up within about two seconds.
    $command = "& { $tabHelper } $([int]$procId)"
    $si = New-Object Diagnostics.ProcessStartInfo "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe",
        ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command)))
    $si.UseShellExecute = $false
    $si.CreateNoWindow = $true
    # Its output goes to pipes, so nothing it prints can end up in the session's terminal.
    $si.RedirectStandardOutput = $true
    $si.RedirectStandardError = $true
    try {
        $p = [Diagnostics.Process]::Start($si)
        [void]$p.StandardOutput.ReadToEndAsync()
        $p | Add-Member NoteProperty ErrorText $p.StandardError.ReadToEndAsync()
        # BotBar just had the click, so it may hand the helper the right to raise the terminal window.
        [void][BotBar.Native]::AllowSetForegroundWindow($p.Id)
        $script:tabFocus = @($script:tabFocus) + $p
    } catch { Write-ErrorLog "Couldn't look for the terminal tab: $($_.Exception.Message)" }
}

# Called every second: notes a helper that failed outright. Not finding a tab is normal.
function Receive-TabFocus {
    if (-not $script:tabFocus) { return }
    $done = @($script:tabFocus | Where-Object HasExited)
    $script:tabFocus = @($script:tabFocus | Where-Object { -not $_.HasExited })
    foreach ($p in $done) {
        if ($p.ExitCode -eq 5) { Write-ErrorLog "Couldn't select the terminal tab: $("$($p.ErrorText.Result)".Trim())" }
        $p.Dispose()
    }
}

function Get-ProcessTable {
    $procs = @{}
    foreach ($p in Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CommandLine, CreationDate -ErrorAction SilentlyContinue) { $procs[[int]$p.ProcessId] = $p }
    $procs
}

# A WSL session's PID is a Linux one, so there's no Windows process to start from. Instead this
# brings up the window of a wsl.exe (or a distro launcher such as ubuntu.exe) for that distro:
# ones that name it come first, then plain "wsl" (which may be the default distro), newest first.
# With several windows on the same distro it can't tell which one holds the session.
function Show-WslTerminal($distro) {
    $procs = Get-ProcessTable
    $launcher = ($distro -replace '[^A-Za-z0-9]', '') + '.exe'
    $named = '(^|\s)(-d|--distribution)\s+"?' + [regex]::Escape($distro) + '"?(\s|$)'
    $candidates = foreach ($p in $procs.Values) {
        # Skip BotBar's own wsl.exe calls; its window is the notch.
        if ([int]$p.ParentProcessId -eq $PID) { continue }
        $rank = if ($p.Name -eq $launcher) { 0 }
                elseif ($p.Name -eq 'wsl.exe' -and "$($p.CommandLine)" -match $named) { 0 }
                elseif ($p.Name -eq 'wsl.exe' -and "$($p.CommandLine)" -notmatch '(^|\s)(-d|--distribution)\s') { 1 }
                else { continue }
        [pscustomobject]@{ Id = [int]$p.ProcessId; Rank = $rank; Started = $p.CreationDate }
    }
    foreach ($c in @($candidates | Sort-Object Rank, @{ Expression = 'Started'; Descending = $true })) {
        if (Show-Terminal $c.Id $procs) { return $c.Id }
    }
}

function Play-Sound($state) {
    if (-not $settings.Sound) { return }
    try { $players[$state].Play() } catch {}
}

# --- Animation ---
$easeOut = New-Object Windows.Media.Animation.ExponentialEase
$easeOut.Exponent = 5
function Move-To($target, $property, $to, $ms) {
    $a = New-Object Windows.Media.Animation.DoubleAnimation ([double]$to), ([TimeSpan]::FromMilliseconds($ms))
    $a.EasingFunction = $easeOut
    $target.BeginAnimation($property, $a)
}

# Each panel sits at full size inside a clipped box. Opening grows the box to fit while the
# content fades in, so the notch widens smoothly and the text never stretches or reflows.
# -Refit resizes an already-open box after its rows changed.
function Set-Open($panel, $open, [switch]$Refit) {
    $box = $panel.Parent.Parent
    $open = [bool]$open
    $changed = [bool]$box.Tag -ne $open
    if (-not $changed -and -not ($Refit -and $open)) { return }
    $box.Tag = $open
    $w = 0; $h = 0
    if ($open) {
        $panel.Measure((New-Object Windows.Size ([double]::PositiveInfinity), ([double]::PositiveInfinity)))
        $w = $panel.DesiredSize.Width; $h = $panel.DesiredSize.Height
        [Windows.Controls.Canvas]::SetLeft($panel, -$w / 2)
    }
    $ms = if ($open) { 420 } else { 300 }
    Move-To $box ([Windows.FrameworkElement]::WidthProperty) $w $ms
    Move-To $box ([Windows.FrameworkElement]::HeightProperty) $h $ms
    if ($changed) { Move-To $panel ([Windows.UIElement]::OpacityProperty) ([int]$open) $(if ($open) { 380 } else { 160 }) }
}
$alertsPanel.Opacity = 0
$details.Opacity = 0

$script:lastSignature = $null
$script:info   = @{}    # session id -> @{ State; TurnStart; Unseen }, remembered between refreshes
$script:alerts = @()    # sessions that just finished or started waiting, shown for a few seconds
$script:active = 0      # sessions in progress or waiting
$script:unseen = 0      # sessions that finished and have not been looked at
$script:lastActivity = Get-Date
function Update-Bar {
    $all = @(Get-Sessions)
    $now = Get-Date

    $present = @{}
    foreach ($s in $all) {
        $present[$s.Id] = $true
        $i = $script:info[$s.Id]
        if (-not $i) {
            $i = @{ State = $s.State; TurnStart = $(if ($s.State -ne 'done') { $s.Since }); Unseen = $false }
            $script:info[$s.Id] = $i
        } else {
            if ($s.State -eq 'busy') {
                if ($i.State -eq 'done') { $i.TurnStart = $s.Since }
                $i.Unseen = $false
            }
            if ($i.State -ne $s.State -and $s.State -ne 'busy') {
                if ($s.State -eq 'done') {
                    $i.Unseen = $true
                    if ($i.TurnStart) { $s.Took = Format-Span ($s.Since - $i.TurnStart) }
                }
                $s.Unseen = $i.Unseen
                $script:alerts = @($script:alerts | Where-Object { $_.Session.Id -ne $s.Id }) + @{ Session = $s; Until = $now.AddSeconds($alertSeconds) }
                Play-Sound $s.State
            }
            $i.State = $s.State
        }
        $s.Unseen = $i.Unseen
    }
    foreach ($id in @($script:info.Keys)) { if (-not $present[$id]) { $script:info.Remove($id) } }

    $script:alerts = @($script:alerts | Where-Object { $_.Until -gt $now })
    $script:active = @($all | Where-Object State -ne 'done').Count
    $script:unseen = @($all | Where-Object Unseen).Count

    # Activity = something running or waiting right now, or the most recent status change.
    if ($script:active -gt 0 -or $script:alerts) { $script:lastActivity = $now }
    else {
        $latest = ($all | Measure-Object Since -Maximum).Maximum
        if ($latest) {
            $changed = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$latest).LocalDateTime
            if ($changed -gt $script:lastActivity) { $script:lastActivity = $changed }
        }
    }

    $sessions = @($all | Where-Object { $settings.ShowDone -or $_.State -ne 'done' } |
        Sort-Object @{ Expression = { $order.IndexOf($_.State) } }, @{ Expression = 'Since'; Descending = $true })
    $signature = (@($sessions | ForEach-Object { "$($_.State)|$($_.Unseen)|$($_.Name)|$($_.Age)|$($_.Reason)" }) +
                  @($script:alerts | ForEach-Object { "alert|$($_.Session.Id)|$($_.Session.State)" }) +
                  @("update|$($script:update.Version)|$($script:installing)")) -join "`n"
    if ($signature -eq $script:lastSignature) { return }
    $script:lastSignature = $signature

    # Alert rows are left in place while the panel closes, so it can animate shut.
    if ($script:alerts) {
        $alertsPanel.Children.Clear()
        foreach ($a in $script:alerts) { [void]$alertsPanel.Children.Add((New-Row $a.Session (Get-AlertStatus $a.Session))) }
    }

    $summary.Children.Clear()
    $details.Children.Clear()

    if (-not $sessions) {
        [void]$summary.Children.Add((New-Dot 'none'))
        $text = if ($settings.ShowDone) { 'No sessions' } else { 'Nothing in progress' }
        [void]$details.Children.Add((New-Text $text '#888888' '8,0,8,6'))
    } elseif ($sessions.Count -le $maxDots) {
        # One dot per session, in the same order as the list.
        foreach ($s in $sessions) {
            $dot = New-Dot (Get-Tone $s)
            $dot.Margin = '4,4,4,4'
            [void]$summary.Children.Add($dot)
        }
    } else {
        foreach ($state in $order) {
            $count = @($sessions | Where-Object State -eq $state).Count
            if (-not $count) { continue }
            $chip = New-Object Windows.Controls.StackPanel
            $chip.Orientation = 'Horizontal'
            $chip.Margin = '6,0,6,0'
            [void]$chip.Children.Add((New-Dot $state))
            [void]$chip.Children.Add((New-Text $count '#FFFFFF' '6,0,0,0'))
            [void]$summary.Children.Add($chip)
        }
    }

    foreach ($s in $sessions) { [void]$details.Children.Add((New-Row $s (Get-Status $s))) }
    if ($script:update) { [void]$details.Children.Add((New-UpdateRow)) }

    Set-Open $alertsPanel $script:alerts -Refit
    Set-Open $details $detailsBox.Tag -Refit
}

# --- Placement ---
function Get-Screen {
    $all = [System.Windows.Forms.Screen]::AllScreens
    $match = $all | Where-Object DeviceName -eq $settings.Monitor | Select-Object -First 1
    if ($match) { $match } else { [System.Windows.Forms.Screen]::PrimaryScreen }
}

# The entries of the Screen menu: the main screen, whichever that is, then each screen from left to
# right. A chosen screen that is unplugged stays listed, and the notch goes back when it returns.
function Get-ScreenChoices($screens, $saved) {
    [pscustomobject]@{ Label = 'Main screen'; Device = ''; Checked = -not $saved; Connected = $true }
    foreach ($s in @($screens | Sort-Object { $_.Bounds.X }, { $_.Bounds.Y })) {
        $label = "Screen $($s.DeviceName -replace '^.*?(\d+)$', '$1'): $($s.Bounds.Width) x $($s.Bounds.Height)$(if ($s.Primary) { ' (main)' })"
        [pscustomobject]@{ Label = $label; Device = $s.DeviceName; Checked = $s.DeviceName -eq $saved; Connected = $true }
    }
    if ($saved -and @($screens | ForEach-Object { $_.DeviceName }) -notcontains $saved) {
        [pscustomobject]@{ Label = "Screen $($saved -replace '^.*?(\d+)$', '$1') (not connected)"; Device = $saved; Checked = $true; Connected = $false }
    }
}

function Get-Scale {   # screen pixels per WPF unit
    $source = [Windows.PresentationSource]::FromVisual($window)
    if ($source) { $source.CompositionTarget.TransformToDevice.M11 } else { 1 }
}

# Put the window at $winLeft with the pill anchored $anchor units from the window's left edge.
# Anchor in the middle = grows evenly both ways; at an edge = grows away from that edge.
function Set-Anchor($winLeft, $anchor) {
    $anchor = [math]::Max(0, [math]::Min($windowWidth, $anchor))
    $window.Left = $winLeft
    $padLeft.Width  = New-Object Windows.GridLength $anchor, ([Windows.GridUnitType]::Star)
    $padRight.Width = New-Object Windows.GridLength ($windowWidth - $anchor), ([Windows.GridUnitType]::Star)
}

# Centre the pill on $centre, keeping the whole window on the monitor that spans $left..$left+$width.
function Set-Centre($centre, $left, $width) {
    $winLeft = [math]::Max($left, [math]::Min($left + $width - $windowWidth, $centre - $windowWidth / 2))
    Set-Anchor $winLeft ($centre - $winLeft)
}

# Position is Left / Center / Right, or Custom with Offset = where the notch's centre sits
# across the monitor (0 to 1).
function Set-Position {
    if ($script:dragging) { return }
    $scale = Get-Scale
    $screen = Get-Screen
    if (-not $screen) { return }
    $script:placedOn = "$($screen.DeviceName) $($screen.Bounds)"
    $b = $screen.Bounds
    $left = $b.X / $scale; $width = $b.Width / $scale; $edge = 48
    $window.Top = $b.Y / $scale
    switch ($settings.Position) {
        'Left'   { Set-Anchor ($left + $edge) 0 }
        'Right'  { Set-Anchor ($left + $width - $edge - $windowWidth) $windowWidth }
        'Custom' { Set-Centre ($left + $width * $settings.Offset) $left $width }
        default  { Set-Centre ($left + $width / 2) $left $width }
    }
}

# Called every second: puts the notch back in place when its screen is plugged in, unplugged, moved
# or changes resolution.
$script:placedOn = $null
function Update-Screen {
    $screen = Get-Screen
    if ($screen -and "$($screen.DeviceName) $($screen.Bounds)" -ne $script:placedOn) { Set-Position }
}

# True when the app in front on the screen with these bounds is fullscreen: a game, a video, a
# slideshow. It needn't have the focus, so clicking on another screen, or presenting with the notes
# on one, changes nothing. $windows come front to back, as GetWindows gives them.
function Test-ScreenCovered($windows, $bounds) {
    foreach ($w in $windows) {
        if ($w.Overlay -and -not $w.Foreground) { continue }
        $covers = $w.Left -le $bounds.Left -and $w.Top -le $bounds.Top -and $w.Right -ge $bounds.Right -and $w.Bottom -ge $bounds.Bottom
        if ($covers -and $w.Class -notin 'Progman', 'WorkerW') {
            # Where there is no taskbar a maximised window covers the screen too, but its frame
            # hangs over the edges; a fullscreen one fits exactly.
            return -not ($w.Maximized -and $w.Top -lt $bounds.Top)
        }
        # The taskbar, a volume popup, a picture-in-picture video: above everything, but not the app in front
        if ($w.Topmost) { continue }
        # Anything else on this screen is the app in front (or the desktop). A maximised window on
        # the next screen hangs over by a few pixels, which doesn't count.
        $across = [math]::Min($w.Right, $bounds.Right) - [math]::Max($w.Left, $bounds.Left)
        $down   = [math]::Min($w.Bottom, $bounds.Bottom) - [math]::Max($w.Top, $bounds.Top)
        if ($across -gt 40 -and $down -gt 40) { return $false }
    }
    $false
}

function Test-Fullscreen {
    $screen = Get-Screen
    [bool]($screen -and (Test-ScreenCovered ([BotBar.Native]::GetWindows($PID)) $screen.Bounds))
}

# Tucking: the notch narrows and slides up off the top edge of the screen (and back down).
$squeeze = New-Object Windows.Media.ScaleTransform
$slide   = New-Object Windows.Media.TranslateTransform
$tuck    = New-Object Windows.Media.TransformGroup
$tuck.Children.Add($squeeze); $tuck.Children.Add($slide)
$pill.RenderTransform = $tuck
$pill.RenderTransformOrigin = '0.5,0'
$script:tucked = $false
function Set-Tucked($away) {
    if ($script:tucked -eq $away) { return }
    $script:tucked = $away
    $time = [TimeSpan]::FromMilliseconds($(if ($away) { 450 } else { 220 }))
    $ease = New-Object Windows.Media.Animation.CubicEase
    $ease.EasingMode = if ($away) { 'EaseIn' } else { 'EaseOut' }
    $y = New-Object Windows.Media.Animation.DoubleAnimation ($(if ($away) { -($pill.ActualHeight + 4) } else { 0 })), $time
    $x = New-Object Windows.Media.Animation.DoubleAnimation ($(if ($away) { 0.3 } else { 1 })), $time
    $y.EasingFunction = $ease; $x.EasingFunction = $ease
    $slide.BeginAnimation([Windows.Media.TranslateTransform]::YProperty, $y)
    $squeeze.BeginAnimation([Windows.Media.ScaleTransform]::ScaleXProperty, $x)
}

# Hidden under fullscreen apps; small and dim while nothing is in progress, waiting or unseen;
# tucked away entirely once nothing has happened for a while. Hovering always brings it back.
$script:hidden = $false
$script:faded = $false
function Update-Look {
    $fullscreen = -not $menu.IsOpen -and (Test-Fullscreen)
    $script:hidden = $settings.HideFullscreen -and $fullscreen
    $window.Opacity = if ($script:hidden) { 0 } else { 1 }
    # A fullscreen app that takes the foreground can end up above us even though we are topmost
    # (setting Topmost again is a no-op in WPF), so push back to the top of the topmost band.
    if ($fullscreen -and -not $script:hidden) {
        $hwnd = (New-Object Windows.Interop.WindowInteropHelper $window).Handle
        # HWND_TOPMOST; SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE
        [void][BotBar.Native]::SetWindowPos($hwnd, [IntPtr]::new(-1), 0, 0, 0, 0, 0x13)
    }
    $resting = $script:active -eq 0 -and $script:unseen -eq 0 -and -not $script:alerts -and
               -not $detailsBox.Tag -and -not $menu.IsOpen -and -not $script:dragging
    $faded = [bool]($settings.FadeIdle -and $resting)
    if ($faded -ne $script:faded) {
        $script:faded = $faded
        Move-To $pill ([Windows.UIElement]::OpacityProperty) $(if ($faded) { 0.45 } else { 1 }) 300
        $to = if ($faded) { New-Object Windows.Thickness 10, 2, 10, 3 } else { New-Object Windows.Thickness 18, 5, 18, 7 }
        $pad = New-Object Windows.Media.Animation.ThicknessAnimation $to, ([TimeSpan]::FromMilliseconds(300))
        $pad.EasingFunction = $easeOut
        $pill.BeginAnimation([Windows.Controls.Border]::PaddingProperty, $pad)
    }

    # BOTBAR_TUCK_SECONDS shortens the wait, for testing.
    $limit = if ($env:BOTBAR_TUCK_SECONDS) { [double]$env:BOTBAR_TUCK_SECONDS } else { 60 * $settings.HideAfterMinutes }
    Set-Tucked ($resting -and $limit -gt 0 -and ((Get-Date) - $script:lastActivity).TotalSeconds -ge $limit)
}

# --- Dragging: slide along the top edge of any monitor ---
$script:dragStart = $null
$script:dragging = $false
$pill.Add_MouseLeftButtonDown({ if (-not $settings.Locked) { $script:dragStart = [System.Windows.Forms.Cursor]::Position } })
$pill.Add_MouseMove({
    if (-not $script:dragStart) { return }
    $c = [System.Windows.Forms.Cursor]::Position
    if (-not $script:dragging) {
        if ($_.LeftButton -ne 'Pressed') { $script:dragStart = $null; return }
        if ([math]::Abs($c.X - $script:dragStart.X) + [math]::Abs($c.Y - $script:dragStart.Y) -lt 6) { return }
        # Capturing the mouse also keeps the release from counting as a click on a session row.
        $script:dragging = $true
        Set-Open $details $false
        [void]$pill.CaptureMouse()
    }
    $scale = Get-Scale
    $b = [System.Windows.Forms.Screen]::FromPoint($c).Bounds
    $window.Top = $b.Y / $scale
    Set-Centre ($c.X / $scale) ($b.X / $scale) ($b.Width / $scale)
})
$pill.Add_MouseLeftButtonUp({
    $script:dragStart = $null
    if (-not $script:dragging) { return }
    $script:dragging = $false
    $pill.ReleaseMouseCapture()
    $c = [System.Windows.Forms.Cursor]::Position
    $screen = [System.Windows.Forms.Screen]::FromPoint($c)
    $b = $screen.Bounds
    $settings.Monitor = $screen.DeviceName
    $settings.Position = 'Custom'
    $settings.Offset = [math]::Round([math]::Max(0, [math]::Min(1, ($c.X - $b.X) / $b.Width)), 4)
    Save-Settings
    Set-Position
})

# --- Bug reports: a small window that sends a log, with an optional note and email, to nvnx.dev ---
# BOTBAR_BUG_API points it somewhere else, for testing with a fake server.
$bugReportApi  = if ($env:BOTBAR_BUG_API) { $env:BOTBAR_BUG_API } else { 'https://nvnx.dev/api/bug-report' }
$bugMessageMax = 4000      # characters
$bugContactMax = 200
$bugLogMax     = 60000
$bugBodyMax    = 100000    # bytes
$script:report       = $null   # the open report window and its controls
$script:reportDraft  = $null   # note and email, kept if the window is closed while sending
$script:reportSend   = $null   # the send running in the background

# Takes the profile path, account name and computer name out of text that leaves the PC.
function Hide-Names([string]$text) {
    if (-not $text) { return $text }
    $homes = @(@($env:USERPROFILE, [Environment]::GetFolderPath('UserProfile')) |
        Where-Object { $_ -and $_.Length -gt 3 } | ForEach-Object { $_.TrimEnd('\', '/') } |
        Select-Object -Unique | Sort-Object { $_.Length } -Descending)
    foreach ($h in $homes) {
        # As written, with forward slashes, and with doubled backslashes as JSON writes it
        foreach ($form in $h, ($h -replace '\\', '/'), ($h -replace '\\', '\\')) {
            $text = [regex]::Replace($text, [regex]::Escape($form), '<profile>', 'IgnoreCase')
        }
    }
    # Other spellings of a user folder, such as the short NAME~1 form
    $text = [regex]::Replace($text, '(?i)\b(users(?:\\{1,2}|/))[^\\/\r\n"''<>:]+', '$1<user>')
    $names = @(@{ Name = $env:USERNAME; As = '<user>' })
    foreach ($h in $homes) { $names += @{ Name = (Split-Path $h -Leaf); As = '<user>' } }
    $names += @{ Name = $env:COMPUTERNAME; As = '<computer>' }, @{ Name = $env:USERDOMAIN; As = '<computer>' }
    foreach ($n in $names) {
        if ("$($n.Name)".Length -gt 1) {
            $text = [regex]::Replace($text, '(?<![^\W_])' + [regex]::Escape($n.Name) + '(?![^\W_])', $n.As, 'IgnoreCase')
        }
    }
    $text
}

# BotBar, Windows and display details, then the end of the error log.
function Get-ReportLog {
    $build = if ($portable) { 'portable exe' } elseif ($exeInstall) { 'installed exe' } else { 'script' }
    $lines = @("BotBar $version ($build)")
    $os = [Environment]::OSVersion.Version
    try {
        $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $number = [int]$cv.CurrentBuildNumber
        $lines += "Windows $(if ($number -ge 22000) { 11 } else { $os.Major }) $($cv.DisplayVersion) (version $($os.Major).$($os.Minor).$number.$($cv.UBR))"
    } catch { $lines += "Windows (version $os)" }
    try { $lines += 'Display scale: {0}%' -f [math]::Round([Windows.Media.VisualTreeHelper]::GetDpi($window).DpiScaleX * 100) } catch {}
    $screens = @([System.Windows.Forms.Screen]::AllScreens)
    $lines += "Monitors: $($screens.Count)"
    $i = 0
    foreach ($s in $screens) {
        $i++
        $b = $s.Bounds
        $lines += "  ${i}: $($b.Width)x$($b.Height) at $($b.X),$($b.Y)$(if ($s.Primary) { ' (primary)' })"
    }
    $codex = try { if (Test-CodexHooks) { 'on' } else { 'off' } } catch { 'unknown' }
    $lines += "Position: $($settings.Position); updates: $($settings.UpdateMode); Codex tracking: $codex; WSL tracking: $(if (-not (Test-WslInstalled)) { 'no WSL' } elseif ($settings.Wsl) { 'on' } else { 'off' })"
    $lines += '', '--- error log ---'
    $head = ($lines -join "`n") + "`n"
    $errors = ''
    if (Test-Path $errorLogPath) {
        try { $errors = [IO.File]::ReadAllText($errorLogPath) } catch { $errors = '(the error log could not be read)' }
    }
    # Names are hidden before trimming, so a cut can't leave half a path unrecognised
    $errors = Hide-Names $errors
    if (-not "$errors".Trim()) { $errors = 'no errors logged' }
    $room = $bugLogMax - $head.Length
    if ($errors.Length -gt $room) { $errors = $errors.Substring($errors.Length - $room) }
    $head + $errors
}

# The JSON to send, as UTF-8. The oldest log text is dropped if it is too large.
function New-ReportBody($message, $log, $contact) {
    $mark = "--- error log ---`n"
    $ver = "$version"
    if ($ver.Length -gt 40) { $ver = $ver.Substring(0, 40) }
    while ($true) {
        $json = [ordered]@{ app = 'BotBar'; version = $ver; message = $message; log = $log; contact = $contact } | ConvertTo-Json -Compress
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        if ($bytes.Length -le $bugBodyMax -or -not $log) { return ,$bytes }
        # A character is at most 6 bytes of JSON, so this never drops too much
        $cut = [math]::Max(1, [math]::Floor(($bytes.Length - $bugBodyMax) / 6))
        $at = $log.IndexOf($mark)
        $from = if ($at -ge 0) { $at + $mark.Length } else { 0 }
        if ($log.Length - $from -gt $cut) { $log = $log.Substring(0, $from) + $log.Substring($from + $cut) }
        elseif ($log.Length -gt $cut) { $log = $log.Substring($cut) }
        else { $log = '' }
    }
}

# Posts the report on a background runspace so the bar never freezes; a timer on the
# report window collects the answer. Gives '' once the server has accepted it, else text to show.
function Start-ReportSend($bytes) {
    $ps = [powershell]::Create()
    [void]$ps.AddScript({
        param($url, $body, $agent)
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        function Read-Reply($response) {
            try {
                $reader = New-Object IO.StreamReader ($response.GetResponseStream(), [Text.Encoding]::UTF8)
                try { $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Close() }
            } catch { $null }
        }
        function Get-ServerError($reply) {
            $e = $reply.error
            if ($e -is [string] -and $e.Trim()) { $e = $e.Trim(); if ($e.Length -gt 300) { $e.Substring(0, 300) } else { $e } }
        }
        try {
            $req = [Net.HttpWebRequest]::Create($url)
            $req.Method = 'POST'
            $req.ContentType = 'application/json'
            $req.UserAgent = $agent
            $req.Timeout = 20000
            $req.ReadWriteTimeout = 20000
            $req.ContentLength = $body.Length
            $stream = $req.GetRequestStream()
            $stream.Write($body, 0, $body.Length)
            $stream.Close()
            $res = $req.GetResponse()
            try { $code = [int]$res.StatusCode; $reply = Read-Reply $res } finally { $res.Close() }
            if ($code -eq 201 -and $reply.ok -is [bool] -and $reply.ok) { return @{ Error = '' } }
            $said = Get-ServerError $reply
            if ($said) { @{ Error = $said } } else { @{ Error = "The server didn't confirm that it received the report." } }
        } catch {
            $ex = $_.Exception
            while ($ex -and $ex -isnot [Net.WebException] -and $ex.InnerException) { $ex = $ex.InnerException }
            if ($ex -is [Net.WebException] -and $ex.Response) {
                $code = [int]$ex.Response.StatusCode
                $said = Get-ServerError (Read-Reply $ex.Response)
                $ex.Response.Close()
                if ($said) { @{ Error = $said } } else { @{ Error = "The server couldn't take the report (error $code)." } }
            } elseif ($ex -is [Net.WebException]) {
                @{ Error = "Couldn't reach the server. Check your internet connection."; Detail = $ex.Message }
            } else {
                @{ Error = 'Something went wrong while sending the report.'; Detail = $_.Exception.Message }
            }
        }
    })
    [void]$ps.AddArgument($bugReportApi)
    [void]$ps.AddArgument($bytes)
    [void]$ps.AddArgument("BotBar/$version")
    $script:reportSend = @{ Ps = $ps; Handle = $ps.BeginInvoke() }
    $poll = New-Object Windows.Threading.DispatcherTimer
    $poll.Interval = [TimeSpan]::FromMilliseconds(150)
    $poll.Add_Tick({ if ($script:reportSend.Handle.IsCompleted) { $this.Stop(); Complete-ReportSend } })
    $poll.Start()
}

function Complete-ReportSend {
    $j = $script:reportSend
    $script:reportSend = $null
    $result = $null
    try { $result = @($j.Ps.EndInvoke($j.Handle))[0] } catch { $result = @{ Error = 'Something went wrong while sending the report.'; Detail = $_.Exception.Message } }
    finally { $j.Ps.Dispose() }
    if (-not $result) { $result = @{ Error = 'Something went wrong while sending the report.' } }
    $error_ = "$($result.Error)"
    if ($error_) { Write-ErrorLog "Bug report not sent: $error_$(if ($result.Detail) { " ($($result.Detail))" })" }
    else { $script:reportDraft = $null }
    $r = $script:report
    if ($r) { & $r.Done $error_ }
    elseif ($error_) { Show-Message "Your bug report wasn't sent: $error_`n`nOpen Report a bug to try again." 'Warning' }
    else { Show-Message 'Your bug report was sent. Thank you!' }
}

function Get-CleanText([string]$text) {
    ([regex]::Replace("$text", '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', '') -replace "`r`n", "`n").Trim()
}

# Open the report window, or bring the open one forward.
function Show-ReportWindow {
    if ($script:report) { $w = $script:report.Window; $w.WindowState = 'Normal'; [void]$w.Activate(); return }
    [xml]$x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Report a bug" Width="360" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False"
        WindowStartupLocation="CenterScreen" Background="#141414" Foreground="#FFFFFF"
        FontFamily="Segoe UI" FontSize="13" UseLayoutRounding="True">
  <Window.Resources>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#1F1F1F"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="CaretBrush" Value="#FFFFFF"/>
      <Setter Property="SelectionBrush" Value="#4DA3FF"/>
      <Setter Property="BorderBrush" Value="#333333"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="6,5"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="4">
              <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" Focusable="False"
                            HorizontalScrollBarVisibility="Hidden" VerticalScrollBarVisibility="Hidden"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="IsKeyboardFocused" Value="True">
          <Setter Property="BorderBrush" Value="#4DA3FF"/>
        </Trigger>
        <Trigger Property="IsReadOnly" Value="True">
          <Setter Property="Foreground" Value="#B8B8B8"/>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="Button">
      <Setter Property="FontFamily" Value="Segoe UI Semibold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="{TemplateBinding Background}" CornerRadius="4" Padding="14,5">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <StackPanel Margin="16,10,16,16">
    <TextBlock Text="Send a bug report" FontFamily="Segoe UI Semibold" FontSize="16"/>
    <TextBlock Text="A log is included. A note helps us find the problem." Foreground="#B8B8B8" FontSize="12" Margin="0,2,0,12"/>
    <Grid>
      <TextBox Name="Note" Height="76" TextWrapping="Wrap" AcceptsReturn="True" AcceptsTab="False"/>
      <TextBlock Name="NoteHint" Text="What happened? (optional)" Foreground="#7A7A7A" IsHitTestVisible="False" Margin="9,6,0,0"/>
    </Grid>
    <Grid Margin="0,8,0,0">
      <TextBox Name="Contact"/>
      <TextBlock Name="ContactHint" Text="Email, if you'd like a reply (optional)" Foreground="#7A7A7A" IsHitTestVisible="False" Margin="9,6,0,0"/>
    </Grid>
    <TextBlock Foreground="#7A7A7A" FontSize="11" TextWrapping="Wrap" Margin="0,10,0,0"
               Text="Sends your note, email and a log to nvnx.dev: BotBar and Windows versions, displays, a few settings and recent errors. Your user, profile folder and PC names are hidden."/>
    <TextBlock Name="Status" FontSize="12" TextWrapping="Wrap" Margin="0,10,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
      <Button Name="Cancel" Content="Cancel" Background="#141414" Foreground="#B8B8B8" Margin="0,0,6,0"/>
      <Button Name="Send" Content="Send report" Background="#2B7FD9" Foreground="#FFFFFF"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $x))
    $r = @{ Window = $w }
    foreach ($n in 'Note', 'NoteHint', 'Contact', 'ContactHint', 'Status', 'Cancel', 'Send') { $r[$n] = $w.FindName($n) }
    $r.Colors = @{ Send = '#2B7FD9'; SendLit = '#4DA3FF'; Cancel = '#141414'; CancelLit = '#262626'; Off = '#333333' }
    $script:report = $r

    # Dark title bar in the window's own colour (Windows 11; older versions ignore it)
    $w.Add_SourceInitialized({
        $hwnd = (New-Object Windows.Interop.WindowInteropHelper $this).Handle
        foreach ($a in @(@(20, 1), @(35, 0x141414), @(36, 0xB8B8B8), @(34, 0x333333))) {
            $v = [int]$a[1]
            try { [void][BotBar.Native]::DwmSetWindowAttribute($hwnd, $a[0], [ref]$v, 4) } catch {}
        }
        # No icon at all: a dialog frame with its icons cleared shows none in the title bar.
        # The window stays off the taskbar, which would otherwise show PowerShell's icon.
        try {
            [void][BotBar.Native]::SetWindowLong($hwnd, -20, ([BotBar.Native]::GetWindowLong($hwnd, -20) -bor 0x1))   # WS_EX_DLGMODALFRAME
            foreach ($size in 0, 1) { [void][BotBar.Native]::SendMessage($hwnd, 0x80, [IntPtr]$size, [IntPtr]::Zero) }   # WM_SETICON small, big
            [void][BotBar.Native]::SetWindowPos($hwnd, [IntPtr]::Zero, 0, 0, 0, 0, 0x27)   # NOSIZE|NOMOVE|NOZORDER|FRAMECHANGED
        } catch {}
    })

    $draft = if ($script:reportDraft) { $script:reportDraft } else { @('', '') }
    $r.Note.Text = $draft[0]
    $r.Contact.Text = $draft[1]
    $r.Note.Add_TextChanged({ $script:report.NoteHint.Visibility = if ($this.Text) { 'Collapsed' } else { 'Visible' } })
    $r.Contact.Add_TextChanged({ $script:report.ContactHint.Visibility = if ($this.Text) { 'Collapsed' } else { 'Visible' } })
    if ($r.Note.Text) { $r.NoteHint.Visibility = 'Collapsed' }
    if ($r.Contact.Text) { $r.ContactHint.Visibility = 'Collapsed' }
    # Put each hint exactly where the box draws its first character, so the cursor
    # sits right before the hint's first letter instead of over it.
    $w.Add_ContentRendered({
        $r = $script:report
        foreach ($pair in @(@($r.Note, $r.NoteHint), @($r.Contact, $r.ContactHint))) {
            try {
                $box, $hint = $pair
                $at = $box.GetRectFromCharacterIndex(0)
                if (-not $at.IsEmpty -and $at.Left -ge 0) { $hint.Margin = New-Object Windows.Thickness ($at.Left, $at.Top, 0, 0) }
            } catch {}
        }
    })

    $r.Say = {
        param($text, $color = '#B8B8B8')
        $s = $script:report.Status
        $s.Text = $text
        $s.Foreground = $brushes.ConvertFromString($color)
        $s.Visibility = if ($text) { 'Visible' } else { 'Collapsed' }
    }
    $r.Busy = {
        $b = $script:report.Send
        $b.IsEnabled = $false
        $b.Background = $brushes.ConvertFromString($script:report.Colors.Off)
        $b.Foreground = $brushes.ConvertFromString('#7A7A7A')
        & $script:report.Say "Sending$([char]0x2026)"
    }
    $r.Done = {
        param($problem)
        $c = $script:report
        if (-not $problem) {
            & $c.Say "$([char]0x2713)  Report sent. Thank you!" '#3DDC84'
            $c.Cancel.Content = 'Close'
            $c.Send.Visibility = 'Collapsed'
            $c.Note.IsReadOnly = $true
            $c.Contact.IsReadOnly = $true
            [void]$c.Cancel.Focus()
        } else {
            $c.Send.IsEnabled = $true
            $c.Send.Background = $brushes.ConvertFromString($c.Colors.Send)
            $c.Send.Foreground = $brushes.ConvertFromString('#FFFFFF')
            & $c.Say $problem '#FF8F8F'
        }
    }
    $r.Submit = {
        $c = $script:report
        if ($script:reportSend -or -not $c.Send.IsEnabled -or $c.Send.Visibility -ne 'Visible') { return }
        $note = Get-CleanText $c.Note.Text
        $who  = Get-CleanText $c.Contact.Text
        if ($note.Length -gt $bugMessageMax) { & $c.Say "The note is too long ($($note.Length) of $bugMessageMax characters)." '#FFB020'; return }
        if ($who.Length -gt $bugContactMax) { & $c.Say "The email is too long (limit $bugContactMax characters)." '#FFB020'; return }
        & $c.Busy
        try { $body = New-ReportBody $note (Get-ReportLog) $who }
        catch {
            Write-ErrorLog "Bug report not prepared: $($_.Exception.Message)"
            & $c.Done 'Something went wrong while preparing the report.'
            return
        }
        Start-ReportSend $body
    }

    foreach ($pair in @(@($r.Send, 'Send'), @($r.Cancel, 'Cancel'))) {
        $pair[0].Tag = $pair[1]
        $pair[0].Add_MouseEnter({ if ($this.IsEnabled) { $this.Background = $brushes.ConvertFromString($script:report.Colors["$($this.Tag)Lit"]) } })
        $pair[0].Add_MouseLeave({ if ($this.IsEnabled) { $this.Background = $brushes.ConvertFromString($script:report.Colors[$this.Tag]) } })
    }
    $r.Send.Add_Click({ & $script:report.Submit })
    $r.Cancel.Add_Click({ $script:report.Window.Close() })
    $w.Add_PreviewKeyDown({
        $k = $args[1]
        if ($k.Key -eq 'Escape') { $k.Handled = $true; $this.Close() }
        elseif ($k.Key -eq 'Return' -and (([Windows.Input.Keyboard]::Modifiers -band 'Control') -or $k.OriginalSource -eq $script:report.Contact)) {
            $k.Handled = $true; & $script:report.Submit
        }
    })
    $w.Add_Closed({
        # Closed while sending: keep the text in case it fails
        $c = $script:report
        $script:reportDraft = if ($script:reportSend) { @($c.Note.Text, $c.Contact.Text) } else { $null }
        $script:report = $null
    })

    if ($script:reportSend) { & $r.Busy }   # reopened before an earlier send finished
    $w.Add_ContentRendered({ [void]$script:report.Note.Focus() })
    $w.Show()
    [void]$w.Activate()
}

# --- Right-click menu ---
function Add-MenuItem($parent, $header, $checked, $action) {
    $item = New-Object Windows.Controls.MenuItem
    $item.Header = $header
    $item.IsChecked = [bool]$checked
    if ($action) { $item.Add_Click($action) }
    [void]$parent.Items.Add($item)
    $item
}

# A ticked menu entry that flips one on/off setting.
function Add-Toggle($header, $key) {
    $item = Add-MenuItem $menu $header $settings[$key] {
        $settings[$this.Tag] = -not $settings[$this.Tag]
        Save-Settings
        $script:lastSignature = $null
        Update-Bar
    }
    $item.Tag = $key
}

$preview = New-Object Windows.Threading.DispatcherTimer
$preview.Interval = [TimeSpan]::FromMilliseconds(1500)
$preview.Add_Tick({ $preview.Stop(); try { $players.waiting.Play() } catch {} })

function Build-Menu {
    $menu.Items.Clear()

    if ($script:update -and -not $script:installing) {
        $label = if ($exeInstall) { "Update to BotBar $($script:update.Version)" } else { "Download BotBar $($script:update.Version)" }
        [void](Add-MenuItem $menu $label $false { Install-Update })
        [void]$menu.Items.Add((New-Object Windows.Controls.Separator))
    }

    if ($script:unseen) {
        [void](Add-MenuItem $menu 'Mark all as seen' $false {
            foreach ($i in $script:info.Values) { $i.Unseen = $false }
            $script:lastSignature = $null
            Update-Bar
        })
        [void]$menu.Items.Add((New-Object Windows.Controls.Separator))
    }

    $choices = @(Get-ScreenChoices ([System.Windows.Forms.Screen]::AllScreens) $settings.Monitor)
    if ($choices.Count -gt 2) {   # more than "Main screen" and the only screen there is
        $screenMenu = Add-MenuItem $menu 'Screen'
        foreach ($c in $choices) {
            $item = Add-MenuItem $screenMenu $c.Label $c.Checked { $settings.Monitor = $this.Tag; Save-Settings; Set-Position; Update-Look }
            $item.Tag = $c.Device
            $item.IsEnabled = $c.Connected
        }
    }
    $snap = Add-MenuItem $menu 'Snap to'
    foreach ($p in 'Left', 'Center', 'Right') {
        $item = Add-MenuItem $snap $p ($settings.Position -eq $p) { $settings.Position = $this.Tag; Save-Settings; Set-Position }
        $item.Tag = $p
    }
    Add-Toggle 'Lock position' 'Locked'
    [void]$menu.Items.Add((New-Object Windows.Controls.Separator))

    Add-Toggle 'Show completed sessions' 'ShowDone'
    Add-Toggle 'Two-line rows' 'TwoLine'
    Add-Toggle 'Shrink and dim when idle' 'FadeIdle'
    $full = Add-MenuItem $menu 'Fullscreen apps'
    foreach ($hide in $true, $false) {
        $label = if ($hide) { 'Hide under them' } else { 'Show on top of them' }
        $item = Add-MenuItem $full $label ($settings.HideFullscreen -eq $hide) { $settings.HideFullscreen = $this.Tag; Save-Settings; Update-Look }
        $item.Tag = $hide
    }
    $away = Add-MenuItem $menu 'Slide away when idle'
    foreach ($m in 0, 5, 10) {
        $label = if ($m) { "After $m minutes" } else { 'Never' }
        $item = Add-MenuItem $away $label ($settings.HideAfterMinutes -eq $m) { $settings.HideAfterMinutes = $this.Tag; Save-Settings }
        $item.Tag = $m
    }
    [void]$menu.Items.Add((New-Object Windows.Controls.Separator))

    Add-Toggle 'Play a sound on alerts' 'Sound'
    [void](Add-MenuItem $menu 'Preview sounds' $false { try { $players.done.Play() } catch {}; $preview.Start() })
    if ((Test-Path $codexHome) -or (Test-CodexHooks)) {
        [void](Add-MenuItem $menu 'Track Codex sessions' (Test-CodexHooks) {
            try {
                if (Test-CodexHooks) { Uninstall-CodexHooks }
                else {
                    Install-CodexHooks
                    [void][Windows.MessageBox]::Show(
                        "BotBar added its hooks to $codexHooksFile.`n`nCodex asks you to trust new hooks before they run: open Codex and run /hooks (or Settings > Hooks in the app) and trust the BotBar ones. Sessions then show up once you send a prompt.",
                        'BotBar', 'OK', 'Information')
                }
            } catch {
                Write-ErrorLog "Codex hooks not changed: $($_.Exception.Message)"
                [void][Windows.MessageBox]::Show("Couldn't update $codexHooksFile`n`n$($_.Exception.Message)", 'BotBar', 'OK', 'Warning')
            }
            $script:lastSignature = $null
            Update-Bar
        })
    }
    if (Test-WslInstalled) { Add-Toggle 'Track WSL sessions' 'Wsl' }
    $updates = Add-MenuItem $menu 'Updates'
    [void](Add-MenuItem $updates 'Check for updates now' $false { Start-UpdateCheck -Asked })
    [void]$updates.Items.Add((New-Object Windows.Controls.Separator))
    $modes = [ordered]@{ Auto = 'Install updates automatically'; Notify = 'Tell me when one is out'; Off = "Don't check for updates" }
    foreach ($m in $modes.Keys) {
        $item = Add-MenuItem $updates $modes[$m] ($settings.UpdateMode -eq $m) { $settings.UpdateMode = $this.Tag; Save-Settings }
        $item.Tag = $m
        # Only the exe versions can replace themselves; a cloned or unzipped copy is updated by hand.
        if ($m -eq 'Auto' -and -not $exeInstall) { $item.IsEnabled = $false; $item.Header = "$($modes[$m]) (exe versions only)" }
    }
    [void]$updates.Items.Add((New-Object Windows.Controls.Separator))
    $about = Add-MenuItem $updates "BotBar $version$(if ($portable) { ' (portable)' })" $false
    $about.IsEnabled = $false
    [void](Add-MenuItem $menu 'Report a bug' $false { Show-ReportWindow })
    [void](Add-MenuItem $menu 'Start with Windows' (Test-Path $startupLink) {
        if (Test-Path $startupLink) { Remove-Item $startupLink }
        else {
            $link = (New-Object -ComObject WScript.Shell).CreateShortcut($startupLink)
            # The portable copy starts through its exe, so it still knows it's portable after a restart.
            if ($portable) { $link.TargetPath = $portableExe }
            else {
                $link.TargetPath = 'wscript.exe'
                $link.Arguments = '"{0}"' -f (Join-Path $PSScriptRoot 'BotBar.vbs')
            }
            $link.Save()
        }
    })
    [void]$menu.Items.Add((New-Object Windows.Controls.Separator))
    [void](Add-MenuItem $menu 'Exit BotBar' $false { $window.Close() })
}

# Activating the window lets the menu notice clicks elsewhere and close itself.
$menu.Add_Opened({ Build-Menu; [void]$window.Activate() })

# Expand while the cursor is over the notch. Polled rather than MouseEnter/Leave, which
# fire spuriously while the notch resizes under the cursor and make it flicker.
$hover = New-Object Windows.Threading.DispatcherTimer
$hover.Interval = [TimeSpan]::FromMilliseconds(40)
$hover.Add_Tick({
    if ($menu.IsOpen -or $script:dragging) { return }
    $c = [System.Windows.Forms.Cursor]::Position
    $p = $slot.PointFromScreen((New-Object Windows.Point $c.X, $c.Y))
    # A little slack around the notch so the small idle version is still easy to hit.
    $slack = 12
    $over = -not $script:hidden -and $p.X -ge -$slack -and $p.Y -ge 0 -and
            $p.X -le $slot.ActualWidth + $slack -and $p.Y -le $slot.ActualHeight + $slack
    if ([bool]$detailsBox.Tag -ne $over) { Set-Open $details $over; Update-Look }
})
$window.Add_ContentRendered({ Set-Position; $hover.Start() })

# Tool window: stays out of Alt-Tab.
$window.Add_SourceInitialized({
    $hwnd = (New-Object Windows.Interop.WindowInteropHelper $window).Handle
    $style = [BotBar.Native]::GetWindowLong($hwnd, -20)
    [void][BotBar.Native]::SetWindowLong($hwnd, -20, $style -bor 0x80)
    Set-Position
})

$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(1)
$timer.Add_Tick({ Receive-TabFocus; Receive-WslPoll; Start-WslPoll; Update-Bar; Update-Screen; Update-Look; Update-Updates; if (-not $menu.IsOpen) { $window.Topmost = $true } })
$timer.Start()

# Anything that would otherwise go unseen is written to the error log first.
$window.Dispatcher.Add_UnhandledException({ Write-ErrorLog "Unexpected error: $($args[1].Exception)" })

Update-Bar
Update-Look
[void]$window.ShowDialog()
$timer.Stop()
$hover.Stop()
$mutex.ReleaseMutex()
if ($script:restartWith) {
    if ($script:restartArgs) { Start-Process $script:restartWith -ArgumentList $script:restartArgs }
    else { Start-Process $script:restartWith }
}
