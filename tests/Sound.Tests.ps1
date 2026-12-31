# Tests for the volume of the sounds. They look at the sound data and play nothing.

Describe 'Sound volume' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        . ([scriptblock]::Create((Get-BotBarCode -Function 'Get-Gain', 'Update-Sounds')))
        # The C# at the top of BotBar.ps1, compiled on its own
        $add = (Get-ScriptAst $botbarPath).Ast.Find({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.Extent.Text -like 'Add-Type -TypeDefinition*' }, $true)
        if (-not ('BotBar.Native' -as [type])) { . ([scriptblock]::Create($add.Extent.Text)) }
        $players = @{}
        function Get-Peak($volume, $sound) {
            $settings = @{ Volume = $volume }
            Update-Sounds
            $bytes = $players[$sound].Stream.ToArray()
            $peak = 0
            for ($i = 44; $i -lt $bytes.Length; $i += 2) { $peak = [math]::Max($peak, [math]::Abs([int][BitConverter]::ToInt16($bytes, $i))) }
            $peak
        }
    }

    It 'leaves the sounds as they are at 50 and stays between silent and 4 times as loud' {
        Assert-Equal 1 (Get-Gain 50) 'the gain at 50'
        Assert-Equal 0 (Get-Gain 0) 'the gain at 0'
        Assert-Equal 4 (Get-Gain 100) 'the gain at 100'
        Assert-Equal 0 (Get-Gain -20) 'the gain below 0'
        Assert-Equal 4 (Get-Gain 900) 'the gain above 100'
    }

    It 'gets louder without distorting, down to silence' {
        foreach ($sound in 'done', 'waiting') {
            $normal = Get-Peak 50 $sound; $full = Get-Peak 100 $sound
            Assert-Equal 0 (Get-Peak 0 $sound) "the peak of $sound at 0"
            Assert-True ([math]::Abs($full - 4 * $normal) -le 4) "$sound to be 4 times as loud at 100 as at 50, not cut off ($normal, $full)"
            Assert-True ($full -lt 32000) "$sound to stay clear of the limit at 100 ($full)"
        }
    }
}
