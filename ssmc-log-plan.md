# セッションログ記録 実装計画

> **実装担当のエージェントへ:** `superpowers:subagent-driven-development` でタスクごとに実装する（このプロジェクトでは、実装は `model: "sonnet"` のサブエージェント、計画とレビューはメインセッション）。各ステップは `- [ ]` で進捗を管理する。**利用者から「実装して」と指示があるまで着手しない。**

**目的:** シェル接続中の画面出力を、読めるテキストとしてファイルに記録する（引数・設定ファイル・対話モードの F2 で ON/OFF、ファイル名はパターン指定）。

**方式:** plugin を ConPTY（疑似コンソール）の中で動かし、出力を画面とログに流す。ConPTY・出力の整形は C#（`lib/SsmcRecorder.cs`）で書き、`Add-Type -Path` で読み込む。設定・ファイル名・メニューは PowerShell。

**技術:** Windows PowerShell 5.1 / PowerShell 7、C# 5 の構文、Pester 5.5 以上。

**設計書:** [ssmc-log-design.md](ssmc-log-design.md)（本計画はこれを実装する。§番号はこの設計書のもの）。既存仕様は [ssm-connector-design.md](ssm-connector-design.md)。

## 全体の制約（すべてのタスクに適用）

- Windows PowerShell 5.1 と PowerShell 7 の両方で動かす。三項演算子、`??`、`?.`、`&&` / `||`、`-AsHashtable` などは使わない。
- C#（`lib/SsmcRecorder.cs`）は **C# 5 の構文だけ**を使う（文字列補間 `$""`、`?.`、式形式メンバー、`nameof`、自動プロパティ初期化子は不可）。
- `.ps1` / `.psm1` / `.cs` は UTF-8（BOM 付き）・CRLF で保存する。
- `aws` は必ず `Invoke-Aws` / `Invoke-AwsInteractive` を通す。ただし ConPTY 経由の接続は例外で、`Invoke-SsmcRecordedSession`（Task 6）が `Get-SsmcAwsPath` と `ConvertTo-SsmcArgumentString` で作ったコマンドラインを実行する。
- MFA コードとクレデンシャルを画面・ログに出さない。
- 終了コード 0 / 1 / 2 / 3 の意味を変えない。設定・環境の誤りは 1、ログファイルを開けない／接続の失敗は 3。
- 記録の対象はシェル接続だけ。ポートフォワードは記録しない。
- 単体テストでは AWS に接続しない。`test-env/test-env.sh` は実行しない（利用者に依頼する）。
- 実行コマンド（各タスクの最後に、両方で全体を実行する）:
  - `pwsh -NoProfile -Command "Import-Module Pester -MinimumVersion 5.5.0; Invoke-Pester -Path tests -Output Detailed"`
  - `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5.0; Invoke-Pester -Path tests -Output Detailed"`
- コミットメッセージは `feat:` / `test:` / `docs:` 形式。

## レビューの重点（仕様が黙っているが、利用者が踏みやすい入力）

各項目は、担当タスクにテストとして入れてある（`RF` と記載）。

1. `-Log` と `-NoLog` の同時指定、`-LogDir` に相対パス → 終了コード 1（Task 2）
2. `enabled` が文字列 `"true"` など真偽値でない → 終了コード 1（Task 2）
3. Name タグが日本語・空・`<Nameタグなし>` 相当 → ファイル名に使える（日本語はそのまま、タグなしはインスタンス ID）（Task 3, 7）
4. 出力先と同名のファイル／ファイル名が OS の予約名などで開けない → 終了コード 3 でメッセージ（Task 3）
5. 出力が細切れに届き、エスケープシーケンスや全角文字の途中で区切られる → 結果が変わらない（Task 5）

---

## ファイル構成

