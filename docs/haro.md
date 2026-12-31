# E14　同じ原因の再観測と、新しく起きた事象の区別

2026-12-31 JST。[設計](design.md)・[採否と撤回条件](roadmap.md#haro)。同じ調査依頼が別の通知で再び届いた場合、元の仕事とその未照合を見つけたい。一度解消して再発した場合は、前の結果を使って新しい調査を消してはいけない。

## 公開情報から何を採るか

| 一次資料 | 公開された範囲 | NemuOki の判断 |
| --- | --- | --- |
| [LayerX、haro の構成](https://tech.layerx.co.jp/entry/why-we-built-our-background-agent) | TypeScript と Temporal Workflow からクラウド上の実行環境を制御。ローカルの並列開発に伴う資源制約も動機 | 復帰判断と実行環境の責任を分ける。ホストが起床・確定・配送を担い、単体にサービスや起動権限を加えない |
| [LayerX、アラート巡回](https://tech.layerx.co.jp/entry/haro-alert-loop) | 調査のやり直しと重複PRを経験。未完了と直近14日間に閉じたPRを検索し、RPC・関数名や作業中のファイルを確認。改善記録と承認を要する変更を区別 | 調査前の照合、失敗の回帰例化、承認の分離を採用。検索一致を同一性の証明にしない。記録が繰り返されても権限・担当範囲を拡大しない |
| [LayerX、探索的テスト](https://tech.layerx.co.jp/entry/haro-et-agent) | 探索の報告をログやコードで検証し、同じ原因を集約。次のラウンドに未検証項目を持ち越す。設計・確認と画面操作を別のモデルに分担 | 確認済みの対応だけを照合し、未照合は持ち越す。原因の推定、知識の昇格、モデルの選択は担当外。操作受理を業務完了の根拠にしない |

記事は同じ修正のPRを作る問題が手順変更後に起きなくなったと報告している。誤抑止の件数、識別キー、同時確定や遅着の扱いは記事から確定できない。以下は合成反例と NemuOki の実測で、haro 本体・モデル・本番環境は実行していない。

## 組込側での使い方

[ResumePolicy.swift](../Sources/NemuOki/ResumePolicy.swift) 内だけで利用する内部診断。Suisui の取込対象5ファイルではこの1件だけが変わる。単体の公開 API、v1 の通信、生成型、共通 Wire、CLI は不変。

```swift
let key = ResumePolicy.Cause(scopeRef: "prod", causeID: "C", episodeID: "1")
let records = [(cause: key, workId: "w1")]
let match = try ResumePolicy.assessCause(key, bindings: records, complete: true)
```

- ホストが許可された範囲で、対象と目的を含む確認済み原因ID、発生から解消まで安定した発生回ID、仕事IDを対応付ける。同じ原因であっても解消後の再発は別の発生回。別の目的も別キーにする。時刻、通知ID、文言の類似度からこれらを推定しない。原因が未確定なら照合を保留する。
- `complete` はその確定版で対象の対応と競合を検出できる範囲が揃う場合だけ真とする。保持切れ、検索失敗、古い版や不完全な列は偽。入力に矛盾がなければ偽のときは候補が見えても `.unknown`。完全で一意なら `.existing(workId:)`、対応なしなら `.unseen`。後者でも新設前にホストが確定版を再読込みし、同時作成を一意制約等で防ぐ。いずれも実行許可を与えない。
- 同じ組の反復は許す。対象が複数の仕事に結び付く、またはその仕事が同じ範囲で別の原因や発生回に結び付くと `denied`。別範囲の同じ文字列は別の仕事。全行の識別子を検査し、不正は `invalid`。空白を除く印字可能 ASCII 1〜256バイト、最大10,000行。超過は `limit`。列の切り捨てで通さない。最大2回の線形走査で、索引を保持しない。
- 元の仕事に観測を添える場合も、別の照会、承認、取消、結果はそれぞれ別のイベント。既存一致から `consumed` を直接導出しない。同じ発火の再配達と確認できたものだけホストの消費台帳で重複にする。結果イベントは元の workId と operationRef に結び、最新の発生回に付け替えない。証拠が不足する場合は台帳と未確認事項を残す。

## 比較

[比較コードと全ラベル](../research/cause/main.swift)。同じ調査の開始判断だけを比べた。15例は既存7、新規5、保留または競合3。調査開始がすでに消費済みという設定で、各方式の一致を元の開始発火の再配達に、非一致を新規の起床に投影した。判定不能と競合の場合は呼び出しを保留。他は同じ仮想時刻で `ProductPort` の局所呼出と `Product.respond` 経由の交換の出力を全項目照合した。比較用の投影には誤った照合が消費済み扱いに直結する場合を含む。製品 v1 自身は仕事の新設も原因の推定もしない。

| 判定条件 | 余分な observe / 既存7 | 新規の誤抑止 / 5 | 保留すべき例の確定 / 3 |
| --- | ---: | ---: | ---: |
| firing　発火IDの一致だけで元の開始を見つけるホスト | 6 | 0 | 3 |
| search　記事由来の検索条件を単純化 | 3 | 3 | 3 |
| cause-only　範囲と原因だけ一致 | 0 | 1 | 3 |
| indexed　範囲・原因・発生回の確定対応 | 0 | 0 | 0 |

- search は同一範囲で、未完了なら RPC 名またはファイル、完了後14日以内なら RPC 名の一致を採用した。検索結果で同じ調査と即断するのは比較用の仮定。名前の変更、終了後15日目、取消後の未照合を見落とし、同じファイルの別原因・同名RPCの別原因・翌日の再発を取り違えた。
- indexed は完全性と正しい発生回を追加で必要とする。索引欠落と部分一致の2例を不明、同じ発生回の仕事ID競合1例を拒否した。識別子を誤って採番したケースや正本が全て失われた場合を自力で訂正できない。実際の重複PR発生率や処理能力を示す値ではない。
- 変更前の3条件45行は変更後も一致した。[回帰試験](../Tests/NemuOkiTests/ReplayTests.swift)ではさらに逆向きの競合、順序、別範囲、上限、不正ID、取消までと遅着後の両方の確定履歴を検査した。

## 3プロセスでの引継ぎ

[別プロセスの再生](../research/cause/restart.swift)では合成した確定状態をファイルで引き継ぎ、再起動ごとに同じ原因の別発生回も含めた索引を組み立てた。残2手でタイムアウト後、1手使って照会1件を記録。次のプロセスで同じ発火を別IDで再配達しても増えず、別回の起床で照会が計2件になった。取消後は残0手で done、元操作 K を保持。最後のプロセスで別操作の受理を stale で拒否し、K の遅着受理だけで参照を解消した。受理の再配達後も配達待ちの記録は同じ2件。これは配達台帳の履歴で、取消後の送信指示ではない。正常終了後の再読込みで、同時作成や破損の試験は別に扱った。

## 境界と配布の判断

[Node-API の ABI 保証範囲](https://nodejs.org/api/n-api.html#implications-of-abi-stability)は外部ライブラリ全体には及ばない。[バッファの寿命](https://nodejs.org/api/n-api.html#napi_get_buffer_info)と例外処理に加え、[Swift の C 公開型の制限](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0495-cdecl.md)がある。文字列、タプル列、関連値付き列挙と throws をそのまま C の関数に渡す想定は採らない。バイト列にすれば長さ、上限、エラー、解放元と入力検査の契約が増える。Node 用の製品利用先も C からの直接呼出要件も現時点では確認できない。Swift 組込と JSON Lines を維持し、両方とも今回は見送る。

[既存ベンチ](../bench.py)の最初の適合例を release CLI に送り、初回7.298 ms、続く10,000件の往復は中央値79.167 µs、p95 224.000 µs、p99 443.542 µs。Python のパイプ往復を含み、初回のプロセス生成と応答の正解照合は計時外。各応答は毎回照合した。同じMac上で他の作業が並行。これらは CLI の参考値で、内部の原因照合、Node-API、C ABI の費用や短縮可能量ではない。共通の境界計測は統合側の別評価。

## 再現

macOS arm64、Swift 6.4.4、Python 3.13.5。比較前は `7f6dc48e46eb4e3262b052d518bd0cfcb55ab8cd` の製品ソースで下記の before を実行した。現行の同一ツリーで下記を行うと、追加診断の呼出有無を比較できる。旧版の実測と各行、使用したコマンドは Satechi の研究 run `nemuoki-haro-20261231-663421bf175545e2/results/measurement.json` に記録。検証依存は [AGENTS.md](../AGENTS.md) に従う。

```sh
df -h /Volumes/Satechi
V=$(~/.local/bin/verify-tmp new) || exit 1
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -o pipefail -c '
  export PYENV_ROOT="$HOME/.pyenv" HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache"
  mkdir -p "$HOME" "$XDG_CACHE_HOME"
  log="$VERIFY_LOGS"
  compiler=(swiftc -O -whole-module-optimization -j 1 -swift-version 6 -module-cache-path "$TMPDIR/clang")
  "${compiler[@]}" Sources/NemuOki/*.swift research/cause/main.swift -o "$TMPDIR/before"
  "$TMPDIR/before" > "$log/before.jsonl"
  "${compiler[@]}" Sources/NemuOki/*.swift research/cause/main.swift -D WITH_CAUSE -o "$TMPDIR/after"
  "$TMPDIR/after" > "$log/after.jsonl"
  head -n 3 "$log/after.jsonl" | cmp "$log/before.jsonl" -
  "${compiler[@]}" -parse-as-library Sources/NemuOki/*.swift research/cause/restart.swift -o "$TMPDIR/restart"
  "$TMPDIR/restart" start > "$log/start.json"
  "$TMPDIR/restart" resume < "$log/start.json" > "$log/resume.json"
  "$TMPDIR/restart" late < "$log/resume.json" > "$log/late.json"
  bash scripts/ci.sh ci
  python3 -B bench.py "$VERIFY_TMP/target/swift/arm64-apple-macosx/release/nemuoki"
'
```

完全検証は XCTest 26件、Python 5件、生成型、適合37件・通信11件、障害再生36履歴252段階、READMEとZIP内容に合格。SwiftPM の native 指定に非推奨警告。既存の [E11 の照合](durable.md#再現手順)と [E12 の競合・中断](replicas.md#再現手順)も E13 と同じ合成条件で再検査した。これらは従来の台帳検査の回帰。v1 の状態遷移は変えず、追加診断の形式証明や統合試験は実施していない。
