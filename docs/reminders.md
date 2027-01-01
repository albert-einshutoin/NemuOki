# E18　未解決の仕事と再通知

2027-01-02 JST。NemuOki 単体、macOS arm64、Swift 6.4.4、Node 24.22.1。合成入力を使った。外部の通知・承認・実行、実運用の計測は行っていない。

## 組込の入口

[ResumePolicy.swift](../Sources/NemuOki/ResumePolicy.swift) の内部関数を、業務自体の起床とは別の再通知タイマーに使う。以下は試験値。

```swift
let input = ResumePolicy.Input(
    snapshot: .init(state: "waiting", remainingSteps: 2),
    event: .init(id: "probe-1", kind: "wake", consumed: false),
    now: "2027-01-01T15:55:00Z")
let next = try ResumePolicy.assessReminder(
    input, reason: .decision, due: "2027-01-01T16:00:00Z",
    lastActivity: "2027-01-01T15:50:00Z", lastReminder: nil,
    attempts: 0, limit: 2, quietSeconds: 1800)
precondition(next == .wait(seconds: 300))
```

- この回の時刻と直近の確定活動、前回の通知予約の確定時刻を秒単位UTCで渡す。初回は待機を開始した時刻を活動とする。読んだだけ、自動応答、通知の再配達は活動に数えない。時計が活動・通知時刻より前に戻っていたら、次の間隔を算出せず `stale` で再確認する。
- `attempts` はこの待機で確定した回数。0のときだけ `lastReminder` が nil。上限 `limit` と回数は各0〜10,000、間隔は正の秒数。形の違反は `invalid`、回数の上限超過は `limit`。欠測を0に補わない。ホストが回数を復元できない場合は予約を保留する。
- 判断待ち `.decision` と承認待ち `.approval` だけが通知候補。初回は活動からの間隔とホスト指定の初回通知期限 `due` の早い方。期限なしなら間隔だけを使う。以後は直近の確定活動と前回通知の遅い方から間隔を取る。既に過ぎた初回期限で連続起床させない。間隔は回ごとに指定できる。

| 戻り値 | ホストの扱い |
| --- | --- |
| `.wait(seconds:)` | 正の秒数後に再検査する。業務本体の `wakeAt` を変更しない |
| `.remind(attempt:)` | 同じ質問を指す候補。範囲・仕事・待機発生ID・回番号を一意にし、版確認、発火消費、回数、時刻、配達待ちを一括確定。競合したら読み直す。既読でも解決扱いしない |
| `.stopped` | 外部待ち `.external`、通常の待機以外、手数なし、無効設定（上限0）・上限到達で通知予約を止める。業務と履歴を維持。再起動・新しい配達ID・単なる返信で回数を戻さない。解除後は同じ回数で再評価し、新しい待機と確認できた場合だけ別の発生IDで開始 |
| `.reevaluate` | `.invalidated` の古い判断に基づく通知を取り下げ、影響を受ける仕事をホストが再評価する。同じ失効の再配達を再起動の契機にしない |
| `.step(output)` | 消費済み、未照合あり、または wake・resume 以外は既存 v1 の結果だけを返す。二重に step しない。未照合は進行可能なら reconcile、休止や取消後も参照を保持。確定結果は通常の遷移で扱う |

成功しても通知・再送の権限は生じない。失敗した配達を別の回として発行しない。稼働セッションは `assessDelivery` で確認し、不明時は照合を維持する。照会間隔は `nextReadDelay`、同じ原因の対応と再入診断は `assessCause` と `assessReentry` を使う。既存の仕事の起床・取消・新事実・受理結果は再通知時刻まで遅らせない。

再起動後は、同じ待機発生IDの確定済み回数と最終通知時刻、最後の確定活動、業務の状態と消費記録を読み戻して再評価する。既読は別の記録であり、回数を減らしたり待機を終了したりしない。別IDの再配達もホストが同じ発火に対応付けて `consumed` を渡す。送信結果が不明なら未照合の元操作参照を渡し、`.step` の照合結果を扱う。期限変更や新事実はホストが確定版で更新してから再評価し、古い候補は配達しない。

手元の[保存と再起動の合成試験](../research/reminder/restart.py)は、使い捨てファイルから回数等を読み戻し、判定ごとに新しいプロセスを起動する。消費状態と未照合の有無は試験側から明示しており、ホストのDB取引・配達・実際の障害復旧は検証しない。[Swift回帰試験](../Tests/NemuOkiTests/ReminderTests.swift)でも保存した回数、既読と解決の分離、期限と上限を確認する。

