# E13　周期への再入と試行済み配達の照合

2026-12-31 JST。比較対象は [TAKT 1157cb9](https://github.com/nrslib/takt/blob/1157cb9112e3956f3ab793b12a7712fb8cc0a02b/docs/workflows.ja.md#L1220-L1245) と [Noodle 82d2921](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/docs/concepts/scheduling.md#L7-L16)。NemuOki は [Swift の公開窓口](../Sources/NemuOki/Product.swift)からも利用できる2つの読み取り専用の診断を追加した。今回の30例はすべて合成。実機1台の部分実行で、競合製品全体の起動、AI判定、外部配送、本番の成功率や性能比較は含めていない。

## 何を比較したか

[入力と期待値](../research/reentry/compare.py)を先に固定。Swift 変更前と変更後の [同じアダプタ](../research/reentry/main.swift)で `Product.respond` の `output` 全体をJSON値として比較し、変更後にだけ補助診断を照合した。30例中30例で出力一致。うち24例の `reconcile` は元の操作の照会要求で、再実行の指示はない。消費済みは `duplicate` で残2、手数0は `paused/exhausted`、取消と取消済みの起床は `done/unresolved`。いずれも未解決参照を保持し、遅れて届いた受理は `done/accepted` で参照を解消した。

競合には各方式が読める同じ事例の情報を渡した。TAKT は工程と遷移先、Noodle は注文・実行段階・復帰ファイルを読む。NemuOki の v1 単独では周期、進捗、稼働セッションを表現しない。新しい Swift 診断にはホストが別途検証した進捗と配達先の証拠を付与した。各方式の入力の差があるため、結果を一つの正解率にまとめない。

## TAKT から採る範囲

- [説明](https://github.com/nrslib/takt/blob/1157cb9112e3956f3ab793b12a7712fb8cc0a02b/docs/workflows.ja.md#L1220-L1245)の例は review、fix、無視する verify、閾値3、進捗を判定する judge。[設定の検査](https://github.com/nrslib/takt/blob/1157cb9112e3956f3ab793b12a7712fb8cc0a02b/src/core/models/workflow-schemas.ts#L1078-L1094)は正の閾値と無視工程の重複禁止を課す。説明だけでは繰り返しを数え終わった時点と再入する時点の違いが分かりにくい。
- [CycleDetector.recordAndCheck](https://github.com/nrslib/takt/blob/1157cb9112e3956f3ab793b12a7712fb8cc0a02b/src/core/workflow/engine/cycle-detector.ts#L54-L135)は完了した工程を記録し、次が周期先頭の場合に無視工程を除いた末尾を照合する。[WorkflowRunLoop](https://github.com/nrslib/takt/blob/1157cb9112e3956f3ab793b12a7712fb8cc0a02b/src/core/workflow/engine/WorkflowRunLoop.ts#L1247-L1295)は自然な COMPLETE と ABORT を先に処理し、周期が成立した後で別の judge を呼ぶ。[LoopDetector.check](https://github.com/nrslib/takt/blob/1157cb9112e3956f3ab793b12a7712fb8cc0a02b/src/core/workflow/engine/loop-detector.ts#L11-L53)の既定は同じ工程が10回を超えた時の警告で独立している。
- 指定版の[再入・離脱・無視工程・リセット](https://github.com/nrslib/takt/blob/1157cb9112e3956f3ab793b12a7712fb8cc0a02b/src/__tests__/cycle-detector.test.ts#L33-L123)、[自然終了の順序](https://github.com/nrslib/takt/blob/1157cb9112e3956f3ab793b12a7712fb8cc0a02b/src/__tests__/workflow-run-loop-cycle-order.test.ts#L66-L110)、[連続10回と11回](https://github.com/nrslib/takt/blob/1157cb9112e3956f3ab793b12a7712fb8cc0a02b/src/__tests__/loop-detector.test.ts#L27-L55)、[judge に渡す履歴](https://github.com/nrslib/takt/blob/1157cb9112e3956f3ab793b12a7712fb8cc0a02b/src/__tests__/engine-loop-monitors.test.ts#L582)の試験を読んだ。今回実行したのは検出器2ファイルの固定版を Node で型除去したもの。呼出順と終了時のスキップは比較用コードで再現した。上流試験一式や judge は実行していない。

18例で最後の遷移を比較。通常は A→B が2回、I と V は無視、次が A。介入例だけ一巡後に `reset()` を呼ぶ。その他は途中で judge による分岐や履歴リセットを入れず、確定列を最後まで評価した。

| 入力群 | 件数 | TAKT の最終周期検出 | NemuOki |
| --- | ---: | ---: | --- |
| 閾値ちょうど、複数の無視工程、古い進捗が窓外、単工程3回・10回 | 5 | 5 | stalled 5 |
| 同じ周期で最後に進展、または末尾の無視工程に進展 | 2 | 2 | progressing 2 |
| 一部の進捗が未観測 | 1 | 1 | unknown 1 |
| 短い、別工程へ移動、中断した列、介入後、同じ工程11回から離脱 | 5 | 0 | none 5 |
| 完了、取消、消費済み、手数0、既に終了で次がない | 5 | 呼出なし | none 5 |

周期の成立は8例。別の連続判定だけが11回から離脱する1例で発火した。進捗あり2例と不明1例を一律に停滞扱いする反例があるため、**再入条件を採用し、回数による強制停止とAI必須化は見送る**。TAKT の judge がこれらを誤判定したという結果ではない。

`assessReentry` は確定区間を古い順に受け取る。先に全入力を検査し、発火IDの再利用は stale。周期は末尾から必要な回数だけ数え、最も古い一致工程から末尾まで、無視工程の進捗も保持する。1つでも実質的な進捗が確定すれば progressing、全件が明示的な進捗なしなら stalled、残りは unknown。版更新や単なる照会回数を進捗の根拠にしない。進捗があるまま何周も進む事例を止めず、古い進展だけで直近の停滞を隠さない。区間外・欠損した履歴からは停滞の有無を保証できない。ホストで欠損が分かれば判定を保留する。

## Noodle から採る範囲

- [スケジュールの説明](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/docs/concepts/scheduling.md#L7-L16)は待機工程を配送と要約する。[dispatchableStages](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/loop/orders.go#L195-L237)は稼働、捕捉済み、チケット等を除外する。[実際の計画経路](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/loop/loop_cycle_pipeline.go#L378-L424)は [PlanDispatches](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/internal/dispatch/dispatch.go#L38-L129)で容量や保留理由、注文内の稼働も検査する。比較では両方を確認した。
- [起動時の順序](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/loop/reconcile.go#L52-L69)は [recoverAdoptedSessions](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/loop/reconcile.go#L98-L149) の後に [reconcileStaleDispatchStages](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/loop/reconcile.go#L198-L264)。復帰エラーを記録して処理を続け、未捕捉の非終端注文で running/dispatching を pending に戻し、直近の実行中の試行を cancelled にする。復帰した対象は注文IDがキーで、同じ注文の複数記録では後の値が残る。
- [processRuntime.Recover](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/runtime/process_recover.go#L27-L80) は PID、生存確認、メタデータの特定文字列と[プロンプトの注文参照](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/runtime/process_recover.go#L114-L130)を使う。指定版の[生存・終了・PID欠落](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/runtime/process_recover_test.go#L13-L145)、[捕捉後の維持と未捕捉工程の再開](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/loop/integration_scale_test.go#L569-L752)、[候補](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/loop/orders_test.go#L873-L930)と[計画](https://github.com/poteto/noodle/blob/82d2921c52370f23f29086de81ccfb600939c037/internal/dispatch/dispatch_test.go#L13)の試験を確認した。上流試験一式は実行していない。

12例は同一の試行済み配達 d を想定。Go では注文 job、実行中の1工程、容量1、他の保留条件なし。固定版の上記関数と補助関数を[行番号とハッシュで固定](../research/reentry/fixed.py)し、パッケージ修飾とイベント名をつなぎ直した。[比較用の型と入出力](../research/reentry/noodle.go.in)は代替実装。イベント、ログ、保存はスタブ、PID は比較プロセス自身、ファイルは使い捨て。照会エラーは sessions の位置を通常ファイルにして起こした。Swift への稼働記録、受領確認は合成したホスト証拠で、ファイルを読んで自動生成していない。

| 条件 | 件数 | Noodle で候補に戻る件数（両経路一致） | NemuOki |
| --- | ---: | ---: | --- |
| 正しい稼働、コンパクトなメタデータ | 1 | 0 | running(s1) |
| 同じJSON値で `"status": "running"` に空白 | 1 | 1 | running(s1) |
| PIDファイル・メタデータ・プロンプト各欠落、照会失敗、別注文、記録なし | 6 | 6 | unknown 6 |
| 同じ注文で別の配達 d2 | 1 | 0、s1 を捕捉 | unknown |
| 同じ注文に s1 と s2 が稼働 | 1 | 0、s2 が残る | denied エラー |
| 受領証だけあり | 1 | 1 | acknowledged |
| 取消済みで元の結果は不明 | 1 | 0 | unknown、v1 の未照合を保持 |

8例が候補に戻った。これは配送実績や二重送信件数を表さない。空白の反例は外部で書式が変わった想定で、標準の書き手がその形式を出すとは確認していない。**稼働の再捕捉は採用し、注文IDだけの流用と捕捉失敗を根拠にした再送は見送る**。Swift は受領1、稼働2、不明8、競合拒否1。全結果は診断に限定し、別配達や照会不能から不在確定を生成しない。ホストで権限、範囲、版、受け手の証拠を再検査する。競合が解決せず止まり続ける可能性は残る。

## 公開範囲

取込対象の Swift 3ファイルだけで一時モジュールを生成した。モジュール内で両方の関数を型検査でき、外部から `import SharedProbe` 後に `ResumePolicy.self` を参照するとコンパイラが拒否した。単体の `Product` とその公開結果型は共有ファイルに含まない。公開範囲の検査コマンドは下記の測定記録に含めた。

## 再現手順

macOS arm64、Swift 6.4.4、Python 3.13.5、Node 24.22.1、Go 1.26.3。比較用に公開ソース10ファイルを HTTPS で読み、SHA-256 が一致した場合だけ標準入力から実行・コンパイルする。外部モデル、Go モジュール、npm の追加は不要。製品ルートで実行する。

```sh
df -h /Volumes/Satechi
V=$(~/.local/bin/verify-tmp new) || exit 1
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -o pipefail -c '
  export PYENV_ROOT="$HOME/.pyenv" HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache"
  export GOTOOLCHAIN=local GOCACHE="$TMPDIR/go" GOPATH="$TMPDIR/gopath" GOPROXY=off GOFLAGS="-p=1" GOMAXPROCS=1
  mkdir -p "$HOME" "$XDG_CACHE_HOME"
  compiler=(swiftc -swift-version 6 -O -whole-module-optimization -j 1 -module-cache-path "$TMPDIR/clang")
  "${compiler[@]}" Sources/NemuOki/*.swift research/reentry/main.swift -o "$TMPDIR/before"
  python3 -B research/reentry/compare.py before
  "${compiler[@]}" Sources/NemuOki/*.swift research/reentry/main.swift -D INSPECT -o "$TMPDIR/after"
  python3 -B research/reentry/compare.py after
  python3 -B research/reentry/fixed.py
'
```

今回の before は編集前の実物（[E12](replicas.md)のカーネル SHA-256 `7adc3c1fb6a8b9af0a6d2cd4b63ac024295572c4e65f7fa83dc00cf2e564f2d5`）。上のコマンドを現行版だけで再実行すると、診断呼出の有無で v1 への干渉を確認できる。編集前との厳密な比較には前半で E12 のソースを使うか、記録済みの before を使う。実測の各行、版とハッシュは研究 run `nemuoki-reentry-20261231-f02dfab6fcc4454e` の `results/measurement.json` に保存する。競合コードを製品に同梱しない。

[単体検証の手順](../AGENTS.md)に沿って1ジョブで release XCTest 22件（[今回の6件](../Tests/NemuOkiTests/ReentryTests.swift)を含む）、Python 5件、生成型、release CLI 37件と通信11件、ZIP内容、READMEのSwift 5例のビルドと新しい例の実行を確認した。SwiftPM の native 指定には非推奨警告あり。XState 5.19.2 と[障害再生](reliability.md#e9)36履歴252段階、[台帳照合](durable.md#再現手順)の `inspect_cuts.py`（入力は `{"counts":[[20,"no_terminal",3360]]}` を既存規則で16件に間引き、8組で二重消費128件を拒否）、[独立ストア試験](replicas.md#再現手順)の競合36試行、プロセス中断12試行、WAL加工24例も再検査した。これらは従来の復旧検査の回帰で、新しい診断がホストで動作した実績には含めない。実物の電源断・複数端末・Suisui 取込は対象外。
