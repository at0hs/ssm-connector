# SSM Connector の開発ルール

この指示はリポジトリ全体に適用する。

## モデルの使い分け

- 設計には Astra を使い、推論レベルは `medium`（mid）にする。
- 実装には Sol を使い、推論レベルは `high` にする。

## 実装と検証

- Windows PowerShell 5.1 と PowerShell 7 の両方で動作する構文と API を使う。
- `.ps1` と `.psm1` は UTF-8（BOM 付き）で保存する。
- AWS CLI の呼び出しには既存の `Invoke-Aws` または `Invoke-AwsInteractive` を使い、単体テストではこれらをモックする。
- コード変更後は Pester 5.5 以上を使い、両方の PowerShell で `tests/` を実行する。実行コマンドは [README の開発者向け手順](README.md#開発者向け) を参照する。

仕様と設計判断は [設計書](ssm-connector-design.md)、利用方法と設定例は [README](README.md) を参照する。
