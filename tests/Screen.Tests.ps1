# Tests for placing the notch and hiding it under fullscreen apps. They use made-up
# screens and windows, so they give the same result on any PC.

Describe 'Following its screen' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Update-Screen')))
        function New-Screen([int]$number, [int]$x, [int]$width, [int]$height, [bool]$primary) {
            [pscustomobject]@{ DeviceName = "\\.\DISPLAY$number"; Primary = $primary; Bounds = [pscustomobject]@{ X = $x; Y = 0; Width = $width; Height = $height }; WorkingArea = 'all of it' }
        }
        $screens = @((New-Screen 1 2560 1920 1080 $false), (New-Screen 2 0 2560 1440 $true), (New-Screen 3 -1080 1080 1920 $false))
    }

    It 'moves the notch only when its screen changes' {
        $current = @{ Screen = $screens[0] }; $moves = @{ Count = 0 }
        function Get-Screen { $current.Screen }
        function Set-Position { $moves.Count++; Set-BotBarState placedOn "$($current.Screen.DeviceName) $($current.Screen.Bounds) $($current.Screen.WorkingArea)" }
        Set-BotBarState placedOn $null
        Update-Screen; Update-Screen
        Assert-Equal 1 $moves.Count 'moves while nothing changes'
        $current.Screen = $screens[1]
        Update-Screen; Update-Screen
        Assert-Equal 2 $moves.Count 'moves after the screen was unplugged'
    }
}

Describe 'Dragging to an edge or corner' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Get-DragMount', 'Get-MountCentre', 'Get-Anchor')))
        Add-Type -AssemblyName PresentationFramework
        # A screen to the right of another one, so its left edge isn't at 0, with a taskbar at the bottom
        $bounds = [pscustomobject]@{ X = 2560; Y = 0; Width = 1920; Height = 1080 }
        $area = [pscustomobject]@{ X = 2560; Y = 0; Width = 1920; Height = 1040 }
        function Get-MountAt([int]$x, [int]$y, $snap = $true, $scale = 1, $current = '') {
            $p = [pscustomobject]@{ X = $x; Y = $y }
            Get-DragMount $p $p $bounds $area $scale $snap $current
        }
    }

    It 'stays at the top, wherever it is dropped, with snapping off' {
        foreach ($at in @(2565, 500), @(2561, 1079), @(4000, 700), @(4479, 2)) {
            Assert-Equal 'Top' (Get-MountAt $at[0] $at[1] $false).Edge "the edge at $at"
        }
        Assert-Equal 0.75 (Get-MountAt 4000 300 $false).Offset 'the place along the top'
        Assert-Equal 0.5099 (Get-MountAt 3539 0 $false).Offset 'no pull towards the middle'
    }

    It 'goes to the nearest edge, or a corner when close to one' {
        Assert-Equal 'Left' (Get-MountAt 2600 500).Edge 'the edge by the left side'
        Assert-Equal 'Right' (Get-MountAt 4400 500).Edge 'the edge by the right side'
        Assert-Equal 'Top' (Get-MountAt 3500 500).Edge 'the edge in the middle'
        Assert-Equal 'TopLeft' (Get-MountAt 2570 10).Edge 'the top left corner'
        Assert-Equal 'TopRight' (Get-MountAt 4470 10).Edge 'the top right corner'
        Assert-Equal 'BottomLeft' (Get-MountAt 2570 1030).Edge 'the bottom left corner'
        Assert-Equal 'BottomRight' (Get-MountAt 4470 1079).Edge 'the bottom right corner, over the taskbar'
    }

    It 'allows for the display scale' {
        Assert-Equal 'Top' (Get-MountAt 2710 10 $true 1).Edge 'the edge 150 pixels in at 100%'
        Assert-Equal 'TopLeft' (Get-MountAt 2710 10 $true 2).Edge 'the edge 150 pixels in at 200%'
    }

    It 'is drawn to the middle and holds on to the edge it is on' {
        Assert-Equal 0.5 (Get-MountAt 3530 5).Offset 'the middle of the top'
        Assert-Equal 0.5 (Get-MountAt 2570 530).Offset 'the middle of a side'
        Assert-Equal 'Top' (Get-MountAt 2860 290 $true 1 'Top').Edge 'the edge between two when at the top'
        Assert-Equal 'Left' (Get-MountAt 2860 310 $true 1 'Left').Edge 'the edge between two when on the side'
    }

    It 'puts the closed notch exactly where it was shown, on the screen' {
        $size = [pscustomobject]@{ Width = 116; Height = 28 }
        foreach ($scale in 1, 1.5) {
            foreach ($edge in 'Top', 'Left', 'Right', 'TopLeft', 'TopRight', 'BottomLeft', 'BottomRight') {
                foreach ($offset in 0, 0.04, 0.5, 0.97, 1) {
                    $spot = Get-MountCentre $edge $offset $size $bounds $area $scale
                    $a = Get-Anchor ($spot.X / $scale) $size.Width 520 ($bounds.X / $scale) ($bounds.Width / $scale)
                    # The columns either side of the notch share what it leaves over.
                    $left = $a.Start + (520 - $size.Width) * $a.Anchor / 520
                    Assert-True ([math]::Abs($left + $size.Width / 2 - $spot.X / $scale) -lt 0.01) "$edge $offset at scale $scale to match"
                    Assert-True ($a.Start * $scale -ge 2559.9 -and ($a.Start + 520) * $scale -le 4480.1) "the window at $edge $offset to stay on its screen"
                    $bottom = $spot.Y + 14 * $scale
                    if ($edge -like 'Bottom*') { Assert-Equal 1080 $bottom "the bottom of the notch at $edge, over the taskbar" }
                    else { Assert-True ($bottom -le 1040.1 -and $spot.Y - 14 * $scale -ge -0.1) "$edge $offset to stay clear of the taskbar" }
                }
            }
        }
    }
}