## 比較元と採否

- Cookout [learn.md の受信箱](https://github.com/mattpocock/cookout/blob/489f2febaf3f68b7a5fc38ccff5100c1286306d7/docs/learn.md#the-inbox)と[起床処理](https://github.com/mattpocock/cookout/blob/489f2febaf3f68b7a5fc38ccff5100c1286306d7/docs/learn.md#wake-run)では、既読位置と通知、未読メンションの処理が異なる。通常の ack は同じ範囲の以前の項目にも及ぶ。業務単位の消費や結果確定には流用しない。[dueOf](https://github.com/mattpocock/cookout/blob/489f2febaf3f68b7a5fc38ccff5100c1286306d7/app/modules/storage/lib/server/nudges.ts#L97-L119) は活動とスヌーズの遅い方を基準に、[初回3日・次回7日](https://github.com/mattpocock/cookout/blob/489f2febaf3f68b7a5fc38ccff5100c1286306d7/app/modules/inbox/index.ts#L47)を使う。[試験](https://github.com/mattpocock/cookout/blob/489f2febaf3f68b7a5fc38ccff5100c1286306d7/app/modules/sdk/tests/server/nudges.test.ts#L128-L174)にある静かな期間の上限を参考にした。返信で毎回上限が戻ると、機械同士の会話が再通知を生むため、仕事の待機ごとに数える。
- [起床キュー](https://github.com/mattpocock/cookout/blob/489f2febaf3f68b7a5fc38ccff5100c1286306d7/app/modules/cli/lib/server/wake-waiting.ts#L63-L121) はメッセージIDと試行回数を管理し、[実行後に未読を再確認](https://github.com/mattpocock/cookout/blob/489f2febaf3f68b7a5fc38ccff5100c1286306d7/app/modules/cli/lib/server/wake-given.ts#L65-L89)する。[実行中のまとめと上限の試験](https://github.com/mattpocock/cookout/blob/489f2febaf3f68b7a5fc38ccff5100c1286306d7/app/modules/cli/tests/server/runner-queue.test.ts#L119-L180)に倣い、ホストが同じ発火をまとめる。記録は [キュー生成時のメモリ](https://github.com/mattpocock/cookout/blob/489f2febaf3f68b7a5fc38ccff5100c1286306d7/app/modules/cli/lib/server/wake-queue.ts#L165-L203)にも依存する。手動再配送の説明は新しい起床1回だが、[withRedelivered](https://github.com/mattpocock/cookout/blob/489f2febaf3f68b7a5fc38ccff5100c1286306d7/app/modules/cli/lib/server/wake-waiting.ts#L171-L177) は回数を消す。[再配送試験](https://github.com/mattpocock/cookout/blob/489f2febaf3f68b7a5fc38ccff5100c1286306d7/app/modules/cli/tests/server/runner-redeliver.test.ts#L64-L83)は通算3回目に届くことを確認する。未読が続く場合に追加1回だけと仮定しない。
- [判断 #101](https://github.com/mattpocock/cookout-decisions/issues/101) と [here-mentions.test.ts](https://github.com/mattpocock/cookout/blob/489f2febaf3f68b7a5fc38ccff5100c1286306d7/app/modules/sdk/tests/server/here-mentions.test.ts#L72-L141)は、人のスレッド返信から投稿時の対象を決め、自動主体の一斉呼出を抑止する。ホストが権限と版を確認した待機だけを渡す考え方を採る。購読者列挙や送信は単体に持ち込まない。
- [Skills PR #1622](https://github.com/mattpocock/skills/pull/1622) は調査時ドラフト。[判断記録](https://github.com/mattpocock/skills/blob/6e4d39b9e546c4ab7fd0f1ffb6906f97707a45af/skills/engineering/setup-matt-pocock-skills/decisions.md)の根拠・却下案・決定者・変更範囲・置換先と[レビュー要件](https://github.com/mattpocock/skills/blob/6e4d39b9e546c4ab7fd0f1ffb6906f97707a45af/skills/engineering/setup-matt-pocock-skills/REVIEW-POLICY.md)を区別する。[decision-review](https://github.com/mattpocock/skills/blob/6e4d39b9e546c4ab7fd0f1ffb6906f97707a45af/skills/in-progress/decision-review/SKILL.md#L14-L57) は前回の取得開始時刻から更新を集め、置換関係を整理して一度の回答で確認する。取得例は500件上限。全件性の根拠や業務の消費台帳にせず、部分失効では対象部分だけ再検査する。未指摘をレビュー済みと扱う手順から個別の承認を推定しない。試行の文書を確認した範囲で、スキルやボード自体は実行していない。

## 同じ入力の比較

[20件](../research/reminder/compare.py)は独立した時計の断面。待機起点は1月1日、両方式とも初回3日、次回7日。業務上の期待値を通知6件とその他14件に固定した。各件に時刻、活動、前回通知、期限、回数、状態などを用意した。Cookout には同じ記録のうち該当するスレッド情報を渡し、業務上の承認・期限・発火消費を判定する補足規則は加えていない。

| 比較 | 余分な候補 / 14 | 見逃し / 6 |
| --- | ---: | ---: |
| v1 の observe を催促と解釈する仮説 | 6 | 5 |
| Cookout の dueOf をそのまま通知候補に使用 | 8 | 1 |
| assessReminder | 0 | 0 |

変更前 `e90ef10` と変更後で [単体呼出と交換応答](../research/reminder/main.swift) を照合し、通常の要求種別は同じ20件中20件で一致。observe は観測の要求であり、実際に通知した件数ではない。Cookout は短い期限を知らず、同秒の活動、自動返信、通知無効、証拠待ち、失効、再配達、未照合、休止の8件でも候補になった。業務向け条件を追加する必要性を示す比較で、スレッド通知自体の誤りや製品全体の優劣を示さない。

[固定版の関数試験](../research/reminder/cookout.py)はSHA-256照合後の指定行をNodeで実行した。配列操作とUTC日加算は試験側で提供し、活動は導入後、スヌーズなし、利用可能な受取人とした。単一メッセージ32個の入力は1個に集約。未読のまま2回で停止し、明示的な再配送によるカウント破棄後はさらに2回、空のキューからの別試行でも2回になった。これは関数を組み合わせた再現で、実プロセス再起動、ネットワーク、DB、同時配信を試していない。

[NemuOkiの回帰試験](../Tests/NemuOkiTests/ReminderTests.swift)では同じ確定状態に各回32個の異なるイベントIDを与え、候補の回番号が各回1種類に揃った。確定後の再配達は duplicate、2回で上限に達し、1年後の検査でも自動復活しない。新しい待機なら再開する。永続化や排他がなければ候補を重複配達できる。ホストでの検証が必要。

<a id="metrics"></a>
## P2　合成したホスト記録での集計検査

同名の判断候補9件を照合。再質問率は有効な回答がある3件中で再度質問した割合、再利用率は候補9件中で採用した割合、誤適用率は採用後に正誤が判明したものを分母とした。ホスト側を模擬した比較であり、NemuOki 自身は回答を検索・採用しない。

| ホスト仮説 | 再質問 | 再利用 | 誤適用 | 残る問題 |
| --- | ---: | ---: | ---: | --- |
| 毎回聞く | 3/3 | 0/9 | 算出不可 | 採用例なし |
| 同名なら使う | 0/3 | 9/9 | 5/8 | 有効期限欠測1件は正誤不明 |
| 範囲・版・期限・確認状態と要承認を照合 | 0/3 | 3/9 | 0/3 | 残り6件は保留。自動解決に数えない |

通知候補6件に事前設定した合成の介入開始・終了時刻を結合した。実働時間を求められたのは4件（20、35、55、80秒）、中央値45秒。2件は時刻欠測。本人の所要時間や短縮効果は未測定。再通知を同じ質問の新規発行に数えない。運用では再提示の件数も別に追い、実際の人の負担を確認する。

## 再現

[専用領域](../AGENTS.md)を作り、製品ルートで実行。通常はオフライン。Cookout の固定版と照合する場合は最後の `compare.py` に `--cookout` を付ける。追加で curl と Node 24 が必要。ソースの取得以外に通信せず、合成入力を外部に送らない。

```sh
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -c '
  swiftc -j 1 -swift-version 6 -module-cache-path "$TMPDIR/clang" \
    Sources/NemuOki/*.swift research/reminder/main.swift -o "$TMPDIR/probes"
  python3 -B research/reminder/compare.py
  python3 -B research/reminder/restart.py
'
```

集計記録は `nemuoki-reminder-8e67330cb54240f2/results/measurement.json`。既存の Lean 証明は v1 の遷移を対象とし、再通知の補助判定は有限試験で検証した。
