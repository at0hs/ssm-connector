# SSM Connector 設計書

- 作成日: 2026-10-21
- 対象: AWS SSM Session Manager 接続自動化スクリプト（Windows / PowerShell）

---

## 1. 概要

### 1.1 背景

- **認証基盤の制約**
  - AWS Organizations が利用できず、IAM Identity Center (SSO) による権限委任が行えない。
  - 利用者は各アカウントの IAM ユーザー（アクセスキー非保持）で、初期認証はブラウザベースの `aws login --profile <profile>` を使用する。このコマンドでプロファイル自体も作成される。
  - 作業時は各環境（開発・検証・本番等）の IAM ロールへ AssumeRole（スイッチロール）する。
- **接続方式とセキュリティ要件**
  - EC2 への接続には SSM Session Manager を使用する。
  - Session Manager Run As が有効化されており、AssumeRole 時にセッションタグ `SSMSessionRunAs=<IAMユーザー名>` を付与することが必須。
  - スイッチ元 IAM ユーザーには MFA が強制されている。

### 1.2 目的

- 「ブラウザログイン確認 → MFA 入力 → セッションタグ付き AssumeRole → 一時クレデンシャル設定 → サーバー指定 → SSM セッション開始」を半自動化する。
- 次の 2 種類の利用者がどちらもストレスなく使えるようにする。
  - **初見・不定期ユーザー**: サーバー一覧から対話的に選んで接続する。
  - **定常運用者**: 決まったサーバーへ最短手数（ショートカットのダブルクリック等）で接続する。

### 1.3 前提となる環境上の事実

| 項目 | 内容 |
|---|---|
| MFA デバイス名 | IAM ユーザー名と同一。シリアルは `arn:aws:iam::<Account>:mfa/<UserName>` |
| セッションタグ | キー `SSMSessionRunAs`（固定）、値 = IAM ユーザー名 |
| ロールセッション名 | IAM ユーザー名（検証スクリプトでの実績に合わせる） |
| ロール権限 | `ec2:DescribeInstances` は付与済み（実績あり）。`ssm:DescribeInstanceInformation` は任意 |
| 信頼ポリシー | `sts:AssumeRole` と `sts:TagSession` の許可が必要 |

---

## 2. 方針・決定事項

| 項目 | 決定内容 |
|---|---|
| 実装方式 | PowerShell で AWS CLI v2 をラップする |
| 対応バージョン | Windows PowerShell 5.1 と PowerShell 7 のどちらでも動作すること |
| 文字コード | `.ps1` / `.psm1` は UTF-8 (BOM 付き) で保存する（5.1 の文字化け対策） |
| 必須の外部ツール | AWS CLI v2（`aws login` 対応版）、Session Manager Plugin |
| サーバー一覧 | AssumeRole 後に API で動的に取得する。running のインスタンスをすべて表示し、SSM の状態を横に添える |
| 最短接続 | プリセット名を引数で指定する（`ssmc prod-web01`） |
| 一時クレデンシャル | DPAPI で暗号化した専用キャッシュに保存し、有効期限内は再利用する |
| TTL | 全体で 1 つの値（既定 60 分）。AssumeRole の `--duration-seconds` にも同じ値を指定する |
| セッション種別 | シェル接続とポートフォワード |
| 設定 | 共通設定（チーム配布）と個人設定の 2 層 |
| 選択 UI | 矢印キーで選択し、文字入力で絞り込む |
| セッションログ | シェル接続の画面出力を、読めるテキストとしてファイルへ記録できる（既定は記録しない）。ConPTY を使う C# を `Add-Type` で読み込んで実現する。設計判断は [ssmc-log-design.md](ssmc-log-design.md) |

### 2.1 対象外（今回は実装しない）

- ポートフォワード開始後のクライアントアプリ（mstsc 等）の自動起動
- 環境ごとの TTL 設定
- `~/.aws/credentials` へのクレデンシャル書き出し
- ポートフォワードの記録、ログのローテーション・自動削除、行ごとのタイムスタンプ（セッションログの対象外。ssmc-log-design.md §1.3）

---

## 3. 全体構成

```
ssm-connector/
├─ ssmc.ps1                  # エントリポイント（引数解析 → モード振り分け）
├─ ssmc.bat                  # ダブルクリック／ショートカット用ラッパー
├─ ssmc.shared.json          # 共通設定（環境定義・共通プリセット）
├─ lib/
│   ├─ SsmcCore.psm1         # aws ラッパー・事前チェック・設定・ログ設定・認証・キャッシュ・一覧取得・接続
│   ├─ SsmcMenu.psm1         # 矢印キー選択 UI（AWS に依存しない汎用部品）
│   └─ SsmcRecorder.cs       # セッションログ記録（ConPTY の中継とログ整形。Add-Type で読み込む C#）
├─ tests/                    # Pester 5
└─ ssm-connector-design.md   # 本書
```

