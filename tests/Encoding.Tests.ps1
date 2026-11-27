BeforeDiscovery {
    $root = Split-Path -Parent $PSScriptRoot
    # 5.1 では -LiteralPath と -Include の併用で全ファイルが対象になるため、拡張子で絞り込む
    $files = @(Get-ChildItem -LiteralPath $root -Recurse -File |
        Where-Object { $_.Extension -in '.ps1', '.psm1', '.cs' } |
        ForEach-Object { @{ Path = $_.FullName; Name = $_.Name } })
}

Describe 'ファイルの文字コード' {
    It '<Name> は UTF-8 (BOM 付き) で保存されている' -ForEach $files {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        ($bytes[0..2] -join ',') | Should -Be '239,187,191'
    }
    It '<Name> の改行は CRLF だけである (LF 単独の行がない)' -ForEach $files {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        $text = [System.Text.Encoding]::GetEncoding(28591).GetString($bytes)
        $lone = [regex]::Matches($text, '(?<!' + [char]13 + ')' + [char]10).Count
        $lone | Should -Be 0
    }
}
