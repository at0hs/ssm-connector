BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\lib\SsmcMenu.psm1') -Force
    function New-TestItems {
        param([int]$Count)
        foreach ($i in 1..$Count) {
            $name = 'srv{0:D2}' -f $i
            [pscustomobject]@{ Label = $name; SearchText = "$name i-$i 10.0.0.$i"; Dim = $false; Value = $name }
        }
    }
    function Invoke-Keys {
        param($Items, [string[]]$Keys, [int]$PageSize = 5)
        $state = New-SsmcMenuState
        foreach ($key in $Keys) {
            if ($key.Length -eq 1) {
                $state = Update-SsmcMenuState -State $state -Items $Items -KeyName 'A' -KeyChar $key -PageSize $PageSize
            } else {
                $state = Update-SsmcMenuState -State $state -Items $Items -KeyName $key -PageSize $PageSize
            }
        }
        return $state
    }
}

Describe 'Get-SsmcMenuFilteredIndex' {
    It '絞り込み文字列が空ならすべての添字を返す' {
        @(Get-SsmcMenuFilteredIndex -Items @(New-TestItems 3) -Filter '').Count | Should -Be 3
    }
    It 'SearchText を大文字小文字を区別せずに部分一致で絞り込む' {
        (@(Get-SsmcMenuFilteredIndex -Items @(New-TestItems 12) -Filter 'SRV1') -join ',') | Should -Be '9,10,11'
    }
    It 'IP でも絞り込める' {
        (@(Get-SsmcMenuFilteredIndex -Items @(New-TestItems 3) -Filter '10.0.0.2') -join ',') | Should -Be '1'
    }
}

Describe 'Update-SsmcMenuState' {
    BeforeAll { $items = @(New-TestItems 12) }
    It '下矢印で移動し、末尾で止まる' {
        (Invoke-Keys $items @('DownArrow', 'DownArrow')).Cursor | Should -Be 2
        (Invoke-Keys $items (@('DownArrow') * 20)).Cursor | Should -Be 11
    }
    It '上矢印で移動し、先頭で止まる' {
        (Invoke-Keys $items @('UpArrow')).Cursor | Should -Be 0
    }
    It 'PageDown / PageUp で 1 ページ分移動する' {
        (Invoke-Keys $items @('PageDown')).Cursor | Should -Be 5
        (Invoke-Keys $items @('PageDown', 'PageDown', 'PageUp')).Cursor | Should -Be 5
    }
    It 'End / Home で末尾・先頭へ移動する' {
        (Invoke-Keys $items @('End')).Cursor | Should -Be 11
        (Invoke-Keys $items @('End', 'Home')).Cursor | Should -Be 0
    }
    It 'カーソルが表示範囲を超えたらスクロールする' {
        $state = Invoke-Keys $items (@('DownArrow') * 6)
        $state.Cursor | Should -Be 6
        $state.Top | Should -Be 2
        (Invoke-Keys $items @('End')).Top | Should -Be 7
    }
    It '文字入力で絞り込み、カーソルを先頭に戻す' {
        $state = Invoke-Keys $items @('DownArrow', 'DownArrow', '1')
        $state.Filter | Should -Be '1'
        $state.Cursor | Should -Be 0
        $state.Top | Should -Be 0
    }
    It 'Backspace で 1 文字消す' {
        (Invoke-Keys $items @('s', 'r', 'Backspace')).Filter | Should -Be 's'
    }
    It 'Enter で Select になる' {
        (Invoke-Keys $items @('Enter')).Action | Should -Be 'Select'
    }
    It '該当がなければ Enter しても Select にならない' {
        (Invoke-Keys $items @('z', 'z', 'Enter')).Action | Should -Be 'None'
    }
    It 'Escape で Cancel になる' {
        (Invoke-Keys $items @('Escape')).Action | Should -Be 'Cancel'
    }
}