個人設定は `%APPDATA%\ssmc\ssmc.user.json` に、キャッシュは `%LOCALAPPDATA%\ssmc\cache\` に置く。

### 3.1 各ファイルの責務

| ファイル | 責務 | 依存先 |
|---|---|---|
| `ssmc.ps1` | 引数を解析し、§3.2 の流れに沿って Core と Menu の関数を呼ぶ。終了コードを決める | SsmcCore, SsmcMenu |
| `lib/SsmcCore.psm1` | AWS とのやり取りと、それを支える処理をまとめる（下表） | SsmcRecorder.cs（ログ記録時だけ） |
| `lib/SsmcMenu.psm1` | 選択 UI。キー入力に対する状態遷移は純粋関数とし、描画とは分ける。ログの ON/OFF の切り替えは、汎用の部品（切り替えキーと、表示文字列を作る scriptblock を渡す）として持つ | なし |
| `lib/SsmcRecorder.cs` | 疑似コンソール（ConPTY）の中で `aws` を動かして画面と入力を中継し、出力を整形してログへ書く（`SessionRecorder`）。整形は `LogSanitizer` で、画面への出力とは別の純粋な処理にしてある。`Add-Type -Path` で実行時にコンパイルして使う。C# 5 の構文だけで書く | なし |

`SsmcCore.psm1` は `#region` で次のように区切る。

| region | 内容 |
|---|---|
| AwsCli | `Invoke-Aws`：`aws` を実行し、終了コード・stdout・stderr を回収して JSON を解析する。エラーを分類する |
| Prereq | 必須ツールと共通設定の存在確認 |
| Config | 設定の読み込み・マージ・検証、プリセットの解決 |
| Log | ログ設定（`log`）の検証と、引数との合成（`Resolve-SsmcLogOption`）。出力先の解決、ファイル名パターンの展開、重複しないログファイルの作成（`New-SsmcLogFile`）、メニューの切り替え部品（`New-SsmcLogToggle`） |
| CredCache | 暗号化した保存・読み出し、有効期限の判定、削除 |
| Auth | ログイン確認、MFA 入力、AssumeRole。キャッシュがあれば利用する |
| Inventory | `describe-instances` と `describe-instance-information` を呼び、結果を結合して並べ替える |
| Session | `start-session` の組み立てと実行、ローカルポートの空き確認。ログ記録時は、`SsmcRecorder.cs` の読み込みと使用可否の確認（`Initialize-SsmcRecorder`）、ログファイルの用意、記録付きの実行（`Invoke-SsmcRecordedSession`） |
| Help | `-Help` で表示する文字列の組み立て |

### 3.2 処理の流れ

1. 事前チェックを行う（§5.1）。
2. 設定を読み込み、引数からプリセット・環境・接続先を解決する。
3. ログ記録の初期状態（ON/OFF、出力先、ファイル名パターン）を、引数と設定から決める（§6.4）。引数の矛盾や設定の誤りは、ここで知らせて終了する（終了コード 1）。ポートフォワードのときは記録しない。記録が ON なら、`lib/SsmcRecorder.cs` が使えること（`Add-Type`、ConPTY、対話的なコンソール）をここで確認する。MFA の入力より前に確認するのは、入力したあとで失敗させないため。
4. 環境が決まっていなければ、環境選択メニューを表示する。
5. 対象ロールのキャッシュが有効なら、ステップ 8 へ進む。
6. ログインを確認する。ログインが切れていれば `aws login` を実行する（§5.2）。
7. MFA コードを入力してもらい、タグ付き AssumeRole を実行して、結果をキャッシュに保存する。
8. 一時クレデンシャルを環境変数に設定する。
9. 接続先が決まっていなければ、一覧を取得してサーバー選択メニューを表示する。シェル接続のときは、メニューの F2 でこの接続の記録を切り替えられる（§5.6）。
10. 記録が OFF なら、今までどおり `start-session` を実行する。記録が ON なら、接続の直前に出力先フォルダを作ってログファイルを開き（失敗したら終了コード 3）、ConPTY の中で同じ `start-session` を実行して、画面の内容をログへ書く（§5.7）。
11. 終了時に環境変数を元に戻す。

---

## 4. 利用方法（コマンドライン仕様）

```
ssmc [[-Preset] <名前>] [-Env <環境キー>] [-Target <Name または InstanceId>]
     [-LocalPort <n> -RemotePort <n> [-RemoteHost <host>]]
     [-Log] [-LogDir <フォルダ>] [-NoLog]
     [-NoCache] [-ClearCache] [-Verbose] [-Help]
```

| 用途 | 例 | 動作 |
|---|---|---|
| 対話モード | `ssmc` | 環境を選び、サーバーを選んでシェル接続する |
| プリセット | `ssmc prod-web01` | MFA を入力するだけで接続する（キャッシュが有効なら入力も不要） |
| 環境だけ指定 | `ssmc -Env prod` | サーバーをメニューで選ぶ |
| 接続先も指定 | `ssmc -Env prod -Target web01` | 該当が 1 件なら確認せずに接続し、複数件ならメニューを出す |
| ポートフォワード | `ssmc -Env prod -LocalPort 15432 -RemotePort 5432 -RemoteHost mydb.xxx` | 接続先（踏み台）をメニューで選んでから転送を開始する |
| 接続を記録する | `ssmc -Env prod -Target web01 -Log` | 画面に出た内容を、テキストのログファイルへ記録する（シェル接続のみ。§5.7、§6.5） |
| 出力先を指定して記録する | `ssmc -LogDir D:\logs` | 指定したフォルダへ記録する。指定した時点で記録も有効になる |
| 今回は記録しない | `ssmc prod-web01 -NoLog` | 設定で自動記録が有効でも、今回は記録しない |
| キャッシュを使わない | `ssmc prod-web01 -NoCache` | 必ず MFA から取り直す |
| キャッシュを削除 | `ssmc -ClearCache` | キャッシュをすべて削除して終了する |
| ヘルプ | `ssmc --help` | 使い方と、定義済みの環境・プリセット一覧を表示する（§4.1） |

