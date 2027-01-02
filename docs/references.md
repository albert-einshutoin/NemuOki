# NemuOki 参考資料（Loop）

[概要](../README.md) · [v1 契約](contract.md) · [設計](design.md) · [ロードマップ](roadmap.md) · [参考資料](references.md)

水曜15時に端末が休止していたとき、復帰後のタイマーと受信イベントが重なっても、催促を二度作らず、確認待ちを見失わずに済むか。これを「どこから再開するか」「元の操作が受理されたか」「人がまだ介入できるか」に分けて検証する。

2026-12-30 JST 調査。旧版の外部資料8件を掲載順に R01〜R08 とした。内訳は OSS 4件（リポジトリと解説を同じ項目に集約）、論文2件、ガイド2件。旧版の統合案は [S01〜S07](#s01) に対応する。採否は**着想ごと**の設計判断。v1 の正本は[スキーマ](../contracts/v1/schema.json)と[実装](../Sources/NemuOki/ResumePolicy.swift)。他製品の性能を超えたという判定はない。

[言語・遷移方式の調査](#languages) · [E5 判定と変換費](#e5) · [E6 履歴再生と MoonBit・Bend2](#e6) · [P1 Lean の証明と反例](#p1) · [E7 入出力・起動費](#e7) · [P2 復元と規則検査](#p2) · [切替・撤回条件](roadmap.md#language-gates)

[E11　長期の申請記録とSQLiteからの復帰](durable.md)に、BPI Challenge 2012 の出典・公開ミラーとハッシュ、実履歴の観測値と試験側の仮定、XState 5.19.2 との対比較、発火IDの採否、障害再生と完結あたりの費用を記録した。

[E12　独立ストアの同時再開と保存中断](replicas.md)に、Kleppmann のリース世代の照合、SQLiteのWALと同期設定、受け手ごと世代が戻る反例、SwiftとXStateの対比較、実際のプロセス終了とファイルによる電源断の模擬を記録した。

[E13　再入と配達の診断](reentry.md)に、TAKT の周期検出と同一工程の連続、Noodle の再捕捉と候補選択、指定版の文書・実装・試験の違い、30例の実行範囲を記録した。

[E14　haro の巡回と発生回の照合](haro.md)に、LayerX の設計・アラート対応・探索的テストの3記事、検索条件を使った比較規則と実装の違い、再起動・取消・遅着、Node-API と C ABI の採否を記録した。

[E15　時計・期限索引・結果照会と復旧](scheduling.md) に、AWS の再試行と分散、RFC 9110、SQLite と時刻処理、正常・中断1万組、Lean の追加3定理、コマンドと限界を記録した。

[E16　例外待ちの期限と再観測](#e16) に、担当・理由と元操作の境界、予定がない場合と古い場合の比較を記録した。

[E17　端末引継ぎで比較できる範囲](#e17) に、未照合参照と期限・手数の比較、状態が同じまま消費記録が消える反例を記録した。

[E18　Cookout と Skills PR #1622](reminders.md) に、固定版の起床回数と再配送、判断レビュー、合成20条件の比較と計測の限界を記録した。

[E19　成果物の進捗と安全な復帰](harness-evaluation.md) に指定8資料、担当範囲の採否と再現可能な反例を記録した。

[E20　工程間の手数・反復と長期復帰](ibm-harness.md) に指定資料の確認状況、採否と合成反例を記録した。

[E21　有効化と未照合操作](kody.md) にKodyの一次資料・公開試験、組込入口と比較範囲を記録した。

<a id="r01"></a>
## 復元時に何が動くか

下記は公開文書と固定タグのソースを照合した静的調査。ファイル名の後に Git blob SHA の先頭12桁を記す。Web文書は更新され得る。初回調査後、R01 は [E9 の実物比較](reliability.md#xstate)と [E10 の公開履歴による復元・状態量・再配達の比較](recovery.md)で同じ版を実行した。E10 に Google の公開データからの変換方法、Temporal の公表負荷試験と条件差、Swift の[追加検査の前後差](recovery.md#audit)を記載した。R02〜R04 のSDKやサーバーは実行していない。

| ID・一次資料 | 固定版の処理と限界 | 判断と比較方法 |
| --- | --- | --- |
| R01 [XState](https://github.com/statelyai/xstate)（MIT）・[Persistence](https://stately.ai/docs/xstate/v5/persistence) | [5.19.2 StateMachine.ts](https://github.com/statelyai/xstate/blob/xstate@5.19.2/packages/core/src/StateMachine.ts#L464-L585) `171872c4fb77`。restoreSnapshot が子を保存状態から構成し、start が active な子を起動。過去の action は再実行されず、invocation は再始動し得る。 | **限定採用**。復帰時に観測をやり直せるが、起動処理に送信を置くと受理後の再起動で重複し得る。S04・S05 で起動時に書く対照と観測だけの案を比べ、後者の再送0と最新事実の反映を要求。 |
| R02 [DBOS Python](https://github.com/dbos-inc/dbos-transact-py)（MIT）・[Durable Workflows](https://docs.dbos.dev/python/tutorials/workflow-tutorial) | [1.0.0 _core.py](https://github.com/dbos-inc/dbos-transact-py/blob/1.0.0/dbos/_core.py#L1060-L1105) `80b4337d3af2`。decorate_step 内の check_existing_result は workflow ID・function ID と step 名を使う。record_step_result は関数実行後に結果を保存。外部受理から保存までに停止できる。 | **限定採用**。記録済み結果の再利用は有用。別の起床から同じ業務操作に至る場合に備え操作IDを独立させる。S05 で再受理と未解決の消失をともに0にした上で、同じ耐久性で復元時間・保存量を比較。DBOS必須化は見送る。 |
| R03 [Temporal TypeScript SDK](https://github.com/temporalio/sdk-typescript)（MIT）・[Workflow](https://docs.temporal.io/workflow-definition)・[Activity](https://docs.temporal.io/activity-definition) | [v1.11.8 workflow.ts](https://github.com/temporalio/sdk-typescript/blob/v1.11.8/packages/workflow/src/workflow.ts#L78-L196) `3c735389942f`。sleep → timerNextHandler が startTimer、scheduleActivityNextHandler が ID・再試行方針付きコマンドを積む。履歴再生では Activity の型とIDを照合しても引数の変化を検出しない場合がある。 | **採用**するのは時計・観測の入力固定と要求列の再現。Activity の冪等性は呼出先との契約に依存。S03・S05 では同じIDで宛先だけ変え、ホストが拒否できることも測る。サーバー前提の導入は保留。 |
| R04 [LangGraph](https://github.com/langchain-ai/langgraph)（MIT）・[Persistence](https://docs.langchain.com/oss/python/langgraph/persistence) | [0.4.8 pregel/loop.py](https://github.com/langchain-ai/langgraph/blob/0.4.8/libs/langgraph/langgraph/pregel/loop.py#L607-L656) `d4c075a995d1`。skip_done_tasks 時に _match_writes が保留書き込みをタスクIDで照合し、ERROR・INTERRUPT・RESUME を除外。thread の途中結果を再利用できる。 | **限定採用**。部分進捗を保存する。判断器のチェックポイントを承認や受領の正本にする案は不採用。判断器を空にして再開し、ホストだけで承認待ち・期限・操作参照の欠落0を検査。 |

<a id="r05"></a>
## 復旧をどう評価するか

- **R05 採用**　Burckhardt ほか [Durable Functions: Semantics for Stateful Serverless](https://www.microsoft.com/en-us/research/publication/durable-functions-semantics-for-stateful-serverless/)（OOPSLA 2021）。計算と保存を分けたモデル、記録再生モデルを障害のない抽象モデルと対応させる。最終状態だけでは途中の二重送出を見逃す。E1 を起点に、正常列と障害列で確定後の状態・消費・要求順・模擬先の受理列まで比較する。論文の証明は本製品や任意の外部APIに移せない。
- **R06 保留**　Burckhardt ほか [Serverless Workflows with Durable Functions and Netherite](https://arxiv.org/abs/2103.00033)（2021、[本文 pp.7–8](https://arxiv.org/pdf/2103.00033#page=7)）。ログ位置とチェックポイントから区画を復旧し、再生量を抑える。端末では追加の書き込みと管理が重い。状態1行と対象イベントの方式が復帰1秒を超え、頻度別の保存量と復元時間の比較で改善する場合だけ再検討。分散環境の処理量を流用しない。
- **R07 採用**　Malcolm Featonby [Making retries safe with idempotent APIs](https://aws.amazon.com/builders-library/making-retries-safe-with-idempotent-APIs/)。同じ引数でも独立した依頼があり得る。初回から呼出者の意図をIDに結び、受け手がIDと変更を原子的に記録する。遅着の保持期間、同じIDでの引数不一致、意味が等しい応答を区別する。EC2の保持例は全サービス共通の期限ではない。ホストは元の操作と引数を保存し、同一内容の別依頼、再計画、遅着、保持切れを試す。引数違いの誤統合0、未確定の自動再送0。受け手の保証をローカル保存から推定しない。
- **R08 採用**　[Temporal Go Testing suite](https://docs.temporal.io/develop/go/best-practices/testing-suite) と [SDK v1.32.1 internal_workflow_testsuite.go](https://github.com/temporalio/sdk-go/blob/v1.32.1/internal/internal_workflow_testsuite.go#L886-L935) `134c7b26a2ba`。autoFireNextTimer は同時刻なら timerID で順序を決め、実行中の活動がなければ模擬時計を進める。長い待機を短時間で検査できる。E2 は同時刻の結果を先に処理。逆順と遅着も次段で比較し、OSの実際の復帰遅延は別に測る。

<a id="h01"></a>
## 理論・人物・最近の研究

| ID・根拠 | 採否、効用と限界、反証の仕方 |
| --- | --- |
| H01 Birrell・Nelson [Implementing Remote Procedure Calls](https://www.cs.cmu.edu/afs/cs/academic/class/15712-s19/www/papers/birrell84.pdf#page=12)（1984） | **限定採用**。呼出識別子は古い応答の排除にも重複検知にも効く。単調な通番だけでは再起動時の再利用や並行処理が問題になる。E1 の別操作への応答と、同じ引数・別IDの2依頼を区別する。 |
| H02 Saltzer・Reed・Clark [End-to-End Arguments in System Design](https://cyber.harvard.edu/openlaw/msdoj/endtoend.pdf#page=5)（1984） | **採用**。配送の応答だけでは受け手での業務完了が分からない。送信受理後も資料が未着の例を置き、誤完了を0にする。受領証拠がなければ未確認が残るので、その件数・最長経過時間も報告する。 |
| H03 Achlioptas・Horvitz [通知延期の意思決定モデル](https://www.microsoft.com/en-us/research/publication/principles-of-bounded-deferral-for-balancing-information-awareness-with-interruption/) と Horvitz ほか [実験](https://www.microsoft.com/en-us/research/publication/balancing-awareness-interruption-investigation-notification-deferral-policies/)（2005） | **限定採用**。延期に上限を設け、割り込みと情報の遅れを両方評価する。E2 の介入時刻の式は本製品向けの仮説。多忙度の推定や個人の効用は未検証。即時より割り込みが減っても介入機会が失われれば保留する。 |
| H04 Marc Brooker [Timeouts, retries, and backoff with jitter](https://aws.amazon.com/builders-library/timeouts-retries-and-backoff-with-jitter/) | **限定採用**。過負荷時の同期した再試行を避ける。ホストの読み取り照会だけに回数・時間上限を設け、間隔を分散する案を試す。期限を越して通知を遅らせない。集中復帰で照会の最大同時数と最長待ちが改善しなければ撤回。 |
| H05 Boao Dong [SafeRetry-Bench v1](https://arxiv.org/abs/2612.22975v1)（2026、[限界 §6](https://arxiv.org/pdf/2612.22975#page=17)） | **試験だけ採用**。30課題・6,840試行で個別記録の照会と集計だけの照会を区別。強整合・単一書き手などの制約がある。E4 の同じ総数で結果が違う対を作り、誤完了と停止を併記。モデルの成績は転用しない。 |
| H06 Maraschi・Collina [Workflow Upgrade Risk v1](https://arxiv.org/abs/2607.13617v1)（2026） | **保留**。既存履歴の復元可能性と以後の分岐リスクを分ける発想は有用。観測の薄い分岐を確率で移行許可する根拠はない。固定版どうしで旧履歴を再生し、不一致を一件でも見逃す判定器は採らない。 |

H05・H06 はプレプリント。査読状況と追試結果は未確認。継続調査では Featonby の寄稿は [Builders’ Library](https://aws.amazon.com/builders-library/) で署名と改訂を確認する（個人の定期発信は未確認）。[Maxim Fateev 本人の解説](https://se-radio.net/?p=8712) が掲げる障害を越えた実行継続は R03 の再生と外部活動に分解し、[Temporal Blog](https://temporal.io/blog) と SDK 差分を突き合わせる。[Horvitz の Publications](https://erichorvitz.com/) で通知判断の評価方法、[Brooker の技術記事](https://brooker.co.za/blog/) で再試行の失敗仮説を追う。個人の見解・広告と固定版の挙動を区別する。

<a id="c01"></a>
## 商用サービスと実障害

公開仕様と運営者報告のみ。契約プラン別の差、実運用の可用性・速度・価格は未測定。

| ID・一次資料 | 設計判断と試験への変換 |
| --- | --- |
| C01 [Temporal Cloud の上限](https://docs.temporal.io/evaluate/cloud/limits) | 長期待機と履歴再生が強み。1実行の履歴に51,200イベントまたは50 MBの上限がある。**必須化は不採用**。常駐サーバーなしで復帰できる範囲、長期の保存量と復帰時間を比較。履歴を縮めて未照合を落とす案は失格。 |
| C02 AWS Step Functions [種別](https://docs.aws.amazon.com/step-functions/latest/dg/choosing-workflow-type.html)・[Redrive](https://docs.aws.amazon.com/step-functions/latest/dg/redrive-executions.html) | Standard は通常一度の実行だが Retry 指定や失敗箇所の再開がある。対象の失敗実行は終了後14日以内などの条件付き。Express は非同期と同期で保証が異なる。**部分復旧だけ限定採用**。結果不明の Task を再始動する案は不採用。S05 で受理済み・応答消失後の送出回数を測る。 |
| C03 [Stripe API v1 の冪等性](https://docs.stripe.com/api/idempotent_requests) | 開始済みの初回結果は500応答も再利用。キーは24時間以上経過すると削除され得て、削除後は新規扱い。**保持条件を試験に採用**。同じキーなら永久に安全という推論を退け、削除前後とも不明なら再送0。 |
| F01 [AWS 北バージニア障害 2025年10月](https://aws.amazon.com/message/101925/) | 適用開始時の版確認が遅延中に古くなり、旧DNS計画が新計画を上書きした後、清掃が使用中の旧計画を削除した。**採用**。旧版を読んだまま停止、新版確定、旧版復帰の順で、条件付き確定と参照中の操作の保持を検査。事前確認だけの案を棄却。 |
| F02 [Cloudflare 2025-09-12](https://blog.cloudflare.com/deep-dive-into-cloudflares-sept-12-dashboard-and-api-outage/) | 再生成される依存オブジェクトで API 呼出が増え、サービス更新も重なった。再起動後も再認証が集中。**採用**。同じ操作を異なる発生源から再配達する E4 に加え、別操作が一斉復帰する負荷試験を行う。同一操作の集約だけでは後者を防げない。 |

<a id="s01"></a>
## 旧版の統合案と反例

Suisui の資料は固定版 `1f0d6f8c` のみを確認。現在の連携実装を推定しない。S04〜S07 は統合試験の期待値で、実アプリでの合格記録ではない。

| ID | 旧項目と採否 | 何をもって改善とするか |
| --- | --- | --- |
| S01 | [DeadlineWatcherRuntime.swift](https://github.com/albert-einshutoin/Suisui/blob/1f0d6f8ce79211064861bae2649fecd482508f12/Sources/SuisuiApp/Composition/DeadlineWatcherRuntime.swift#L70-L108) の30分周期は**比較基準に限定**。日次確認は維持。 | 一律周期で逃す介入時刻がある。E2 の切上げ模擬から、実際の起床回数・最長遅延を測る比較へ進む。 |
| S02 | [ExternalSideEffectJournal.swift の状態](https://github.com/albert-einshutoin/Suisui/blob/1f0d6f8ce79211064861bae2649fecd482508f12/Sources/SuisuiCore/Tools/ExternalSideEffectJournal.swift#L3-L9) prepared・started・unknown と、[照合操作](https://github.com/albert-einshutoin/Suisui/blob/1f0d6f8ce79211064861bae2649fecd482508f12/Sources/SuisuiCore/Tools/ExternalSideEffectJournal.swift#L77-L104) recoverStartedAsUnknown・reconcileSucceeded の区別を**採用**。 | ホストが台帳を持つ。操作参照単独で受理は証明できない。復帰後、開始済みの消失0と照合根拠なしの完了0。 |
| S03 | 旧境界案の純粋な遷移を**採用**。別引数の remainingBudget・任意の通知出力は**不採用**。 | [v1](contract.md) は snapshot 内に remainingSteps、event 内に consumed。版・引数の照合はホスト。古い結果からの配達0、呼出側を替えても同一入力の応答が一致。 |
| S04 | 14:59休止、15:02資料受領、15:10復帰。**採用**。 | 受信と期限の順を入れ替える。期限だけで催促すると誤る。再観測で受領確認後の催促0、観測不足なら未確認を維持。 |
| S05 | 模擬先で受理、応答消失直後に再起動。**採用**。 | 計画変更や起床IDの変化で新規送信しない。受理1、再送0。照会不能なら操作を保持し経過時間を測る。 |
| S06 | 会議開始後に復帰、操作は未照合。**採用**。 | 旧催促0、参照の消失0。業務終了を理由に台帳を捨てる方式を退ける。 |
| S07 | 連続する同一通知と修正回数の枯渇。**採用**。 | 消費済みの再減算0、再起動による予算増加0。停止しても未解決が一覧から消えない。v1 の手数とホストの修正回数は別に数える。 |

<a id="e1"></a>
## E1　修正前の Swift CLI と独立した計数基準（実測）

以下は当時の7例を使った記録。修正後の適合例と同じ24履歴の再生結果は[ロードマップ](roadmap.md#現在地と採否)を参照。

2026-12-30 JST、arm64 macOS、Swift 6.4.4（言語モード6）、Python 3.13.5 標準ライブラリ。製品改変なし。再現用の版は SHA-256 先頭16桁で `ResumePolicy.swift 63af950eea959cf3`、`schema.json 408ba4bf1ed9331f`、`cases.json 8e632496be3b5452`。全ソース・契約ファイルのハッシュ全文・履歴・集計は下記のローカル研究記録に収録。再現時は新規領域を使う。

- run-id `nemuoki-20261230-909c9542025340fd`、検証領域 `/Volumes/Satechi/Codex/Verify/v-909c9542025340fd`。一時領域は再利用しない。
- `/Volumes/Satechi/Codex/Research/nemuoki-20261230-909c9542025340fd/results/verification.json`、SHA-256 `e106b465edeb0fb1ba7029f4c0a69971ba70ff3e7c7aaa76e9074ba645690653`。架空データのみ。保存ファイルがなくても下記の条件から再構成できる。

リポジトリ直下で既存ソースだけをビルドする。入力の生成・比較も同じ領域の `verify-tmp run "$V" python3 -B -` で行い、CLI は `$TMPDIR/nemuoki` を使う。

```sh
V=$(~/.local/bin/verify-tmp new) || exit 1
~/.local/bin/verify-tmp run "$V" zsh -eu -c '
d="$VERIFY_TMP/tmp"
swiftc -swift-version 6 -module-cache-path "$d/cache" -module-name NemuOki -emit-module -emit-module-path "$d/NemuOki.swiftmodule" -emit-library -static Sources/NemuOki/*.swift -o "$d/libNemuOki.a"
swiftc -swift-version 6 -module-cache-path "$d/cache" -I "$d" -L "$d" -lNemuOki Sources/NemuOkiCLI/main.swift -o "$d/nemuoki"
'
```

1. [適合例](../contracts/v1/cases.json)を [ContractTests](../Tests/NemuOkiTests/ContractTests.swift) と同じ外枠で JSON Lines にし、応答をオブジェクト比較。**7/7一致**。CLI としての比較であり、全トランスポート検証は未実施。
2. `awaiting_result`、操作 op1。初期予算 0・1・2・4 × 取消なし／wake を cancel に置換／resume を cancel に置換 × 最終結果 accepted／confirmed_absent の24履歴。2026-12-23 06:00 UTC から5分刻みで timeout(op1)、同じイベントを consumed=true で再配達、wake、resume、facts、accepted(op2)、最終結果(op1)。再配達以外は新ID・未消費。版は各入力で v0〜v6 とし、stale 時は前状態を維持。実際の保存競合は含まない。
3. 独立基準は取消より前の未消費の照合機会（timeout・wake・resume・facts）を数える。予算まで reconcile、超えれば paused、取消後は done のまま参照保持。再配達は duplicate、照合中と取消後は unresolved、超過時は exhausted を予想。異なる op2 は stale。正しい最終結果で参照解除。受理時は accepted、取消後の不成立は terminal、未取消の不成立は残数0なら exhausted と予想し、余れば observe。この集合で取消なしの照合機会は4回なので、最終時の余力あり分岐は未試験。
4. **168入力**で reconcile 30、none 114、stale 24。状態・要求・残数・参照の差0。初回は理由の差で停止し、全履歴で再比較。**完全一致165/168**。取消なし・予算0/1/2の3件で paused 中の confirmed_absent は予想した exhausted に対し [実際は waiting](../Sources/NemuOki/ResumePolicy.swift#L42-L64)。先に参照を消してから paused の待機判定に入る。基準との差を保持し、理由だけで未解決を決める案を棄却。検証当時は理由の一意な対応表がなく、その後[契約説明](contract.md#1件の遷移)に明記した。

<a id="e2"></a>
## E2　通知方針の同条件比較（ホストの模擬）

前回の27件を再構成し、新たに所要時間の過小見積りと休止を交差させた。CLI の計測と独立。全方式で操作は最初の1回だけ、追加送信の経路は置かない。再送0はモデルの制約で、外部の一回性の実証ではない。休止は結果の観測と通知を遅らせる。通知済みの人の作業中断や、本人の行動が照合結果を変える効果はモデルに含めない。

**再現手順**　Python 3.13.5 の `sched.scheduler` に分単位の仮想時計を渡す。時刻0は15時、締切60は16時。乱数なし。各組を等重みで1回ずつ実行する。

- 照合結果の到着 R ∈ {7, 47, なし}、介入見積り D ∈ {10, 30, 50}、（業務別余裕 B, 実際の着手遅延 L）∈ {(0,0), (5,0), (5,5)}。前回は過小見積り E=0・休止なし。追加比較は E ∈ {0,5}、休止なし／[20,38) の直積で108件（元の27件を含む）。実所要時間 D+E。
- 予定時刻 T は表の式を0以上に丸める。休止中の結果と予定はともに復帰時刻へ移す。同時なら結果を先に処理し、未解決の場合だけ1回通知。見えている結果の時刻を C、実際の通知時刻を A とし、欠けた値は無限大とする。結果は送信受理の照合であり資料受領ではない。
- 事後評価専用の限界 H=60−D−E−L。通知済みで C≤H が「回避可能」。C>60 かつ A>H が前回の「手遅れ」。C>H かつ A>H が「介入機会喪失」。後者は締切前に遅れて解消した例も含む。H 時点の着手準備開始は間に合う扱い。本人の実害や通知の有用性そのものは測っていない。
- Python のタイマー実行結果を直接の時刻比較とも照合。各欄は **通知数 / 回避可能 / 手遅れ / 介入機会喪失**。30分周期は15時起点で業務別時刻を切り上げた単純基準。Suisui を実行した値ではない。

| 方式 | T（分） | 前回再現 27件 | 拡張 108件 |
| --- | --- | ---: | ---: |
| 通知なし | 予定なし | 0 / 0 / 9 / 17 | 0 / 0 / 36 / 76 |
| 即時 | 0 | 27 / 10 / 0 / 0 | 108 / 32 / 0 / 0 |
| 介入時間だけ逆算 | 60−D | 15 / 0 / 3 / 7 | 60 / 0 / 26 / 60 |
| 前回の業務別案 | 60−D−B | 19 / 2 / 0 / 0 | 76 / 4 / 16 / 36 |
| 一律5分 | 60−D−5 | 21 / 4 / 0 / 0 | 84 / 8 / 11 / 24 |
| 誤差5分を追加 | 60−D−B−5 | 21 / 4 / 0 / 0 | 84 / 8 / 6 / 12 |
| 30分周期 | 業務別案を次の30分境界へ切上げ（境界ならその時刻） | 15 / 0 / 7 / 13 | 60 / 0 / 34 / 72 |
| 休止予定を加味（E3） | 誤差込みの T が [20,38) なら19 | — | 84 / 8 / 0 / 0 |

前回の別試験 B=5、L=8、E=0、休止なしの9件も再現し、業務別案の手遅れは3件。108件中、締切まで照合不能が36件で、通知なし以外は全方式でこの36件への未通知0。通知しただけでは解決しない。

休止なし・E=5 の27件では誤差を加えると手遅れ6→0。休止ありでは E=0 と5の各27件で誤差込みでも3件ずつ残る。業務別案の手遅れが一律5分を上回る条件があり、前回案の一律適用を撤回する。108件に現実の発生率は反映していない。0件でも現実の遅延上限を保証しない。

<a id="e3"></a>
## E3　休止予定を使える条件（模擬）

全108件で実際に休止するかに関係なく、15:20〜15:38 の予定が最初から見えていると仮定。15:19 に前倒しする方式の手遅れ0は、開始時刻を外さない条件と粗い回復時刻に依存する。

追加4組は D=30、B=L=E=0、R ∈ {22, なし}、休止なし／[18,38)。即時・前回案・誤差込み・休止予定込みを比較。休止せず15:22に解消すると前倒しは回避可能な通知1件、誤差込みだけなら0件。15:18から休止して未解決なら前倒しも15:38まで届かず、即時だけが間に合う。休止の予告と実際の可用性を混同しない。

<a id="e4"></a>
## E4　照合の集約と証拠（模擬）

- 同じ照合回に3発生源、全6順列。各発生源は（範囲, 仕事, 操作）を (a,x,1)、(a,x,2)、(b,x,1)、(a,y,1) の順で2周送る。各順列で集合を空に戻す。入力計144、発生源もキーに含む重複排除なら72、操作ごとの集合なら24。各回4操作を保持。研究記録では E3.merging と E3.aggregate にこの比較を収録。後続の再照会まで永久に抑止する試験ではない。版違い、引数違い、並行保存、実際の配達は未検証。
- 対象操作の受理数と別操作の受理数を (1,0)、(0,1) とする。総数が正なら成功とする基準は2件中1件で誤完了。操作別の肯定証拠だけを採ると確定1、未確認1、誤完了0。記録が見えないことは不成立の証明にならない。

**証拠の範囲**　E1 はメモリ上の単発要求列、E2〜E4 は比較モデル。DB、OS、競合製品、本人の応答、実送信の実測はない。速度優位・通知の標準値・移行可否は[ロードマップの次段](roadmap.md#checks)で別に判定する。

<a id="languages"></a>
## L01〜L07　遷移の記述、証明と配布

2026-12-30 JST。公式仕様と固定版の実装を読んだ。初回の実測を [E5](#e5)、追加の履歴再生と証明を [E6](#e6)・[P1](#p1) に記録した。[採否と次回の条件](roadmap.md#language-gates) では、ホストが保持する履歴の長さと、単体が処理する1イベントの計算量を区別する。消費済みかどうかは入力済みで、いずれの判定方式も履歴を走査しない。

| ID・資料 | 確認した仕組み | 今回の適用範囲と弱点 |
| --- | --- | --- |
| L01 [Swift の switch](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/controlflow/)・[Swift 6.1 の TypeCheckSwitchStmt](https://github.com/swiftlang/swift/blob/swift-6.1-RELEASE/lib/Sema/TypeCheckSwitchStmt.cpp#L13-L65) | 網羅性を型検査できる。ソースは仕組みの参考で、測定した処理系は6.4.4 | [現行](../Sources/NemuOki/ResumePolicy.swift)は契約の文字列を検査後に分岐する。enum 化すれば追加時の漏れを検出しやすいが、文字列との対応が増える。今回は現行を維持。整数化した Swift も E5 で比較 |
| L02 [Rust の match](https://doc.rust-lang.org/reference/expressions/match-expr.html)・[配置規則](https://doc.rust-lang.org/reference/type-layout.html)・[Apple 対応](https://doc.rust-lang.org/rustc/platform-support/apple-darwin.html) | [1.96.0 の SliceIndex::get](https://github.com/rust-lang/rust/blob/ac68faa20c58cbccd01ee7208bf3b6e93a7d7f96/library/core/src/slice/index.rs#L218-L230) は範囲外を None にする。試作では行・列とも検査し、アクションを整数に変えて返す | 依存のない判定部を no_std で比較可能。macOS arm64 のサポート下限11は製品の14を含む。失敗を含む v1 全体を独立配布するには別の入出力実装と試験が必要。[E7](#e7) 後は比較用途に限定 |
| L03 [WG14 N1570 §7.20.1.1](https://www.open-std.org/jtc1/sc22/wg14/www/docs/n1570.pdf#page=308)・[Clang UBSan](https://clang.llvm.org/docs/UndefinedBehaviorSanitizer.html) | C11 草案の固定幅整数は処理系によって省略可。手元の C17 では uint64_t と int32_t を利用できた。[SQLite 3.49.1 の sqlite3GetToken](https://github.com/sqlite/sqlite/blob/version-3.49.1/src/tokenize.c#L273-L282) はバイトを表で分類してから分岐する | 分類と判定を分ける比較基準。短い関数だけでは ID 長・シフト・ABI の管理やパーサの検査を代替できない。[E7](#e7) で UBSan のトラップ設定を使用。SQLite 自体の導入なし |
| L04 [Zig 0.15.2](https://ziglang.org/documentation/0.15.2/)・[std.json.ParseOptions](https://github.com/ziglang/zig/blob/0.15.2/lib/std/json/static.zig#L19-L30) | switch の網羅性、ReleaseSafe と ReleaseFast の検査差を確認。既定では重複・未知フィールドをエラーにする | 明示 null、整数表記、1 MiB 超過後の次行復帰まで含む適合性は不明。[E7](#e7) で追加の配布要件がなく、今回は導入見送り |
| L05 [Lean の decide](https://lean-lang.org/doc/reference/latest/Tactic-Proofs/Tactic-Reference/)・[v4.19.0 の ElabTerm](https://github.com/leanprover/lean4/blob/v4.19.0/src/Lean/Elab/Tactic/ElabTerm.lean#L357-L407)・[FFI](https://lean-lang.org/doc/reference/latest/Run-Time-Code/Foreign-Function-Interface/) | 判定可能な閉じた命題を検査できる。ネイティブ評価では信頼する範囲が広がる。FFI では Lean オブジェクトの所有と参照数にも配慮が要る | 初回案を [P1](#p1) で検証し、モデルの証明を採用した。モデルと実装の対応、時刻の構文、保存の正しさは別に検証。実行系の同梱は見送り |
| L06 [Blood 公式](https://blood-lang.org/)・[anomalyco/blood 固定版](https://github.com/anomalyco/blood/blob/1147dfd94b430f32570260d816b2a4e47ca49df1/README.md#L20-L63) | ネイティブと Wasm が候補。現時点は pre-alpha、1.0 前の互換性保証がなく所有権検査に既知の不足。導入案内は Apple Silicon の macOS 15 以上。未取得の指定版を自動取得する動作もある | **運用を見送り**。製品の [macOS 14](../Package.swift) での生成物の動作可否は未確認。導入環境の下限だけで非対応とは断定できない。固定版をオフラインで再現し、以下の障害を識別できることが必要 |
| L07 [Ragel 6.10 §5.11](https://www.colm.net/files/ragel/ragel-guide-6.10.pdf#page=46) | データ表と直接コード化のほか、小さな入力集合向けの平坦な表を比較している | 6状態×未照合の有無×7イベントの84枠を試した。空きや重複する行があり、保守時に表の外の優先順も検査する必要がある。Ragel 生成器は使っていない。E5 は手書き2方式の比較 |

**Blood の配布条件を確認した別試験（2026-12-30）**　Suisui で [v0.0.26 の設定](https://github.com/anomalyco/blood/blob/v0.0.26/docs/blood-defaults.md#macos-version)を検証した。macOS arm64 静的ライブラリの全21オブジェクトで、14.0 指定時の `minos` は15.0、14.4 指定時は14.4。現行の14.0下限を満たさない。旧 OS での動作は未検証。対象は Yomikaji の判断関数で、NemuOki の性能は測っていない。呼出し直後にトラップ情報を確認したが、異常時の再開処理は未検証。 記録は Satechi の `Codex/Research/suisui-languages-20261230-zZAmpLd3/results/targets.txt`。

**Blood の運用上の反例**　[固定版の FFI ガイド](https://github.com/anomalyco/blood/blob/1147dfd94b430f32570260d816b2a4e47ca49df1/docs/guide/ffi.md#L22-L31)では `@export` は非ジェネリックで `fails` を持てない。通常のネイティブライブラリでトラップ時に0が返ると、E5 の [BAD=0](../research/step-v1/kernels.h) と衝突する。同一スレッドですぐ `blood_last_trap_code()` を確認せずに移植すると、処理系の停止原因を入力違反と誤認し得る。これは仕様からの推論で、障害を発生させた実測はない。

**Blood の探索候補**　同じ版の [Spec.try_explore / Spec.explore](https://github.com/anomalyco/blood/blob/1147dfd94b430f32570260d816b2a4e47ca49df1/pkg/verify/space.blood#L183-L223) と [判定型](https://github.com/anomalyco/blood/blob/1147dfd94b430f32570260d816b2a4e47ca49df1/pkg/verify/README.md#L20-L31) は、幅優先探索の上限打切り（Bounded）と探索完了（Proved）を区別する。[E7](#e7) で既存データから2変種を検出できたため、追加導入は見送り。完了でもモデル外の実行や保存は保証できない。調査対象は anomalyco の実装に限る。

<a id="e5"></a>
## E5　言語・分岐・表駆動と変換費（実測）

識別子 `suisui-lang-20261230-1244`。2026-12-30 JST、Apple M4 arm64、macOS 27.0（26A428）、Swift 6.4.4、Apple Clang 21.0.0、rustc 1.96.0（ac68faa20、LLVM 22.1.2）。E5 時点の PATH には Zig、Lean、Blood がなく、いずれもこの測定では未実行。合成データのみ。1プロセスで直列、同時進行の他製品の負荷を排除できていない。

**保存先**　`/Volumes/Satechi/Codex/Research/nemuoki-lang-20261230-3b79c31598db49d3/results/measurement.json`。入力・ソースの SHA-256、実行環境、集計、198バッチの生値、プロセス統計を収録。検証領域は `/Volumes/Satechi/Codex/Verify/v-3b79c31598db49d3`。再現には下の手順で新規領域を使う。

### 何を固定したか

- [測定プログラム](../research/step-v1/main.swift)は検査済みの入力から状態、イベント、消費、未照合、参照の有無と一致、起床時刻と現在の関係、ID長、残り手数を [64ビットに分類](../research/step-v1/kernels.h)する。判定結果は整数で返し、共通の Swift が元の入力と合わせて全出力か失敗に復元する。任意の整数、未検証の JSON を渡せる公開 API ではない。
- 言語比較は同じ規則を Swift、[Rust](../research/step-v1/rules.rs)、[C](../research/step-v1/branch.c) の分岐で記述し、同じ C 呼出規約・ループ・入力順で実行。方式比較は Rust の同じ関数をコンパイル時定数で分け、形・重複・別操作の検査と起床・予算・長さ判定を共用。中央だけ分岐または12×7表とする。コンパイラが生成する機械語の分岐数は固定していない。
- 照合は4方式とも[現行 evaluate](../Sources/NemuOki/ResumePolicy.swift)と成功出力全体（参照、予定、残り手数、理由、配達IDを含む）または失敗コードを比較。各8,293件、差0。入力の重なりがあり、独立な8,293履歴とは数えない。

| 入力群 | 件数 | 検査内容 |
| --- | ---: | --- |
| [適合例](../contracts/v1/cases.json) | 37 | 期待値とも一致 |
| [E1](#e1) と同じイベント列 | 24×7＝168 | 予算0・1・2・4、取消3通り、最終結果2通り。timeout の再配達、wake、resume、facts、別操作への受理、対応する確定結果。毎段 Swift の次状態を引き継ぎ、stale は直前の状態を維持。重複による状態変更、確定前の参照消失、手数の増加、observe は各0。OS の休止は模擬していない |
| 組合せ | 8,064 | 6状態×7イベント×消費2×状態参照2×イベント参照3×予定4（なし・1秒後・同時・1秒前）×残数4（0・1・2・100000）。構造検査後の invalid 4,864、stale 672、成功2,528。エラーを意図的に多く含む |
| 配達ID境界 | 24 | 元ID長1・246・247・248・249・256×未照合の有無×残数0・1。発行時に256バイトを超えた6件が limit、残数0なら発行なし |

**交換形式の範囲**　別に適合37件と履歴168件を同一の有効な封筒に入れ、[Product.respond](../Sources/NemuOki/Product.swift) と [ProductWire.respond](../Sources/NemuOki/ProductWire.swift) 内で判定部だけ Rust 表にした試作を JSON オブジェクトとして比較。205件で差0。入力検査は両方 Swift で、そこで拒否した入力は表に届かない。E1 の版番号列は再現せず共通の版 `v` を固定した。CLI の行処理、壊れた封筒、交換相手の応答検証、Rust 単独の v1 は今回の測定外。照会・通知・保存・自動再実行の経路は試作に含めていない。

### 時間と資源

単位は1件あたり ns、各バッチ平均の **中央値［最小〜最大］**。各方式1回の予熱後、先頭の方式を順にずらして9回。履歴は時系列順、組合せは種12345で一度並べ替えた。履歴／組合せの1回の処理件数は判定だけ299,880／298,368件、型付き入力23,856／16,128件。JSON 応答は履歴336件だけ。正しさは計時前に検査し、計時中は結果の集計値を消費した。

| 測定区間 | 履歴 | 組合せ |
| --- | ---: | ---: |
| 分類済み Swift 分岐 | 3.02［2.66〜3.32］ | 2.44［2.16〜2.68］ |
| 分類済み Rust 分岐 | 2.24［2.08〜2.57］ | 2.69［2.19〜3.61］ |
| 分類済み Rust 表 | 2.28［1.86〜2.46］ | 2.75［2.45〜4.16］ |
| 分類済み C 分岐 | 1.92［1.79〜2.15］ | 2.45［2.23〜2.90］ |
| Swift での入力分類のみ | 15.55［14.68〜16.80］ | 35.86［34.18〜40.58］ |
| 現行 Swift evaluate | 76.88［72.29〜99.24］ | 82.56［74.04〜93.62］ |
| 分類＋Swift 分岐＋復元 | 86.38［81.22〜115.05］ | 81.26［77.08〜98.31］ |
| 分類＋Rust 分岐＋復元 | 84.07［80.57〜94.04］ | 80.65［78.27〜89.99］ |
| 分類＋Rust 表＋復元 | 86.05［78.21〜91.34］ | 81.87［74.39〜87.16］ |
| 分類＋C 分岐＋復元 | 83.29［79.96〜88.88］ | 79.31［76.68〜88.04］ |
| JSON 応答・現行 Swift | 25,750.87［24,987.10〜27,281.37］ | 未測定 |
| JSON 応答・Swift と Rust 表 | 26,061.38［25,170.14〜26,693.33］ | 未測定 |

- 同じ回の時間比を先に求めると、Rust 表／分岐の中央値は履歴0.970（表が短い6/9）、組合せ1.120（3/9）。表中の各中央値を割った値とは異なる。履歴の JSON 応答は混成／現行1.002（4/9）。この結果から一貫した短縮は認められない。
- 型付き測定は結果集計を含む。JSON 応答は用意済み要求バイト列から応答バイト列まで。前者の現行76.88 ns は後者25,750.87 ns の約0.30%に相当する。別々のループの比なので、内部処理の構成比や変換だけの時間を引き算で推定しない。文字列長、エラー比率、分岐予測、他の負荷で変わり得る。個別要求の p95 や有意差は未測定。
- 検査と測定を含むプロセス全体で実時間0.63秒、最大 RSS 11,190,272バイト、非自発的コンテキスト切替971回。`size` の `__TEXT` は C オブジェクト328バイト（1方式）、Rust 1,112バイト（2方式）、検査込み実行ファイル114,688バイト。方式別の配布容量や RSS は比較できない。

### 再現コマンド

リポジトリ直下で上記の導入済み処理系を使う。集計は `samples.txt` の history / grid 行を方式別に集め、各行の第5列（ns）を第4列（件数）で割る。第3列が回、第6列が集計値。検査で不一致があれば終了し、時間を採用しない。

```sh
V=$(~/.local/bin/verify-tmp new) || exit 1
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -c '
set -eu
dir=research/step-v1
bin="$TMPDIR/lang"
mkdir -p "$bin"
export RUSTUP_AUTO_INSTALL=0
clang -std=c17 -O3 -Wall -Wextra -Werror -c "$dir/branch.c" -o "$bin/c.o"
rustc --edition 2021 --crate-type lib -C opt-level=3 -C codegen-units=1 -C panic=abort --emit=obj "$dir/rules.rs" -o "$bin/rust.o"
swiftc -swift-version 6 -j 1 -O -whole-module-optimization -module-cache-path "$bin/cache" -import-objc-header "$dir/kernels.h" Sources/NemuOki/*.swift "$dir/main.swift" "$bin/c.o" "$bin/rust.o" -o "$bin/compare"
ulimit -c 0
/usr/bin/time -l "$bin/compare" < contracts/v1/cases.json > "$VERIFY_LOGS/samples.txt" 2>"$VERIFY_LOGS/time.log"
size "$bin/c.o" "$bin/rust.o" "$bin/compare"
'
```

<a id="e6"></a>
## E6　復帰履歴と MoonBit・Bend2 の比較（実測）

2026-12-30 JST、`suisui-proof-20261230-1349`。単発の分類を比べた E5 から、各候補が出した状態をそのまま次の呼出へ渡す比較に進めた。[採否と次の条件](roadmap.md#language-gates) は入力変換、配布要件、障害の識別まで含む。

### 実装と一次資料

- **L08 MoonBit**　[Wasm のエクスポート設定](https://docs.moonbitlang.com/en/latest/toolchain/moon/package.html)と [FFI](https://docs.moonbitlang.com/en/latest/language/ffi.html)を確認。[step.mbt](../research/replay/step.mbt) を moonc v1.0.0-rc3+59b6157b9 の wasm 対象でコンパイル。生成物はインポートなし、公開関数は step のみ。整数2個の呼出を [E7](#e7) で JSON の試作へ拡張した。Wasm GC、実際の統合先は未試験。
- **L09 Bend2**　[bendlang/bend](https://github.com/bendlang/bend) 2.0.41、6dda2093ab08。共有済みの固定版で [ガイドのモジュール境界](https://github.com/bendlang/bend/blob/6dda2093ab084e21529e1906b3d0e55b8b5ebe50/guide/GUIDE.md#L410-L417)、[cli_emit](https://github.com/bendlang/bend/blob/6dda2093ab084e21529e1906b3d0e55b8b5ebe50/bend2/main.ts#L432-L439)、[js_lib](https://github.com/bendlang/bend/blob/6dda2093ab084e21529e1906b3d0e55b8b5ebe50/bend2/comp.ts#L3086-L3110) を読んだ。[step.bend](../research/replay/step.bend) は U32 と Bool による純粋な選択を行い、生成した ES モジュールを呼ぶ。引数を検査済みの範囲に限る。U32 への変換を不正入力の検査として使えない。旧 Bend、HVM、GPU、ネイティブ出力の成績は含まない。Bend 側で安全性の定理を証明したという主張もない。
- **L02・L07 再評価**　[rules.rs](../research/step-v1/rules.rs) の分岐・表を同じ [Rust の状態更新](../research/replay/step.rs)に接続。時間比較の呼出側を [Bun 1.5.0](https://bun.sh/docs/runtime/ffi) に統一した。Rust の2関数は実験段階の bun:ffi 経由。Wasm と JS では呼出境界も異なり、言語だけの差は切り出せない。
- **基準**　[合成入力生成](../research/replay/main.swift)が [Swift の evaluate](../Sources/NemuOki/ResumePolicy.swift) を各段階で実行し、37例は期待値とも照合。成功時の参照・起床時刻が引き継ぎか解除であること、配達IDの規則を確認してから符号化した。エラー時は入力状態を保持する。Lean の同じ入力での検査は [P1](#p1) を参照。

### 入出力と反例

1行は群名、初期状態、以後はイベントと期待結果の対。状態は `phase + 8×未照合 + 16×予定あり + 32×残数`、イベントは `kind + 8×消費済み + 16×参照 + 64×期限前 + 128×ID長`。状態・種別の並びは [Swift 生成側](../research/replay/main.swift) に固定。参照はなし0・初期操作と同じ1・別2。単体では新しい操作や期限を追加しない履歴なので、初期操作からの解除後も同じ符号を使える。時刻は期限前かどうかに縮約。結果は `16×次状態 + タグ`。下位4ビットは [E5 の0〜14](../research/step-v1/kernels.h) で要求・理由または失敗を表す。個々のID文字列、JSONやUTCの構文、ホストの消費済み判定は比較外。

**実測した一致**　各起動で長さ1の8,125列と連続130履歴（2,050段階）、計8,255列・10,175段階。Rust 2方式、MoonBit、Bend2 と Lean の5方式は各段階の状態・タグで Swift と差0。未照合で確定証拠のない5,517段階で参照消失・observe・再実行は0。消費済み4,807入力で状態変更0、手数消費は要求560件と一致。これらの分母には不正な組合せや重なりも含む。イベントの重複を識別する台帳、保存失敗、外部作用、OS の休止は試していない。

| 入力群 | 列／段階 | 変えた条件と観測 |
| --- | ---: | --- |
| fixtures・grid・length | 8,125／8,125 | 適合37例、E5 と同じ8,064組（列挙順）、ID境界24例。grid で invalid 4,864、stale 672。length で limit 6 |
| recovery | 30／210 | E1 の24履歴に予算100000を加えた。取消なし・wake 時取消・resume 時取消。照合要求44、重複30、別操作の stale 30 |
| order | 60／360 | タイムアウト T、確定結果 R、取消 C の6順序×予算5種×受理・不成立。後続に R 再配達、別操作の受理、resume。各順序10履歴で照合／再観測は TRC 8／3、TCR 8／0、RTC 0／4、RCT 0／4、CTR・CRT は各0／0。全列の最後は未照合のない done。順序間で途中の要求や残数まで同じとは限らない |
| paused | 10／70 | 予定と未照合のある paused に timeout、重複、facts、resume、別操作の受理、対応する確定結果、新しい facts を渡す。照合要求0、参照保持の exhausted 30。不成立確定後に限り残数のある4列で再観測 |
| delay | 10／680 | timeout 後に異なる wake・resume を5分刻みで64回、別操作の受理、確定結果、再配達。照合要求144、停止中の exhausted 498。照合要求回数は実際の外部照会回数ではない |
| duplicates | 10／670 | timeout 後に同じイベントを消費済みで64回、確定結果とその再配達。重複650、照合要求は最初の8件だけ。遅延中に新しい起床を繰り返す場合と差が出る |
| failure | 10／60 | 参照欠落の消費済み受理、別操作、長さ247の timeout、通常の timeout、取消、確定結果。invalid 10、stale 10、limit 8。残り2列は手数0で配達IDを作らない |

### 時間測定

Apple M4 arm64、macOS 27.0（26A428）、Swift 6.4.4、rustc 1.96.0。別々の検証領域で2回起動。[測定側](../research/replay/measure.mjs)は各群を5万段階以上に反復し、2回予熱後、先頭を順に入れ替えて9回計測した。1回の起動で324バッチ。毎段階の戻り値を次状態と集計値に使い、各バッチで期待値から求めた集計値と照合した。以下は **1段階あたり ns のバッチ中央値、初回／再現時**。目標値や個々の処理の p95 ではない。

| 群 | Rust 分岐 | Rust 表 | MoonBit Wasm | Bend2 JS |
| --- | ---: | ---: | ---: | ---: |
| fixtures | 10.01 / 8.63 | 9.95 / 8.43 | 7.51 / 6.60 | 36.94 / 27.33 |
| recovery | 8.71 / 9.09 | 8.87 / 8.49 | 5.46 / 5.42 | 33.09 / 28.87 |
| order | 7.41 / 7.77 | 7.02 / 7.91 | 5.17 / 5.38 | 32.34 / 28.98 |
| paused | 7.39 / 7.67 | 7.72 / 7.98 | 5.48 / 5.78 | 31.26 / 28.41 |
| delay | 7.23 / 7.44 | 9.24 / 10.01 | 4.69 / 5.09 | 32.75 / 27.35 |
| duplicates | 6.23 / 6.46 | 6.13 / 6.33 | 4.52 / 4.69 | 31.62 / 29.39 |
| failure | 7.41 / 8.01 | 7.16 / 7.86 | 5.60 / 5.66 | 32.32 / 29.52 |
| grid | 7.92 / 7.77 | 7.59 / 7.56 | 5.77 / 5.84 | 30.71 / 28.42 |
| length | 9.73 / 9.85 | 9.64 / 9.64 | 7.70 / 7.48 | 35.11 / 27.35 |

- 再現時の recovery の最小〜最大は表の列順に8.57〜9.31、8.09〜9.59、5.10〜6.49、24.79〜32.12 ns。Rust 2方式は起動間で順位が変わった。MoonBit はこの判定と呼出の範囲で短く、Bend2 は両回とも長い。実行は直列、他製品の並行負荷と JIT の影響が残る。E5 の Swift や JSON 応答とは測定区間が異なる。
- 初期化は各起動1標本。合成行の読込と行分割0.92／1.32 ms、数値配列への変換5.51／3.72 ms。Rust 2方式を含む動的ライブラリの読込と FFI 準備203.96／235.07 ms、Wasm 読込とインスタンス化5.29／1.19 ms、ES モジュール読込2.32／0.98 ms。順番は固定で初回の変換・ロード・ランタイム準備を含み、処理系固有の固定費とは断定できない。
- 実ファイルは dylib 416,176バイト、Wasm 719バイト、mjs 8,026バイト。ホストや標準ライブラリの同梱範囲が異なる。Bun の測定プロセス全体は両回とも0.53秒、最大 RSS は53,805,056／53,346,304バイト。方式別の RSS・配布容量や本番切替の可否は未判定。

<a id="p1"></a>
## P1　結果不明の再実行禁止（Lean 4 による機械検査）

[Replay.lean](../research/replay/Replay.lean) を Lean 4.37.1（6be762c4573d）で検査した。[帰納法](https://lean-lang.org/theorem_proving_in_lean4/Induction-and-Recursion/)、[公理の意味](https://lean-lang.org/theorem_proving_in_lean4/Axioms-and-Computation/)、[検査コマンド](https://lean-lang.org/doc/reference/latest/Interacting-with-Lean/)と、使用版の [printAxiomsOf](https://github.com/leanprover/lean4/blob/6be762c4573d467cf3159beda61a8e74cc269a36/src/Lean/Elab/Print.lean#L293-L303) を確認。以下は `#print axioms` の結果で、未証明項、自作公理、ネイティブ計算による証明は使っていない。

| 定理 | 証明した範囲 | 依存公理 |
| --- | --- | --- |
| unresolved_step | 参照 id が残り、未消費かつ同じ id の accepted・confirmed_absent に当たらない1件なら、参照は同じで要求は idle または reconcile。retry を禁止 | なし |
| unresolved_history | イベント列の帰納法で、最初の対応する確定結果の直前まで各段階で上記が成立。確定結果のない任意長の有限列では最後にも同じ参照が残る | なし |
| duplicate_keeps_state | 消費済みなら状態全体を維持し要求なし。不正な形は失敗のまま状態を保存 | なし |
| one_charge_per_request | 次の残数に observe・reconcile なら1、ほかは0を足すと元の残数。失敗時も増減なし | Lean 標準の propext、Classical.choice |
| reject_retry | 参照7、残り1で timeout のとき同じ状態のまま retry を出す変種は安全条件を破る | なし |
| reject_loss | 同じ初期状態で timeout 後に cancel で参照を消す変種も安全条件を破る | なし |

**モデルと境界**　操作IDと手数は自然数、時刻は期限前かどうかと予定の有無で表す。ID照合、重複、終了、休止、予算、配達ID長を [v1 の優先順](contract.md#1件の遷移)で判定する。idle は v1 の none。失敗は失敗タグと入力状態の組として扱う。retry（タグ15）は反例用にモデルで表現できるようにした。証明を「再実行という選択肢が型にない」ことだけに依存させない。

証明はこのモデルに対するもの。確定結果の真偽はホストが保証する前提で、確定した段階以後の実行許可を導かない。Swift との対応は、証明した step を実行する `lean -j1 --run` で E6 と同じ10,175段階を照合した有限試験。[P2](#p2) の復元条件を超える全域での等価性、Swift や生成物の正しさ、並行保存、配達、外部再送防止、いずれ照合できることは未証明。

### E6・P1 の再現

リポジトリ直下で、上記の処理系を用意済みのディレクトリを環境変数 `T` に指定する。配下は `lean/bin`、`moon/bin`、`moon/lib/core/_build/wasm/release/bundle`、`bun/bin`、`bend/bend2`。Swift・Rust・Python 3 は PATH に必要。[run.zsh](../research/replay/run.zsh) が検証領域内に HOME とキャッシュを分け、コンパイル、Lean 検査、照合、測定、集計を直列に行う。製品のビルドや依存追加は不要。

```sh
V=$(~/.local/bin/verify-tmp new) || exit 1
export BEND_NO_TELEMETRY=1
~/.local/bin/verify-tmp run "$V" /bin/zsh research/replay/run.zsh "$T"
```

検証領域は `/Volumes/Satechi/Codex/Verify/v-18492f3d08dc4691` と `/Volumes/Satechi/Codex/Verify/v-674190cf7f3b45a4`。初回は個別コマンド、再現時は上記スクリプトを使用。同一合成列の SHA-256 は `70e1cde35f51110893f924af510607fda7cca378ca74a3dec5c513603e3a1838`。研究記録は `/Volumes/Satechi/Codex/Research/nemuoki-proof-20261230-18492f3d08dc4691/results/` の `cases.txt` と `measurement.json`。後者は各起動の全バッチ、時間分布、タグ件数、順序別集計、検査出力、ソースのハッシュを含む。

## BendTT による追加検査

2026-12-30、Suisui 側で `research/replay/step.bend`（SHA-256 先頭 `b7fed1782be69ef5`）を再検査した。Bend 2.0.41 の[指定版](https://github.com/bendlang/bend/blob/6dda2093ab084e21529e1906b3d0e55b8b5ebe50/bend2/safe.ts#L1629-L1674)に合わせて、単体の証明に使った Lean 4.37.1 と別に Lean 4.34.0 で BendTT を構築。`BEND_NO_TELEMETRY=1` で更新確認を止め、`--verdict` が `ALL PROOFS CHECK` を返した。 元の試作には業務条件を述べる `law` 宣言がない。ここで確認したのは定義の検査であり、業務条件は Lean のモデルと実行試験で別途検査した。生成した JavaScript の正しさまでは証明していない。

再現する場合は製品ルートから、隔離した HOME と指定版の `lean`、`leanc`、Bun 1.5.0 を使い、`BEND_NO_TELEMETRY=1 bun --no-env-file --no-install "$T/bend/bend2/main.ts" research/replay/step.bend --verdict` を実行する。記録は Satechi の `Codex/Research/suisui-proof-20261230-qkisiqvR/results/bendtt.txt`。

<a id="e7"></a>
## E7　履歴検査、移植時の入出力と初回応答

2026-12-30 JST、`suisui-apply-20261230-1707`。Apple M4、macOS 27.0、Swift 6.4.4。言語・版は [E6](#e6) と同じ。合成入力だけを使い、他製品の並行負荷がある環境で1プロセスずつ測定した。[採否と再開条件](roadmap.md#language-gates)を参照。

### 単体に組み込んだ検査

未照合の op1、残り1手で timeout(a) を処理すると reconcile と残数0になる。次の timeout(b) には paused と none を返す。ここで古い残数1の入力を差し込むと、修正前の CLI は2件目にも reconcile を返した。無状態な1件呼出だけでは履歴の不連続を識別できない。

[verifyRecordedStep](../Sources/NemuOki/ResumePolicy.swift) に前段の状態を別に渡すと、不連続なら stale になる。記録済みの成功は既存の verify に渡し、失敗は同じ計算で同じ失敗が起きるか確認する。照合に失敗した記録から状態を進めない。入力記録そのものの形式違反は、記録された失敗の一致として受理しない。参照の Unicode 等価表現も比較前に形式を検査する。実行前のホストの版照合は引き続き必要。

- [ReplayTests](../Tests/NemuOkiTests/ReplayTests.swift) が独立した期待値で直接・交換の両方を検査。重複、他操作の結果、取消後の受理、受理後の timeout、長すぎる配達IDによる失敗後の不成立確定を含む。記録の差し替えも検査する。既存分を含む XCTest 7件が成功。生成契約に差なし。release CLI は適合37件と通信11件、README の先頭例に合格した。
- [生成側](../research/replay/main.swift)が Swift の公開 API で各段階を処理し、記録を本体の検査に通してから次の状態を渡す。E6 と同じ8,255列、10,175段階で符号化列の SHA-256 も一致した。公開応答と検査は同じ判定部を共有するため、別途 [P2](#p2) で Lean のモデルと比較した。

### 候補ごとの JSON 往復

[ports.py](../research/replay/ports.py) で Swift の release CLI と、[実験用の変換](../research/replay/bridge.mjs)を共用する5構成を比較した。子プロセス起動直前から最初の1行受信までを測り、適合37件を予熱後、recovery・order・failure の630件を1件ずつ送受信。計時は応答行の読み取りまで。各行を計時後に JSON として期待値と照合。各構成3起動、先頭の構成を毎回ずらした。3回目はさらに全10,175要求と不正例2件を照合した。

| 構成 | 初回 ms | 通常 p50 µs | 通常 p95 µs |
| --- | ---: | ---: | ---: |
| Swift | 6.55 / 5.61 / 5.33 | 38.62 / 38.25 / 44.13 | 48.21 / 47.83 / 122.96 |
| Rust 分岐 | 35.93 / 16.06 / 16.73 | 20.17 / 19.73 / 20.04 | 56.96 / 40.67 / 31.71 |
| Rust 表 | 15.87 / 17.59 / 15.59 | 18.83 / 19.83 / 18.96 | 28.38 / 40.46 / 30.58 |
| MoonBit Wasm 再利用 | 24.64 / 16.45 / 15.75 | 18.62 / 20.19 / 23.54 | 28.33 / 47.50 / 33.21 |
| MoonBit Wasm 都度生成 | 15.83 / 15.55 / 15.48 | 49.08 / 48.44 / 45.25 | 484.62 / 511.67 / 472.25 |
| Bend2 JS | 17.17 / 16.16 / 17.50 | 20.00 / 19.50 / 20.38 | 35.33 / 32.08 / 40.04 |

各セルは起動順。p50 は中央値、p95 は昇順599番目。都度生成はコンパイル済みモジュールから要求ごとにインスタンスを作る。通常時間には JSON の変換、判定、出力の復元、パイプの往復が入る。Swift 実行ファイル265,320バイト、Rust 2方式のライブラリ416,176バイト、Wasm 719バイト、ES モジュール8,026バイト。候補側の数値に Bun と変換コードは含まない。

**反例**　全構成で10,175件の業務応答が一致。時刻・参照・配達IDを含む復元とエラーを比較した。各要求の入力は Swift が作った履歴のスナップショット。候補自身の出力で続行する試験は E6 で別に実施した。先頭要求に同値の revision を重ねた場合と未知の extra を足した場合、Swift は両方 invalid。5構成は両方を誤受理した。共通の実験用 JSON 処理が重複を失い、未知項目を無視するためで、各言語の判定関数に起因する差とは判定できない。この変換は合成入力専用で v1 として配布しない。通常時間が短くても入力検査の費用が違い、共通の切替条件も満たさない。

### 追加の判定材料

- **Bend2**　今回の単体環境でも提供された BendTT と `--verdict` で `ALL PROOFS CHECK` を確認。上の追加検査と同じく、業務規則の証明を含まない。
- **C・Zig**　[probes.py](../research/replay/probes.py) が C17 分岐を未定義動作でトラップする設定で呼び、10,175段階の判定タグが一致。C の出力復元と外部入力は未測定。Zig と Blood は PATH と提供ツールに存在せず、新規取得していない。既存の L06 配布試験記録を読み直し、14.0 指定で Zig は14.0が1件、Blood は15.0が21件だった。これは別製品の記録。NemuOki での両処理系の性能・適合性は不明。
- **有限探索**　Blood の追加導入の必要性を調べるため、同じ Python スクリプトで grid の状態・イベントから遷移表を作った。予定なし、未照合、awaiting_result、残り2手から開始し、同じ操作の未消費の確定結果を除いて幅優先で7状態・280辺を走査した。ID長1、起床予定の新設なし。参照消失、再観測、再送は0。timeout で再送する変種は1段階、照合中の取消で参照を失う変種は resume、cancel の2段階で反例を検出した。これは限定したグラフの検査で、Blood 自体の測定ではない。

<a id="p2"></a>
## P2　正規化した出力の復元と規則変更時の検査

[Replay.lean の restore_result](../research/replay/Replay.lean) を追加。状態番号0〜5、タグ0〜14、次の操作参照が元と同じか空という条件で、`restore prior (code s * 16 + tag) = (s, tag)` が成立する。残数は自然数、時刻は予定の有無。標準公理は propext、Classical.choice、Quot.sound。任意の参照の新設や具体的な時刻文字列の復元、Swift の整数変換の全域を証明していない。

[check.zsh](../research/replay/check.zsh) は Swift と Lean 4.37.1 だけで実行可能。公開応答を含む合成履歴から判定語を生成し、Lean の計算結果と符号・復元後の両方で全10,175段階を照合する。P1 の6定理と合わせた公理一覧、件数、警告を含む検査出力に差があれば失敗する。負例は先頭結果1051の1050への改変、イベント対の欠落、未定義の種別7。いずれも個別に非ゼロ終了を確認した。

### 再現手順と証跡

単体の規則変更時は [README の手順](../README.md#checking-changes-to-the-transition-rules)を使う。以下は候補比較を再実行する場合。E6 と同じ T、ビルド済み `$T/bendtt`、[開発用 Python 要件](../requirements-dev.txt)がある環境で、リポジトリ直下から実行する。検証用ディレクトリは新規に作る。

```sh
V=$(~/.local/bin/verify-tmp new) || exit 1
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -o pipefail -c '
  T="$1"
  export T BEND_NO_TELEMETRY=1 DO_NOT_TRACK=1 BUN_CONFIG_NO_INSTALL=1
  export BENDTT="$T/bendtt" MOON_HOME="$T/moon" PATH="$T/lean/bin:$T/moon/bin:$T/bun/bin:$PATH"
  export RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}" RUSTUP_AUTO_INSTALL=0
  export HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache" BUN_INSTALL_CACHE_DIR="$TMPDIR/bun-cache"
  mkdir -p "$HOME" "$XDG_CACHE_HOME" "$BUN_INSTALL_CACHE_DIR"
  d=research/replay
  b="$TMPDIR/out"
  spm=(--build-system native --disable-automatic-resolution --jobs 1 --scratch-path "$TMPDIR/spm")
  swift test "${spm[@]}"
  python3 -B script/products/contracts.py
  swift build -c release "${spm[@]}"
  cli="$TMPDIR/spm/release/nemuoki"
  python3 -B verify.py "$cli"
  /bin/zsh "$d/run.zsh" "$T"
  bun --no-env-file --no-install "$T/bend/bend2/main.ts" "$d/step.bend" --verdict
  "$b/golden" --frames < contracts/v1/cases.json > "$b/frames.tsv"
  python3 -B "$d/ports.py" "$b" "$cli" > "$VERIFY_LOGS/ports.json"
  clang -std=c17 -O2 -Wall -Wextra -Werror -fsanitize=undefined -fsanitize-trap=undefined -dynamiclib research/step-v1/branch.c -o "$b/tags.dylib"
  python3 -B "$d/probes.py" "$b/cases.txt" "$b/tags.dylib"
' replay "$T"
```

今回の検証領域は `/Volumes/Satechi/Codex/Verify/v-d9a199cf88a349d0`。研究記録は `/Volumes/Satechi/Codex/Research/nemuoki-apply-20261230-d9a199cf88a349d0/results/`。measurement.json にソースのハッシュ、実行環境、分布、証明・試験結果、探索結果を、ports.json に通常・初回の全生値（ns）と不正例の応答を、replay.json に E6 再測定の324バッチを保存した。

<a id="e16"></a>
## E16　例外待ちの期限と再観測

2027-01-01 JST、macOS arm64、Swift 6.4.4。合成入力 `suisui-industries-v-415302f68fc84199` の `results/review.md` と `results/matrix.md` では、試験側の規則を含めた30件中12件が例外等の提示に留まった。提示後の放置に関する比較のため、同じ `cases.json`（SHA-256 `3122cd52ea5c3c2875841cbda2efc0ea11855f977da105d43feb09b8566c4b2a`）から仕事IDと業種名だけを読んだ。業種名は集計専用。期待値、証憑、業務規則の入力はない。

[比較プログラム](../research/exception/main.swift)では10業種30件の各IDに独立な `waiting` を3通り与えた。既存の予定は未設定、15:59:59、16:00:00。例外期限は一律16:00:00 UTC、手数2、未照合なし。未消費の `resume` を期限の1秒前と同時刻に別々に評価した。時刻と担当は試験値。

| 入力 | 期限前に observe | 到来時に none | 同じ入力による交換応答との差 |
| --- | ---: | ---: | ---: |
| 例外期限を渡さない v1 | 30/90 | 30/90 | 0/180 |
| `exception` と期限を反映した v1 | 0/90 | 0/90 | 0/180 |

変更前 `2cce863` と変更後の通常 v1 の集計は一致。期限情報が正しい30件では元から差がない。差は入力の期限を揃えた効果で、業種別判断、実際の起床、処理速度、30件の業務完結率を測っていない。元操作の結果が不明な場合は[回帰試験](../Tests/NemuOkiTests/ExceptionTests.swift)で別に確認する。担当・理由の正当性、取消後も残す記録、配達や通知は[ホストの責務](design.md#担当と連携)。

```swift
let next = try ResumePolicy.exception(input, owner: "queue.1", reason: "review",
                                      due: "2027-01-01T16:00:00Z")
```

再現は製品ルートで専用検証領域を作り、`CASES` に上記ファイルの場所を指定する。単体では `[{"id":"sample","industry":"example"}]` のような一意の合成ID配列でも実行できる。1件あたり各時点3条件。

```sh
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -c '
  swiftc -j 1 -swift-version 6 -module-cache-path "$TMPDIR/clang" \
    Sources/NemuOki/*.swift research/exception/main.swift -o "$TMPDIR/compare"
  "$TMPDIR/compare" < "$1"
' exception "$CASES"
```

集計は研究記録 `nemuoki-exception-674b12223ee34fbc/results/measurement.json`。Lean の検査は既存の v1 モデルが対象。組込時の期限設定とホストの保存は証明範囲外。

<a id="e17"></a>
## E17　端末引継ぎで比較できる範囲

2027-01-01 JST、macOS arm64、Swift 6.4.4。合成データのみ。変更前 `2891ee4` の単体呼出と交換応答を基準に、同じ候補を[回帰試験](../Tests/NemuOkiTests/ReplayTests.swift)で比較した。どちらの v1 経路にも従来は前端末の状態を渡さない。履歴全体を持つ場合の [E12](replicas.md) は別の検査である。

| 条件 | 実測 |
| --- | --- |
| 期限到来の waiting、元操作 K、残り1手。参照欠落、別ID、ready への変更、期限削除、期限を前後1秒移動、残り2手への増加 | 従来の resume は両経路とも各7/7件を受理。欠落で observe、他6件で reconcile。新しい事前検査は7/7件を拒否 |
| 未照合の6状態 × 期限の有無 × 手数維持または10万から0へ減少 | 24/24件を受理。逆方向の手数増加12件と、期限の後付け1件を拒否 |
| 操作なし、ASCII外の同値文字、負の手数、上限超過、未知状態、存在しない日付を元・復元先・両方に配置 | 18/18件が invalid |
| 未照合の done で状態が同一。消費済み発火を1件削除し、次に対応する末尾イベントも削除 | 2状態の値は一致。確定履歴との比較は台帳だけの欠落で unavailable、履歴ごとの巻戻しで stale |

```swift
try ResumePolicy.validateHandoff(previous: committed, restored: candidate)
```

状態遷移や照会要求の生成は行わない。ホストは [担当と連携](design.md#担当と連携) に沿って履歴を別途照合する。同じ誤った記録を両側から渡すと後退は判定できない。実機の移行、保存、台帳接続、長期完結率はこの比較に含まない。

単体の再現は製品ルートで [専用領域](../AGENTS.md) を作成後、次を実行する。`testHandoffRejectsChangesThatAreValidInIsolation` で通常 v1 の両経路と追加検査を同じ候補で比較できる。

```sh
~/.local/bin/verify-tmp run "$V" swift test -c release --build-system native \
  --disable-automatic-resolution --jobs 1 --scratch-path "$V/target/swift" \
  --filter 'ReplayTests.test(Handoff|TrustedOrder)'
```

研究記録は `nemuoki-handoff-add642f9c9664938/results/measurement.json`。既存の Lean モデルは v1 の遷移が対象。2状態検査の数値は有限の回帰試験による。