| ファイル | 変更 |
|---|---|
| `lib/SsmcCore.psm1` | `#region Log`（設定の変換、ファイル名、ファイルを開く）を追加。`Merge-SsmcConfig` に `Log` を追加。`#region Session` に記録の起動処理と、`Start-SsmcSession` の `-Log` を追加 |
| `lib/SsmcRecorder.cs` | 新規。`Ssmc.LogSanitizer`（整形）と `Ssmc.SessionRecorder`（ConPTY の中継） |
| `lib/SsmcMenu.psm1` | F2 の切り替え（`Update-SsmcMenuState`、`Show-SsmcMenu`、`Read-SsmcConfirmation`） |
| `ssmc.ps1` | `-Log` `-LogDir` `-NoLog`、記録の初期状態の決定、メニューへの切り替えの受け渡し |
| `ssmc.shared.json` | `log` の設定例（`enabled: false`） |
| `tests/SsmcCore.Tests.ps1`、`tests/SsmcMenu.Tests.ps1`、`tests/SsmcRecorder.Tests.ps1`（新規）、`tests/Encoding.Tests.ps1` | テスト |
| `ssm-connector-design.md`、`README.md`、`AGENTS.md` | §10 の変更 |

---

### Task 1: ConPTY の使い捨て試作（スパイク）【利用者が実行】

設計書 §9。**この試作は本実装に流用せず、コミットもしない**（終了後に削除する）。

**Files:** Create（未コミット）: `spike-conpty.ps1`（リポジトリ直下）

**Produces:** 試作の実行結果（利用者の報告）。Task 5・6 の前提を確定する材料。

- [x] **Step 1:** `spike-conpty.ps1 -CommandLine <文字列> [-Raw <ファイル>]` を作る。C# を `Add-Type` で内蔵し、`CreatePseudoConsole` / `CreateProcess`（`PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE`）で `-CommandLine` を実行する。出力は実コンソールへそのまま書き（実コンソールの出力側で仮想端末処理を有効にする）、`-Raw` 指定時は受け取った生のバイト列もファイルに保存する。入力は実コンソールから読み、ConPTY へ転送する。現在のウィンドウ幅・高さを渡し、変化したら `ResizePseudoConsole` する。
- [x] **Step 2:** `-Env <キー> -Target <名前>` を指定した場合は、`ssmc.ps1` と同じ流れ（`Get-SsmcConfig`、`Get-SsmcRoleCredential`、`Invoke-SsmcWithCredential`、`Get-SsmcInstance`）で認証・接続先の解決をしてから、`aws ssm start-session --target <id> --region <r>` を `-CommandLine` として実行する。
- [x] **Step 3:** AWS なしで `-CommandLine cmd.exe` と `powershell.exe` が普通に使える（入力、日本語、Ctrl+C、`exit`、ウィンドウのサイズ変更）ことを確認する。
- [x] **Step 4（利用者・完了 2026-11-27、異常なし）:** 設計書 §9 の 4 項目（接続・日本語・Ctrl+C・`exit`、端末サイズ（`stty size`）とサイズ変更の追従、生出力の採取、Windows Terminal と従来のコンソールホスト）を実機で確認し、結果と `-Raw` の出力を報告する。
- [x] **Step 5（メインセッション）:** 結果を受けて、設計書 §3・§6.2 を更新し、Task 5・6 の記述を必要なら直す。**この確認が済むまで Task 5・6 には着手しない。** うまく動かない場合は方式を相談する。

---

### Task 2: 設定と引数の解決

設計書 §4.1・§4.2。

**Files:** Modify `lib/SsmcCore.psm1`（`#region Config` の後に `#region Log` を新設し、`Merge-SsmcConfig` を修正）／Test `tests/SsmcCore.Tests.ps1`