- 対話モードは常にシェル接続とする。ポートフォワードはプリセットか引数で指定する。
- `-Log` と `-LogDir` は記録を有効にし、`-NoLog` は無効にする。`-NoLog` と `-Log` / `-LogDir` を同時に指定すると設定エラー（終了コード 1）。`-LogDir` は絶対パス（展開後）で指定する。引数は、メニューの初期状態にも反映される（§5.6）。
- ポートフォワードでは記録しない。`-Log` / `-LogDir` を明示したときだけ「ポートフォワードは記録の対象外です。」と表示する（設定の自動記録では表示しない）。
- `ssmc.bat` は `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0ssmc.ps1" %*` を実行する。終了コードが 0 以外のときだけ `pause` する。
- 定常運用者は、`ssmc.bat prod-web01` を実行するショートカットを作り、ダブルクリックで使う。

### 4.1 ヘルプ

ヘルプは次の 2 つの仕組みで提供する。

1. **コメントベースヘルプ**: `ssmc.ps1` の先頭に `.SYNOPSIS` / `.DESCRIPTION` / `.PARAMETER` / `.EXAMPLE` を記述する。`ssmc -?` や `Get-Help .\ssmc.ps1 -Detailed` で表示される。
2. **独自ヘルプ**: `-Help` スイッチ、またはプリセット名（第 1 位置引数）が `--help` / `-h` / `/?` / `help` のいずれかである場合に表示する。PowerShell では `--help` がプリセット名として受け取られるため、入口でこの値を判定する。

独自ヘルプの表示例:

```
使い方: ssmc [プリセット名] [-Env <環境>] [-Target <Name|InstanceId>]
            [-LocalPort <n> -RemotePort <n> [-RemoteHost <host>]]
            [-Log] [-LogDir <フォルダ>] [-NoLog]
            [-NoCache] [-ClearCache] [-Verbose] [-Help]

例:
  ssmc                          対話モードで環境とサーバーを選んで接続
  ssmc prod-web01               プリセットで接続
  ssmc -Env prod -Target web01  環境と接続先を指定して接続
  ssmc -Env prod -LocalPort 15432 -RemotePort 5432 -RemoteHost mydb.example.internal
                                踏み台を選んでポートフォワードを開始
  ssmc -NoCache                 キャッシュを使わず MFA から取り直す
  ssmc -ClearCache              キャッシュを削除
  ssmc -Log                     今回の接続を記録する（シェル接続のみ）
  ssmc -LogDir D:\logs          出力先を指定して記録する

詳細: Get-Help <ssmc.ps1 のパス> -Detailed

環境:
  dev            開発
  prod           本番

プリセット:
  prod-web01     本番 / web01 / shell
  prod-db        本番 / bastion01 / portForward 15432 -> mydb.xxxx...:5432
```

- 環境とプリセットの一覧は、マージ後の設定（共通設定と個人設定）から作る。
- 設定ファイルが読めない場合は一覧を省き、使い方だけを表示する（ヘルプ表示ではエラーにしない）。
- ヘルプ表示時は、事前チェック（§5.1）を行わない。
- 終了コードは 0 とする。

---

## 5. 機能詳細

### 5.1 事前チェック

どれか 1 つでも満たさなければ案内を表示して、終了コード 1 で終了する。

