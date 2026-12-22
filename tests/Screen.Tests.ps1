# Tests for choosing the notch's screen and hiding it under fullscreen apps. They use made-up
# screens and windows, so they give the same result on any PC.

Describe 'Choosing a screen' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Get-ScreenChoices', 'Update-Screen')))
        function New-Screen([int]$number, [int]$x, [int]$width, [int]$height, [bool]$primary) {
            [pscustomobject]@{ DeviceName = "\\.\DISPLAY$number"; Primary = $primary; Bounds = [pscustomobject]@{ X = $x; Y = 0; Width = $width; Height = $height } }
        }
        $screens = @((New-Screen 1 2560 1920 1080 $false), (New-Screen 2 0 2560 1440 $true), (New-Screen 3 -1080 1080 1920 $false))
    }

    It 'lists the main screen, then every screen from left to right' {
        $labels = @(Get-ScreenChoices $screens '' | ForEach-Object { $_.Label }) -join '; '
        Assert-Equal 'Main screen; Screen 3: 1080 x 1920; Screen 2: 2560 x 1440 (main); Screen 1: 1920 x 1080' $labels 'the menu entries'
    }

    It 'ticks only the chosen screen' {
        foreach ($saved in '', '\\.\DISPLAY1', '\\.\DISPLAY2') {
            $ticked = @(Get-ScreenChoices $screens $saved | Where-Object Checked)
            Assert-Equal 1 $ticked.Count "ticked entries for '$saved'"
            Assert-Equal $saved $ticked[0].Device 'the ticked screen'
        }
    }

    It 'keeps a chosen screen listed while it is unplugged' {
        $ticked = @(Get-ScreenChoices $screens '\\.\DISPLAY4' | Where-Object Checked)
        Assert-Equal 1 $ticked.Count 'ticked entries'
        Assert-Equal 'Screen 4 (not connected)' $ticked[0].Label 'its label'
        Assert-True (-not $ticked[0].Connected) 'it not to be selectable'
    }

    It 'moves the notch only when its screen changes' {
        $current = @{ Screen = $screens[0] }; $moves = @{ Count = 0 }
        function Get-Screen { $current.Screen }
        function Set-Position { $moves.Count++; Set-BotBarState placedOn "$($current.Screen.DeviceName) $($current.Screen.Bounds)" }
        Set-BotBarState placedOn $null
        Update-Screen; Update-Screen
        Assert-Equal 1 $moves.Count 'moves while nothing changes'
        $current.Screen = $screens[1]
        Update-Screen; Update-Screen
        Assert-Equal 2 $moves.Count 'moves after the screen was unplugged'
    }
}

Describe 'Hiding under fullscreen apps' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Test-ScreenCovered')))
        function New-Bounds([int]$left, [int]$top, [int]$right, [int]$bottom) { [pscustomobject]@{ Left = $left; Top = $top; Right = $right; Bottom = $bottom } }
        function New-Window([int]$left, [int]$top, [int]$right, [int]$bottom, [hashtable]$extra = @{}) {
            $w = @{ Class = 'App'; Left = $left; Top = $top; Right = $right; Bottom = $bottom; Foreground = $false; Topmost = $false; Maximized = $false; Overlay = $false }
            foreach ($k in $extra.Keys) { $w[$k] = $extra[$k] }
            [pscustomobject]$w
        }
        $main = New-Bounds 0 0 2560 1440
        $side = New-Bounds 2560 0 4480 1080
        $desktop = New-Window 0 0 4480 1440 @{ Class = 'Progman' }
        $taskbar = New-Window 0 1392 2560 1440 @{ Class = 'Shell_TrayWnd'; Topmost = $true }
        $slideshow = New-Window 2560 0 4480 1080
    }

    It 'does not hide on an empty desktop' {
        Assert-True (-not (Test-ScreenCovered @($taskbar, $desktop) $main)) 'the desktop not to count'
        Assert-True (-not (Test-ScreenCovered @() $main)) 'no windows not to count'
    }

    It 'hides only on the screen the fullscreen app is on' {
        $windows = @($taskbar, $slideshow, $desktop)
        Assert-True (Test-ScreenCovered $windows $side) 'the slideshow to cover its own screen'
        Assert-True (-not (Test-ScreenCovered $windows $main)) 'the other screen not to be covered'
    }

    It 'stays hidden while you work on another screen' {
        $notes = New-Window 100 100 1500 900 @{ Foreground = $true }
        Assert-True (Test-ScreenCovered @($notes, $slideshow, $desktop) $side) 'an unfocused slideshow to count'
    }

    It 'ignores a maximised window hanging over from the next screen' {
        $next = New-Window -8 -8 2568 1400 @{ Maximized = $true; Foreground = $true }
        Assert-True (Test-ScreenCovered @($next, $slideshow) $side) 'the slideshow to count'
    }

    It 'shows when another app is in front of the fullscreen one' {
        $chat = New-Window 2700 100 3500 800
        Assert-True (-not (Test-ScreenCovered @($chat, $slideshow) $side)) 'a covered slideshow not to count'
    }

    It 'does not hide for maximised windows, even without a taskbar' {
        Assert-True (-not (Test-ScreenCovered @((New-Window -8 -8 2568 1400 @{ Maximized = $true })) $main)) 'a maximised window above a taskbar'
        Assert-True (-not (Test-ScreenCovered @((New-Window 2552 -8 4488 1088 @{ Maximized = $true })) $side)) 'a maximised window on a screen with no taskbar'
        Assert-True (Test-ScreenCovered @((New-Window 2560 0 4480 1080 @{ Maximized = $true })) $side) 'a window that fits the screen exactly'
    }

    It 'looks past overlays and small always-on-top windows' {
        $overlay = New-Window 0 0 2560 1440 @{ Overlay = $true; Topmost = $true }
        $pip = New-Window 2000 900 2500 1200 @{ Topmost = $true }
        $game = New-Window 0 0 2560 1440 @{ Topmost = $true }
        Assert-True (-not (Test-ScreenCovered @($overlay, $taskbar, $desktop) $main)) 'a click-through overlay not to count'
        Assert-True (Test-ScreenCovered @($overlay, $pip, $game, $desktop) $main) 'the game behind them to count'
    }
}

Describe 'Listing windows' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        # The C# at the top of BotBar.ps1, compiled on its own
        $add = (Get-ScriptAst $botbarPath).Ast.Find({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.Extent.Text -like 'Add-Type -TypeDefinition*' }, $true)
        if (-not ('BotBar.Native' -as [type])) { . ([scriptblock]::Create($add.Extent.Text)) }
    }

    It 'compiles and reads the windows of this PC' {
        $windows = [BotBar.Native]::GetWindows($PID)
        Assert-True ($null -ne $windows) 'a list, even if it is empty'
        Assert-True (@($windows | Where-Object Foreground).Count -le 1) 'at most one window in the foreground'
    }
}