**Produces:**
- `ConvertTo-SsmcLogSetting -DefaultsLog [IDictionary]$null -UserLog [IDictionary]$null` → `[pscustomobject]@{ Enabled=[bool]; Directory=[string]; FileNamePattern=[string] }`。項目ごとに 個人設定 → 共通設定 → 既定値の順で決める。`Directory` は `[Environment]::ExpandEnvironmentVariables` で展開済みの絶対パス（`C:\` 形式または `\\` 始まり）。違反は終了コード 1。
- `Assert-SsmcLogPattern -Pattern [string]`：空、`\` `/` を含む、`{date} {time} {env} {name} {id}` 以外の `{...}` を含む場合は終了コード 1 で例外。
- `Merge-SsmcConfig` の戻り値に `Log`（上記の型）を追加する。入力は `$Shared['defaults']['log']` と `$User['log']`。
- `Resolve-SsmcLogOption -Setting <Log> [-Log] [-LogDir <string>] [-NoLog]` → `[pscustomobject]@{ Enabled; Directory; FileNamePattern; Explicit=[bool] }`。`Explicit` は `-Log` または `-LogDir` の指定があるとき `$true`。`-LogDir` の値も `Directory` と同じ展開・絶対パス検査をする。`-NoLog` が優先して `Enabled=$false` にするが、`-Log`/`-LogDir` との同時指定は終了コード 1。

- [ ] **Step 1: 失敗するテストを書く**（`Describe 'Log: ConvertTo-SsmcLogSetting'`、`'Log: Resolve-SsmcLogOption'`、`'Config: Merge-SsmcConfig の log'`）
  - 既定値: 何も指定しないと `Enabled=$false`、`Directory` が `$env:USERPROFILE\Documents\ssmc-logs`、`FileNamePattern` が `{date}_{time}_{env}_{name}.log`
  - 優先順位: 項目ごとに 個人 → 共通 → 既定（共通が `enabled=true`＋`directory`、個人が `directory` のみ → `enabled` は共通、`directory` は個人）
  - 環境変数の展開（テスト内で `$env:SSMC_TEST_DIR` を設定して `%SSMC_TEST_DIR%\logs` を検証）
  - **RF2:** `enabled` が `"true"`（文字列）／`1` → 終了コード 1。`directory` が空文字、数値 → 終了コード 1
  - 相対パス `logs`、`.\logs` → 終了コード 1
  - パターン: `{foo}`、`a\b.log`、`a/b.log`、空文字 → 終了コード 1。`{date}-{id}.txt` は通る
  - `Resolve-SsmcLogOption`: 引数なしは設定どおり／`-Log` で `Enabled=$true, Explicit=$true`／`-LogDir C:\x` で `Enabled=$true, Directory='C:\x'`／`-NoLog` で `Enabled=$false`
  - **RF1:** `-Log -NoLog` と `-LogDir C:\x -NoLog` は終了コード 1。`-LogDir logs`（相対）は終了コード 1
- [ ] **Step 2:** 失敗を確認する（両方のシェルで `Invoke-Pester -Path tests/SsmcCore.Tests.ps1`）。
- [ ] **Step 3:** 上記の 3 関数と `Merge-SsmcConfig` の修正を実装する。既存の検証は `[bool]` 型の判定に `-is [bool]` を使う。
- [ ] **Step 4:** テスト全体が両方のシェルで通ることを確認する。
- [ ] **Step 5:** コミットする。

---

### Task 3: ファイル名の解決とログファイルの作成

設計書 §5。

**Files:** Modify `lib/SsmcCore.psm1`（`#region Log`）／Test `tests/SsmcCore.Tests.ps1`

**Consumes:** `Assert-SsmcLogPattern`（Task 2）

**Produces:**
- `Get-SsmcLogFileName -Pattern [string] -Time [datetime] -EnvKey [string] -Name [string] -InstanceId [string]` → `[string]`。`{date}`=`yyyyMMdd`、`{time}`=`HHmmss`（`InvariantCulture`）。値に含まれる `\ / : * ? " < >` `|` と制御文字は `_` に置換。
- `New-SsmcLogFile -Directory [string] -FileName [string]` → `[pscustomobject]@{ Path=[string]; Stream=[System.IO.FileStream] }`。フォルダがなければ作り、`FileMode.CreateNew`・`FileAccess.Write`・`FileShare.Read` で開く。同名があれば拡張子の前に `_2`、`_3`…を付けて試し、`_1000` を超えたら失敗。**追記・上書きはしない。** 失敗（フォルダ作成不可、予約名、権限、連番の上限）は終了コード 3、メッセージに出力先のパスを含める。