| チェック | 判定方法 | 失敗時の案内 |
|---|---|---|
| AWS CLI v2 | `Get-Command aws` で存在を確認し、`aws --version` で `aws login` に対応するバージョンか確認する | インストール／更新手順の URL |
| Session Manager Plugin | `Get-Command session-manager-plugin`。PATH になければ `C:\Program Files\Amazon\SessionManagerPlugin\bin\` も確認する | インストール手順の URL と「処理を終了します」 |
| 共通設定ファイル | 存在すること、JSON として正しいこと、必須項目がそろっていること | 問題のあるファイル名と項目名 |

### 5.2 認証

1. `aws sts get-caller-identity --profile ssmc --region <region>` を実行する。プロファイル名は ssmc 専用の `ssmc` に固定し、利用者には入力させない。`<region>` は選んだ環境のリージョン。
   - 失敗した場合（プロファイルがない／ログインが切れている）は「ブラウザでログインします」と表示して `aws login --profile ssmc --region <region>` を実行し、もう一度確認する。2 回目も失敗したら終了コード 2 で終了する。プロファイルがなければ `aws login` が作成する。
2. 結果の `Arn` から末尾をユーザー名として取り出し、`Account` と組み合わせて MFA シリアル `arn:aws:iam::<Account>:mfa/<UserName>` を組み立てる。
3. MFA コードを入力してもらう。6 桁の数字でなければその場で再入力させる。30 秒で無効になる値のため、入力は画面に表示する。
4. 次のコマンドで AssumeRole する。

   ```
   aws sts assume-role --profile ssmc --region <region>
     --role-arn <roleArn>
     --role-session-name <UserName>
     --serial-number arn:aws:iam::<Account>:mfa/<UserName>
     --token-code <code>
     --duration-seconds <credentialTtlMinutes × 60>
     --tags "Key=SSMSessionRunAs,Value=<UserName>"
   ```

   - MFA コードが誤っている、または期限切れの場合は再入力させる（最大 3 回）。
   - それ以外の AccessDenied（信頼ポリシーの不備、TagSession の権限不足など）は、内容を表示して終了コード 2 で終了する。
   - `--duration-seconds` がロールの最大セッション時間を超えて拒否された場合は、TTL の設定を見直すよう案内する。

### 5.3 一時クレデンシャルのキャッシュ

- **保存先**: `%LOCALAPPDATA%\ssmc\cache\<roleArn の SHA-256 先頭 16 文字>.dat`。環境名ではなくロール ARN から作ることで、設定変更後に別ロールのクレデンシャルを誤って使うことを防ぐ。
- **中身**: `{AccessKeyId, SecretAccessKey, SessionToken, Expiration, RoleArn, UserName}` を JSON にし、`ConvertTo-SecureString -AsPlainText -Force | ConvertFrom-SecureString` で暗号化する（DPAPI、CurrentUser スコープ）。
- **再利用の条件**: 復号でき、`RoleArn` が一致し、有効期限まで 5 分以上残っていること。条件を満たさないキャッシュは削除して、MFA から取り直す。
- `Expiration` は文字列のまま保存し、読み出し時に `[DateTimeOffset]` へ変換する（PowerShell 7 の `ConvertFrom-Json` は日時文字列を自動で DateTime に変換するため、5.1 と動作を揃える）。
- `-NoCache` でキャッシュを使わず、`-ClearCache` でキャッシュをすべて削除する。

### 5.4 クレデンシャルの受け渡し

- `AWS_ACCESS_KEY_ID`、`AWS_SECRET_ACCESS_KEY`、`AWS_SESSION_TOKEN`、`AWS_REGION` をプロセスの環境変数に設定し、`AWS_PROFILE` を一時的に外してから `aws ec2` / `aws ssm` を実行する。
- `try/finally` で、実行前の値に必ず戻す（未設定だった変数は削除する）。既存の PowerShell から `.\ssmc.ps1` を直接実行しても、呼び出し元にクレデンシャルが残らないようにするため。

### 5.5 サーバー一覧の取得

1. `aws ec2 describe-instances --filters Name=instance-state-name,Values=running` で、Name タグ・InstanceId・PrivateIp を取得する。
2. `aws ssm describe-instance-information` で、各インスタンスの `PingStatus` を取得する。
   - 結果に含まれないインスタンスは「未登録」とする。
   - この API が AccessDenied になった場合は状態を表示しないだけにして、処理は続ける。
3. Name の昇順で並べる。Name タグがないものは末尾に置き、`<Nameタグなし>` と表示する。
4. running のインスタンスが 0 件なら、その旨を表示して終了コード 3 で終了する。

- aws コマンドの結果は `Out-String | ConvertFrom-Json` で解析し、1 件だけの場合も `@()` で配列に揃える。

### 5.6 選択メニュー

```
[本番] 接続先を選択  [↑↓:移動 Enter:決定 F2:ログ切替 文字:絞り込み Esc:終了]
 ログ: ON → C:\Users\xxx\Documents\ssmc-logs\20261127_143000_prod_web01.log
 絞り込み: web_
   app01    i-0abc...  10.0.1.10  Online
 > web01    i-0def...  10.0.1.20  Online
   web02    i-0456...  10.0.1.21  ConnectionLost
