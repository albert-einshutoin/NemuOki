# E21　有効化と未照合操作

2027-01-02 JST。Kodyの[公開資料](https://kody.codes/docs/triggers)と[公開リポジトリ](https://github.com/kody-hq/kody/tree/c1cc65d5c6752048ea82de96eac513b3b78bea31)を読み取りで確認。Kodyのサーバー・実行環境・外部サービスには接続せず、実装や契約を移植していない。以下の比較は合成入力によるNemuOki単体の検証。

## 採否と責任

| 項目 | Kodyの資料と検査 | NemuOkiの判断 |
| --- | --- | --- |
| P0 試行・有効化・期限 | [lifecycle](https://kody.codes/docs/package-lifecycle)は既存の再利用と試行を経て継続する実装を選ぶ。[triggers](https://kody.codes/docs/triggers)は無効で公開し試した後に有効化、期限と停止理由を持つ | 期限・無効・消費台帳の不足を純粋に判断する `assessScheduledWake` を採用。試行の正当性、有効化した主体、権限と停止理由の記録はホストが確認・保存する。単発成功だけでは有効にしない |
| P0 秘密と許可操作 | [credentials](https://kody.codes/docs/credentials)は秘密を値ではなく限定されたクライアントに扱わせる。[drafts-only](https://kody.codes/docs/locked-gmail-drafts)は送信可能なトークンと下書き専用操作を区別 | 資格情報の取扱い・操作可否・承認はホストの責任。NemuOkiの判定、成功、既読を送信許可に使わない |
| P1 状態の分離と必要な仕様 | [memory](https://kody.codes/docs/memory)は記憶、知識、コード、認証情報、実行時の状態を分ける。[search-and-execute](https://kody.codes/docs/search-and-execute)は検索後に該当する仕様を読む | 実行状態・未照合を仕事に結び、業務知識や技能コードと混ぜない。検索や技能管理はホストと他製品の担当。検索結果や記憶だけで消費・承認を確定しない |
| P2 小型アプリと専用画面 | [local-execute](https://kody.codes/docs/local-execute)はローカル実行と失敗時の扱いを記載。[how-kody-works](https://kody.codes/docs/how-kody-works)と[トップ](https://kody.codes/)は複数の利用面を示す | Suisuiの外枠、ナビゲーション、承認と会話欄は固定。生成済み画面の構造変更は別版の差分と本人確認を経る。画面のデータ・構造・実行権限を分離し、NemuOkiは画面生成や操作権限を持たない。利用面の長期効率・使いやすさは未測定 |

[個人アプリ向けreliability](https://kody.codes/docs/agent-wiki-building-apps-reliability)のページ本体は取得できず、検索結果に現れた説明だけを参考にした。Kody自体の性能や失敗率は未測定。[LICENSE](https://github.com/kody-hq/kody/blob/c1cc65d5c6752048ea82de96eac513b3b78bea31/LICENSE)は独自のFSL系条件を含む。実装の転載・利用契約は行っていない。

固定版の公開テストでは、[有効化時のジョブと期限](https://github.com/kody-hq/kody/blob/c1cc65d5c6752048ea82de96eac513b3b78bea31/packages/worker/src/enablements/enablement-arms-cron-job.node.test.ts#L263)、[取得したスロットの競合と停止](https://github.com/kody-hq/kody/blob/c1cc65d5c6752048ea82de96eac513b3b78bea31/packages/worker/src/jobs/run-due-jobs-claim-fence.node.test.ts#L336)、[同一キーの実行中・完了時](https://github.com/kody-hq/kody/blob/c1cc65d5c6752048ea82de96eac513b3b78bea31/packages/worker/src/jobs/execution-safety.node.test.ts#L48)、[配信前に設定が変更された場合](https://github.com/kody-hq/kody/blob/c1cc65d5c6752048ea82de96eac513b3b78bea31/packages/worker/src/webhooks/delivery.node.test.ts#L48)を読んだ。公開テストの確認であり、Kodyを実行した比較ではない。

## 組込入口

```swift
let decision = try ResumePolicy.assessScheduledWake(
    input, enabled: false, expiresAt: "2027-01-01T12:00:01Z",
    ledgerComplete: true)
// 新規のwake/resume、未照合なしなら .disabled
```

入力とUTC期限を先に検査する。期限の等時点は期限切れ。未消費の自動wake/resumeについて消費記録の確定範囲が不完全なら `.incomplete`、未照合がなければ無効は `.disabled`、期限切れは `.expired`。この3つは状態を変更せず、元の仕事・停止理由・発火をホストが保持する。

記録が完全で未照合があれば、無効化後・期限後も既存の `.step(output)` を返し、進行可能なら元操作の結果照合を優先する。予算切れや取消後は新しい要求を出さず元の参照を維持する。重複済みは `.step` のduplicate。取消、新事実、結果などの明示イベントも既存のv1に通す。期限や自動化の停止で遅着結果を失わない。すべての返値は外部送信、実行権限や有効化の証拠ではない。

ホストは各発火に安定したキーを付けて完全な消費台帳を読み、同じキーの再配達を `event.consumed` に反映する。各キーとイベント内容の対応、別の発火の区別、版・有効化・期限の最終再検査、状態・消費・手数・配達待ちの一括確定、送信前の操作参照の保存、受け手側の重複排除を担う。`ledgerComplete: true` はホストが証明した入力であり、この関数だけで真正性・排他・exactly-onceを保証しない。判定後に権限や版が変わったら確定せず読み直す。既読後に停止し、送信の開始有無や元操作の記録を復元できない場合も不完全とし、操作参照が見えないことだけを未送信の証拠にしない。台帳が不完全なら停止し、読取可能な根拠から元の操作を照合する。

## 反例・再現・限界

[回帰試験](../Tests/NemuOkiTests/ScheduledWakeTests.swift)は、既存v1が有効化・期限・台帳の情報を持たず新規観測を返す同じ入力で、無効・期限切れ・台帳不足を区別する。既読に相当する観測後、ホストが送信前に元操作を保存し、結果を失った想定では、停止・期限切れの後も同じ参照を照合する。既存の[発火IDの復旧試験](../Tests/NemuOkiTests/ReplayTests.swift)は、別IDによる同一発火の再配達と消費台帳の欠落を扱う。どちらも外部送信はしない。

```sh
~/.local/bin/verify-tmp run "$V" swift test -c release --build-system native \
  --disable-automatic-resolution --jobs 1 --scratch-path "$V/target/swift" \
  --filter 'ScheduledWakeTests|ReplayTests.testRecoveryBindsRedeliveriesToHostOccurrences'
```

同一キーの実際の重複実行、既読と送信の間のクラッシュ、異なる端末での永続性はホストの統合試験が必要。利用候補は、版変更や停止直後にも不要な実行0、別発火の誤抑止0、未照合消失0を満たすときに再評価する。いずれか破れば自動運転を停止し、記録と元操作の照合を維持する。
