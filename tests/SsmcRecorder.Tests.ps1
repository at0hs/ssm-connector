BeforeDiscovery {
    # Describe の -Skip は探索時に決まるため、型の読み込みもここで行う
    if (-not ('Ssmc.SessionRecorder' -as [type])) {
        Add-Type -Path (Join-Path $PSScriptRoot '..\lib\SsmcRecorder.cs')
    }
    $script:conPtySmoke = [Ssmc.SessionRecorder]::IsSupported()
}

BeforeAll {
    # 同じセッションで Add-Type を 2 回実行すると型の重複で失敗するため、未読み込みのときだけ実行する
    if (-not ('Ssmc.LogSanitizer' -as [type])) {
        Add-Type -Path (Join-Path $PSScriptRoot '..\lib\SsmcRecorder.cs')
    }
    # ログへの書き込みが必ず失敗するストリーム（ログ書き込み失敗のテスト用）
    if (-not ('SsmcTestSupport.ThrowingStream' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
namespace SsmcTestSupport
{
    public sealed class ThrowingStream : Stream
    {
        public override bool CanRead { get { return false; } }
        public override bool CanSeek { get { return false; } }
        public override bool CanWrite { get { return true; } }
        public override long Length { get { throw new NotSupportedException(); } }
        public override long Position { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) { throw new NotSupportedException(); }
        public override long Seek(long offset, SeekOrigin origin) { throw new NotSupportedException(); }
        public override void SetLength(long value) { throw new NotSupportedException(); }
        public override void Write(byte[] buffer, int offset, int count) { throw new IOException("disk full"); }
    }
}
'@
    }
    $script:E = [string][char]27
    $script:Bel = [string][char]7

    # まとめて Feed し、最後に Flush した結果（改行付きの確定行 + 保持分）を返す
    function Invoke-Sanitize {
        param([string]$Text)
        $s = New-Object Ssmc.LogSanitizer
        $s.Feed($Text) + $s.Flush()
    }
    # 1 文字ずつ Feed し、最後に Flush した結果を返す
    function Invoke-SanitizeByChar {
        param([string]$Text)
        $s = New-Object Ssmc.LogSanitizer
        $sb = New-Object System.Text.StringBuilder
        foreach ($c in $Text.ToCharArray()) { [void]$sb.Append($s.Feed([string]$c)) }
        [void]$sb.Append($s.Flush())
        $sb.ToString()
    }
}

Describe 'LogSanitizer の基本' {
    It '色の指定を取り除く' {
        Invoke-Sanitize "$E[31mred$E[0m`r`n" | Should -Be "red`r`n"
    }
    It 'Backspace で 1 文字戻って上書きする' {
        Invoke-Sanitize "abc`b`bX`r`n" | Should -Be "aXc`r`n"
    }
    It 'Backspace は行頭より先へ戻らない' {
        Invoke-Sanitize "`b`bab`r`n" | Should -Be "ab`r`n"
    }
    It '\r で行頭に戻って上書きする' {
        Invoke-Sanitize "hello`rHE`r`n" | Should -Be "HEllo`r`n"
    }
    It 'CSI K（0）でカーソル以降を消す' {
        Invoke-Sanitize "abcdef$E[3D$E[K`r`n" | Should -Be "abc`r`n"
    }
    It 'CSI 1K でカーソルまでを消す' {
        Invoke-Sanitize "abcdef$E[3D$E[1K`r`n" | Should -Be "    ef`r`n"
    }
    It 'CSI 2K で行全体を消す' {
        Invoke-Sanitize "abcdef$E[2Kxy`r`n" | Should -Be "      xy`r`n"
    }
    It 'CSI P で文字を削除して詰める' {
        Invoke-Sanitize "abcdef$E[3D$E[2P`r`n" | Should -Be "abcf`r`n"
    }
    It 'CSI @ で空白を挿入する' {
        Invoke-Sanitize "abcd$E[2D$E[2@`r`n" | Should -Be "ab  cd`r`n"
    }
    It 'CSI X でカーソル位置から文字を空白にする' {
        Invoke-Sanitize "abcdef$E[4D$E[2X`r`n" | Should -Be "ab  ef`r`n"
    }
    It 'CSI G で桁を指定する（1 始まり）' {
        Invoke-Sanitize "abcdef$E[2GX`r`n" | Should -Be "aXcdef`r`n"
    }
    It 'OSC（BEL 終端）が残らない' {
        Invoke-Sanitize ("$E]0;title here$Bel" + "ok`r`n") | Should -Be "ok`r`n"
    }
    It 'OSC（ST 終端）が残らない' {
        Invoke-Sanitize "$E]0;title here$E\ok`r`n" | Should -Be "ok`r`n"
    }
    It '全角文字はそのまま残る' {
        Invoke-Sanitize "本番`r`n" | Should -Be "本番`r`n"
    }
    It '全画面アプリ（代替画面）の出力も省略しない' {
        Invoke-Sanitize "before`r`n$E[?1049h$E[Hvim line$E[K`r`n$E[?1049lafter`r`n" |
            Should -Be "before`r`nvim line`r`nafter`r`n"
    }
    It 'タブは残り、その他の制御文字は落ちる' {
        Invoke-Sanitize "a`tb$Bel$([char]0)$([char]0x7f)c`r`n" | Should -Be "a`tbc`r`n"
    }
    It '行末の空白を取り除く' {
        Invoke-Sanitize "abc   `r`n" | Should -Be "abc`r`n"
    }
    It '空行が続いても崩れない' {
        Invoke-Sanitize "exit`r`n`n`n" | Should -Be "exit`r`n`r`n`r`n"
        Invoke-Sanitize "^C`r`n" | Should -Be "^C`r`n"
    }
}

Describe 'LogSanitizer の ConPTY の出力の例' {
    It 'プロンプトの再描画が 1 行になる' {
        Invoke-Sanitize ("sh-5.2`$ `r" + "sh-5.2`$$E[K$E[1Cvim test.txt`r`n") | Should -Be "sh-5.2`$ vim test.txt`r`n"
    }
    It '空白の代わりのカーソル移動を空白で埋める' {
        Invoke-Sanitize "a$E[5Cb`r`n" | Should -Be "a     b`r`n"
    }
    It '通常の出力はそのまま行になる' {
        Invoke-Sanitize "free`r`nMem:          422188      124520`r`n" |
            Should -Be "free`r`nMem:          422188      124520`r`n"
    }
    It '行が変わる絶対位置指定は改行になる' {
        $s = New-Object Ssmc.LogSanitizer
        $s.Feed("$E[2;1Hfoo$E[3;1Hbar") | Should -Be "foo`r`n"
        $s.Flush() | Should -Be 'bar'
    }
    It '同じ行への絶対位置指定は桁だけを合わせる' {
        Invoke-Sanitize "abc$E[1;2HX`r`n" | Should -Be "aXc`r`n"
        Invoke-Sanitize "abc$E[1;1HX`r`n" | Should -Be "Xbc`r`n"
    }
    It '画面消去は確定済みの行を消さない' {
        $s = New-Object Ssmc.LogSanitizer
        $out = $s.Feed("one`r`nx$E[2J$E[Hy`r`n")
        $out | Should -Be "one`r`nx`r`ny`r`n"
    }
    It 'CSI J（0, 1）は行を変えない' {
        Invoke-Sanitize "abc$E[J$E[1Jdef`r`n" | Should -Be "abcdef`r`n"
    }
    It 'モード切り替えやウィンドウ操作は取り除く' {
        Invoke-Sanitize "$E[?25l$E[?2004h$E[8;30;120t$E[39;49mok$E[?25h`r`n" | Should -Be "ok`r`n"
    }
    It '内容のない行で位置が変わっても何も出さない' {
        Invoke-Sanitize "$E[5;1H$E[6;1Hx`r`n" | Should -Be "x`r`n"
    }
}

Describe 'LogSanitizer の分割と終端' {
    It 'Feed は確定した行だけを返し、続きは Flush で返す' {
        $s = New-Object Ssmc.LogSanitizer
        $s.Feed("line1`r`npart") | Should -Be "line1`r`n"
        $s.Feed('ial') | Should -Be ''
        $s.Flush() | Should -Be 'partial'
        $s.Flush() | Should -Be ''
    }
    It 'Flush は行末の空白を取り除く' {
        $s = New-Object Ssmc.LogSanitizer
        [void]$s.Feed('abc   ')
        $s.Flush() | Should -Be 'abc'
    }
    It 'Flush の後は新しい行から始まる' {
        $s = New-Object Ssmc.LogSanitizer
        [void]$s.Feed('abc')
        [void]$s.Flush()
        $s.Feed("x`r`n") | Should -Be "x`r`n"
    }
    It '1 文字ずつ Feed してもまとめて Feed した結果と同じになる' -ForEach @(
        @{ Name = '色と CRLF'; Text = "$E[31mred$E[0m`r`nplain`r`n" }
        @{ Name = 'Backspace と上書き'; Text = "abc`b`bX`rHE`r`nsh-5.2`$ `rsh-5.2`$$E[K$E[1Cvim`r`n" }
        @{ Name = 'OSC（BEL と ST）'; Text = "$E]0;t1$Bel" + "a$E]2;t2$E\b`r`n" }
        @{ Name = '絶対位置と画面消去'; Text = "$E[2;1Hfoo$E[3;1Hbar$E[2J$E[Hy$E[5Cz`r`n" }
        @{ Name = 'サロゲートペア'; Text = "a" + [char]::ConvertFromUtf32(0x20BB7) + "b本番`r`n" }
        @{ Name = '代替画面'; Text = "$E[?1049hhello$E[K`r`n$E[?1049lbye`r`n" }
    ) {
        $whole = Invoke-Sanitize $Text
        $byChar = Invoke-SanitizeByChar $Text
        $byChar | Should -Be $whole
        $whole.Length | Should -BeGreaterThan 0
    }
    It 'サロゲートペアの途中で区切っても 1 文字として出る' {
        $pair = [char]::ConvertFromUtf32(0x20BB7)
        $s = New-Object Ssmc.LogSanitizer
        [void]$s.Feed('a' + $pair[0])
        $s.Feed([string]$pair[1] + "`r`n") | Should -Be ('a' + $pair + "`r`n")
    }
    It '対にならないサロゲートは捨てる' {
        $pair = [char]::ConvertFromUtf32(0x20BB7)
        Invoke-Sanitize ('a' + $pair[0] + 'b' + $pair[1] + "c`r`n") | Should -Be "abc`r`n"
    }
    It 'ESC シーケンスの途中で区切っても続きが文字として出ない' {
        $s = New-Object Ssmc.LogSanitizer
        $out = $s.Feed("a$E[3") + $s.Feed('1mb') + $s.Feed("$E") + $s.Feed(']0;t') + $s.Feed("$Bel" + "c`r`n")
        $out | Should -Be "abc`r`n"
    }
}

Describe 'LogSanitizer の不正な入力' {
    It 'ESC の後が導入文字でなければ ESC と次の 1 文字を捨てる' {
        Invoke-Sanitize "a$($E)7b$($E)Mc$($E)=d`r`n" | Should -Be "abcd`r`n"
    }
    It '文字集合の指定（ESC ( B）を取り除く' {
        Invoke-Sanitize "a$E(Bb`r`n" | Should -Be "ab`r`n"
    }
    It '終わらない CSI は 64 文字で諦めて止まらない' {
        $long = $E + '[' + ('1;' * 40) + 'tail'
        $out = Invoke-Sanitize ($long + "`r`n")
        $out | Should -Not -Match ([regex]::Escape($E))
        $out | Should -Match 'tail'
    }
    It '終わらない OSC は 512 文字で諦めて止まらない' {
        $out = Invoke-Sanitize ("$E]0;" + ('x' * 600) + "`r`nnext`r`n")
        $out | Should -Not -Match ([regex]::Escape($E))
        $out | Should -Match 'next'
    }
    It '桁の大きすぎる指定でも例外にならず、極端に大きくならない' {
        $out = Invoke-Sanitize "a$E[999999999Cb`r`n"
        $out.Length | Should -BeLessThan 20000
    }
    It '文字の途中の ESC は新しいシーケンスとして扱う' {
        Invoke-Sanitize "a$E[3$($E)[1mb`r`n" | Should -Be "ab`r`n"
    }
    It '挿入（CSI @）を繰り返しても 1 行の上限を超えない' {
        $s = New-Object Ssmc.LogSanitizer
        [void]$s.Feed("abc`r")
        $insert = "$E[9999@"
        $s.Feed($insert * 3000) | Should -Be ''
        $text = $s.Flush()
        $text.Length | Should -BeLessOrEqual 20000
        $text | Should -Match 'abc$'
    }
    It '改行のない 1 MB の行は 20000 文字で切り詰める' {
        $s = New-Object Ssmc.LogSanitizer
        $chunk = 'x' * 65536
        1..16 | ForEach-Object { [void]$s.Feed($chunk) }
        $s.Flush().Length | Should -Be 20000
    }
    It '桁の大きすぎる右移動の後でも行は上限を超えない' {
        $out = Invoke-Sanitize "$E[99999999999CY`r`n"
        $out.Length | Should -BeLessOrEqual 20002
        $out | Should -Match ('Y' + [char]13 + [char]10 + '$')
    }
    It '9999 桁を超える行でも右移動で戻らない' {
        $out = Invoke-Sanitize (('x' * 12000) + "$E[CY`r`n")
        $out | Should -Be (('x' * 12000) + " Y`r`n")
    }
    It '改行を受け取ると行番号が進み、同じ行番号への移動で前の行を上書きしない' {
        Invoke-Sanitize "a$E[2;1Hb`r`nc$E[2;1Hd`r`n" | Should -Be "a`r`nb`r`nc`r`nd`r`n"
    }
}

# SessionRecorder.Run は実コンソールが要るため、対話の動作（キー入力、リサイズ、Ctrl+C）は自動テストしない（設計書 §8.2 の手動確認）。
# ここでは、cmd.exe を ConPTY の中で動かして、出力のログへの記録と終了コードだけを確認する。
Describe 'SessionRecorder.IsSupported' {
    It '例外を投げずに真偽値を返す' {
        [Ssmc.SessionRecorder]::IsSupported() | Should -BeOfType [bool]
    }
}

Describe 'SessionRecorder.Run (ConPTY 実機)' -Skip:(-not $script:conPtySmoke) {
    BeforeAll {
        # ハングしても Pester が止まらないよう、別スレッドで実行して時間を区切る
        function Invoke-RunWithTimeout {
            param([string]$CommandLine, $Log, $Screen, [int]$TimeoutSeconds = 30)
            $ps = [powershell]::Create()
            $timedOut = $false
            try {
                [void]$ps.AddScript({
                    param($CommandLine, $Log, $Screen)
                    [Ssmc.SessionRecorder]::Run($CommandLine, $Log, $Screen)
                }).AddArgument($CommandLine).AddArgument($Log).AddArgument($Screen)
                $async = $ps.BeginInvoke()
                if (-not $async.AsyncWaitHandle.WaitOne($TimeoutSeconds * 1000)) {
                    # Stop() は同期的で、止まらない Run では戻ってこないため、待たずに止めて失敗にする
                    [void]$ps.BeginStop($null, $null)
                    $timedOut = $true
                    throw "Run が $TimeoutSeconds 秒以内に終わりませんでした。"
                }
                $output = $ps.EndInvoke($async)
                if ($ps.HadErrors) { throw $ps.Streams.Error[0].Exception }
                return $output[0]
            } finally {
                # 止まらなかった場合の Dispose も待ちに入る可能性があるため、行わずに残す
                if (-not $timedOut) { $ps.Dispose() }
            }
        }
    }
    BeforeEach {
        $script:log = [System.IO.MemoryStream]::new()
        $script:screen = [System.IO.MemoryStream]::new()
    }
    It '出力を整形してログ（UTF-8、BOM なし）へ、画面用のストリームへはそのまま書く' {
        $result = Invoke-RunWithTimeout -CommandLine 'cmd.exe /c echo hello-conpty' -Log $script:log -Screen $script:screen
        $result.ExitCode | Should -Be 0
        $result.LogWriteFailed | Should -BeFalse
        $bytes = $script:log.ToArray()
        $bytes.Length | Should -BeGreaterThan 0
        ($bytes[0..2] -join ',') | Should -Not -Be '239,187,191'
        [System.Text.Encoding]::UTF8.GetString($bytes) | Should -BeLike '*hello-conpty*'
        # 画面側には端末制御用の ESC 入りの生の出力が届く
        [System.Text.Encoding]::UTF8.GetString($script:screen.ToArray()) | Should -BeLike '*hello-conpty*'
        $script:screen.ToArray() -contains 27 | Should -BeTrue
        # ログには端末制御の ESC も、文字化けの代替文字（U+FFFD）も入らない
        $bytes -contains 27 | Should -BeFalse
        [System.Text.Encoding]::UTF8.GetString($bytes).Contains([string][char]0xFFFD) | Should -BeFalse
        # ログは閉じない（呼び出し元のもの）ので、Run のあとも書き込める
        $script:log.CanWrite | Should -BeTrue
        { $script:log.WriteByte(65) } | Should -Not -Throw
    }
    It '日本語の出力も UTF-8 のままログに記録する' {
        $result = Invoke-RunWithTimeout -CommandLine 'cmd.exe /c echo 日本語テスト' -Log $script:log -Screen $script:screen
        $result.ExitCode | Should -Be 0
        [System.Text.Encoding]::UTF8.GetString($script:log.ToArray()) | Should -BeLike '*日本語テスト*'
    }
    It '子プロセスの終了コードを返す' {
        $result = Invoke-RunWithTimeout -CommandLine 'cmd.exe /c exit 7' -Log $script:log -Screen $script:screen
        $result.ExitCode | Should -Be 7
    }
    It '最後の出力に改行がなくても、書きかけの行は CRLF で終わる（続けて書く行が同じ行に載らない）' {
        $result = Invoke-RunWithTimeout -CommandLine 'cmd.exe /c "<nul set /p=abc & exit /b 0"' -Log $script:log -Screen $script:screen
        $result.ExitCode | Should -Be 0
        $text = [System.Text.Encoding]::UTF8.GetString($script:log.ToArray())
        $text.EndsWith("abc`r`n") | Should -BeTrue
    }
    It 'ログへの書き込みが失敗しても、セッションは続いて LogWriteFailed になる' {
        $failing = [SsmcTestSupport.ThrowingStream]::new()
        $result = Invoke-RunWithTimeout -CommandLine 'cmd.exe /c echo hello-conpty' -Log $failing -Screen $script:screen
        $result.ExitCode | Should -Be 0
        $result.LogWriteFailed | Should -BeTrue
        [System.Text.Encoding]::UTF8.GetString($script:screen.ToArray()) | Should -BeLike '*hello-conpty*'
    }
}