Describe 'Update-SsmcMenuState（切り替えキー）' {
    BeforeAll {
        $items = @(New-TestItems 12)
        function Invoke-ToggleKeys {
            param($Items, [string[]]$Keys, [string]$ToggleKey = 'F2')
            $state = New-SsmcMenuState
            foreach ($key in $Keys) {
                if ($key.Length -eq 1) {
                    $state = Update-SsmcMenuState -State $state -Items $Items -KeyName 'A' -KeyChar $key -PageSize 5 -ToggleKey $ToggleKey
                } else {
                    $state = Update-SsmcMenuState -State $state -Items $Items -KeyName $key -PageSize 5 -ToggleKey $ToggleKey
                }
            }
            return $state
        }
    }
    It '-ToggleKey F2 のとき F2 は Toggle になり、絞り込みとカーソルは変わらない' {
        $state = Invoke-ToggleKeys $items @('s', 'DownArrow', 'DownArrow', 'F2')
        $state.Action | Should -Be 'Toggle'
        $state.Filter | Should -Be 's'
        $state.Cursor | Should -Be 2
    }
    It '-ToggleKey なしの F2 は従来どおり何もしない' {
        $state = Invoke-Keys $items @('DownArrow', 'F2')
        $state.Action | Should -Be 'None'
        $state.Filter | Should -Be ''
        $state.Cursor | Should -Be 1
    }
    It '絞り込み中でも F2 は文字として入らない' {
        $state = Invoke-ToggleKeys $items @('1', 'F2')
        $state.Filter | Should -Be '1'
        $state.Action | Should -Be 'Toggle'
    }
    It 'ToggleKey を渡しても Enter と Escape は従来どおり' {
        (Invoke-ToggleKeys $items @('Enter')).Action | Should -Be 'Select'
        (Invoke-ToggleKeys $items @('Escape')).Action | Should -Be 'Cancel'
    }
    It 'ToggleKey が空なら F2 でも Toggle にならない' {
        (Invoke-ToggleKeys $items @('F2') -ToggleKey '').Action | Should -Be 'None'
    }
}

Describe 'Switch-SsmcMenuToggle / Get-SsmcMenuToggleText' {
    BeforeAll {
        function New-ToggleObject {
            param([bool]$Enabled, [string]$Reason = '')
            $validate = if ($Reason) { { $Reason }.GetNewClosure() } else { { $null } }
            [pscustomobject]@{
                Enabled  = $Enabled
                Describe = { param($Value, $On) "describe $Value $On" }
                Validate = $validate
                Message  = ''
            }
        }
    }
    It 'OFF から ON へ切り替える（Validate が $null）' {
        $toggle = New-ToggleObject -Enabled $false
        Switch-SsmcMenuToggle -Toggle $toggle
        $toggle.Enabled | Should -BeTrue
        $toggle.Message | Should -Be ''
    }
    It 'ON から OFF へは Validate を呼ばずに切り替える' {
        $toggle = New-ToggleObject -Enabled $true -Reason '呼ばれてはいけない'
        Switch-SsmcMenuToggle -Toggle $toggle
        $toggle.Enabled | Should -BeFalse
        $toggle.Message | Should -Be ''
    }
    It 'Validate が理由を返したら OFF のままで Message に理由が入る' {
        $toggle = New-ToggleObject -Enabled $false -Reason '作れません'
        Switch-SsmcMenuToggle -Toggle $toggle
        $toggle.Enabled | Should -BeFalse
        $toggle.Message | Should -Be '作れません'
    }
    It 'Message が残っていても切り替えに成功すれば消える' {
        $toggle = New-ToggleObject -Enabled $false
        $toggle.Message = '古い理由'
        Switch-SsmcMenuToggle -Toggle $toggle
        $toggle.Message | Should -Be ''
    }
    It '表示行は Describe に強調行の Value と Enabled を渡す' {
        Get-SsmcMenuToggleText -Toggle (New-ToggleObject -Enabled $true) -Value 'srv02' | Should -Be 'describe srv02 True'
    }
    It 'Message があるときは Describe の代わりに ログ: OFF（理由） を表示する' {
        $toggle = New-ToggleObject -Enabled $false
        $toggle.Message = '作れません'
        Get-SsmcMenuToggleText -Toggle $toggle -Value 'srv02' | Should -Be 'ログ: OFF（作れません）'
    }
    It '該当なしのとき Value は $null で渡る' {
        Get-SsmcMenuToggleText -Toggle (New-ToggleObject -Enabled $false) -Value $null | Should -Be 'describe  False'
    }
}

