# ssmc — SSM Connector

AWS SSM Session Manager で EC2 に接続するまでの手順を半自動化する、Windows 用の PowerShell ツールです。

```
aws login のログイン確認 → MFA 入力 → セッションタグ付き AssumeRole → サーバー選択 → SSM セッション開始
```

- サーバーは一覧から矢印キーで選べます。文字を入力すると絞り込めます。
- よく使う接続先はプリセットとして登録でき、ショートカットのダブルクリックで接続できます。
- 一時的な認証情報は暗号化（DPAPI）して保存し、有効期限内は MFA の入力を省略します。
- シェル接続と、ポートフォワード（インスタンス自身、またはインスタンス経由で別ホストへ）に対応しています。
- シェル接続中に画面へ出た内容を、読めるテキストとしてファイルへ記録できます（[ログを記録する](#ログを記録する)）。

## 動作環境

| 必要なもの | 備考 |
|---|---|
| Windows PowerShell 5.1 または PowerShell 7 | どちらでも動作します |
| [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) 2.32.0 以上 | `aws login` を使うため |
| [Session Manager Plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) | |
| Windows 10 1809 以降 | ログを記録する場合だけ必要です（疑似コンソール ConPTY を使うため） |

起動時にこれらを確認し、足りないものがあればインストール先を案内して終了します。

## はじめて使うとき

1. このフォルダを任意の場所に置きます。
2. `ssmc.shared.json` に、接続する環境（ロール ARN）が設定されていることを確認します。通常は管理者が配布します（[設定ファイル](#設定ファイル)）。
3. `ssmc.bat` をダブルクリックするか、PowerShell で `.\ssmc.ps1` を実行します。
4. 初回、またはログインが切れている場合は、自動で `aws login` が実行されてブラウザが開きます。サインインすると続行します。
   ssmc は専用のプロファイル `ssmc` を使います（`~/.aws/config` に自動で作られます）。同じ名前のプロファイルをほかの用途で使っている場合は、名前を変えてください。
5. 環境を選び、MFA コードを入力し、サーバーを選ぶと接続します。

> どこからでも `ssmc` と打って起動したい場合は、このフォルダを環境変数 `PATH` に追加してください（`ssmc.bat` が呼ばれます）。

## 使い方

```
ssmc [プリセット名] [-Env <環境>] [-Target <Name|InstanceId>]
     [-LocalPort <n> -RemotePort <n> [-RemoteHost <host>]]
     [-Log] [-LogDir <フォルダ>] [-NoLog]
     [-NoCache] [-ClearCache] [-Verbose] [-Help]
```

| やりたいこと | 例 | 動作 |
|---|---|---|
| 対話的に選んで接続する | `ssmc` | 環境とサーバーをメニューで選び、シェル接続します |
| プリセットで接続する | `ssmc prod-web01` | 確認なしで接続します（キャッシュが有効なら MFA も不要） |
| 環境だけ指定する | `ssmc -Env prod` | サーバーをメニューで選びます |
| 接続先まで指定する | `ssmc -Env prod -Target web01` | 該当が 1 件なら確認なしで接続し、複数件ならメニューを出します |
| ポートフォワードする | `ssmc -Env prod -LocalPort 15432 -RemotePort 5432 -RemoteHost mydb.example.internal` | 経由するサーバー（踏み台）を選び、`localhost:15432` から転送します |
| 接続を記録する | `ssmc -Env prod -Target web01 -Log` | 画面に出た内容をログファイルへ記録します（シェル接続のみ） |
| 出力先を指定して記録する | `ssmc -LogDir D:\logs` | 指定したフォルダへ記録します（`-Log` も有効になります） |
| 今回は記録しない | `ssmc prod-web01 -NoLog` | 設定で自動記録にしていても、今回は記録しません |
| MFA から取り直す | `ssmc prod-web01 -NoCache` | キャッシュを使いません |
| キャッシュを削除する | `ssmc -ClearCache` | 保存した認証情報をすべて削除します |
| 実行する aws コマンドを表示する | `ssmc -Verbose` | |
| ヘルプを表示する | `ssmc --help` | 使い方と、定義済みの環境・プリセットの一覧を表示します |

- `-RemoteHost` を省略すると、選んだサーバー自身の `-RemotePort` へ転送します。
- `-Target` には Name タグまたはインスタンス ID を指定できます。
- 選んだサーバーの SSM の状態が `Online` 以外の場合は、接続前に確認します。

### メニューの操作

| キー | 動作 |
|---|---|
| ↑ / ↓、PageUp / PageDown | 移動 |
| 文字入力 / Backspace | 絞り込み（Name・インスタンス ID・IP の部分一致） |
| Enter | 決定 |
| Esc | 終了 |
| F2 | この接続のログ記録を ON / OFF（シェル接続のサーバー選択メニューだけ。[ログを記録する](#ログを記録する)） |

PowerShell ISE など、キー入力を直接受け取れない環境では、番号を入力して選ぶ方式に自動で切り替わります（`q` で終了）。この方式では F2 が使えないため、サーバーを選んだあとに「ログを記録しますか？」と聞かれます（[ログを記録する](#ログを記録する)）。

### ポートフォワードの終了

ウィンドウを閉じるか、Ctrl+C を押すとトンネルが切れます。

`ssmc.bat` から起動した場合は、Ctrl+C の後に「バッチ ジョブを終了しますか (Y/N)?」（Terminate batch job）と表示されます。`Y` を押して閉じてください。これは cmd の動作で、トンネルは正しく切断されています。

### ショートカットで接続する

よく使う接続先は、プリセットを登録してショートカットを作ると、ダブルクリックだけで接続できます。

1. 個人設定（または共通設定）の `presets` にプリセットを追加します（[プリセットの書き方](#プリセットの書き方)）。
2. `ssmc.bat` のショートカットを作り、プロパティの「リンク先」の末尾にプリセット名を付けます。
   ```
   "C:\tools\ssm-connector\ssmc.bat" prod-web01
   ```

正常に終了したウィンドウはそのまま閉じます。エラーで終了した場合だけ、メッセージを読めるよう `pause` します。

## ログを記録する

シェル接続中に画面へ出た内容を、読めるテキストとしてファイルへ記録できます（Tera Term のログ機能のようなもの）。サーバーの初期設定や導入作業の記録をもとに、手順書を作りたいときに使えます。記録はお好みで ON にするもので、既定では記録しません。

```
ssmc -Env prod -Target web01 -Log        # 今回の接続を記録する
ssmc -LogDir D:\logs                     # 出力先を指定して記録する
ssmc prod-web01 -NoLog                   # 設定で自動記録にしていても、今回は記録しない
```

- `-Log` または `-LogDir` を指定すると、その接続を記録します。`-LogDir` は絶対パスで指定します。
- `-NoLog` は記録しません。`-Log` / `-LogDir` と同時には指定できません（終了コード 1）。
- 接続するとき `   ログ: <ファイルのパス>` と表示され、終了すると `ログを保存しました: <ファイルのパス>` と表示されます。
- ログの先頭と末尾に、開始・終了の日時、環境、サーバーを示す行（`# ssmc セッションログ` など）が付きます。文字コードは UTF-8（BOM なし）、改行は CRLF です。
- 記録される内容は、色などの制御文字を除き、Backspace や行の書き換えを反映した「画面を見たときの文字」です。日本語もそのまま残ります。

### メニューで切り替える

サーバー選択メニューに `ログ: ON → <ファイルのパス>` または `ログ: OFF` の行が出ます。**F2** で ON / OFF を切り替えられます（最初の状態は、引数と設定で決まった値です）。ON のときは、カーソルがあるサーバーで作られるファイルのパスが表示されます。

- ログを使えない環境で F2 を押すと、理由が表示されて OFF のままになります。
- PowerShell ISE など、番号入力方式のメニューでは、サーバーを選んだあとに「ログを記録しますか？」と聞かれます（最初の状態が ON なら `[Y/n]`、OFF なら `[y/N]`）。ログを使えない環境で Y と答えると、警告を表示して、記録なしで接続します。
- `-Target` やプリセットで接続先が決まり、メニューを出さずに接続する場合は、最初の状態のとおりになります（切り替えはできません。`-Log` / `-NoLog` で指定してください）。

### 設定ファイルで指定する

共通設定の `defaults.log`、個人設定の `log` に、同じ形で書けます。書かなかった項目は既定値になります。

```json
"log": {
  "enabled": true,
  "directory": "%USERPROFILE%\\Documents\\ssmc-logs",
  "fileNamePattern": "{date}_{time}_{env}_{name}.log"
}
```

| 項目 | 既定 | 説明 |
|---|---|---|
| `enabled` | `false` | `true` にすると、シェル接続を自動で記録します |
| `directory` | `%USERPROFILE%\Documents\ssmc-logs` | 出力先のフォルダ。`%NAME%` 形式の環境変数を展開します。展開後は絶対パス（`C:\...` や `\\server\share\...`）にしてください。フォルダがなければ作ります |
| `fileNamePattern` | `{date}_{time}_{env}_{name}.log` | ファイル名のパターン。拡張子も含めて書きます |

- 既定の出力先は、ユーザープロフィール（`%USERPROFILE%`）の下の `Documents\ssmc-logs` です。OneDrive などで「ドキュメント」フォルダをリダイレクトしている場合、エクスプローラーで「ドキュメント」として表示されるフォルダとは別の場所になることがあります。実際のパスは、接続時と終了時に画面へ表示されます。
- 項目ごとに、引数 → 個人設定 → 共通設定 → 既定値の順で優先されます。たとえば、チームで `enabled` を共通設定に書き、出力先だけ個人設定で変える、ということができます。
- 設定の誤り（型が違う、相対パス、使えない変数など）は、MFA を入力する前に知らせて終了します（終了コード 1）。

ファイル名のパターンに使える変数:

| 変数 | 内容 | 例 |
|---|---|---|
| `{date}` | 接続開始日（`yyyyMMdd`） | `20261127` |
| `{time}` | 接続開始時刻（`HHmmss`） | `143000` |
| `{env}` | 環境のキー | `prod` |
| `{name}` | サーバーの Name タグ（なければインスタンス ID） | `web01` |
| `{id}` | インスタンス ID | `i-0def1234567890abc` |

- これ以外の `{...}` や、パス区切り（`\` `/`）を含むパターンは設定エラーです（サブフォルダは作りません）。変数以外の部分に、ファイル名に使えない文字（`: * ? " < > |`）を書いた場合も設定エラーです。
- 値に含まれるファイル名に使えない文字（`\ / : * ? " < > |` など）は `_` になります。
- **既存のファイルには追記も上書きもしません。** 同じ名前のファイルがあれば、`web01.log` → `web01_2.log` → `web01_3.log` … のように連番の新しいファイルを作ります（上限 1000。超えると終了コード 3）。

### 記録の対象と注意点

- 記録の対象は**シェル接続だけ**です。ポートフォワードは画面に何も出ないため記録しません（`-Log` / `-LogDir` を指定したときは、その旨が表示されます）。`aws login` と MFA の入力も記録しません。
- **画面に出た内容はすべて残ります。** `cat` で表示した設定ファイルの中身など、秘密情報が画面に出れば、ログにも残ります。パスワードの入力（`sudo` など、画面にエコーされない入力）は記録されません。MFA コードと一時的な認証情報は、ssmc が画面にもログにも出しません。
- 出力先のフォルダのアクセス権は、ご自身で管理してください（ssmc は変更しません）。ログの削除や整理も自動では行いません。
- vim、less、top などの全画面アプリの出力も、省略せずに記録します。画面の描き直しが重なって、読みにくいログになります。
- SSM 側の監査ログは、ssmc の記録の有無にかかわらず、これまでどおり残ります。ssmc のログは監査の代わりではなく、手元の作業記録です。
- 記録には Windows 10 1809 以降の ConPTY と、対話的なコンソール（標準入出力をリダイレクトしていないこと）が必要です。PowerShell ISE など、標準入出力がコンソールでない環境では記録できません。その環境で設定が `enabled: true` のときは、終了コード 1 で終了します（`-NoLog` で記録なしにできます）。番号入力方式のメニューで Y と答えた場合は、警告を表示して記録なしで接続します。

### 記録を使えない環境

ssmc は、記録に必要な C# のコード（`lib/SsmcRecorder.cs`）を、実行時に PowerShell の `Add-Type` でコンパイルして使います。PowerShell の制限された言語モードや AppLocker などで `Add-Type` が使えない環境、または ConPTY がない古い Windows では、記録が ON の接続は理由を表示して**終了コード 1** で終了します（MFA の入力より前に分かります）。黙って記録なしで接続することはありません。

記録なしで接続したいときは `-NoLog` を指定してください。設定で `enabled` を `true` にしている場合も、`-NoLog` で接続できます。

## 設定ファイル

設定は 2 つのファイルに分かれていて、起動時にマージされます。同じキーがある場合は個人設定が優先されます。

| ファイル | 置き場所 | 内容 |
|---|---|---|
| 共通設定 `ssmc.shared.json` | `ssmc.ps1` と同じフォルダ | 環境の定義、チームで共有するプリセット、ログ記録の既定。管理者が配布します |
| 個人設定 `ssmc.user.json` | `%APPDATA%\ssmc\` | 個人のプリセット、有効時間・ログ記録の設定の上書き |

### 共通設定 `ssmc.shared.json`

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
    "prod": { "displayName": "本番", "roleArn": "arn:aws:iam::333333333333:role/Operator", "region": "ap-northeast-1" }
  },
  "presets": {}
}
```

| 項目 | 必須 | 説明 |
|---|---|---|
| `version` | ○ | `1` |
| `defaults.region` | ○ | 既定のリージョン |
| `defaults.credentialTtlMinutes` | ○ | 一時的な認証情報の有効時間（分）。15 以上。ロールの最大セッション時間以下にしてください |
| `defaults.log` | − | ログ記録の設定（`enabled` / `directory` / `fileNamePattern`）。[ログを記録する](#設定ファイルで指定する) |
| `environments.<キー>.displayName` | ○ | メニューに表示する名前 |
| `environments.<キー>.roleArn` | ○ | スイッチ先のロール ARN |
| `environments.<キー>.region` | − | その環境のリージョン（省略時は `defaults.region`） |
| `presets` | − | チームで共有するプリセット |

### 個人設定 `%APPDATA%\ssmc\ssmc.user.json`

```json
{
  "credentialTtlMinutes": 30,
  "log": {
    "enabled": true,
    "directory": "D:\\work\\ssmc-logs"
  },
  "presets": {
    "prod-web01": { "env": "prod", "target": { "name": "web01" } }
  }
}
```

| 項目 | 必須 | 説明 |
|---|---|---|
| `credentialTtlMinutes` | − | 共通設定の値を上書きします |
| `log` | − | ログ記録の設定。共通設定の `defaults.log` と同じ形で、書いた項目だけ上書きします |
| `presets` | − | 個人のプリセット |

### プリセットの書き方

```json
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
```

| 項目 | 必須 | 説明 |
|---|---|---|
| `env` | ○ | `environments` のキー |
| `target.name` または `target.instanceId` | ○ | どちらか一方。インスタンスを作り直しても使える `name`（Name タグ）がお勧めです |
| `type` | − | `shell`（既定）または `portForward` |
| `remotePort` / `localPort` | portForward のとき ○ | 転送先のポートと、ローカルで待ち受けるポート |
| `remoteHost` | − | 指定すると、インスタンスを経由してこのホストへ転送します |

## 終了コード

| コード | 意味 |
|---|---|
| 0 | 正常終了（Esc やキャンセルで終了した場合を含む） |
| 1 | 事前チェックまたは設定のエラー（ログ設定の誤り、`-NoLog` と `-Log` / `-LogDir` の同時指定、ログの記録を使えない環境を含む） |
| 2 | 認証の失敗（ログイン、MFA、AssumeRole） |
| 3 | 接続の失敗（対象のサーバーがない、ローカルポートが使用中、セッションの開始に失敗、ログファイルを開けない） |

## 困ったとき

| 症状 | 対処 |
|---|---|
| MFA コードが通らない | MFA デバイス名が IAM ユーザー名と同じである必要があります（[AWS 側の準備](#aws-側の準備管理者向け)）。3 回失敗すると終了コード 2 で終了します |
| ロールへのスイッチに失敗する（AccessDenied） | ロールの信頼ポリシーで `sts:AssumeRole` と `sts:TagSession` が許可されているか、管理者に確認してください |
| `DurationSeconds` に関するエラーが出る | `credentialTtlMinutes` がロールの最大セッション時間を超えています。値を小さくしてください |
| 古い認証情報が使われる | `ssmc -NoCache` で取り直すか、`ssmc -ClearCache` で削除してください |
| サーバーの状態が「未登録」になる | そのインスタンスが SSM に登録されていません（SSM Agent、インスタンスプロファイル、ネットワークを確認） |
| 「ログの記録を準備できませんでした」と表示されて終了する（終了コード 1） | 記録用の C# コードを `Add-Type` でコンパイルできない環境（制限された言語モード、AppLocker など）です。表示の続きに理由が出ます。記録なしで接続するには `-NoLog` を付けてください |
| 「ログの記録には ConPTY が必要です（Windows 10 1809 以降）」と表示されて終了する（終了コード 1） | お使いの Windows が ConPTY に対応していません。Windows を 1809 以降に更新するか、`-NoLog` を付けて記録なしで接続してください |
| 「ログの記録には対話的なコンソールが必要です」と表示されて終了する（終了コード 1） | 標準入力または標準出力をリダイレクトしていると記録できません。通常のコンソールから実行するか、`-NoLog` を付けてください |
| 「ログの出力先を用意できません」「ログファイルを作成できません」と表示される（終了コード 3） | 出力先のフォルダの権限や、ドライブ・ネットワークの状態を確認するか、`-LogDir` で別のフォルダを指定してください。同名ファイルの連番が 1000 を超えた場合は、フォルダを整理してください |
| `-LogDir` や `directory` でエラーになる | 環境変数を展開したあとの絶対パス（`C:\...`、`\\server\share\...`）で指定してください |
| `ログ: OFF（…）` と表示されて F2 で ON にできない | 括弧の中が理由です（上の 3 つの項目と同じ原因）。記録なしで接続するなら、そのまま Enter で接続できます |
| 接続後に「ログへの書き込みに失敗したため…」と表示された | ディスクの空き容量などを確認してください。接続自体は続いていますが、ログは途中までです |
| 原因が分からない | `-Verbose` を付けて実行すると、実行した aws コマンドとログ記録の設定が表示されます |

`powershell.exe -File .\ssmc.ps1 -?` は Windows PowerShell 5.1 の仕様で何も表示されません。ヘルプは `ssmc --help`、詳細は `Get-Help .\ssmc.ps1 -Detailed` で見てください。

## AWS 側の準備（管理者向け）

ssmc は次の構成を前提にしています。

- 利用者は IAM ユーザーで、`aws login`（ブラウザでのサインイン）を使います。アクセスキーは不要です。
- IAM ユーザーには MFA が必須で、**MFA デバイス名は IAM ユーザー名と同じ**にします。ssmc は MFA の ARN を `arn:aws:iam::<アカウント>:mfa/<ユーザー名>` と組み立てます。
- 各環境のロールへ AssumeRole するときに、セッションタグ `SSMSessionRunAs=<IAM ユーザー名>` を付けます。ロールセッション名も IAM ユーザー名です。
- Session Manager の Run As を有効にし、接続先の OS には IAM ユーザー名と同じ名前のユーザーを作っておきます。

### 環境ロールの信頼ポリシー（例）

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "AWS": "arn:aws:iam::<アカウント>:user/<ユーザー名>" },
      "Action": "sts:AssumeRole",
      "Condition": { "Bool": { "aws:MultiFactorAuthPresent": "true" } }
    },
    {
      "Effect": "Allow",
      "Principal": { "AWS": "arn:aws:iam::<アカウント>:user/<ユーザー名>" },
      "Action": "sts:TagSession",
      "Condition": {
        "Bool": { "aws:MultiFactorAuthPresent": "true" },
        "StringEquals": { "aws:RequestTag/SSMSessionRunAs": "${aws:username}" },
        "ForAllValues:StringEquals": { "aws:TagKeys": ["SSMSessionRunAs"] }
      }
    }
  ]
}
```

`aws:RequestTag/SSMSessionRunAs` を `${aws:username}` に限定すると、ほかのユーザーの名前で Run As することを防げます。

### 環境ロールの権限（例）

```json
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": ["ec2:DescribeInstances", "ssm:DescribeInstanceInformation"], "Resource": "*" },
    {
      "Effect": "Allow",
      "Action": "ssm:StartSession",
      "Resource": [
        "arn:aws:ec2:<リージョン>:<アカウント>:instance/*",
        "arn:aws:ssm:<リージョン>:<アカウント>:document/SSM-SessionManagerRunShell",
        "arn:aws:ssm:<リージョン>::document/AWS-StartPortForwardingSession",
        "arn:aws:ssm:<リージョン>::document/AWS-StartPortForwardingSessionToRemoteHost"
      ]
    },
    { "Effect": "Allow", "Action": ["ssm:TerminateSession", "ssm:ResumeSession"], "Resource": "arn:aws:ssm:*:<アカウント>:session/*" }
  ]
}
```

`ssm:DescribeInstanceInformation` はなくても動きます。その場合、一覧に SSM の状態が表示されません。

### 接続先の EC2

- インスタンスプロファイルに `AmazonSSMManagedInstanceCore` を付けます。
- SSM のエンドポイントへ外向きに通信できるようにします（パブリック IP、NAT、または VPC エンドポイント）。インバウンドのポートを開ける必要はありません。
- OS に、IAM ユーザー名と同じ名前のユーザーを作ります。

## 開発者向け

```
ssm-connector/
├─ ssmc.ps1                # 入口。引数の解析、全体の流れ、終了コード
├─ ssmc.bat                # ダブルクリック／ショートカット用のラッパー
├─ ssmc.shared.json        # 共通設定（サンプル）
├─ lib/
│   ├─ SsmcCore.psm1       # aws の呼び出し、事前チェック、設定、ログ設定、キャッシュ、認証、一覧、接続、ヘルプ
│   ├─ SsmcMenu.psm1       # 矢印キーの選択 UI、番号入力方式、y/N 確認、ログの切り替え
│   └─ SsmcRecorder.cs     # セッションログ記録（ConPTY の中継とログ整形。Add-Type で読み込む C#）
├─ tests/                  # Pester のテスト
├─ test-env/               # 実機確認用の AWS 環境（CloudFormation）
├─ ssm-connector-design.md # 設計書
└─ ssmc-log-design.md      # セッションログ記録の設計書
```

- `.ps1` / `.psm1` / `.cs` は **UTF-8（BOM 付き）・CRLF** で保存してください。Windows PowerShell 5.1 での文字化けを防ぐためで、`tests/Encoding.Tests.ps1` が BOM と LF 単独の行がないことを検査します。
- 三項演算子、`??`、`?.`、`ConvertFrom-Json -AsHashtable` など、PowerShell 7 だけの機能は使わないでください。
- `lib/SsmcRecorder.cs` は **C# 5 の構文だけ**で書いてください（Windows PowerShell 5.1 の `Add-Type` が C# 5 のコンパイラを使うため）。文字列補間（`$""`）、`?.`、式形式メンバー、`nameof`、自動プロパティの初期化子、`out var`、`is` のパターン、タプルは使えません。`Add-Type -Path` で 1 セッションに 1 回だけ読み込みます。
- AWS の呼び出しはすべて `Invoke-Aws` / `Invoke-AwsInteractive` を通し、テストではこれをモックします。記録まわりのテストは、ConPTY を呼ぶ薄いラッパー（`Invoke-SsmcRecorderRun` など）をモックします。ConPTY の実機のスモークテスト（`tests/SsmcRecorder.Tests.ps1`）は、使える環境でだけ実行されます。
- ConPTY、F2 の切り替え、vim などの実機の動きは、設計書 §8.2 のチェックリストで手動確認します。

テストには Pester 5.5 以上が必要です。PowerShell 7 と 5.1 の両方で実行してください。

```powershell
pwsh -NoProfile -Command "Import-Module Pester -MinimumVersion 5.5.0; Invoke-Pester -Path tests -Output Detailed"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5.0; Invoke-Pester -Path tests -Output Detailed"
```

### 実機確認用の環境

`test-env/` の CloudFormation テンプレートで、環境ロール 3 つ（`ssmc-dev` / `ssmc-stg` / `ssmc-prod`）と、接続先の EC2 2 台（`ssmc-web01` / `ssmc-db01`）を作れます。Git Bash で実行します。

```bash
bash test-env/test-env.sh up       # EC2 を作る（初回はロールなども作る）
bash test-env/test-env.sh status   # EC2 と SSM の状態を表示する
bash test-env/test-env.sh down     # EC2 だけ削除する（ロールなどは残す）
bash test-env/test-env.sh destroy  # すべて削除する
```

`up` は、テスト用の共通設定 `ssmc.shared.test.json` も作ります。このファイルがあると、ssmc は `ssmc.shared.json` の代わりにそちらを読みます。Git には登録されません。スクリプトは AWS の操作にプロファイル `ssmc-admin` を使います。別のプロファイルを使う場合は、環境変数 `SSMC_TEST_PROFILE` で指定してください（ssmc 本体が使う `ssmc` プロファイルとは別です）。