```

`ログ:` の行と `F2:ログ切替` は、シェル接続でログの切り替えを付けるときだけ出る（ポートフォワードの踏み台を選ぶメニューと、環境選択メニューには出ない）。

| 操作 | 動作 |
|---|---|
| ↑ / ↓ | カーソルを移動する |
| PageUp / PageDown | 1 画面分移動する |
| Enter | 決定する |
| Esc | 終了する（終了コード 0） |
| 文字入力 / Backspace | その場で絞り込む（Name・InstanceId・IP の部分一致、大文字小文字を区別しない） |
| F2 | この接続のログ記録を ON/OFF する（切り替えが付いているメニューだけ。文字キーは絞り込みに使うため F2 にしてある） |

- 画面の高さを超える場合は、カーソル位置に合わせてスクロールする。
- 状態が Online 以外の行は灰色で表示する。選ぶことはでき、その場合は接続前に警告して確認する。
- 実装は `[Console]::ReadKey($true)` でキー入力を受け取り、`[Console]::SetCursorPosition` でメニュー部分だけを描き直す。
- 「キー入力 → 状態（絞り込み文字列、カーソル位置、表示開始位置）の更新」は純粋関数として実装し、描画とは分ける。
- キー入力を受け取れない環境（`$Host.Name -ne 'ConsoleHost'`、または `[Console]::IsInputRedirected`）では、番号入力方式に自動で切り替える。
- 環境選択メニューでも同じ部品を使う。ただし、ログの切り替えは付けない。
- ログの切り替えの仕様（詳細は ssmc-log-design.md §4.4）:
  - 初期状態は、引数と設定で決まった値（§6.4）。
  - ON のときは、強調している行のサーバーで解決したログのファイルパスを `ログ: ON → <パス>` と表示する（カーソルを動かすとファイル名が変わる。時刻は表示時点のもので、実際の名前は接続の直前に決まる）。OFF のときは `ログ: OFF`。
  - OFF から ON にするときは、記録を使えるか（§7.2）を確認する。使えなければ ON にせず、行に `ログ: OFF（<理由>）` と表示してメニューを続ける。ON から OFF へは常に切り替えられる。
  - 番号入力方式では、F2 が使えないため、接続先を選んだあとに「ログを記録しますか？ [Y/n]」と聞く（初期状態が OFF のときは `[y/N]`、既定の答えは初期状態）。シェル接続のメニューのときだけ聞く。記録が使えない場合は、「ログを記録できません: <理由>。ログを記録せずに接続します。」と警告して、記録なしで接続する。
  - `-Target` やプリセットで接続先が 1 件に決まり、メニューを出さない場合は、初期状態のとおりにする。
  - 切り替えの部品（`Show-SsmcMenu -Toggle`）は AWS に依存させず、切り替えキーの扱いは純粋関数（`Update-SsmcMenuState` の `ToggleKey`）で、描画と分けてある。
- 接続先を指定して（プリセットまたは `-Target`）候補が 1 件に決まった場合は、確認せずに接続する。指定した時点で接続の意思が明確なため（実機確認後に利用者の要望で変更）。接続直前に接続先の名前とインスタンス ID は表示する。
- SSM の状態が Online 以外のインスタンスに接続する場合は、指定の有無にかかわらず警告して確認する。

### 5.7 接続実行

| 種別 | コマンド |
|---|---|
| シェル | `aws ssm start-session --target <id>` |
| ポートフォワード（インスタンス自身） | `aws ssm start-session --target <id> --document-name AWS-StartPortForwardingSession --parameters portNumber=<p>,localPortNumber=<lp>` |
| ポートフォワード（別ホスト経由） | `aws ssm start-session --target <id> --document-name AWS-StartPortForwardingSessionToRemoteHost --parameters host=<h>,portNumber=<p>,localPortNumber=<lp>` |

- `--parameters` は JSON ではなく shorthand 構文で渡す。PowerShell 5.1 はネイティブコマンドに渡す引数の `"` を正しく扱えないため。
- ポートフォワードの前に、`System.Net.Sockets.TcpListener` でローカルポートが空いているか確認する。使用中なら案内を表示して終了コード 3 で終了する。
- ポートフォワード開始時は次のように案内する。
  - `localhost:<lp>` で待ち受け中であること
  - 接続は別のアプリ（mstsc、ブラウザ、DB クライアント等）から行うこと
  - このウィンドウを閉じる、または Ctrl+C を押すとトンネルが切れること
  - `ssmc.bat` から起動した場合、Ctrl+C の後に cmd の「バッチ ジョブを終了しますか (Y/N)?」が表示されるので Y を押すこと（Ctrl+C はコンソール上の全プロセスに届くため .bat 側では抑止できない。実機確認で判明し、案内で対応すると決定）
- プリセットの `target.name` に該当するインスタンスが 0 件ならエラー（終了コード 3）とし、複数件ならそれらに絞ったメニューを表示する。
- セッションが終わったら、スクリプトも終了する。

#### 記録付きのシェル接続（ログ記録が ON のとき）

記録の対象はシェル接続だけである。ポートフォワードは画面に何も出ないため記録しない（§4）。

- 接続の直前に、接続開始時刻を 1 回だけ決め、出力先フォルダ（なければ作る）にログファイルを開く（§6.5）。開けなければ、接続せずに終了コード 3 で終了する。
- 接続メッセージの次の行に `   ログ: <ファイルのパス>` を表示する。
- `start-session` は、`Invoke-AwsInteractive` ではなく、ConPTY（疑似コンソール）の中で同じコマンドとして実行する（`Invoke-SsmcRecordedSession` → `Ssmc.SessionRecorder.Run`）。plugin から見て ConPTY が端末になるため、端末サイズ（ウィンドウの変更に追従する）、日本語、Ctrl+C（リモート側へ届く）、vim や less は、記録なしのときと同じように使える。出力は画面へそのまま流し、同時に整形してログへ書く。クレデンシャルは環境変数のまま子プロセスへ引き継がれる。
- plugin の終了コードは、記録なしのときと同じ規則で扱う（0 以外は終了コード 3）。
- 終了後に `ログを保存しました: <ファイルのパス>` を表示する。接続中にログへの書き込みが失敗した場合（ディスクフルなど）は、セッションは続け、終了後に「ログへの書き込みに失敗したため、記録が完全ではない可能性があります。」と警告する。
- 記録の途中で失敗した場合（ConPTY を作れないなど）は、`セッションの記録に失敗しました: <理由>` で終了コード 3。
- ログの形式と整形規則は ssmc-log-design.md §6 に従う。ファイルは UTF-8（BOM なし）、改行は CRLF で、先頭に `# ssmc セッションログ` と `# 開始: <日時>  環境: <キー>  サーバー: <Name> (<InstanceId>)`、末尾に `# 終了: <日時>` を付ける。

---

## 6. 設定ファイル

### 6.1 共通設定 `ssmc.shared.json`（`ssmc.ps1` と同じフォルダ）