Describe 'Keeping it in the taskbar' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Get-MountCentre')))
        Add-Type -AssemblyName PresentationFramework
        $bounds = [pscustomobject]@{ X = 2560; Y = -100; Width = 1920; Height = 1080 }
        function Get-Middle([int]$taskbar, $scale, $tuck) {
            $settings = @{ BarLook = $(if ($tuck) { 'Corner' } else { 'Pill' }) }
            $area = [pscustomobject]@{ X = 2560; Y = -100; Width = 1920; Height = 1080 - $taskbar }
            Get-MountCentre 'BottomBarLeft' 0.5 ([pscustomobject]@{ Width = 88; Height = 24 }) $bounds $area $scale
        }
    }

    It 'sits right in the bottom left corner when tucked into it, whatever the size of the taskbar' {
        foreach ($taskbar in 0, 32, 48) { Assert-Equal '2604,968' "$(Get-Middle $taskbar 1 $true)" "the middle with a taskbar of $taskbar" }
        Assert-Equal '2626,962' "$(Get-Middle 72 1.5 $true)" 'the middle at 150%'
    }

    It 'sits halfway up the taskbar when not tucked into the corner' {
        Assert-Equal '2608,964' "$(Get-Middle 32 1 $false)" 'the middle in a small taskbar'
        Assert-Equal '2608,956' "$(Get-Middle 48 1 $false)" 'the middle in a normal taskbar'
        Assert-Equal '2632,944' "$(Get-Middle 72 1.5 $false)" 'the middle at 150%'
        Assert-Equal '2608,964' "$(Get-Middle 0 1 $false)" 'the middle with a taskbar that hides itself'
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

    It 'has springs that settle on the target without going past it' {
        foreach ($fps in 30, 60, 165) {
            $s = New-Object BotBar.Spring
            $s.X = 500; $s.V = -90000   # thrown hard at the edge
            $s.Tame(0, 24)
            for ($i = 0; $i -lt $fps; $i++) { $s.Step(0, 24, 1 / $fps); Assert-True ($s.X -ge -0.001) "no overshoot at $fps frames a second" }
            Assert-True ($s.X -lt 0.5) "it to arrive within a second at $fps frames a second"
        }
    }

    It 'bends round a corner, half along the top or bottom and half down the side' {
        Add-Type -AssemblyName PresentationFramework
        foreach ($count in 1, 2, 5, 8) {
            foreach ($corner in 'TopLeft', 'TopRight', 'BottomLeft', 'BottomRight') {
                $bend = New-Object BotBar.Bend
                $bend.Orientation = 'Horizontal'; $bend.Corner = $corner
                for ($i = 0; $i -lt $count; $i++) { $d = New-Object Windows.Controls.Border; $d.Width = 16; $d.Height = 16; [void]$bend.Children.Add($d) }
                $bend.Measure((New-Object Windows.Size 500, 500))
                $length = @{ 1 = 16; 2 = 28; 5 = 48; 8 = 78 }[$count]   # longer with every dot
                Assert-Equal "$length,$length" "$($bend.DesiredSize)" "the size of $count dots at $corner"
                $bend.Arrange((New-Object Windows.Rect $bend.DesiredSize))
                $edgeX = if ($corner -like '*Left') { 0 } else { $length - 16 }
                $edgeY = if ($corner -like 'Top*') { 0 } else { $length - 16 }
                $at = @(foreach ($d in $bend.Children) { $d.TransformToAncestor($bend).Transform((New-Object Windows.Point 0, 0)) })
                Assert-Equal $count @($at | ForEach-Object { "$_" } | Select-Object -Unique).Count "separate places at $corner"
                $side = @($at | Where-Object { $_.X -eq $edgeX -and $_.Y -ne $edgeY }).Count
                $along = @($at | Where-Object { $_.Y -eq $edgeY -and $_.X -ne $edgeX }).Count
                Assert-Equal ([math]::Floor($count / 2)) $side "dots down the side at $corner"
                Assert-Equal ([math]::Floor($count / 2)) $along "dots along the edge at $corner"
                for ($i = 1; $i -lt $count; $i++) { Assert-True ($at[$i].X -ge $at[$i - 1].X) "$corner to read from left to right" }
            }
        }
    }

    It 'is a plain row in the taskbar' {
        Add-Type -AssemblyName PresentationFramework
        $bend = New-Object BotBar.Bend
        $bend.Orientation = 'Horizontal'; $bend.Corner = 'BottomLeft'; $bend.Flat = $true
        for ($i = 0; $i -lt 5; $i++) { $d = New-Object Windows.Controls.Border; $d.Width = 16; $d.Height = 16; [void]$bend.Children.Add($d) }
        $bend.Measure((New-Object Windows.Size 500, 500))
        Assert-Equal '80,16' "$($bend.DesiredSize)" 'the size of 5 dots'
        Assert-True (-not $bend.Bent) 'no bend'
        Assert-Equal 16 $bend.Beside 'the lists to open above the dots'
    }

    It 'piles the dots up in the corner of the taskbar' {
        Add-Type -AssemblyName PresentationFramework
        $last = 0
        foreach ($count in 1..8) {
            $bend = New-Object BotBar.Bend
            $bend.Corner = 'BottomLeft'; $bend.Flat = $true; $bend.Heap = $true
            for ($i = 0; $i -lt $count; $i++) { $d = New-Object Windows.Controls.Border; $d.Width = 16; $d.Height = 16; [void]$bend.Children.Add($d) }
            $bend.Measure((New-Object Windows.Size 500, 500))
            $size = $bend.DesiredSize.Width
            Assert-Equal "$size,$size" "$($bend.DesiredSize)" "as high as wide with $count dots"
            Assert-True ($size -gt 0 -and $size -ge $last -and $size -le 48) "$count dots to fit in the taskbar, not $size"
            $last = $size
            $bend.Arrange((New-Object Windows.Rect $bend.DesiredSize))
            # The middle of each dot, across and up from the corner
            $at = @(foreach ($d in $bend.Children) { $p = $d.TransformToAncestor($bend).Transform((New-Object Windows.Point 8, 8)); New-Object Windows.Point $p.X, ($size - $p.Y) })
            for ($i = 0; $i -lt $count; $i++) {
                Assert-True ($at[$i].X -ge 8 -and $at[$i].Y -ge 8) "dot $i of $count clear of the edges of the screen"
                Assert-True ([math]::Sqrt($at[$i].X * $at[$i].X + $at[$i].Y * $at[$i].Y) + 4 -le $bend.Round - 3) "dot $i of $count inside the curve"
                for ($j = 0; $j -lt $i; $j++) { Assert-True (($at[$i] - $at[$j]).Length -ge 11) "dots $j and $i of $count apart" }
            }
        }
    }

    It 'compiles and reads the windows of this PC' {
        $windows = [BotBar.Native]::GetWindows($PID)
        Assert-True ($null -ne $windows) 'a list, even if it is empty'
        Assert-True (@($windows | Where-Object Foreground).Count -le 1) 'at most one window in the foreground'
    }
}
