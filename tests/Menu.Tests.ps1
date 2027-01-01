# Tests for the right-click menu. They build it with made-up settings and click its rows, without
# showing it or saving anything.

Describe 'Right-click menu' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        # The C# at the top of BotBar.ps1, compiled on its own
        $add = (Get-ScriptAst $botbarPath).Ast.Find({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.Extent.Text -like 'Add-Type -TypeDefinition*' }, $true)
        Add-Type -AssemblyName PresentationFramework
        if (-not ('BotBar.MenuRow' -as [type])) { . ([scriptblock]::Create($add.Extent.Text)) }
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Add-MenuItem', 'Add-MenuLine', 'Add-Toggle', 'Add-Drop', 'Add-Volume', 'Build-Menu' `
            -Variable '[xml]$menuXaml', 'menuStyles', 'glyphs')))

        $calls = @{ Save = 0; Move = 0 }
        $codex = @{ On = $false }
        function Save-Settings { $calls.Save++ }
        function Move-Notch { $calls.Move++ }
        function Update-Bar { }
        function Test-CodexHooks { $codex.On }
        function Test-WslInstalled { $true }
        $volumeSet = New-Object Windows.Threading.DispatcherTimer   # never ticks: nothing runs the dispatcher
        $version = '1.2.3'; $portable = $false; $exeInstall = $false
        $codexHome = $PSScriptRoot
        $startupLink = Join-Path $PSScriptRoot 'no such shortcut.lnk'
        $menu = New-Object Windows.Controls.ContextMenu
        $settings = @{}

        # The menu with the settings a new copy starts with, except for the ones given
        function New-Menu([hashtable]$with = @{}) {
            $start = @{
                Locked = $false; Snap = $false; Edge = 'Top'; Taskbar = $false; BarLook = 'Corner'; Position = 'Center'; Offset = 0.5
                ShowDone = $true; Sound = $true; Volume = 50; FadeIdle = $true; HideFullscreen = $true; TwoLine = $true
                ClickOpen = $false; AlertOpen = $true; HideAfterMinutes = 5; UpdateMode = 'Notify'; Claude = $true; Wsl = $true
            }
            $settings.Clear()
            foreach ($k in $start.Keys) { $settings[$k] = $start[$k] }
            foreach ($k in $with.Keys) { $settings[$k] = $with[$k] }
            $calls.Save = 0; $calls.Move = 0
            Set-BotBarState edge $settings.Edge
            Build-Menu
        }
        function Get-Names($parent) { @($parent.Items | Where-Object { $_ -is [BotBar.MenuRow] } | ForEach-Object { $_.Header }) -join ', ' }
        function Get-Row([string]$path) {
            $at = $menu
            foreach ($name in $path -split ' > ') {
                $at = @($at.Items | Where-Object { $_ -is [BotBar.MenuRow] -and "$($_.Header)" -eq $name -and $_.Kind -ne 'Label' })[0]
                if (-not $at) { throw "No '$name' in the menu, looking for '$path'" }
            }
            $at
        }
        function Invoke-Row($row) { $row.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.MenuItem]::ClickEvent), $row)) }
        function Get-Ticked($parent) { @($parent.Items | Where-Object { $_.IsChecked } | ForEach-Object { $_.Header }) -join ', ' }
    }

    BeforeEach {
        Set-BotBarState update $null
        Set-BotBarState installing $false
        Set-BotBarState unseen 0
    }

    It 'has its rows in order, each with an icon' {
        New-Menu
        Assert-Equal 'Layout, Behavior, Agents, Start with Windows, Updates, Report a bug, Exit BotBar' (Get-Names $menu) 'the rows'
        foreach ($row in $menu.Items) { if ($row -is [BotBar.MenuRow]) { Assert-Equal 1 $row.Glyph.Length "the length of the icon of $($row.Header)"; Assert-True ([int][char]$row.Glyph -ge 0xE700) "an icon for $($row.Header)" } }
    }

    It 'puts an update and unseen sessions on top' {
        Set-BotBarState update @{ Version = '9.9' }
        Set-BotBarState unseen 2
        New-Menu
        Assert-True ((Get-Names $menu) -like 'Download BotBar 9.9, Mark all as seen, Layout, *') "both on top, not $(Get-Names $menu)"
        Set-BotBarState info @{ a = @{ Unseen = $true }; b = @{ Unseen = $false } }
        Invoke-Row (Get-Row 'Mark all as seen')
        Assert-True (-not (Get-BotBarState info).a.Unseen) 'the session to be marked as seen'
        Set-BotBarState installing $true
        New-Menu
        Assert-True ((Get-Names $menu) -like 'Mark all as seen, *') 'no update row while it installs'
    }

    It 'has switches that show, change and save their setting and leave the menu open' {
        $switches = [ordered]@{
            'Layout > Lock position' = 'Locked'; 'Layout > Show completed sessions' = 'ShowDone'
            'Behavior > Open on click, not hover' = 'ClickOpen'; 'Behavior > Open on alerts' = 'AlertOpen'
            'Behavior > Shrink and dim' = 'FadeIdle'; 'Behavior > Hide under them' = 'HideFullscreen'; 'Behavior > Play a sound on alerts' = 'Sound'
            'Agents > Track Claude Code sessions' = 'Claude'; 'Agents > Track WSL sessions' = 'Wsl'
        }
        foreach ($path in $switches.Keys) {
            $key = $switches[$path]
            foreach ($on in $true, $false) {
                New-Menu @{ $key = $on }
                $row = Get-Row $path
                Assert-Equal 'Switch' $row.Kind "the kind of $path"
                Assert-Equal $on $row.IsChecked "$path at the start"
                Invoke-Row $row
                Assert-Equal (-not $on) $settings[$key] "the setting after clicking $path"
                Assert-Equal (-not $on) $row.IsChecked "$path after clicking it"
                Assert-Equal 1 $calls.Save "saves after clicking $path"
                Assert-True $row.StaysOpenOnClick "the menu to stay open after clicking $path"
            }
        }
    }

    It 'shows Compact on while two-line rows are off' {
        New-Menu
        $row = Get-Row 'Layout > Compact'
        Assert-True (-not $row.IsChecked) 'Compact off with two-line rows'
        Invoke-Row $row
        Assert-True ($row.IsChecked -and -not $settings.TwoLine) 'Compact on and two-line rows off'
    }

    It 'offers every minute up to 10 for sliding away, with the current one ticked' {
        New-Menu
        $drop = Get-Row 'Behavior > Slide away'
        Assert-Equal ((@('Never', 'After 1 minute') + (2..10 | ForEach-Object { "After $_ minutes" })) -join ', ') (Get-Names $drop) 'the choices'
        Assert-Equal 'After 5 minutes' $drop.Value 'the current choice'
        foreach ($pick in @('After 1 minute', 1), @('Never', 0), @('After 10 minutes', 10)) {
            Invoke-Row (Get-Row "Behavior > Slide away > $($pick[0])")
            Assert-Equal $pick[1] $settings.HideAfterMinutes "the setting for $($pick[0])"
            Assert-Equal $pick[0] $drop.Value 'the choice shown'
            Assert-Equal $pick[0] (Get-Ticked $drop) 'the choice ticked'
        }
        Assert-Equal 3 $calls.Save 'saves'
    }

    It 'keeps a time set by hand in the settings file' {
        New-Menu @{ HideAfterMinutes = 45 }
        $drop = Get-Row 'Behavior > Slide away'
        Assert-Equal 'After 45 minutes' $drop.Value 'the choice shown'
        Assert-Equal 'After 45 minutes' (Get-Ticked $drop) 'the choice ticked'
        Assert-Equal 12 $drop.Items.Count 'choices'
    }

    It 'brings the notch back to the top when snapping is turned off' {
        New-Menu @{ Snap = $true; Edge = 'BottomRight' }
        Invoke-Row (Get-Row 'Layout > Snap to sides and corners')
        Assert-Equal 'False Top 1 Custom' "$($settings.Snap) $($settings.Edge) $($settings.Offset) $($settings.Position)" 'the place'
        Assert-Equal 1 $calls.Move 'moves'
    }

    It 'greys out snapping while the notch is in the taskbar' {
        New-Menu
        Assert-True (Get-Row 'Layout > Snap to sides and corners').IsEnabled 'snapping to be available'
        Invoke-Row (Get-Row 'Layout > Keep in the taskbar')
        Assert-Equal 'True 1' "$($settings.Taskbar) $($calls.Move)" 'the setting and the moves'
        New-Menu @{ Taskbar = $true }
        Assert-True (-not (Get-Row 'Layout > Snap to sides and corners').IsEnabled) 'snapping to be greyed out'
    }

    It 'offers the shapes for the taskbar only while the notch is in it' {
        New-Menu
        Assert-True (-not (Get-Row 'Layout > Taskbar shape').IsEnabled) 'the shapes to be greyed out'
        New-Menu @{ Taskbar = $true }
        $drop = Get-Row 'Layout > Taskbar shape'
        Assert-True $drop.IsEnabled 'the shapes to be available'
        Assert-Equal 'Tucked in the corner, Along the bottom, Floating pill' (Get-Names $drop) 'the shapes'
        Assert-Equal 'Tucked in the corner' (Get-Ticked $drop) 'the shape ticked'
        Invoke-Row (Get-Row 'Layout > Taskbar shape > Along the bottom')
        Assert-Equal 'Line 1 1' "$($settings.BarLook) $($calls.Save) $($calls.Move)" 'the setting, saves and moves'
        Assert-Equal 'Along the bottom' (Get-Ticked $drop) 'the shape ticked after that'
    }

    It 'has a volume slider that works only while sounds are on' {
        New-Menu @{ Volume = 30 }
        $volume = @((Get-Row 'Behavior').Items | Where-Object { $_.Slider })[0]
        Assert-Equal '30 30%' "$($volume.Slider.Value) $($volume.Slider.Tag.Text)" 'the volume shown'
        $volume.Slider.Value = 80
        Assert-Equal '80 80%' "$($settings.Volume) $($volume.Slider.Tag.Text)" 'the volume after moving the slider'
        Assert-True $volumeSet.IsEnabled 'the volume to be saved once the slider rests'
        $volumeSet.Stop()
        Assert-True $volume.IsEnabled 'the slider to work with sounds on'
        Invoke-Row (Get-Row 'Behavior > Play a sound on alerts')
        Assert-True (-not $volume.IsEnabled) 'the slider to be greyed out with sounds off'
    }

    It 'offers automatic updates only to the exe versions' {
        New-Menu
        Assert-Equal 'Tell me when one is out' (Get-Ticked (Get-Row 'Updates')) 'the choice ticked'
        Assert-True (-not (Get-Row 'Updates > Install automatically (exe versions only)').IsEnabled) 'automatic updates to be greyed out'
        Invoke-Row (Get-Row "Updates > Don't check")
        Assert-Equal 'Off' $settings.UpdateMode 'the setting'
        $exeInstall = $true
        New-Menu
        Assert-True (Get-Row 'Updates > Install automatically').IsEnabled 'automatic updates to be available'
    }

    It 'lists only the agents that can be tracked here' {
        New-Menu
        Assert-Equal 'Track Claude Code sessions, Track Codex sessions, Track WSL sessions' (Get-Names (Get-Row 'Agents')) 'the agents'
        $codexHome = Join-Path $PSScriptRoot 'no such folder'
        function Test-WslInstalled { $false }
        New-Menu
        Assert-Equal 'Track Claude Code sessions' (Get-Names (Get-Row 'Agents')) 'the agents without Codex and WSL'
    }
}
