// SsmcRecorder.cs
//
// セッションログ記録の C# 実装（設計書 ssmc-log-design.md）。
// Windows PowerShell 5.1 の Add-Type は C# 5 のコンパイラを使うため、C# 6 以降の構文は使わない。

using System;
using System.Collections.Generic;
using System.Text;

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
}
