// SsmcRecorder.cs
//
// セッションログ記録の C# 実装（設計書 ssmc-log-design.md）。
// Windows PowerShell 5.1 の Add-Type は C# 5 のコンパイラを使うため、C# 6 以降の構文は使わない。

using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace Ssmc
{
    /// <summary>
    /// 画面に出た文字列の断片を、「画面を見たときの文字」だけの行に整形する（設計書 6.2）。
    /// 1 行ぶんのバッファとカーソル位置だけを持つ。画面全体は保持しない。
    /// 入力は Feed に任意の位置で区切って渡してよい（エスケープシーケンスやサロゲートペアの途中でもよい）。
    /// </summary>
    public sealed class LogSanitizer
    {
        private const int MaxCsiLength = 64;
        private const int MaxOscLength = 512;
        private const int MaxEscIntermediates = 16;
        // 桁やパラメーターの上限。極端に大きい値で巨大な空白を作らないようにする。
        private const int MaxParam = 9999;
        // 1 行の最大長（コードポイント数）。これを超える文字は捨てる（折り返さない）。
        // 改行のない巨大な出力や、挿入（ESC[n@）の繰り返しで、メモリや CPU を使い切らないための上限。
        // MaxLine より長い行は、ログでは MaxLine で切り詰められる。
        private const int MaxLine = 20000;

        private enum State
        {
            Normal,
            Esc,        // ESC の直後
            EscInter,   // ESC ( B のような、中間文字付きの 2 文字以上の列
            Csi,        // ESC [
            Str,        // ESC ] (OSC) / ESC P (DCS) / ESC X / ESC ^ / ESC _ 。BEL か ST まで読み捨てる
            StrEsc      // Str の中で ESC を受け取った直後
        }

        // 現在の行。コードポイントの並び（サロゲートペアは 1 要素）。桁の数え方は文字単位で、全角でも 1。
        private readonly List<int> line = new List<int>();
        private int column;
        // ESC[r;cH の行番号の追跡。最初は 1。
        private int currentRow = 1;
        // 挿入する空白を作るための作業用の領域（呼び出しごとに確保しない）。
        private readonly List<int> blanks = new List<int>();

        private State state = State.Normal;
        private readonly StringBuilder csi = new StringBuilder();
        private int strLength;
        private int interLength;
        private char pendingHigh;

        /// <summary>断片を受け取り、確定した行（各行の末尾は CRLF）を返す。続きが届いていない行は保持する。</summary>
        public string Feed(string chunk)
        {
            if (string.IsNullOrEmpty(chunk))
            {
                return string.Empty;
            }
            StringBuilder output = new StringBuilder();
            for (int i = 0; i < chunk.Length; i++)
            {
                Process(chunk[i], output);
            }
            return output.ToString();
        }

        /// <summary>保持中の行を（改行なしで）返して空にする。何も保持していなければ空文字列。</summary>
        public string Flush()
        {
            string text = LineText();
            line.Clear();
            column = 0;
            state = State.Normal;
            csi.Length = 0;
            pendingHigh = '\0';
            return text;
        }

        private void Process(char c, StringBuilder output)
        {
            switch (state)
            {
                case State.Normal:
                    ProcessNormal(c, output);
                    break;
                case State.Esc:
                    ProcessEsc(c, output);
                    break;
                case State.EscInter:
                    ProcessEscInter(c, output);
                    break;
                case State.Csi:
                    ProcessCsi(c, output);
                    break;
                case State.Str:
                    ProcessStr(c);
                    break;
                case State.StrEsc:
                    if (c == '\\')
                    {
                        state = State.Normal;
                    }
                    else
                    {
                        // ST ではなく、別のシーケンスの開始。文字列は打ち切る。
                        state = State.Esc;
                        ProcessEsc(c, output);
                    }
                    break;
            }
        }

        private void ProcessNormal(char c, StringBuilder output)
        {
            if (pendingHigh != '\0')
            {
                char high = pendingHigh;
                pendingHigh = '\0';
                if (char.IsLowSurrogate(c))
                {
                    Put(char.ConvertToUtf32(high, c));
                    return;
                }
                // 対にならなかった上位サロゲートは捨てる。
            }

            if (c == '\x1b')
            {
                state = State.Esc;
            }
            else if (c == '\n')
            {
                // LF は行を確定する。ConPTY は CRLF で出力するので、LF 単独の扱いは実質使われない。
                // 単独で来た場合は、新しい行の桁を 0 に戻す（階段状に空白が入ってログを読みにくくしない）。
                // 追跡している行番号は 1 つ進める（ESC[r;cH で同じ番号へ戻ったときに、上書きではなく改行にするため）。
                // 画面の下端でのスクロールは追跡しないので、番号はずれうる。ずれた場合は上書きより改行を選ぶ。
                ConfirmLine(output);
                currentRow = Math.Min(currentRow + 1, MaxParam);
            }
            else if (c == '\r')
            {
                column = 0;
            }
            else if (c == '\b')
            {
                if (column > 0)
                {
                    column--;
                }
            }
            else if (c == '\t')
            {
                Put('\t');
            }
            else if (c < ' ' || c == '\x7f' || (c >= '\x80' && c <= '\x9f'))
            {
                // その他の制御文字（BEL など）は捨てる。
            }
            else if (char.IsHighSurrogate(c))
            {
                pendingHigh = c;
            }
            else if (char.IsLowSurrogate(c))
            {
                // 対にならない下位サロゲートは捨てる。
            }
            else
            {
                Put(c);
            }
        }

        private void ProcessEsc(char c, StringBuilder output)
        {
            if (c == '[')
            {
                csi.Length = 0;
                state = State.Csi;
            }
            else if (c == ']' || c == 'P' || c == 'X' || c == '^' || c == '_')
            {
                strLength = 0;
                state = State.Str;
            }
            else if (c >= ' ' && c <= '/')
            {
                interLength = 1;
                state = State.EscInter;
            }
            else if (c == '\x1b')
            {
                // ESC ESC: 後ろの ESC を新しい開始として扱う。
            }
            else if (c < ' ')
            {
                // ESC の直後の制御文字は、ESC だけを捨てて通常どおり扱う（改行を落とさないため）。
                state = State.Normal;
                ProcessNormal(c, output);
            }
            else
            {
                // ESC 7、ESC M、ESC = など。ESC と次の 1 文字を捨てる。
                state = State.Normal;
            }
        }

        private void ProcessEscInter(char c, StringBuilder output)
        {
            if (c >= ' ' && c <= '/' && interLength < MaxEscIntermediates)
            {
                interLength++;
            }
            else if (c >= '0' && c <= '~')
            {
                state = State.Normal;
            }
            else if (c == '\x1b')
            {
                state = State.Esc;
            }
            else
            {
                state = State.Normal;
                ProcessNormal(c, output);
            }
        }

        private void ProcessCsi(char c, StringBuilder output)
        {
            if (c >= '@' && c <= '~')
            {
                state = State.Normal;
                DispatchCsi(c, output);
            }
            else if (c >= ' ' && c <= '?')
            {
                if (csi.Length >= MaxCsiLength)
                {
                    // 終端が来ないシーケンスは、そこまでを捨てて通常の文字に戻る。
                    state = State.Normal;
                    csi.Length = 0;
                    ProcessNormal(c, output);
                }
                else
                {
                    csi.Append(c);
                }
            }
            else if (c == '\x1b')
            {
                state = State.Esc;
            }
            else
            {
                // 途中で制御文字などが来たら、シーケンスを諦めて通常の文字として扱う。
                state = State.Normal;
                ProcessNormal(c, output);
            }
        }

        private void ProcessStr(char c)
        {
            if (c == '\a')
            {
                state = State.Normal;
            }
            else if (c == '\x1b')
            {
                state = State.StrEsc;
            }
            else
            {
                strLength++;
                if (strLength >= MaxOscLength)
                {
                    // 終端が来ない場合は、そこまでを捨てて通常の文字に戻る。
                    state = State.Normal;
                }
            }
        }

        private void DispatchCsi(char final, StringBuilder output)
        {
            string raw = csi.ToString();
            csi.Length = 0;

            // 私的モード（ESC[?1049h など）、中間文字付き（ESC[ q など）は何もしない。
            if (raw.Length > 0)
            {
                char first = raw[0];
                if (first == '?' || first == '<' || first == '=' || first == '>')
                {
                    return;
                }
            }
            for (int i = 0; i < raw.Length; i++)
            {
                if (raw[i] >= ' ' && raw[i] <= '/')
                {
                    return;
                }
            }

            int[] p = ParseParams(raw);
            int p0 = p.Length > 0 ? p[0] : -1;
            int count = p0 > 0 ? p0 : 1; // 省略と 0 はどちらも 1 として扱う個数・桁

            switch (final)
            {
                case 'K':
                    EraseInLine(p0 < 0 ? 0 : p0);
                    break;
                case 'P':
                    if (column < line.Count)
                    {
                        line.RemoveRange(column, Math.Min(count, line.Count - column));
                    }
                    break;
                case '@':
                    if (column < line.Count)
                    {
                        int room = Math.Min(count, MaxLine - line.Count);
                        if (room > 0)
                        {
                            blanks.Clear();
                            for (int i = 0; i < room; i++)
                            {
                                blanks.Add(' ');
                            }
                            line.InsertRange(column, blanks);
                        }
                    }
                    break;
                case 'X':
                    for (int i = column; i < column + count && i < line.Count; i++)
                    {
                        line[i] = ' ';
                    }
                    break;
                case 'D':
                    column = Math.Max(0, column - count);
                    break;
                case 'C':
                    // 行の終端を超える分の空白は、次に文字を書くときに埋める。
                    column = Math.Min(MaxLine, column + count);
                    break;
                case 'G':
                    column = Math.Min(MaxLine, count - 1);
                    break;
                case 'H':
                case 'f':
                    CursorPosition(p, output);
                    break;
                case 'J':
                    // 画面消去。確定済みの行は消さない。画面の内容が消える前に、書きかけの行をログに残す。
                    if (p0 == 2 || p0 == 3)
                    {
                        if (HasContent())
                        {
                            ConfirmLine(output);
                        }
                    }
                    break;
                default:
                    // 色（m）、ウィンドウ操作（t）など。何もしない。
                    break;
            }
        }

        private void CursorPosition(int[] p, StringBuilder output)
        {
            int row = (p.Length > 0 && p[0] > 0) ? p[0] : 1;
            int col = (p.Length > 1 && p[1] > 0) ? p[1] : 1;
            if (row != currentRow)
            {
                // 行が変わった。内容があれば確定し、なければ何も出さない。
                if (HasContent())
                {
                    ConfirmLine(output);
                }
                else
                {
                    line.Clear();
                }
                currentRow = row;
            }
            column = col - 1;
        }

        private void EraseInLine(int mode)
        {
            if (mode == 0)
            {
                if (column < line.Count)
                {
                    line.RemoveRange(column, line.Count - column);
                }
            }
            else if (mode == 1)
            {
                for (int i = 0; i <= column && i < line.Count; i++)
                {
                    line[i] = ' ';
                }
            }
            else if (mode == 2)
            {
                for (int i = 0; i < line.Count; i++)
                {
                    line[i] = ' ';
                }
            }
        }

        // ESC[ の後ろ（パラメーター部分）を ';' で区切って数値にする。省略は -1。
        private static int[] ParseParams(string raw)
        {
            if (raw.Length == 0)
            {
                return new int[0];
            }
            string[] parts = raw.Split(';');
            int[] result = new int[parts.Length];
            for (int i = 0; i < parts.Length; i++)
            {
                int value = -1;
                if (parts[i].Length > 0)
                {
                    value = 0;
                    for (int k = 0; k < parts[i].Length; k++)
                    {
                        char d = parts[i][k];
                        if (d < '0' || d > '9')
                        {
                            // サブパラメーター（':'）などは数値として扱わない。
                            value = -1;
                            break;
                        }
                        value = Math.Min(MaxParam, value * 10 + (d - '0'));
                    }
                }
                result[i] = value;
            }
            return result;
        }

        private void Put(int codePoint)
        {
            if (column >= MaxLine)
            {
                // 1 行の上限を超える文字は捨てる。
                return;
            }
            if (column < line.Count)
            {
                line[column] = codePoint;
            }
            else
            {
                while (line.Count < column)
                {
                    line.Add(' ');
                }
                line.Add(codePoint);
            }
            column++;
        }

        private bool HasContent()
        {
            for (int i = 0; i < line.Count; i++)
            {
                if (line[i] != ' ')
                {
                    return true;
                }
            }
            return false;
        }

        private void ConfirmLine(StringBuilder output)
        {
            output.Append(LineText());
            output.Append("\r\n");
            line.Clear();
            column = 0;
        }

        // 行末の空白（ConPTY が埋めるもの）を取り除いた現在の行。
        private string LineText()
        {
            int end = line.Count;
            while (end > 0 && line[end - 1] == ' ')
            {
                end--;
            }
            StringBuilder sb = new StringBuilder(end);
            for (int i = 0; i < end; i++)
            {
                int cp = line[i];
                if (cp < 0x10000)
                {
                    sb.Append((char)cp);
                }
                else
                {
                    sb.Append(char.ConvertFromUtf32(cp));
                }
            }
            return sb.ToString();
        }
    }

    /// <summary>SessionRecorder.Run の結果。</summary>
    public sealed class RecorderResult
    {
        /// <summary>ConPTY の中で動かしたプロセスの終了コード。</summary>
        public int ExitCode;
        /// <summary>ログへの書き込みに失敗した（以降はログを書かずに画面への中継だけを続けた）。</summary>
        public bool LogWriteFailed;
    }

    /// <summary>
    /// コマンドを疑似コンソール（ConPTY）の中で動かし、出力を画面とログへ流す（設計書 3 章）。
    /// 見た目と操作性は ConPTY なしのときと変わらない。ログは LogSanitizer で整形した文字だけを書く。
    /// </summary>
    public static class SessionRecorder
    {
        /// <summary>この Windows が ConPTY（kernel32 の CreatePseudoConsole）を持っているか。例外は投げない。</summary>
        public static bool IsSupported()
        {
            try
            {
                IntPtr kernel32 = NativeMethods.GetModuleHandle("kernel32.dll");
                if (kernel32 == IntPtr.Zero)
                {
                    return false;
                }
                return NativeMethods.GetProcAddress(kernel32, "CreatePseudoConsole") != IntPtr.Zero;
            }
            catch (Exception)
            {
                return false;
            }
        }

        /// <summary>
        /// commandLine を ConPTY の中で実行して終了を待つ。出力は実コンソールの標準出力へそのまま流し、
        /// 同時に整形して log（UTF-8、BOM なし）へ書く。log は閉じない（呼び出し元が閉じる）。
        /// 環境変数は現在のプロセスのものを引き継ぐ。
        /// </summary>
        public static RecorderResult Run(string commandLine, Stream log)
        {
            return Run(commandLine, log, null);
        }

        /// <summary>
        /// Run の画面出力先を差し替えられる版。screen が null のときは実コンソールの標準出力へ書く。
        /// 実コンソールでなくても動く（自動テスト用）。
        /// </summary>
        public static RecorderResult Run(string commandLine, Stream log, Stream screen)
        {
            if (string.IsNullOrEmpty(commandLine))
            {
                throw new ArgumentException("commandLine が空です。", "commandLine");
            }
            if (log == null)
            {
                throw new ArgumentNullException("log");
            }
            if (!IsSupported())
            {
                throw new InvalidOperationException("この Windows は ConPTY (CreatePseudoConsole) に対応していません（Windows 10 1809 以降が必要）。");
            }

            Stream output = screen;
            if (output == null)
            {
                output = Console.OpenStandardOutput();
            }
            LogWriter logWriter = new LogWriter(log);
            PtyRelay relay = new PtyRelay(output, logWriter);
            RecorderResult result = new RecorderResult();
            result.ExitCode = relay.Execute(commandLine);
            result.LogWriteFailed = logWriter.Failed;
            return result;
        }
    }

    /// <summary>
    /// ConPTY が出したバイト列を、整形してログへ書く。書き込みごとに Flush する（異常終了しても失う分を少なくする）。
    /// 書き込みに失敗したら（ディスクフルなど）、以降はログを書かない。セッション自体は止めない。
    /// </summary>
    internal sealed class LogWriter
    {
        private readonly Stream stream;
        private readonly Encoding encoding = new UTF8Encoding(false);
        // バイト列を任意の位置で区切って受け取るため、マルチバイト文字の途中は次の呼び出しまで保持する。
        private readonly Decoder decoder = new UTF8Encoding(false).GetDecoder();
        private readonly LogSanitizer sanitizer = new LogSanitizer();
        private readonly object sync = new object();
        private bool failed;

        public LogWriter(Stream stream)
        {
            this.stream = stream;
        }

        public bool Failed
        {
            get
            {
                lock (sync)
                {
                    return failed;
                }
            }
        }

        public void Write(byte[] buffer, int count)
        {
            lock (sync)
            {
                if (failed)
                {
                    return;
                }
                try
                {
                    char[] chars = new char[decoder.GetCharCount(buffer, 0, count)];
                    int charCount = decoder.GetChars(buffer, 0, count, chars, 0);
                    Append(sanitizer.Feed(new string(chars, 0, charCount)));
                }
                catch (Exception)
                {
                    // IOException に限らず、ログに関する失敗はすべて「ログを諦めて画面への中継を続ける」にそろえる。
                    failed = true;
                }
            }
        }

        /// <summary>保持している書きかけの行を書き出す。出力がすべて届いたあとに 1 回だけ呼ぶ。</summary>
        public void Finish()
        {
            lock (sync)
            {
                if (failed)
                {
                    return;
                }
                try
                {
                    // 書きかけの行は改行なしで返る。あとに続く行（終了時刻など）が同じ行に載らないよう、CRLF で閉じる。
                    string rest = sanitizer.Flush();
                    if (rest.Length > 0)
                    {
                        Append(rest + "\r\n");
                    }
                }
                catch (Exception)
                {
                    failed = true;
                }
            }
        }

        private void Append(string text)
        {
            if (text.Length == 0)
            {
                return;
            }
            byte[] bytes = encoding.GetBytes(text);
            stream.Write(bytes, 0, bytes.Length);
            stream.Flush();
        }
    }

    /// <summary>
    /// 実コンソールのモードの設定と復元、ウィンドウサイズの取得。
    /// 標準入出力がコンソールでない場合（リダイレクト）は、モードに触らない。
    /// </summary>
    internal sealed class ConsoleModes
    {
        private const uint EnableProcessedOutput = 0x0001;
        private const uint EnableVirtualTerminalProcessing = 0x0004;
        private const uint DisableNewlineAutoReturn = 0x0008;
        private const uint EnableInsertMode = 0x0020;
        private const uint EnableQuickEditMode = 0x0040;
        private const uint EnableExtendedFlags = 0x0080;
        private const uint EnableVirtualTerminalInput = 0x0200;
        private const uint CodePageUtf8 = 65001;

        private readonly IntPtr inputHandle;
        private readonly IntPtr outputHandle;
        private readonly bool inputIsConsole;
        private readonly bool outputIsConsole;
        private uint inputMode;
        private uint outputMode;
        private uint outputCodePage;
        private bool inputChanged;
        private bool outputChanged;
        private bool codePageChanged;

        public ConsoleModes()
        {
            inputHandle = NativeMethods.GetStdHandle(-10);
            outputHandle = NativeMethods.GetStdHandle(-11);
            inputIsConsole = NativeMethods.GetConsoleMode(inputHandle, out inputMode);
            outputIsConsole = NativeMethods.GetConsoleMode(outputHandle, out outputMode);
        }

        public IntPtr InputHandle
        {
            get { return inputHandle; }
        }

        public bool InputIsConsole
        {
            get { return inputIsConsole; }
        }

        public bool OutputIsConsole
        {
            get { return outputIsConsole; }
        }

        public void Apply()
        {
            if (outputIsConsole)
            {
                // ConPTY の出力は VT シーケンス入りの UTF-8 なので、実コンソールにそのまま解釈させる。
                uint vt = outputMode | EnableProcessedOutput | EnableVirtualTerminalProcessing;
                if (NativeMethods.SetConsoleMode(outputHandle, vt | DisableNewlineAutoReturn)
                    || NativeMethods.SetConsoleMode(outputHandle, vt))
                {
                    outputChanged = true;
                }
                outputCodePage = NativeMethods.GetConsoleOutputCP();
                if (NativeMethods.SetConsoleOutputCP(CodePageUtf8))
                {
                    codePageChanged = true;
                }
            }
            if (inputIsConsole)
            {
                // 行入力・エコー・Ctrl+C の処理を切り、キー入力を VT シーケンスの文字として受け取って ConPTY へ渡す。
                // Ctrl+C は 0x03 の文字として届くので、ssmc ではなくリモート側へ届く。
                uint raw = EnableVirtualTerminalInput | EnableExtendedFlags | (inputMode & (EnableQuickEditMode | EnableInsertMode));
                if (NativeMethods.SetConsoleMode(inputHandle, raw))
                {
                    inputChanged = true;
                }
            }
        }

        /// <summary>Apply で変えたものだけを元に戻す。何度呼んでもよい。</summary>
        public void Restore()
        {
            if (inputChanged)
            {
                NativeMethods.SetConsoleMode(inputHandle, inputMode);
                inputChanged = false;
            }
            if (outputChanged)
            {
                NativeMethods.SetConsoleMode(outputHandle, outputMode);
                outputChanged = false;
            }
            if (codePageChanged)
            {
                NativeMethods.SetConsoleOutputCP(outputCodePage);
                codePageChanged = false;
            }
        }

        /// <summary>
        /// 実コンソールの表示領域の大きさを取得する。取得できないとき（リダイレクトなど）は false を返し、120x30 を入れる。
        /// </summary>
        public bool TryGetWindowSize(out short width, out short height)
        {
            width = 120;
            height = 30;
            if (!outputIsConsole)
            {
                return false;
            }
            NativeMethods.CONSOLE_SCREEN_BUFFER_INFO info;
            if (!NativeMethods.GetConsoleScreenBufferInfo(outputHandle, out info))
            {
                return false;
            }
            int w = info.srWindow.Right - info.srWindow.Left + 1;
            int h = info.srWindow.Bottom - info.srWindow.Top + 1;
            if (w <= 0 || h <= 0)
            {
                return false;
            }
            width = (short)w;
            height = (short)h;
            return true;
        }
    }

    /// <summary>
    /// ConPTY を 1 つ作り、その中でコマンドを動かして、入出力を実コンソールとの間で中継する。1 回の Execute だけに使う。
    /// 失敗や例外のときも、ハンドル・スレッド・疑似コンソール・コンソールモードを後始末する。
    /// </summary>
    internal sealed class PtyRelay
    {
        private const uint WaitTimeout = 258;
        private const uint ExtendedStartupInfoPresent = 0x00080000;
        private const uint CreateUnicodeEnvironment = 0x00000400;
        private const int StartfUseStdHandles = 0x00000100;
        private static readonly IntPtr ProcThreadAttributePseudoConsole = (IntPtr)0x00020016;
        // 終了の確認とウィンドウサイズの確認の間隔（ミリ秒）
        private const int PollIntervalMs = 200;

        private readonly Stream screen;
        private readonly LogWriter log;
        private readonly ConsoleModes console = new ConsoleModes();

        // ConPTY への入力（書き込み側）と、ConPTY からの出力（読み取り側）。子側の端は ConPTY が持つので、作成後に閉じる。
        private IntPtr inputWrite = IntPtr.Zero;
        private IntPtr outputRead = IntPtr.Zero;
        private IntPtr pseudoConsole = IntPtr.Zero;
        private IntPtr attributeList = IntPtr.Zero;
        private NativeMethods.PROCESS_INFORMATION process;
        private bool processCreated;
        private Thread outputThread;
        private Thread inputThread;
        private volatile bool stopping;
        private bool screenFailed;

        public PtyRelay(Stream screen, LogWriter log)
        {
            this.screen = screen;
            this.log = log;
        }

        public int Execute(string commandLine)
        {
            try
            {
                console.Apply();
                short width;
                short height;
                console.TryGetWindowSize(out width, out height);

                CreatePseudoConsoleWithPipes(width, height);
                // 出力は、疑似コンソールを作ったらすぐ読み始める（読まないと ConPTY が詰まることがある）。
                outputThread = StartThread(CopyOutput);
                StartProcess(commandLine);
                if (console.InputIsConsole)
                {
                    inputThread = StartThread(ForwardInput);
                }

                WaitForExit(width, height);
                int exitCode = ReadExitCode();

                // 子が終了しても出力側のパイプは閉じない。疑似コンソールを閉じると残りの出力が吐き出されて EOF になる。
                Shutdown();
                if (outputThread == null || !outputThread.IsAlive)
                {
                    log.Finish();
                }
                return exitCode;
            }
            finally
            {
                Shutdown();
                ReleaseHandles();
                console.Restore();
            }
        }

        private static Thread StartThread(ThreadStart start)
        {
            Thread thread = new Thread(start);
            thread.IsBackground = true;
            thread.Start();
            return thread;
        }

        private void CreatePseudoConsoleWithPipes(short width, short height)
        {
            IntPtr inputRead = IntPtr.Zero;
            IntPtr outputWrite = IntPtr.Zero;
            try
            {
                if (!NativeMethods.CreatePipe(out inputRead, out inputWrite, IntPtr.Zero, 0))
                {
                    throw new InvalidOperationException("CreatePipe(入力) に失敗: " + Marshal.GetLastWin32Error());
                }
                if (!NativeMethods.CreatePipe(out outputRead, out outputWrite, IntPtr.Zero, 0))
                {
                    throw new InvalidOperationException("CreatePipe(出力) に失敗: " + Marshal.GetLastWin32Error());
                }
                int hr = NativeMethods.CreatePseudoConsole(new NativeMethods.COORD(width, height), inputRead, outputWrite, 0, out pseudoConsole);
                if (hr != 0)
                {
                    pseudoConsole = IntPtr.Zero;
                    throw new InvalidOperationException("CreatePseudoConsole に失敗: HRESULT 0x" + hr.ToString("X8"));
                }
            }
            finally
            {
                // 子側の端は ConPTY が複製して持つ。こちらが持ち続けると、終了時に EOF が届かない。
                if (inputRead != IntPtr.Zero)
                {
                    NativeMethods.CloseHandle(inputRead);
                }
                if (outputWrite != IntPtr.Zero)
                {
                    NativeMethods.CloseHandle(outputWrite);
                }
            }
        }

        private void StartProcess(string commandLine)
        {
            IntPtr listSize = IntPtr.Zero;
            NativeMethods.InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref listSize);
            attributeList = Marshal.AllocHGlobal(listSize);
            if (!NativeMethods.InitializeProcThreadAttributeList(attributeList, 1, 0, ref listSize))
            {
                Marshal.FreeHGlobal(attributeList);
                attributeList = IntPtr.Zero;
                throw new InvalidOperationException("InitializeProcThreadAttributeList に失敗: " + Marshal.GetLastWin32Error());
            }
            if (!NativeMethods.UpdateProcThreadAttribute(attributeList, 0, ProcThreadAttributePseudoConsole, pseudoConsole, (IntPtr)IntPtr.Size, IntPtr.Zero, IntPtr.Zero))
            {
                throw new InvalidOperationException("UpdateProcThreadAttribute に失敗: " + Marshal.GetLastWin32Error());
            }

            NativeMethods.STARTUPINFOEX startupInfo = new NativeMethods.STARTUPINFOEX();
            startupInfo.StartupInfo.cb = Marshal.SizeOf(typeof(NativeMethods.STARTUPINFOEX));
            startupInfo.lpAttributeList = attributeList;
            // 実標準入出力がリダイレクトされているとき（自動テストを Pester などの非対話ホストで動かす場合）だけ、
            // 子が親のパイプを継承して ConPTY を通らなくなるのを防ぐため、標準ハンドルを NULL に指定する。
            // 本番は PowerShell 側がリダイレクトを拒否するため、対話コンソールの経路は試作で確認した動作と同じ（フラグなし）にしてある。
            if (!console.InputIsConsole || !console.OutputIsConsole)
            {
                startupInfo.StartupInfo.dwFlags = StartfUseStdHandles;
            }

            // lpEnvironment を渡さないので、このプロセスの環境変数（認証情報を含む）がそのまま子へ引き継がれる。
            // ハンドルは継承しない（bInheritHandles = false）。標準入出力は ConPTY のものだけになる。
            StringBuilder buffer = new StringBuilder(commandLine);
            if (!NativeMethods.CreateProcess(null, buffer, IntPtr.Zero, IntPtr.Zero, false,
                    ExtendedStartupInfoPresent | CreateUnicodeEnvironment, IntPtr.Zero, null, ref startupInfo, out process))
            {
                throw new InvalidOperationException("CreateProcess に失敗: " + Marshal.GetLastWin32Error());
            }
            processCreated = true;
        }

        // 子プロセスの終了を待ちながら、実コンソールの大きさが変わったら ConPTY の大きさを合わせる。
        private void WaitForExit(short width, short height)
        {
            short currentWidth = width;
            short currentHeight = height;
            while (NativeMethods.WaitForSingleObject(process.hProcess, PollIntervalMs) == WaitTimeout)
            {
                if (!console.OutputIsConsole)
                {
                    continue;
                }
                short w;
                short h;
                if (console.TryGetWindowSize(out w, out h) && (w != currentWidth || h != currentHeight))
                {
                    NativeMethods.ResizePseudoConsole(pseudoConsole, new NativeMethods.COORD(w, h));
                    currentWidth = w;
                    currentHeight = h;
                }
            }
        }

        private int ReadExitCode()
        {
            uint code;
            if (NativeMethods.GetExitCodeProcess(process.hProcess, out code))
            {
                return unchecked((int)code);
            }
            return -1;
        }

        // ConPTY の出力を、画面へそのまま書き、ログへ整形して書く。
        private void CopyOutput()
        {
            byte[] buffer = new byte[8192];
            while (true)
            {
                uint read;
                if (!NativeMethods.ReadFile(outputRead, buffer, (uint)buffer.Length, out read, IntPtr.Zero) || read == 0)
                {
                    break;
                }
                WriteToScreen(buffer, (int)read);
                log.Write(buffer, (int)read);
            }
        }

        private void WriteToScreen(byte[] buffer, int count)
        {
            if (screenFailed)
            {
                return;
            }
            try
            {
                screen.Write(buffer, 0, count);
                screen.Flush();
            }
            catch (Exception)
            {
                // 画面（コンソールが閉じられたなど）へ書けなくなっても、ログへの記録と子の終了待ちは続ける。
                screenFailed = true;
            }
        }

        // 実コンソールのキー入力を、UTF-8 にして ConPTY へ渡す。VT 入力モードなので、矢印キーなども文字の列として届く。
        private void ForwardInput()
        {
            Encoder encoder = new UTF8Encoding(false).GetEncoder();
            NativeMethods.INPUT_RECORD[] records = new NativeMethods.INPUT_RECORD[128];
            while (!stopping)
            {
                // 入力がないときも 100 ms ごとに stopping を確認できるよう、待ってから読む。
                if (NativeMethods.WaitForSingleObject(console.InputHandle, 100) != 0)
                {
                    continue;
                }
                uint count;
                if (!NativeMethods.ReadConsoleInput(console.InputHandle, records, (uint)records.Length, out count))
                {
                    break;
                }
                List<char> chars = new List<char>();
                for (int i = 0; i < (int)count; i++)
                {
                    NativeMethods.INPUT_RECORD r = records[i];
                    // 1 = KEY_EVENT。キーを離したイベントと、文字を持たないキー（Shift 単独など）は読み捨てる。
                    if (r.EventType != 1 || r.bKeyDown == 0 || r.UnicodeChar == 0)
                    {
                        continue;
                    }
                    int repeat = r.wRepeatCount < 1 ? 1 : r.wRepeatCount;
                    for (int k = 0; k < repeat; k++)
                    {
                        chars.Add((char)r.UnicodeChar);
                    }
                }
                if (chars.Count == 0)
                {
                    continue;
                }
                char[] array = chars.ToArray();
                byte[] bytes = new byte[Encoding.UTF8.GetMaxByteCount(array.Length)];
                // サロゲートペアが 2 回の読み取りに分かれても壊れないよう、Encoder を使い回す。
                int byteCount = encoder.GetBytes(array, 0, array.Length, bytes, 0, false);
                WriteToChild(bytes, byteCount);
            }
        }

        private void WriteToChild(byte[] data, int count)
        {
            int offset = 0;
            while (offset < count)
            {
                byte[] chunk = data;
                if (offset > 0)
                {
                    chunk = new byte[count - offset];
                    Array.Copy(data, offset, chunk, 0, chunk.Length);
                }
                uint written;
                if (!NativeMethods.WriteFile(inputWrite, chunk, (uint)(count - offset), out written, IntPtr.Zero) || written == 0)
                {
                    return;
                }
                offset += (int)written;
            }
        }

        /// <summary>
        /// 入力の転送を止め、疑似コンソールを閉じて、出力スレッドが最後まで読むのを待つ（待ちには上限がある）。何度呼んでもよい。
        /// </summary>
        private void Shutdown()
        {
            stopping = true;
            if (pseudoConsole != IntPtr.Zero)
            {
                // 出力スレッドが読み続けている間に閉じる。閉じると ConPTY が残りの出力を吐き出し、パイプが EOF になる。
                NativeMethods.ClosePseudoConsole(pseudoConsole);
                pseudoConsole = IntPtr.Zero;
            }
            if (outputThread != null)
            {
                outputThread.Join(3000);
            }
            if (inputThread != null)
            {
                inputThread.Join(500);
            }
        }

        private void ReleaseHandles()
        {
            if (attributeList != IntPtr.Zero)
            {
                NativeMethods.DeleteProcThreadAttributeList(attributeList);
                Marshal.FreeHGlobal(attributeList);
                attributeList = IntPtr.Zero;
            }
            if (processCreated)
            {
                NativeMethods.CloseHandle(process.hThread);
                NativeMethods.CloseHandle(process.hProcess);
                processCreated = false;
            }
            // スレッドが止まらなかった場合は、読み書き中のハンドルを閉じずに残す（閉じるより安全）。
            if (inputWrite != IntPtr.Zero && (inputThread == null || !inputThread.IsAlive))
            {
                NativeMethods.CloseHandle(inputWrite);
                inputWrite = IntPtr.Zero;
            }
            if (outputRead != IntPtr.Zero && (outputThread == null || !outputThread.IsAlive))
            {
                NativeMethods.CloseHandle(outputRead);
                outputRead = IntPtr.Zero;
            }
        }
    }

    /// <summary>kernel32 の宣言。</summary>
    internal static class NativeMethods
    {
        [StructLayout(LayoutKind.Sequential)]
        internal struct COORD
        {
            public short X;
            public short Y;

            public COORD(short x, short y)
            {
                X = x;
                Y = y;
            }
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct SMALL_RECT
        {
            public short Left;
            public short Top;
            public short Right;
            public short Bottom;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct CONSOLE_SCREEN_BUFFER_INFO
        {
            public COORD dwSize;
            public COORD dwCursorPosition;
            public ushort wAttributes;
            public SMALL_RECT srWindow;
            public COORD dwMaximumWindowSize;
        }

        // INPUT_RECORD のうちキーイベント（KEY_EVENT_RECORD）の部分だけを定義する。全体のサイズは 20 バイト。
        [StructLayout(LayoutKind.Explicit, Size = 20)]
        internal struct INPUT_RECORD
        {
            [FieldOffset(0)] public ushort EventType;
            [FieldOffset(4)] public int bKeyDown;
            [FieldOffset(8)] public ushort wRepeatCount;
            [FieldOffset(10)] public ushort wVirtualKeyCode;
            [FieldOffset(12)] public ushort wVirtualScanCode;
            [FieldOffset(14)] public ushort UnicodeChar;
            [FieldOffset(16)] public uint dwControlKeyState;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct STARTUPINFO
        {
            public int cb;
            public IntPtr lpReserved;
            public IntPtr lpDesktop;
            public IntPtr lpTitle;
            public int dwX;
            public int dwY;
            public int dwXSize;
            public int dwYSize;
            public int dwXCountChars;
            public int dwYCountChars;
            public int dwFillAttribute;
            public int dwFlags;
            public short wShowWindow;
            public short cbReserved2;
            public IntPtr lpReserved2;
            public IntPtr hStdInput;
            public IntPtr hStdOutput;
            public IntPtr hStdError;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct STARTUPINFOEX
        {
            public STARTUPINFO StartupInfo;
            public IntPtr lpAttributeList;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct PROCESS_INFORMATION
        {
            public IntPtr hProcess;
            public IntPtr hThread;
            public int dwProcessId;
            public int dwThreadId;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        internal static extern IntPtr GetModuleHandle(string lpModuleName);

        [DllImport("kernel32.dll", CharSet = CharSet.Ansi, ExactSpelling = true)]
        internal static extern IntPtr GetProcAddress(IntPtr hModule, string lpProcName);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool CreatePipe(out IntPtr hReadPipe, out IntPtr hWritePipe, IntPtr lpPipeAttributes, uint nSize);

        [DllImport("kernel32.dll")]
        internal static extern int CreatePseudoConsole(COORD size, IntPtr hInput, IntPtr hOutput, uint dwFlags, out IntPtr phPC);

        [DllImport("kernel32.dll")]
        internal static extern int ResizePseudoConsole(IntPtr hPC, COORD size);

        [DllImport("kernel32.dll")]
        internal static extern void ClosePseudoConsole(IntPtr hPC);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool InitializeProcThreadAttributeList(IntPtr lpAttributeList, int dwAttributeCount, int dwFlags, ref IntPtr lpSize);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool UpdateProcThreadAttribute(IntPtr lpAttributeList, uint dwFlags, IntPtr attribute, IntPtr lpValue, IntPtr cbSize, IntPtr lpPreviousValue, IntPtr lpReturnSize);

        [DllImport("kernel32.dll")]
        internal static extern void DeleteProcThreadAttributeList(IntPtr lpAttributeList);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "CreateProcessW")]
        internal static extern bool CreateProcess(string lpApplicationName, StringBuilder lpCommandLine, IntPtr lpProcessAttributes, IntPtr lpThreadAttributes, bool bInheritHandles, uint dwCreationFlags, IntPtr lpEnvironment, string lpCurrentDirectory, ref STARTUPINFOEX lpStartupInfo, out PROCESS_INFORMATION lpProcessInformation);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern uint WaitForSingleObject(IntPtr hHandle, uint dwMilliseconds);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool GetExitCodeProcess(IntPtr hProcess, out uint lpExitCode);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool CloseHandle(IntPtr hObject);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool ReadFile(IntPtr hFile, byte[] lpBuffer, uint nNumberOfBytesToRead, out uint lpNumberOfBytesRead, IntPtr lpOverlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool WriteFile(IntPtr hFile, byte[] lpBuffer, uint nNumberOfBytesToWrite, out uint lpNumberOfBytesWritten, IntPtr lpOverlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern IntPtr GetStdHandle(int nStdHandle);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool GetConsoleScreenBufferInfo(IntPtr hConsoleOutput, out CONSOLE_SCREEN_BUFFER_INFO lpConsoleScreenBufferInfo);

        [DllImport("kernel32.dll")]
        internal static extern uint GetConsoleOutputCP();

        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool SetConsoleOutputCP(uint wCodePageID);

        [DllImport("kernel32.dll", SetLastError = true, EntryPoint = "ReadConsoleInputW")]
        internal static extern bool ReadConsoleInput(IntPtr hConsoleInput, [Out] INPUT_RECORD[] lpBuffer, uint nLength, out uint lpNumberOfEventsRead);
    }
}