- [ ] **Step 1: 失敗するテストを書く**（一時フォルダ `$TestDrive` を使う）
  - 変数 5 種の展開、拡張子は書いたとおり（自動で付けない）
  - 値の置換: `Name='a/b:c'` → `a_b_c`。**RF3:** `Name='本番 web01'` → そのまま（日本語と空白を残す）、`Name=''` はインスタンス ID へ置き換えず空のまま渡る（呼び出し側が決める。Task 7）
  - `New-SsmcLogFile`: 新規作成／フォルダがなければ作る／2 回目は `x_2.log`、3 回目は `x_3.log`／既存ファイルの内容が変わらない（バイト列が同じ）
  - 連番が上限を超えたら終了コード 3（`_2`〜`_1000` を事前に作ってから呼ぶ）
  - **RF4:** 出力先と同名の「ファイル」が存在する（フォルダを作れない）、`FileName` が `CON`（予約名）→ 終了コード 3 でメッセージに出力先を含む
  - 排他的に開くこと: 開いたストリームが生きている間、同じ名前で 2 回目を呼ぶと別名になる
- [ ] **Step 2:** 失敗を確認する。
- [ ] **Step 3:** 2 関数を実装する。
- [ ] **Step 4:** テスト全体が両方のシェルで通ることを確認する。
- [ ] **Step 5:** コミットする。

---

### Task 4: メニューの F2 切り替え

設計書 §4.4。`SsmcMenu.psm1` は AWS に依存させない。キー入力の状態遷移は純粋関数のままにする。

**Files:** Modify `lib/SsmcMenu.psm1`／Test `tests/SsmcMenu.Tests.ps1`

**Produces:**
- `Update-SsmcMenuState` に `-ToggleKey [string]=''` を追加。`KeyName` が `ToggleKey` と一致し、`ToggleKey` が空でなければ `Action='Toggle'`（絞り込み文字列・カーソルは変えない）。`ToggleKey` を渡さない呼び出しの動作は変えない。
- `Show-SsmcMenu` に `-Toggle [pscustomobject]=$null` を追加。`$Toggle` は `@{ Enabled=[bool]; Describe=[scriptblock]; Validate=[scriptblock]; Message=[string] }`（呼び出し側が作る）。
  - 対話描画: タイトルに `F2:ログ切替` を足し、絞り込み行の上に 1 行追加して `& $Toggle.Describe $highlightedValue $Toggle.Enabled`（文字列）を表示する。`Action='Toggle'` のとき、OFF→ON にするなら先に `& $Toggle.Validate`（`$null` なら可、文字列なら不可の理由）を実行し、不可なら `Enabled` は変えず `Message` に理由を入れ、その行に `ログ: OFF（理由）` と表示する。ON→OFF は常に可。`Enabled` は呼び出し元のオブジェクトを直接書き換える。
  - 番号入力方式（`Test-SsmcInteractiveConsole` が偽）: 選択のあとで `Read-SsmcConfirmation -Message 'ログを記録しますか？' -DefaultYes:$Toggle.Enabled` を呼ぶ。Y のとき `Validate` が理由を返したら、理由と「ログを記録せずに接続します」を表示して `Enabled=$false`。N なら `Enabled=$false`。
- `Read-SsmcConfirmation` に `-DefaultYes` スイッチを追加。付けると表示は `[Y/n]` で、空入力は Y。付けない場合は今までどおり（`[y/N]`、空入力は N）。

- [ ] **Step 1: 失敗するテストを書く**
  - `Update-SsmcMenuState`: `-ToggleKey F2` で `F2` が `Action='Toggle'`、`Filter`/`Cursor` が不変／`-ToggleKey` なしの `F2` は従来どおり `None`／絞り込み中でも `F2` は文字として入らない／`ToggleKey` を渡しても `Enter` `Escape` は従来どおり
  - `Read-SsmcConfirmation`: `Mock Read-Host` で、既定（空→偽、`y`→真）、`-DefaultYes`（空→真、`n`→偽）
  - 番号入力方式（`Mock Test-SsmcInteractiveConsole { $false }`、`Mock Read-Host`）: 選択後に確認が出て、Y で `Enabled` が維持、N で偽／Y でも `Validate` が文字列を返したら `Enabled=$false` になり、メッセージ（`Write-Host` を `Mock`）に理由が出る／`-Toggle` なしの呼び出しは確認を出さない