```json
{
  "version": 1,
  "defaults": {
    "region": "ap-northeast-1",
    "credentialTtlMinutes": 60,
    "log": {
      "enabled": false,
      "directory": "%USERPROFILE%\\Documents\\ssmc-logs",
      "fileNamePattern": "{date}_{time}_{env}_{name}.log"
    }
  },
  "environments": {
    "dev":  { "displayName": "開発", "roleArn": "arn:aws:iam::111111111111:role/Operator" },
    "stg":  { "displayName": "検証", "roleArn": "arn:aws:iam::222222222222:role/Operator" },
    "prod": { "displayName": "本番", "roleArn": "arn:aws:iam::333333333333:role/Operator" }
  },
  "presets": {}
}
```

| 項目 | 必須 | 説明 |
|---|---|---|
| `version` | ○ | スキーマのバージョン。現在は `1` |
| `defaults.region` | ○ | 既定のリージョン |
| `defaults.credentialTtlMinutes` | ○ | 一時クレデンシャルの有効時間（分）。15 以上 |
| `defaults.log` | − | セッションログの設定（`enabled` / `directory` / `fileNamePattern`。§6.5）。省略した項目は既定値 |
| `environments.<key>.displayName` | ○ | メニューに表示する名前 |
| `environments.<key>.roleArn` | ○ | スイッチ先ロールの ARN |
| `environments.<key>.region` | − | その環境のリージョン（省略時は `defaults.region`） |
| `presets` | − | チームで共有するプリセット（形式は §6.3） |

同じフォルダに `ssmc.shared.test.json` があれば、`ssmc.shared.json` の代わりにそちらを読み、起動時にその旨を表示する。実機確認用で、`test-env/test-env.sh up` が生成する（`.gitignore` 済み）。

### 6.2 個人設定 `%APPDATA%\ssmc\ssmc.user.json`

```json
{
  "credentialTtlMinutes": 30,
  "log": {
    "enabled": true,
    "directory": "D:\\work\\ssmc-logs"
  },
  "presets": {
    "prod-web01": { "env": "prod", "target": { "name": "web01" } },
    "prod-db": {
      "env": "prod",
      "target": { "name": "bastion01" },
      "type": "portForward",
      "remoteHost": "mydb.xxxx.ap-northeast-1.rds.amazonaws.com",
      "remotePort": 5432,
      "localPort": 15432
    }
  }
}
```

| 項目 | 必須 | 説明 |
|---|---|---|
| `credentialTtlMinutes` | − | 共通設定の値を上書きする |
| `log` | − | セッションログの設定。共通設定の `defaults.log` と同じ形で、書いた項目だけを上書きする（§6.5） |
| `presets` | − | 個人のプリセット |

### 6.3 プリセットの形式

| 項目 | 必須 | 説明 |
|---|---|---|
| `env` | ○ | `environments` のキー |
| `target.name` / `target.instanceId` | ○ | どちらか一方。インスタンスの入れ替えに強い `name` を推奨 |
| `type` | − | `shell`（既定）または `portForward` |
| `remotePort` | portForward 時 ○ | 転送先のポート |
| `localPort` | portForward 時 ○ | ローカルの待ち受けポート |
| `remoteHost` | − | 指定すると、インスタンスを経由してこのホストへ転送する |

### 6.4 マージ規則

- 優先順位（後のものほど優先）: `defaults` → 環境ごとの設定 → 個人設定。
- `environments` と `presets` はキーごとにマージし、同じキーがあれば個人設定を優先する。
- `log` は項目（`enabled` / `directory` / `fileNamePattern`）ごとに決める。優先順位は、**引数 → 個人設定 → 共通設定（`defaults.log`） → 既定値**。たとえば `enabled` は共通設定、`directory` は個人設定、のように分けて書ける。引数は `-Log` / `-LogDir`（記録を有効にする。`-LogDir` は出力先も上書きする）と `-NoLog`（無効にする）。

### 6.5 ログ設定 `log`

| 項目 | 既定 | 説明 |
|---|---|---|
| `enabled` | `false` | `true` にすると、シェル接続を自動で記録する。真偽値でなければ設定エラー（終了コード 1） |
| `directory` | `%USERPROFILE%\Documents\ssmc-logs` | 出力先のフォルダ。環境変数（`%NAME%`）を展開する。展開後は絶対パス（`C:\...`、`C:/...`、`\\server\share\...`）でなければならず、相対パスは設定エラー（終了コード 1）。フォルダがなければ作る。空の文字列は設定エラー |
| `fileNamePattern` | `{date}_{time}_{env}_{name}.log` | ファイル名のパターン。空の文字列は設定エラー |

ファイル名のパターンで使える変数:

| 変数 | 内容 | 例 |
|---|---|---|
| `{date}` | 接続開始日。`yyyyMMdd` | `20261127` |
| `{time}` | 接続開始時刻。`HHmmss` | `143000` |
| `{env}` | 環境キー | `prod` |
| `{name}` | サーバーの Name タグ（なければインスタンス ID） | `web01` |
| `{id}` | インスタンス ID | `i-0def...` |