Describe 'Format-SsmcMenuText' {
    It '幅に足りない分を空白で埋める' {
        Format-SsmcMenuText -Text 'abc' -Width 5 | Should -Be 'abc  '
    }
    It '全角文字を幅 2 として切り詰める' {
        Format-SsmcMenuText -Text 'あいう' -Width 5 | Should -Be 'あい '
    }
}

Describe 'Show-SsmcMenu（番号入力方式）' {
    BeforeEach {
        Mock -ModuleName SsmcMenu Write-Host { }
    }
    It 'コンソールでなければ番号入力方式に切り替える' {
        Mock -ModuleName SsmcMenu Test-SsmcInteractiveConsole { $false }
        Mock -ModuleName SsmcMenu Show-SsmcNumberMenu { 'picked' }
        Show-SsmcMenu -Title 't' -Items @(New-TestItems 2) | Should -Be 'picked'
    }
    It '番号で選んだ項目の Value を返す（不正な入力は聞き直す）' {
        $answers = [System.Collections.Queue]::new(@('x', '9', '2'))
        Mock -ModuleName SsmcMenu Read-Host { $answers.Dequeue() }
        Show-SsmcNumberMenu -Title 't' -Items @(New-TestItems 3) | Should -Be 'srv02'
        Should -Invoke -ModuleName SsmcMenu Read-Host -Times 3 -Exactly
    }
    It 'q で $null を返す' {
        Mock -ModuleName SsmcMenu Read-Host { 'q' }
        Show-SsmcNumberMenu -Title 't' -Items @(New-TestItems 3) | Should -BeNullOrEmpty
    }
}

Describe 'Read-SsmcConfirmation' {
    It 'y なら true' {
        Mock -ModuleName SsmcMenu Read-Host { 'y' }
        Read-SsmcConfirmation -Message '接続しますか？' | Should -BeTrue
    }
    It '空入力なら false' {
        Mock -ModuleName SsmcMenu Read-Host { '' }
        Read-SsmcConfirmation -Message '接続しますか？' | Should -BeFalse
    }
    It '-DefaultYes なら空入力で true' {
        Mock -ModuleName SsmcMenu Read-Host { '' }
        Read-SsmcConfirmation -Message '接続しますか？' -DefaultYes | Should -BeTrue
    }
    It '-DefaultYes でも n なら false' {
        Mock -ModuleName SsmcMenu Read-Host { 'n' }
        Read-SsmcConfirmation -Message '接続しますか？' -DefaultYes | Should -BeFalse
    }
    It '-DefaultYes なら表示は [Y/n]' {
        Mock -ModuleName SsmcMenu Read-Host { '' }
        Read-SsmcConfirmation -Message 'M' -DefaultYes | Out-Null
        Should -Invoke -ModuleName SsmcMenu Read-Host -Times 1 -Exactly -ParameterFilter { $Prompt -eq 'M [Y/n]' }
    }
    It '-DefaultYes なしなら表示は [y/N]' {
        Mock -ModuleName SsmcMenu Read-Host { '' }
        Read-SsmcConfirmation -Message 'M' | Out-Null
        Should -Invoke -ModuleName SsmcMenu Read-Host -Times 1 -Exactly -ParameterFilter { $Prompt -eq 'M [y/N]' }
    }
}