- [ ] **Step 2:** 失敗を確認する。
- [ ] **Step 3:** 上記を実装する。描画関数（`Write-SsmcMenuFrame`）は画面を直接触るためテストしない（既存方針）。
- [ ] **Step 4:** テスト全体が両方のシェルで通ることを確認する。
- [ ] **Step 5:** コミットする。

---

### Task 5: ログ整形（`Ssmc.LogSanitizer`）【Task 1 の確認後に着手】

設計書 §6.2。

**Files:** Create `lib/SsmcRecorder.cs`（まず `LogSanitizer` だけ）、`tests/SsmcRecorder.Tests.ps1`／Modify `tests/Encoding.Tests.ps1`（対象に `.cs` を追加）

**Produces:** `namespace Ssmc`、`public sealed class LogSanitizer`
- `public string Feed(string chunk)`：画面に出る文字列の断片を受け取り、**確定した行**（改行は CRLF）を返す。続きがまだ届いていない行は内部に保持する。
- `public string Flush()`：保持中の行を返して空にする。
- 規則（§6.2。Task 1 の実測を反映済み）: CSI / OSC / その他の ESC シーケンスを取り除く／`\b` で 1 文字戻る／`\r` で行頭へ／`CSI K`（0・1・2）、`CSI P`、`CSI @`、`CSI X`、`CSI D/G` を反映する／`CSI nC` は行の終端を超える分を空白で埋める／`CSI r;cH` は行が変わったら改行して桁を合わせる／`CSI J` はログに影響させない／行の確定時に行末の空白を取り除く／全画面アプリの出力も**省略せず**同じ規則で扱う（終了時の画面の描き直しによる重複は許容）／全角文字はそのまま／`\n` で行を確定。

- [ ] **Step 1: 失敗するテストを書く**（`BeforeAll` で、`[Ssmc.LogSanitizer]` が未読み込みのときだけ `Add-Type -Path lib/SsmcRecorder.cs`。5.1 の C# 5 でコンパイルできることもここで検証される）
  - 色: `"\e[31mred\e[0m\r\n"` → `"red\r\n"`
  - Backspace: `"abc\b\bX\r\n"` → `"aXc\r\n"`
  - `\r` の上書き: `"hello\rHE\r\n"` → `"HEllo\r\n"`
  - `CSI K` / `CSI P`: `"abcdef\e[3D\e[K\r\n"` → `"abc\r\n"`、`"abcdef\e[3D\e[2P\r\n"` → `"abcf\r\n"`
  - OSC（タイトル設定、BEL 終端と ST 終端の両方）が出力に残らない
  - 全角: `"本番\r\n"` → そのまま
  - 全画面アプリ: 代替画面の開始（`\e[?1049h`）〜終了（`\e[?1049l`）の間の文字も出力に含まれる（省略されない）
  - **RF5:** 同じ入力を 1 文字ずつ `Feed` した結果が、まとめて `Feed` した結果と同じ（ESC シーケンスの途中、CRLF の途中、サロゲートペアの途中で区切る）
  - `Flush`: 改行のない末尾が返る／2 回目は空
  - Task 1 で採取した実際の出力を使った例（`ESC` は `\e`）:
    - プロンプトの再描画 `"sh-5.2$ \r" + "sh-5.2$\e[K\e[1Cvim test.txt\r\n"` → `"sh-5.2$ vim test.txt\r\n"`
    - 空白の代わりのカーソル移動 `"a\e[5Cb\r\n"` → `"a     b\r\n"`
    - `"free\r\n" + "Mem:          422188      124520\r\n"` のような通常の出力は、そのまま行になる
    - `"\e[2;1Hfoo\e[3;1Hbar"` → `foo`、`bar` が別の行になる（`Flush` 後を含む）／`"x\e[2J\e[Hy\r\n"` で画面消去が行を消さない
    - 行末の空白: `"abc   \r\n"` → `"abc\r\n"`
    - `"^C"` の行や `"exit\r\n\n\n"` のような、空行が続く出力が崩れない
  - `tests/Encoding.Tests.ps1` が `lib/SsmcRecorder.cs` の BOM を検査する