- 拡張子もパターンに含めて書く（`.log` は自動では付かない）。
- 変数の値に含まれる、ファイル名に使えない文字（`\ / : * ? " < > |` と制御文字）は `_` に置き換える。
- 上の 5 つ以外の `{...}` と、パス区切り（`\` `/`）を含むパターンは設定エラー（終了コード 1。サブフォルダは作らない）。変数を除いた固定の部分に、ファイル名に使えない文字（`: * ? " < > |` と制御文字）があるパターンも設定エラー。
- **既存のファイルには追記も上書きもしない。** 同名のファイルがあれば、拡張子の前に連番を付けた新しいファイルを作る（`name.log` → `name_2.log` → `name_3.log` …）。ファイルは「存在しなければ作る」排他的な方法（`FileMode.CreateNew`）で開く。連番が 1000 を超えるか、ファイルを開けない場合は、終了コード 3。Windows の予約名（`CON` など）もファイル名にはできない（終了コード 3）。
- 開始時刻は、接続の直前に 1 回だけ決める。メニューのパスの表示は、その時点の時刻から計算した見込み。

---

## 7. エラー処理とログ

### 7.1 終了コード

| コード | 意味 |
|---|---|
| 0 | 正常終了（利用者が Esc で終了した場合を含む） |
| 1 | 事前チェックまたは設定のエラー（ログ設定の誤り、`-NoLog` と `-Log` / `-LogDir` の同時指定、ログの記録を使えない環境を含む） |
| 2 | 認証の失敗 |
| 3 | 接続の失敗（対象なし、ポート使用中、start-session の失敗、ログファイルを開けない・記録の実行に失敗） |

### 7.2 aws コマンドの実行ラッパー（`Invoke-Aws`）

- すべての aws コマンドはこのラッパーを通して呼び出す。
- `$LASTEXITCODE` と stderr を回収し、stderr の内容から次のように分類して、利用者向けのメッセージに置き換える。
  - ログイン切れ／プロファイルなし
  - MFA コードの誤り
  - AccessDenied
  - その他（元のメッセージをそのまま表示する）
- `start-session` は対話的に実行するため、出力を取り込まずに直接実行し、終了コードだけを確認する。
- ログ記録が ON のときは、同じコマンドを ConPTY の中で実行する（§5.7）。

#### ログ記録まわりのエラー

| 状況 | 動作 |
|---|---|
| `-NoLog` と `-Log` / `-LogDir` を同時に指定 | 設定エラー。終了コード 1 |
| `log` の設定の誤り（型、空の文字列、相対パス、未知の変数、パス区切りやファイル名に使えない文字の入ったパターン） | 設定エラー。終了コード 1（MFA の入力より前） |
| 記録が ON で、`Add-Type` が使えない／コンパイルに失敗／ConPTY が使えない（Windows 10 1809 より前） | 理由を表示して終了コード 1。`-NoLog` で記録なしなら接続できる旨を案内する。黙って記録なしにはしない（MFA の入力より前） |
| 記録が ON で、標準入力または標準出力がリダイレクトされている | 記録には対話的なコンソールが必要である旨を表示し、終了コード 1 |
| メニューで F2 を押して ON にしたが、記録を使えない | 理由を表示して OFF のまま、メニューを続ける |
| 番号入力方式の確認で Y と答えたが、記録を使えない | 警告を表示して、記録なしで接続する |
| 出力先フォルダの作成・ログファイルを開くのに失敗（連番の上限を含む） | 理由を表示し、接続せずに終了コード 3 |
| 接続中にログへの書き込みが失敗（ディスクフルなど） | セッションは続け、終了後に警告を表示する |

### 7.3 秘密情報とログ

- MFA コードとクレデンシャルは、ssmc 自身は画面にもファイルにも書き出さない。
- `-Verbose` 指定時だけ、実行した aws コマンドを表示する。MFA コード（`--token-code`）も伏せない。ログ記録の設定（有効かどうか、出力先、ファイル名のパターン）も、`-Verbose` のときに表示する。
- **セッションログ（§5.7、§6.5）**: ログ記録を有効にした接続では、SSM セッションの中で画面に出た内容（色などの制御文字を除いたテキスト）を、利用者が指定したフォルダのファイルへ記録する。
  - 記録されるのは画面に出た内容である。`cat` で表示した設定ファイルの中身など、秘密情報が画面に出れば、ログにも残る。パスワードの入力のように画面にエコーされない入力は、記録されない。
  - 記録の対象は SSM セッションの中だけである。`aws login` と MFA コードの入力は記録しない。クレデンシャルは環境変数で plugin に渡すだけで画面には出ないため、ログにも入らない。
  - 出力先フォルダのアクセス権は、利用者が管理する（ssmc は変更しない）。ログの削除・ローテーションも行わない。
  - 既定では記録しない（`enabled` は `false`）。SSM 側のログ（作業の監査）は、ssmc のログ記録の有無にかかわらず従来どおり残るため、ssmc のログは監査の代わりにはならない（手順書づくりのための手元の記録である）。

---

## 8. テスト

### 8.1 自動テスト（Pester 5）

`Invoke-Aws` を `Mock -ModuleName SsmcCore` で差し替え、AWS に接続せずに次をテストする。テストファイルは `tests/SsmcCore.Tests.ps1`、`tests/SsmcMenu.Tests.ps1`、`tests/SsmcRecorder.Tests.ps1`、`tests/Encoding.Tests.ps1` とする。