Describe 'Show-SsmcMenu（番号入力方式の切り替え確認）' {
    BeforeAll {
        function New-TestToggle {
            param([bool]$Enabled, [AllowNull()][string]$Reason = $null)
            $toggle = [pscustomobject]@{
                Enabled  = $Enabled
                Describe = { param($Value, $On) "describe $Value $On" }
                Validate = { $null }
                Message  = ''
            }
            if ($Reason) { $toggle.Validate = { $Reason }.GetNewClosure() }
            return $toggle
        }
    }
    BeforeEach {
        Mock -ModuleName SsmcMenu Write-Host { }
        Mock -ModuleName SsmcMenu Test-SsmcInteractiveConsole { $false }
    }
    It '選択のあとに確認が出て、Y なら Enabled が維持される' {
        $answers = [System.Collections.Queue]::new(@('2', 'y'))
        Mock -ModuleName SsmcMenu Read-Host { $answers.Dequeue() }
        $toggle = New-TestToggle -Enabled $true
        Show-SsmcMenu -Title 't' -Items @(New-TestItems 3) -Toggle $toggle | Should -Be 'srv02'
        $toggle.Enabled | Should -BeTrue
        Should -Invoke -ModuleName SsmcMenu Read-Host -Times 2 -Exactly
        Should -Invoke -ModuleName SsmcMenu Read-Host -Times 1 -Exactly -ParameterFilter { $Prompt -eq 'ログを記録しますか？ [Y/n]' }
    }
    It 'N なら Enabled が false になる' {
        $answers = [System.Collections.Queue]::new(@('1', 'n'))
        Mock -ModuleName SsmcMenu Read-Host { $answers.Dequeue() }
        $toggle = New-TestToggle -Enabled $true
        Show-SsmcMenu -Title 't' -Items @(New-TestItems 3) -Toggle $toggle | Should -Be 'srv01'
        $toggle.Enabled | Should -BeFalse
    }
    It '初期状態が OFF なら空入力は N として扱う' {
        $answers = [System.Collections.Queue]::new(@('1', ''))
        Mock -ModuleName SsmcMenu Read-Host { $answers.Dequeue() }
        $toggle = New-TestToggle -Enabled $false
        Show-SsmcMenu -Title 't' -Items @(New-TestItems 3) -Toggle $toggle | Should -Be 'srv01'
        $toggle.Enabled | Should -BeFalse
        Should -Invoke -ModuleName SsmcMenu Read-Host -Times 1 -Exactly -ParameterFilter { $Prompt -eq 'ログを記録しますか？ [y/N]' }
    }
    It 'Y でも Validate が理由を返したら Enabled=false にして理由を表示する' {
        $answers = [System.Collections.Queue]::new(@('1', 'y'))
        Mock -ModuleName SsmcMenu Read-Host { $answers.Dequeue() }
        $toggle = New-TestToggle -Enabled $false -Reason 'ディレクトリを作れません'
        Show-SsmcMenu -Title 't' -Items @(New-TestItems 3) -Toggle $toggle | Should -Be 'srv01'
        $toggle.Enabled | Should -BeFalse
        Should -Invoke -ModuleName SsmcMenu Write-Host -ParameterFilter { "$Object" -match 'ディレクトリを作れません' -and "$Object" -match 'ログを記録せずに接続します' } -Times 1 -Exactly
    }
    It 'q で終了したときは確認を出さずに $null を返す' {
        Mock -ModuleName SsmcMenu Read-Host { 'q' }
        $toggle = New-TestToggle -Enabled $true
        Show-SsmcMenu -Title 't' -Items @(New-TestItems 3) -Toggle $toggle | Should -BeNullOrEmpty
        Should -Invoke -ModuleName SsmcMenu Read-Host -Times 1 -Exactly
    }
    It '-Toggle なしの呼び出しは確認を出さない' {
        Mock -ModuleName SsmcMenu Read-Host { '2' }
        Show-SsmcMenu -Title 't' -Items @(New-TestItems 3) | Should -Be 'srv02'
        Should -Invoke -ModuleName SsmcMenu Read-Host -Times 1 -Exactly
    }
}