- [ ] **Step 2:** 失敗を確認する。
- [ ] **Step 3:** `LogSanitizer` を実装する。状態は行バッファとカーソル位置、エスケープ解析の状態（通常 / ESC / CSI / OSC）。
- [ ] **Step 4:** 両方のシェルで全体が通ることを確認する（特に Windows PowerShell 5.1 でのコンパイル）。
- [ ] **Step 5:** コミットする。

---

### Task 6: ConPTY の中継と起動処理【Task 1 の確認後に着手】

設計書 §3、§7.1〜§7.2。

**Files:** Modify `lib/SsmcRecorder.cs`（`SessionRecorder` を追加）、`lib/SsmcCore.psm1`（`#region Session`）／Test `tests/SsmcRecorder.Tests.ps1`、`tests/SsmcCore.Tests.ps1`

**Consumes:** `Ssmc.LogSanitizer`（Task 5）、`Get-SsmcAwsPath` / `ConvertTo-SsmcArgumentString` / `Write-SsmcVerbose`（既存）

**Produces:**
- C#: `public sealed class RecorderResult { public int ExitCode; public bool LogWriteFailed; }`、`public static class SessionRecorder`
  - `public static bool IsSupported()`：`kernel32` に `CreatePseudoConsole` があるか。
  - `public static RecorderResult Run(string commandLine, System.IO.Stream log)`：試作で確定した方式で ConPTY を作ってコマンドを実行し、出力を実コンソールと `LogSanitizer` 経由でログ（UTF-8・BOM なし）に流す。入力転送、サイズ追従、終了時のコンソール状態の復元、Ctrl+C の扱いは Task 1 の結果に従う。`log` は閉じない（呼び出し元が閉じる）。書き込み失敗はセッションを止めず `LogWriteFailed=true` にする。
- PowerShell（`#region Session`）:
  - `Initialize-SsmcRecorder` → なし。`Ssmc.SessionRecorder` が未読み込みなら `Add-Type -Path (Join-Path $PSScriptRoot 'SsmcRecorder.cs')`。次のいずれかで終了コード 1 の例外（メッセージに理由と「`-NoLog` なら記録なしで接続できる」旨）: `Add-Type` の失敗、`IsSupported()` が偽、`[Console]::IsInputRedirected` または `[Console]::IsOutputRedirected`。
  - `Invoke-SsmcRecordedSession -Arguments [string[]] -LogStream [System.IO.Stream]` → `[pscustomobject]@{ ExitCode=[int]; LogWriteFailed=[bool] }`。`Write-SsmcVerbose` でコマンドを表示し、`'"' + path + '"' + ' ' + (ConvertTo-SsmcArgumentString $Arguments)` を `Run` へ渡す。

- [ ] **Step 1: 失敗するテストを書く**
  - `Initialize-SsmcRecorder`: `Mock` で `IsSupported` 相当・リダイレクト判定を差し替え、各失敗条件で終了コード 1 とメッセージ（`-NoLog` を含む）を検証。二重に呼んでもエラーにならない
  - `Invoke-SsmcRecordedSession`: `Mock Get-SsmcAwsPath` と、`Run` を呼ぶ薄いラッパー関数（`Invoke-SsmcRecorderRun`、テストで `Mock` する）に渡るコマンドラインが `"C:\path with space\aws.exe" ssm start-session --target i-0abc --region ap-northeast-1` の形であること
  - `SessionRecorder.Run` 自体は実コンソールが要るため自動テストしない（設計書 §8.2 の手動確認に含める）
