# NemuOki

Advance one resumable task by one event. Keep unresolved operations visible across cancellation and budget exhaustion.

**Loop** · [開発版の番号](VERSION) · Swift 6 · macOS 14+ · [MIT](LICENSE)

NemuOki は、確認待ちの仕事をいつ再観測し、どの操作の結果を照合すべきかを端末内で判断します。
`loop/step/v1` は保存状態・イベント1件・現在時刻から次状態と要求を返します。結果不明の操作を再実行しません。

[契約](docs/contract.md) · [設計書](docs/design.md) · [ロードマップ](docs/roadmap.md) · [参考資料](docs/references.md) · [障害再生とXState比較](docs/reliability.md#e9)

## 責任範囲

| Loop · `loop/step/v1` | 分担 |
| --- | --- |
| やること | 保存状態とイベント1件から次の状態と再観測・照合の要否を返します。確定履歴があれば、同じ工程への再入時に進捗と停滞を区別します。 |
| やらないこと | 常駐タイマー、通知の送信、業務手順の選択、永続化や自動再送は担いません。 |

取消後も結果不明の操作参照を残します。いつ起動して宛先に問い合わせるかはホストが管理します。

[入出力契約](docs/contract.md) · [設計と連携](docs/design.md) · [開発計画](docs/roadmap.md)

## Run the example

ソースから使う場合は Swift 6 のツールチェーンがある macOS で、このパッケージのルートから実行します。Suisui、サーバー、APIキーは不要です。

```sh
swift build -c release --build-system native --disable-automatic-resolution --jobs 1
.build/release/nemuoki < examples/request.jsonl
```

CLI は UTF-8 の JSON Lines を1行ずつ読み、入力順に1行ずつ応答します。
[入力例](examples/request.jsonl) は [37件の適合例](contracts/v1/cases.json) の先頭です。
06:00 UTC の起床予定に対して06:05に復帰したので、残り3手のうち1手を使って再観測を求めます。

```json
{"schema":"loop/step/v1","requestId":"resume","scopeRef":"scope","workId":"work","revision":"v1","input":{"snapshot":{"state":"waiting","remainingSteps":3,"wakeAt":"2026-12-23T06:00:00Z"},"event":{"id":"e1","kind":"resume","consumed":false},"now":"2026-12-23T06:05:00Z"}}
```

```json
{"schema":"loop/step/v1","requestId":"resume","scopeRef":"scope","workId":"work","expectedRevision":"v1","output":{"state":{"state":"ready","remainingSteps":2},"request":"observe","reason":"wake","requestId":"e1/observe"}}
```

## 入出力と責任分担

ホストが `snapshot`（状態・残り手数・任意の起床時刻と未照合の操作参照）、`event`（ID・種別・消費済みか・結果イベントの操作参照）、`now` を渡します。成功時の `output` は次の `state`、`request`、`reason` と、要求発行時だけ付く配達用 `requestId` です。

| 要求 | 意味 | 例 |
| --- | --- | --- |
| `none` | 手数を消費せず、返された状態を確認する | 期限前、予定なしの確認待ち、重複、取消、予算切れ。未照合の参照が残る場合がある |
| `observe` | 1手で最新の事実を再観測するよう求める | 期限到来、確認結果などの新事実。送信の許可は与えない |
| `reconcile` | 1手で元の `operationRef` の結果照会を求める | 送信応答が消失。未照合なら将来の起床予定より照合を優先する |

`consumed` はホストが記録済みIDから決めます。取消・手数切れでも未解決の操作を保持します。対応する `accepted` は送信試行の受理を表し、資料の受領は別に確認します。[優先順位と失敗条件](docs/contract.md) を参照してください。

同じ起床の再配達には同じイベントIDを使い、消費済みなら `consumed=true` とします。別IDで二度渡すと次の照合に必要な手数が尽きることがあります。`done` でも `operationRef` があれば照合が残っています。結果照会でまだ見つからないだけの操作に `confirmed_absent` を渡さないでください。

単体は時計、常駐タイマー、通知、DB、権限・承認、外部照会・送信を持ちません。ホストが範囲と版を確認し、排他制御の下で状態・消費済みID・残り手数・配達待ちを一括保存します。呼出間の記憶や外部操作の一回性は単体で保証しません。

## 失敗と上限

- 応答は `output`、識別子付きの `error`、識別子なしの `transportError` のいずれか。失敗時は遷移を採用しません。別実装での自動再試行も行いません。
- 不正な入力は `invalid`、別操作への未消費の結果は `stale`、未対応の操作は `unsupported`。内部の交換経路は宛先や要求の相違を `denied`、古い版を `stale` として拒否します。
- 1行は LF を除き最大1 MiB、深さ16。時刻は UTC 秒単位、残り手数は整数0〜100000。IDは空白を除く表示可能ASCII 1〜256文字。配達IDは `event.id` に `/observe` または `/reconcile` を付けるため、発行時のイベントID上限は各248文字・246文字です。超過は `limit` になります。

## Embed in Swift

アプリの隣にこのソースを置く場合、SwiftPM の依存に `.package(path: "../NemuOki")`、利用ターゲットの依存に `.product(name: "NemuOki", package: "NemuOki")` を追加します。

```swift
import Foundation
import NemuOki

func respond(to request: Data) -> Data {
    NemuOki.Product.respond(request)
}
```

`respond` は区切りの改行を含まない [v1 形式](contracts/v1/schema.json) の1要求を受け取ります。応答の操作名、呼出ID、範囲、仕事ID、期待版を元の要求と照合してください。実行時に必要なのは Swift と Foundation だけです。

### 保存した履歴の検査

同じ起床を2回とも未消費として記録してしまうと、状態がつながっていても余分な照合要求が出ます。Swift ライブラリで、1つの仕事について確定した成功記録を順に検査できます。

```swift
import Foundation
import NemuOki

func checkHistory(_ records: [(request: Data, response: Data)]) throws {
    try NemuOki.Product.verifyReplay(records)
}
```

各組には改行を除いた v1 要求と応答を渡します。最初の消費から再配達までを含め、ホストが手数補充などで状態を編集した地点で区切ってください。1〜10,000組、要求・応答はそれぞれ1 MiB以下、全体で16 MiB以下です。

最初の不一致で `Product.ReplayFailure` を投げます。`index` は0始まりで、`reason` は再消費なら `stale`、初回消費を確認できなければ `unavailable` です。[理由と検査範囲](docs/recovery.md#audit)を確認し、元の台帳と配達待ちを照合してください。この検査は読み取り専用です。実行中の重複防止と保存はホストが担当します。

### 再起動時に台帳と突き合わせる

同じ起床が別のイベントIDで届く場合は、予定を作った時点でホストが発火ごとに確定した `occurrenceID` を使います。同じ時刻でも独立した発火には別のIDが必要です。ホストは発火IDを使って `consumed` を決め、状態・消費記録・配達待ちを同時に確定します。

```swift
import Foundation
import NemuOki

func checkRecovery(_ records: [(request: Data, response: Data, occurrenceID: String)],
                   scope: String, work: String, state: Data,
                   consumed: [String], pending: [String], delivered: [String]) throws {
    try Product.verifyRecovery(records, scopeRef: scope, workId: work, snapshot: state,
                               consumed: consumed, pending: pending, delivered: delivered)
}
```

`state` は区間末尾の v1 状態だけを含むJSONです。`consumed` はこの区間で消費した発火ID、`pending` と `delivered` は出力の配達IDを未配達と確認済みに分けた一覧です。同じ確定時点の値を渡します。IDは空白を除く表示可能ASCIIで1〜256文字、消費一覧と配達2一覧の合計はそれぞれ最大10,000件です。要求・応答の上限は上記と同じです。

区間末尾の照合失敗は `index == records.count` です。欠落は `unavailable`、余分なIDや重複は `invalid` として停止します。発火IDの由来や配達確認の真正性はホストが検査してください。[再起動の検証例](docs/durable.md)では、受け手が既に記録した配達IDを照会してから配達待ちを解消します。ライブラリ自身は保存・配達・再実行を行いません。

### 別端末から受け取った履歴の検査

同じ仕事の記録が2つあり、どちらも単独の検査を通っても、同じ起床に異なる配達IDが付いていることがあります。ホストが確定済みと確認した履歴を基準に、同じ区間の候補を検査できます。

```swift
import NemuOki

func checkHandoff(_ committed: Product.RecoveryCheckpoint,
                  _ candidate: Product.RecoveryCheckpoint,
                  scope: String, work: String) throws {
    try Product.verifyContinuation(from: committed, to: candidate,
                                   scopeRef: scope, workId: work)
}
```

`RecoveryCheckpoint` は上記の `records`、`snapshot`、`consumed`、`pending`、`delivered` を持つタプルです。各側に同じ上限を適用します。確定済みの先頭部分の差し替え・末尾の切捨て・確認済み配達の巻き戻しは `stale` で停止します。同一記録の再読込や正当な追記は通ります。手数補充などで区間が変わる場合には使えません。

ホストは、最新の版とリースを受け手でもう一度照合してください。検査が成功しても実行の許可は得られません。どちらが確定版か確認できないときは両方の記録を保持し、配達を保留します。[独立ストア・障害試験](docs/replicas.md)に具体例があります。

### 再入と再起動時の配達を調べる

Swift 単体では次の2つを任意に呼び出せます。どちらも履歴を変更せず、v1 の応答とは別に診断を返します。

```swift
import NemuOki

func inspectRestart() throws {
    let cycle = try Product.assessReentry(
        history: [("1", "review", false), ("2", "fix", false),
                  ("3", "verify", true), ("4", "review", false), ("5", "fix", false)],
        nextStep: "review", cycle: ["review", "fix"], ignoring: ["verify"], threshold: 2)
    precondition(cycle == .progressing)
    let delivery = try Product.assessDelivery(
        deliveryID: "d", acknowledged: false, sessions: [("other", "s1")])
    precondition(delivery == .unknown)
}
```

- `history` は同じ仕事の確定済み発火を古い順に一度ずつ渡します。各行は発火ID、工程、進捗の有無です。次が周期先頭で連続回数が閾値以上なら、直近の閾値分に進捗あり（`true`）があれば `.progressing`、すべて進捗なし（`false`）なら `.stalled`、残りは `.unknown`。無視工程の進捗も数えます。自然終了は `nextStep: nil`。再入しない場合や観測範囲内で閾値未満なら `.none`。介入や規則変更で区間を切ります。
- `deliveryID` は試行済みの配達の安定したIDです。ホストで範囲と操作を照合し、当該配達の受領確認と、検証済みの稼働中の組（配達ID、セッションID）だけを渡します。確認ありは `.acknowledged`、一意の一致は `.running(sessionID:)`、それ以外は `.unknown`。同じ配達に異なる稼働IDがあれば確認ありでもエラーです。
- ID・工程名は空白を除く印字可能ASCII 1〜256バイト。履歴、無視工程、稼働記録は各1万件まで。周期は空不可、無視工程との重複不可。周期長 × 正の閾値は1万以下。上限超過、不正入力、発火IDの重複はエラーです。

照会不能は不明のまま保持します。診断結果やエラーで再配送を許可したり、元の消費・取消・残り手数・結果照合を上書きしたりしないでください。[E13 の比較と制約](docs/reentry.md)も参照してください。

## Development

完全検証には Python 3.10+ と[検証依存](requirements-dev.txt)が必要です。Swift の実行時依存は追加しません。一般の開発環境では次の順で実行します。このMacでは [AGENTS.md](AGENTS.md) の専用領域を使います。

```sh
python3 -m venv .venv
. .venv/bin/activate
python3 -m pip install --only-binary=:all: -r requirements-dev.txt
bash scripts/ci.sh ci
```

生成型の差、Swiftテスト、release CLIの適合・通信、障害再生、同梱物と上のJSON例を検査します。`ci-pr` もすべて実行し、`ci-plan` は表示だけです。GitHub Actions は main への push と全PRで同じ入口を使います。現行SDKで非推奨の `--build-system native` は既存の単体検査と同じビルド方式を選ぶために使用しています。

[CLI検査ツール](script/products/cli_io.py)は改行を含む1応答の完了まで5秒、一括検査は全体で30秒を上限とします。途中でデータが届いても1行分の期限は延ばしません。LFを除く1 MiB超、途中のEOF、入れ子を含む重複キーは検証失敗です。[回帰試験](Tests/test_cli_tools.py)も完全検証に含みます。

計測は別途 `python3 bench.py .build/release/nemuoki`。先頭の適合例の応答を毎回検査し、初回と p50/p95/p99（ns）、毎秒件数、子プロセスの最大RSS（macOS、バイト）を出力します。意図した契約変更時だけ `python3 -B script/products/contracts.py --write` を実行し、生成型と適合例を一緒に確認します。

### バージョンとローカル配布の準備

[VERSION](VERSION) はパッケージ版の正本です。開発中は `MAJOR.MINOR.PATCH-dev.N`、正式版は `MAJOR.MINOR.PATCH` を使います。通信の `loop/step/v1` は別管理です。破壊的な入出力変更には新しい契約版が必要です。

同梱するのは通常ファイルだけです。実行ファイル・版・文書・例を含むすべての入力で、親ディレクトリを含めてシンボリックリンクを拒否します。配布確認では SwiftPM の `--show-bin-path` が返す実体パスを使い、ZIPから取り出した実行ファイルで例を検査します。

`bash scripts/ci.sh package` は完全検証後、現在のMac用のZIPを `.build/dist/` に新規作成して SHA-256 を表示します。同名の既存ファイルは上書きしません。展開先で `bin/nemuoki < examples/request.jsonl` を実行できます。ZIPには実行ファイル、版、ライセンス、README、契約説明、スキーマ、適合例と入力例が入ります。Swiftライブラリ、設計資料と検証スクリプトはソース側にあります。開発者向けのローカル確認用で、配布用署名・公証・公開は行いません。

### Checking changes to the transition rules

Run `swift test` for the recorded histories and rejected substitutions.
With Swift and Lean 4.37.1 on PATH, run the [model check](docs/references.md#p2)
from the repository root in a fresh verification directory.

```sh
V=$(~/.local/bin/verify-tmp new) || exit 1
~/.local/bin/verify-tmp run "$V" /bin/zsh research/replay/check.zsh
```

On systems without `verify-tmp`, set `TMPDIR` and `VERIFY_LOGS` to fresh, writable
scratch and log directories and run `/bin/zsh research/replay/check.zsh`.

The check compares the public Swift responses with the model at every step and
checks the declared axiom dependencies. Lean is only needed for this check.

[時計・再照会・中断の検証](docs/scheduling.md) に、10定理の範囲、1万組の障害再生と
期限索引の測定方法を記載しています。照会間隔の計算は組込側の内部補助で、
CLI に再試行や永続化の機能はありません。

## Origin

Extracted from the Suisui working tree on 2026-12-29 (base `1f0d6f8c`, including local changes).
This package contains one v1 operation. The design notes and roadmap describe additional goals.