| 対象（region / ファイル） | 主な観点 |
|---|---|
| Config | マージの優先順位、必須項目がない場合のエラー、プリセットの解決 |
| CredCache | 保存して読み出せること、期限切れ・残り 5 分未満・RoleArn 不一致のときに再利用しないこと |
| Auth | MFA シリアルの組み立て、assume-role の引数、MFA 誤りでの再入力、AccessDenied での終了 |
| AwsCli | stderr の分類 |
| Inventory | 2 つの API 結果の結合、並び順、1 件だけの場合の配列化、SSM API が AccessDenied のときも続行すること |
| Menu | キー入力に対する状態遷移（移動、ページ送り、絞り込み、スクロール）。ログの切り替え（F2 と絞り込みの文字入力との区別、OFF から ON のときの確認、番号入力方式の「ログを記録しますか？」） |
| Session | 種別ごとの引数の組み立て、ポート使用中の判定 |
| Log（設定と引数） | `log` の検証とマージ（共通設定 → 個人設定 → 引数の項目ごとの優先、型の誤り）。`-Log` / `-LogDir` / `-NoLog` から記録の初期状態を決めること、`-NoLog` との矛盾のエラー。出力先の解決（環境変数の展開、相対パスの拒否、既定値） |
| Log（ファイル名とファイル） | ファイル名パターンの解決（各変数、使えない文字の置換、未知の変数・パス区切りの拒否）。同名ファイルがあるときの連番、既存ファイルを変更しないこと、上限超過・予約名・開けない場合のエラー（終了コード 3） |
| Session（ログ記録） | `Start-SsmcSession` が、ログ ON のときだけ見出し・末尾を書いて記録付きで実行し、OFF やポートフォワードでは従来どおり `Invoke-AwsInteractive` を呼ぶこと。書き込み失敗の警告、終了コード 3。`Initialize-SsmcRecorder` の失敗（`Add-Type`、ConPTY、リダイレクト）が終了コード 1 になること。`Import-SsmcRecorderType` の二重読み込みの防止。`Invoke-SsmcRecordedSession` が記録用のラッパーへ渡す引数 |
| Recorder（`LogSanitizer`） | 整形の規則（色・OSC の除去、Backspace・`\r`・消去・挿入・削除の反映、全角、全画面アプリの出力を省略しないこと、行末の空白、`ESC[nC` の空白埋め、位置指定による改行、画面消去での書きかけの行の確定）。入力の区切り位置によらず同じ結果になること、サロゲートペア・シーケンスの途中での分割。不正・極端な入力（終わらないシーケンス、巨大な桁、`MaxLine` を超える行）で止まらないこと |
| Recorder（`SessionRecorder`） | `IsSupported` が例外を投げないこと。ConPTY が使える環境では、出力の整形とログへの書き込み、日本語、終了コード、ログへの書き込み失敗でもセッションが続くこと（実機のスモークテスト） |
| Encoding | `.ps1` / `.psm1` / `.cs` の BOM と、LF 単独の行がないこと |

### 8.2 手動確認チェックリスト（実 AWS 環境）

- [ ] `ssmc` プロファイルがない状態で起動すると `aws login` が実行され、プロファイルが作られてそのまま続行できる
- [ ] ログインが切れた状態で起動すると `aws login` が実行され、そのまま続行できる
- [ ] MFA を誤入力すると再入力でき、3 回誤ると終了する
- [ ] 2 回目の接続でキャッシュが使われ、MFA の入力を求められない
- [ ] TTL を過ぎると、再び MFA の入力を求められる
- [ ] 接続先の OS 上で Run As のユーザーとしてログインしている
- [ ] 矢印キー選択と絞り込みが Windows Terminal と conhost の両方で動く
- [ ] PowerShell ISE では番号入力方式に切り替わる
- [ ] Session Manager Plugin がない環境では、案内を表示して終了する
- [ ] プリセットのショートカットをダブルクリックして接続できる
- [ ] `ssmc --help` / `ssmc -?` / `ssmc.bat --help` でヘルプが表示される（設定ファイルがない状態でも表示される）
- [ ] ポートフォワード（インスタンス自身／別ホスト経由）で、別のアプリから接続できる
- [ ] ローカルポートが使用中だと、案内を表示して終了する
- [ ] PowerShell 5.1 と 7 の両方で上記が動く
- [ ] 終了後、呼び出し元の PowerShell に AWS の環境変数が残っていない

セッションログ記録（ssmc-log-design.md §8.2）:

- [ ] 記録 ON で接続し、通常のコマンド実行がログに残る
- [ ] 端末サイズが正しい（`stty size`、ウィンドウを広げて再確認）
- [ ] vim や less が崩れずに使え、ログにも出力が記録される（読みにくくてよい）
- [ ] 同名のファイルがあるとき、連番の新しいファイルができ、既存のファイルは変わらない
- [ ] 日本語の入力と表示、Ctrl+C、Ctrl+D、`exit` での終了
- [ ] 記録 OFF の接続が今までどおり動く
- [ ] 長い出力（`journalctl` など）で記録が抜けない
- [ ] F2 の切り替え、番号入力方式（PowerShell ISE）、`-NoLog`
- [ ] Windows Terminal と、従来のコンソールホストの両方
- [ ] `Add-Type` が使えない環境（制限された言語モードなど）で、記録が ON だと理由を表示して終了コード 1 になり、`-NoLog` なら接続できる
- [ ] ポートフォワードで `-Log` を指定すると、記録の対象外である旨が表示され、トンネルは今までどおり動く