- [ ] **Step 2:** 失敗を確認する。
- [ ] **Step 3:** C# と PowerShell の関数を実装する。
- [ ] **Step 4:** 両方のシェルで全体が通ることを確認する。AWS なしで `cmd.exe` を `Run` に渡す手動確認（利用者の環境）も試作と同様に行う。
- [ ] **Step 5:** コミットする。

---

### Task 7: 接続処理と ssmc.ps1 への組み込み

設計書 §4.3・§4.4・§6.1・§7.1〜§7.3。

**Files:** Modify `lib/SsmcCore.psm1`（`Start-SsmcSession`）、`ssmc.ps1`、`ssmc.shared.json`／Test `tests/SsmcCore.Tests.ps1`

**Consumes:** Task 2〜4・6 の関数

**Produces:**
- `Start-SsmcSession` に `-Log [pscustomobject]=$null` を追加。`$Log` は `Resolve-SsmcLogOption` の戻り値で `Enabled=$true` のもの。次を行う。
  1. `$Request.Type -eq 'portForward'` のときは `$Log` を無視する。
  2. シェルで `$Log` があれば、接続メッセージの直前に開始時刻を 1 回決め、`Get-SsmcLogFileName`（`Name` は `$Instance.Name`、空なら `InstanceId`）→ `New-SsmcLogFile` を実行（失敗は終了コード 3）。見出し（設計書 §6.1）を UTF-8（BOM なし）・CRLF で書き、`Invoke-SsmcRecordedSession` を呼ぶ。終了後に末尾の行を書いてストリームを閉じる（`finally`）。
  3. 接続メッセージにログのパスを表示し、終了後にもパスを表示する。`LogWriteFailed` なら警告する。終了コードの扱い（0 以外は 3）は変えない。
  4. `$Log` がなければ、今までどおり `Invoke-AwsInteractive` を呼ぶ。
- `ssmc.ps1`: 引数 `[switch]$Log`、`[string]$LogDir`、`[switch]$NoLog` を追加し、`Resolve-SsmcRequest` の直後（MFA の前）で `Resolve-SsmcLogOption` を呼ぶ。
  - シェル接続で `Enabled` なら、MFA の前に `Initialize-SsmcRecorder` を呼ぶ（失敗はそのまま終了コード 1）。
  - ポートフォワードで `Explicit` なら「ポートフォワードは記録の対象外です」を 1 行表示する。
  - サーバー選択メニューには、シェル接続のときだけ `-Toggle` を渡す（`Enabled` は初期状態、`Describe` は `ログ: ON → <Get-SsmcLogFileName で解決したパスのプレビュー>` / `ログ: OFF`、`Validate` は `Initialize-SsmcRecorder` を `try` で包み、成功なら `$null`、失敗なら理由の文字列）。メニューを出さずに 1 件に決まった場合は、初期状態のままにする。
  - 選択後、`$toggle.Enabled` のときだけ `Start-SsmcSession -Log` を渡す。
- `ssmc.shared.json`: `defaults.log` に設計書 §4.2 の例（`enabled` は `false`）を追加する。

- [ ] **Step 1: 失敗するテストを書く**（`Mock -ModuleName SsmcCore` で `Invoke-AwsInteractive`、`Invoke-SsmcRecordedSession`、`Get-SsmcAwsPath` を差し替え、`$TestDrive` に出力）
  - `$Log` なし → `Invoke-AwsInteractive` が呼ばれ、`Invoke-SsmcRecordedSession` は呼ばれない（今までと同じ）
  - `$Log` あり（シェル）→ `Invoke-SsmcRecordedSession` が呼ばれ、`Invoke-AwsInteractive` は呼ばれない。ファイルができ、先頭が `# ssmc セッションログ`、末尾が `# 終了:` で始まる。BOM がなく、改行が CRLF
  - **RF3:** `Name` がない（`$null`）インスタンスでは、ファイル名にインスタンス ID が入る
  - ポートフォワードに `$Log` を渡しても記録されない（`Invoke-SsmcRecordedSession` が呼ばれない）
  - 同名のファイルがあるとき、新しい連番のファイルになり、既存のファイルは変わらない
  - `Invoke-SsmcRecordedSession` が `ExitCode=1` を返すと終了コード 3 の例外、`LogWriteFailed=$true` なら警告が出て正常終了
  - ログファイルを開けない（`New-SsmcLogFile` が失敗）→ 終了コード 3 で、`Invoke-SsmcRecordedSession` は呼ばれない
  - `ssmc.shared.json` を読み込んで `Merge-SsmcConfig` が通り、`Log.Enabled` が `$false`
