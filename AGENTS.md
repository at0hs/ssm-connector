# AGENTS.md

ssmc（SSM Connector）は、AWS SSM Session Manager で EC2 に接続するまでの手順（`aws login` → MFA → セッションタグ付き AssumeRole → サーバー選択 → `start-session`）を半自動化する、Windows 用の PowerShell ツールである。

- 仕様と設計判断は [ssm-connector-design.md](ssm-connector-design.md) にある。挙動を変える前に該当する節を読む。
- セッションログ記録（`-Log` など）の設計判断は [ssmc-log-design.md](ssmc-log-design.md) にある。
- 利用方法と設定例は [README.md](README.md) にある。

## 構成

| パス | 役割 |
|---|---|
| `ssmc.ps1` | 入口。引数の解析、全体の流れ、終了コードの決定 |
| `ssmc.bat` | ダブルクリック／ショートカット用のラッパー |
| `ssmc.shared.json` | 共通設定のサンプル |
| `lib/SsmcCore.psm1` | AWS とのやり取り全般。`#region`（AwsCli / Prereq / Config / Log / CredCache / Auth / Inventory / Session / Help）で区切る |
| `lib/SsmcMenu.psm1` | 選択 UI。AWS に依存させない。キー入力の状態遷移は純粋関数にし、描画と分ける |
| `lib/SsmcRecorder.cs` | セッションログ記録。ConPTY の中継とログ整形を行う C#。`Add-Type -Path` で読み込む |
| `tests/` | Pester のテスト |
| `test-env/` | 実機確認用の AWS 環境（CloudFormation と Git Bash 用スクリプト） |

## コードを書くときの決まり

- Windows PowerShell 5.1 と PowerShell 7 の両方で動かす。三項演算子、`??`、`?.`、`&&` / `||`、`ConvertFrom-Json -AsHashtable` など 7 だけの機能は使わない。
- `.ps1` / `.psm1` / `.cs` は UTF-8（BOM 付き）、改行は CRLF で保存する（`.gitattributes` に `*.cs text eol=crlf` がある）。BOM と LF 単独の行がないことは `tests/Encoding.Tests.ps1` が検査する。
- `lib/SsmcRecorder.cs` は C# 5 の構文だけで書く。Windows PowerShell 5.1 の `Add-Type` が C# 5 のコンパイラを使うため。文字列補間（`$""`）、`?.`、式形式メンバー、`nameof`、自動プロパティの初期化子、`out var`、`is` のパターン、タプルは使わない。
- `SsmcRecorder.cs` は `Add-Type -Path` で 1 セッションに 1 回だけ読み込む（型は入れ替えられない）。読み込み済みかを確認してから実行する（`Import-SsmcRecorderType`）。
- 記録の実機の動き（ConPTY、F2 の切り替え、vim など）は自動テストで確かめきれない。設計書 §8.2 の手動確認で見る。
- `aws` コマンドは必ず `Invoke-Aws`（対話的に実行する場合は `Invoke-AwsInteractive`）を通して呼ぶ。直接呼ばない。
- MFA コードとクレデンシャルを画面やログに出さない。例外は `-Verbose` 時のコマンド表示だけで、扱いは設計書 §7.3 に従う。
- `~/.aws/credentials` への書き出しなど、設計書 §2.1 で対象外とした機能は追加しない。ファイルへのログ出力は、セッションログ記録（ssmc-log-design.md）だけが例外で、ほかの用途のログファイルは追加しない。
- 終了コード（0 / 1 / 2 / 3）の意味を変えない（設計書 §7.1）。
- 仕様を変えたときは、設計書と README の該当箇所も同じ変更で直す。

## テスト

Pester 5.5 以上を使い、コードを変えたら PowerShell 7 と 5.1 の両方で `tests/` 全体を実行する。

```powershell
pwsh -NoProfile -Command "Import-Module Pester -MinimumVersion 5.5.0; Invoke-Pester -Path tests -Output Detailed"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5.0; Invoke-Pester -Path tests -Output Detailed"
```

- 単体テストでは AWS に接続しない。`Mock -ModuleName SsmcCore Invoke-Aws`（または `Invoke-AwsInteractive`）で差し替える。
- 記録まわりの単体テストでは、実際の ConPTY を使わず、`Invoke-SsmcRecorderRun` / `Test-SsmcConPtySupported` / `Test-SsmcConsoleRedirected` などの薄いラッパーを `Mock -ModuleName SsmcCore` で差し替える。
- 新しい処理には、設計書 §8.1 の観点に沿ってテストを追加する。
- 実 AWS 環境での確認項目は設計書 §8.2 のチェックリストにある。

## 実機確認用の環境

- `test-env/test-env.sh`（`up` / `status` / `down` / `destroy`）は AWS 上のリソースを作成・削除する。エージェントは実行せず、利用者に実行を依頼する。
- `up` が生成する `ssmc.shared.test.json` は、存在すると `ssmc.shared.json` より優先して読まれる。Git には登録しない（`.gitignore` 済み）。
- スクリプトはプロファイル `ssmc-admin`（環境変数 `SSMC_TEST_PROFILE` で変更可）を使う。ssmc 本体が使う `ssmc` プロファイルとは別物なので混同しない。

## ドキュメント

- 設計書や計画書などのドキュメントは `docs/` ではなくリポジトリ直下に置く。
- ドキュメントは日本語で書く。
