# NemuOki の開発と設計相談

日本語で回答する。新しいチャットでも、設計や仕様の相談は [設計書の「担当と連携」](docs/design.md) から再開する。前のチャットやSuisuiのチェックアウトは不要。

- 本製品が担う操作は `loop/step/v1`。現在の挙動は [契約](docs/contract.md)、[スキーマ](contracts/v1/schema.json)、[適合例](contracts/v1/cases.json) と実装から答える。目的、分担、回答済みの前提を聞き直さない。
- 技術的に比較できる点は [設計書](docs/design.md) と [ロードマップ](docs/roadmap.md) を基に、反例・測定方法・推奨案を示す。未決の比較項目をそのまま質問一覧にしない。推奨案を合意や実装済み機能と混同しない。
- 未解決の判断が今の依頼に影響し、本人の選好や権限に依存するときだけ、具体例と選択の影響を添えて一度に一問に絞る。必要な承認は維持する。
- 設計書を更新するときは「担当と連携」に決定と理由を残し、解消した論点を外す。入出力や責任分担が変わる場合は、ホストとの互換性と影響範囲も記す。

## 単体の検証

macOS 14+、Swift 6、Python 3.10+。[README](README.md) に導入手順、[scripts/ci.sh](scripts/ci.sh) に実行手順を集約する。Suisui の作業ツリーや他製品は不要。新しい契約・配布物・外部依存を承認なしに公開しない。

| 目的 | 製品ルートでのコマンド |
| --- | --- |
| 完全検証 | `bash scripts/ci.sh ci`。生成型、CLI検査ツールの回帰、Swiftテスト、release CLI、適合・通信、障害再生、配布内容とREADME例 |
| CLI検査ツールの回帰 | `python3 -B -m unittest discover -s Tests -p 'test_*.py'`。部分応答、重複キー、1 MiB境界、子の回収、ZIPのリンク拒否 |
| PR・計画 | `bash scripts/ci.sh ci-pr` は単一ターゲットのため未知差分・削除・差分なしを含め常に全件。`bash scripts/ci.sh ci-plan` は表示のみ |
| 障害再生・境界 | `python3 -B script/products/recovery.py .build/release/nemuoki`、`python3 -B verify.py .build/release/nemuoki`。専用領域では下記のビルド先に読み替える |
| 規則変更・研究 | Swiftの判定規則変更時はLean 4.37.1で `/bin/zsh research/replay/check.zsh`。競合実測は [E9](docs/reliability.md#e9) の隔離手順 |
| 配布準備 | `bash scripts/ci.sh package`。検証後にローカルZIP作成、公開なし。版は [VERSION](VERSION) |
| CI定義 | `actionlint .github/workflows/ci.yml`。macOS専用のため act は対象外。UI・専用のセキュリティスキャナはない。境界の拒否試験は完全検証に含む |

このMacでは最初に `df -h /Volumes/Satechi` で空きを確認。1ジョブで実行する。専用領域での例を示す。

```sh
V=$(~/.local/bin/verify-tmp new) || exit 1
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -o pipefail -c '
  python3 -m venv "$TMPDIR/venv"
  . "$TMPDIR/venv/bin/activate"
  python3 -m pip install --no-cache-dir --only-binary=:all: -r requirements-dev.txt
  bash scripts/ci.sh ci 2>&1 | tee "$VERIFY_LOGS/ci.log"
'
```

専用ビルド先は `$V/target/swift`。検証の一時成果物と継続利用する研究結果を分ける。合成入力だけを使い、実運用の起床、承認、永続化、送信を単体に持ち込まない。

[CI](.github/workflows/ci.yml) の検査名は `verify`。標準の `macos-15-intel` で main への push と全PRに実行し、同一PRの古い実行を取り消す。権限は contents の読み取りだけ。公式Actionをコミットで固定し、pipダウンロードだけをキャッシュする。必須チェックの設定はリポジトリ管理側。ローカル検証から hosted CI を起動しない。Intel の成功を arm64 での実行実績に含めない。