- [ ] **Step 2:** 失敗を確認する。
- [ ] **Step 3:** `Start-SsmcSession`、`ssmc.ps1`、`ssmc.shared.json` を実装する。`ssmc.ps1` は画面入出力が中心なので自動テストしない。`pwsh -File ssmc.ps1 -Log -NoLog` と `-LogDir logs` が、MFA の前に終了コード 1 で終わることを確認する。
- [ ] **Step 4:** 両方のシェルで全体が通ることを確認する。
- [ ] **Step 5:** コミットする。

---

### Task 8: ドキュメントの更新

設計書 §10。

**Files:** Modify `ssm-connector-design.md`、`README.md`、`AGENTS.md`

- [ ] **Step 1:** `ssm-connector-design.md` を直す（§2.1 から「ファイルへのログ出力」を削除／§3 の構成・責務に `SsmcRecorder.cs`／§4 に引数／§5.6 にメニューの F2／§5.7 に記録時の接続／§6 に `log` 設定／§7.3 の「ファイルへのログ出力は行わない」を記録機能の説明に置き換え／§8 のテスト観点と手動確認）。
- [ ] **Step 2:** `README.md` に使い方、設定例、注意点（設計書 §6.3: 画面の内容がそのまま残る、エコーされない入力は残らない）を書く。`Add-Type` が使えない環境では `-NoLog` で記録なしになる旨も書く。
- [ ] **Step 3:** `AGENTS.md` を直す（構成の表に `lib/SsmcRecorder.cs`／「ファイルへのログ出力…は追加しない」を「ただしセッションログ記録（ssmc-log-design.md）を除く」とする／C# の書き方の決まり（C# 5 の構文、UTF-8 BOM・CRLF）を追加）。
- [ ] **Step 4:** 設計書の手動確認チェックリスト（§8.2）に、`ssmc-log-design.md` の §8.2 の項目を追加する。
- [ ] **Step 5:** `tests/` 全体を両方のシェルで実行し、通ることを確認してコミットする。

---

### Task 9: 実機での手動確認【利用者が実行】

**Files:** なし

- [ ] **Step 1:** `ssmc-log-design.md` §8.2 の項目（記録・端末サイズ・vim/less・日本語/Ctrl+C/Ctrl+D/`exit`・記録 OFF・長い出力・F2/番号入力/`-NoLog`・同名ファイルの連番・Windows Terminal と従来のコンソールホスト）を `test-env` で確認し、結果を報告する。
- [ ] **Step 2:** 不具合があれば、タスクとして切り出して直す。

---

## 自己レビュー

- **仕様の網羅:** §4.1 引数 → Task 2・7／§4.2 設定 → Task 2・7／§4.3 ポートフォワード → Task 7／§4.4 メニュー → Task 4・7／§5 ファイル名 → Task 3／§6 ログの内容 → Task 5・7／§7 エラー → Task 2・3・6・7／§8 テスト → 各タスク／§9 試作 → Task 1／§10 ドキュメント → Task 8。
- **型の整合:** `Log` の型（`Enabled` / `Directory` / `FileNamePattern`）は Task 2 で定義し、Task 3（`Directory`、`FileNamePattern`）、Task 7（`Start-SsmcSession -Log`）が同じ名前で使う。`Toggle` の形は Task 4 で定義し、Task 7 が同じ形で作る。`RecorderResult` の `ExitCode` / `LogWriteFailed` は Task 6 と 7 で一致。
- **順序:** Task 2→3→4 は試作の結果に依存しない。Task 5・6 は Task 1 の確認後。Task 7 は 2〜6 のあと。同じ `SsmcCore.psm1` を触るため、並列にはしない。
