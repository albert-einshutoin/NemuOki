# NemuOki の v1 契約

[概要](../README.md) · [JSON Schema](../contracts/v1/schema.json) · [適合例](../contracts/v1/cases.json)

状態とイベント1件から次の状態を計算します。時刻の供給、起床、排他制御、保存はホストが担います。

| 操作 | 入力と結果 | 失敗・状態の扱い |
| --- | --- | --- |
| `loop/step/v1` | 保存状態とイベント1件から次状態と要求を算出。時刻も入力 | 処理済みイベントは再消費しない。取消後も未照合の操作を保持。ホストが旧版を照合して、状態・消費済みID・予算・送信待ち要求を一括保存 |

## 1件の遷移

入力は `input.snapshot`（state・remainingSteps・任意の wakeAt と operationRef）、`input.event`（id・kind・consumed・種別に応じた operationRef）、`input.now`。状態は waiting、ready、awaiting_result、reconciling、paused、done の6種。残り手数は0〜100000。出力は `output.state` に次の保存状態一式、同じ階層に request・reason・発行時の requestId を返す。[実例](../examples/request.jsonl) と [適合例](../contracts/v1/cases.json) を参照。

次の順で評価する。待機中でも、保存後に開始された操作をホストが snapshot.operationRef に反映できる。

1. **形の検査**　awaiting_result と reconciling は snapshot.operationRef が必須。event.operationRef は accepted・confirmed_absent・timeout だけに必須で、ほかの種別では禁止する。重複時も形の違反は `invalid`。
2. **重複**　consumed=true なら状態を丸ごと維持し、none / duplicate。取消を再適用せず、過去に照合済みの結果を現在の操作と照合し直さない。既出IDと内容の確認はホストが行う。
3. **未消費の操作結果**　元の操作がない場合や参照が異なる場合は `stale`。timeout では参照を保持。accepted と confirmed_absent だけが一致した参照を解除する。不成立を確定する証拠がなければ、ホストは confirmed_absent を作らない。
4. **終了**　すでに done、cancel、または accepted なら done にして wakeAt を消し、none。未照合なら unresolved、受理時は accepted、参照なしの取消は cancelled、その他は terminal。取消後も同じ操作の遅着結果を反映できる。業務を再開しない。
5. **未照合**　参照が残る場合、paused は none / exhausted を維持。それ以外は期限到来前や facts でも reconcile / unresolved を要求し、次状態は reconciling。手数不足時は下記の規則に従う。
6. **通常の待機**　未照合がない paused は facts 以外で none / waiting。waiting では facts 以外で予定なしなら none / waiting、now < wakeAt なら none / early。手数0でも早着だけでは予定を消さない。
7. **再観測**　残る場合は ready と observe。理由は facts なら refreshed、それ以外は wake。now と wakeAt が等しければ到来済み。confirmed_absent も参照の解除後に上の判定を通るため、paused なら waiting、期限前なら early になり得る。observe は外部操作の実行許可を与えない。

**手数と配達ID**　observe・reconcile を要求する段階で wakeAt を消す。手数0なら paused と none / exhausted を返し、参照はその時点のまま。手数があれば `event.id + "/" + request` を配達IDとし、発行につき1手だけ減らす。最大256文字に収まらなければ `limit` で遷移を返さない。イベントIDは observe 発行時に最大248文字、reconcile 発行時に最大246文字。none は配達IDを付けず、手数を減らさない。残り1手を使った直後は ready または reconciling のまま。

**交換時の検査**　内部の ProductPort は入力形式と操作参照を検査し、不整合のある入力を交換先に渡さない。交換後は外枠と出力形式を検証し、成功応答を同じ入力から求めた1件の遷移と照合する。要求の追加・省略・種別変更は `denied`。種別が同じでも状態、手数、起床時刻、操作参照、理由、配達IDに相違があれば `invalid`。照合用の計算に副作用はなく、不一致や通信失敗をローカルの成功結果で置き換えない。

## 呼び出し

- UTF-8 JSON Lines。1行にオブジェクト1個。標準入力を閉じずに次の要求を送れる。JSON文字列内の改行はエスケープする。応答順は受領順。
- 要求の `schema` は該当ファイルの `$defs.Request.properties.schema.const`。ほかに `requestId, scopeRef, workId, revision, input` が必須。同じ業務を複数製品が扱うため、照合には操作名も含める。IDは権限を付与しない。
- 通常の応答は要求の `requestId, scopeRef, workId` と要求の版を示す `expectedRevision` を返し、`output` または `error` を含む。応答の `schema` は常に `loop/step/v1`。未対応の操作を正しく復号できた場合にもこのIDで `error.code=unsupported` を返す。`transportError` の応答は識別子を含まない。要求と異なる範囲・業務は拒否する。古い版は採用せず、ホストが再観測する。
- JSON Schema Draft 2020-12のローカル参照のみ。未知項目、重複キー、明示的なnull、末尾カンマは禁止。整数は小数点・指数なし。IDは空白を除く表示可能ASCII 1〜256文字。UTCは秒単位の `YYYY-MM-DDTHH:mm:ssZ`。
- LFを除き1メッセージ1 MiB、最大深さ16。型付き入力にもUTF-8 JSONに変換したサイズの上限を適用する。
- `error.code` は invalid（入力・応答不正）、denied（範囲・許される要求の不一致）、unsupported（未対応）、stale（古い版・操作の不一致）、limit（上限）、unavailable（一時利用不能）、cancelled（取消）、uncertain（照合要）。`error.reason` は機密を含まない理由コード。正常な取消イベントは成功応答の `output.reason` で扱う。要求を安全に復号・照合できない場合の `transportError` は invalid または limit のみ。呼び出し失敗時に別実装を自動実行しない。
- 追加フィールドも厳格な読取側と調整する。互換性を壊す変更は次の版に分離する。ホストは交換先の版、上限、動作場所を採用前に照合し、信頼したローカルの処理先に限って資料を渡す。
