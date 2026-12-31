# E10　公開タスク履歴を使った復帰と重複配達の検査

2026-12-31 JST。[設計判断](design.md#担当と連携) · [次の判定条件](roadmap.md#recovery-gates) · [前回 E9](reliability.md#e9)

**結論**　同じ発火の消費記録だけを失うと、状態が連続していても余分な照合要求が成立する。成功記録をまとめて検査する Swift API を追加した。ホストの保存や実行は変えず、再送の可否も決めない。

## 出典と外部の公表値

- Google の [ClusterData 2011 v2.1](https://github.com/google/cluster-data/blob/master/ClusterData2011_2.md) は約12,500台のクラスタの2011年5月の29日分。Google、John Wilkes、Charles Reiss ほかによる公開資料・データ（[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)）。ここでは[タスクイベント1区画](https://storage.googleapis.com/clusterdata-2011-2/task_events/part-00001-of-00500.csv.gz)を集約・変換した。[スキーマ](https://storage.googleapis.com/clusterdata-2011-2/schema.csv)と[形式説明](https://drive.google.com/file/d/0B5g07T_gRDg9Z0lsSTEtTWtpOW8/view?resourcekey=0-cozD56gA4fUDdrkHnLJSrQ)に対応。v3 とはイベント番号が異なる。
- XState は [公式の復元仕様](https://stately.ai/docs/xstate/v5/persistence)と [5.19.2 の StateMachine.ts](https://github.com/statelyai/xstate/blob/xstate@5.19.2/packages/core/src/StateMachine.ts#L444-L585)・[createActor.ts](https://github.com/statelyai/xstate/blob/xstate@5.19.2/packages/core/src/createActor.ts#L230-L245) を照合した。保存された子を復元し、active な子を開始する。過去の遷移アクションと子の開始は区別する。調査した公式資料・実装から同じ負荷とスナップショット条件の公表処理量は確認できなかった。以下は自前の入力に実物を使った結果。
- [Temporal の公表負荷試験](https://temporal.io/blog/scaling-temporal-the-basics)は Kubernetes、MySQL 4コア・32 GB、DB CPU 80%以下を目標とした例。開始時は各サービス2 Pod。シャードを4から512へ、History の資源、Worker 数、ポーラーも調整し、永続化を伴う遷移を150から1,350件/秒に引き上げた。記事のコマンド例は [benchmark-workers](https://github.com/temporalio/benchmark-workers) の ExecuteActivity で Echo を3回指定する。全測定時のイメージの固定版は確認できない。
- Temporal は[イベント履歴で復元](https://docs.temporal.io/encyclopedia/event-history)する。[TypeScript SDK v1.11.8](https://github.com/temporalio/sdk-typescript/blob/v1.11.8/packages/workflow/src/workflow.ts#L78-L196)では timerNextHandler が startTimer、scheduleActivityNextHandler が再試行設定を含むコマンドを積む。前記の Go 負荷試験とこのSDKは別資料。DBやワーカーを含まない step の1件とは単位が違うので速度比を出さず、サーバーも実行しなかった。

## 実際の記録と試験で加えた条件

[project.py](../research/recovery/project.py) は先頭の00000を避け、次の1区画00001だけを固定。圧縮924,634バイト、SHA-256 `c122f250cf1f9817dc722a5b7457eb5caf122619accfada078de66d40f311501`。入力をメモリ上で処理し、ジョブIDとタスク番号はグループ化の間だけ使った。ユーザー列、識別子、元の行は成果物に保存しない。

- **観測**　77,776行、25,006タスク。時刻順に並べ、同一タスク内の同時刻は0件。欠落フラグ付きの行は0件。SCHEDULE が複数あるタスクは436件。区画境界の外にある先行・後続イベントや、記録自体の欠落は分からない。
- **抽出**　EVICT、FAIL、KILL のいずれかの直後に SUBMIT、SCHEDULE が続く3イベントを数えた。起点別に2,489回、468回、5,363回で計8,320回、該当タスク2,830件。区画の先頭から中断で始まる記録も含むので436件とは異なる。対照に、区画内の全列が SUBMIT、SCHEDULE、KILL だけの1,959件を追加。計4,789件を再配置回数と最終イベントが KILL かどうかで集計した。
- **投影**　[corpus.py](../research/recovery/corpus.py) で頻度を保って展開し、1タスクを未照合1操作に見立てた。全件に timeout を1件加え、抽出した3イベント1組を新しい wake 1件に置換。最後が KILL の1,989件だけに cancel と、その後の accepted を1件ずつ入れた。計17,087段階。中間の KILL は再配置の起点にのみ使った。経過時間と同時到着は再現せず、時刻・操作名・手数3と32、応答喪失、遅延受理、再配達は試験側が設定した。実サービスでの重複率や取消率は推定しない。

## XState との同条件比較

[Swift](../research/recovery/main.swift) と [Node](../research/recovery/xstate.cjs) が同じJSONを読み、それぞれの前段の状態から進める。XState は [E9 と共用する状態機械](../research/replay/xstate.cjs)を使い、取消は後着を受け付ける状態とした。通常比較では子処理を付けず、追加条件だけ何も書き込まない fromCallback の起動を数えた。E9 の数値と比較するときはこの違いに注意する。

[計測器](../research/recovery/measure.py)は両方の出力をすべて読み、独立に数えた期待値と状態・元操作・残数・要求の配達IDを各段階で照合する。試験側が当初 cancel と accepted も手数に数え、最初の列の2段階目で停止した。契約に従い手数を使う timeout と wake のみ数えるよう訂正してから全条件を再測定した。

- 2条件とも全段階で4項目の差0。照合要求は手数3で7,845件、32で8,757件。3回ずつ全段階を確認した。タイミングは処理系の起動順を Swift 先、Node 先、Swift 先とし、各回は新しいプロセスで直列に実施した。
- 連続実行では状態をメモリ上で保持。復元条件では毎段階の後に状態だけをコンパクトJSONにし、次の段階があればそこから復元。最後の状態もサイズに含める。Swift は型付き入力検証、遷移・出力検証を行い、復元時には ProductWire の厳格な復号を使う。XState はイベントを送り、復元時には停止・再生成・開始を行う。各処理系の内部表現や検査範囲は同一ではない。共通部分の試験であり v1 の外枠・失敗全種や書込み耐久性の比較には使えない。
- 準備はプログラム内の読込・変換・機械構築等。処理は各タスクの初期化から最終状態までの全段階と共通出力の作成。通算は親から見た起動、入出力、終了を含む。各時間は別々に集計した中央値。保存量は1段階の状態JSONの平均と最大で、メモリ使用量やホストの台帳量ではない。

| 手数 | 方式 | 準備 ms | 処理 ms 中央値（最小〜最大） | 段階/秒 | 通算 ms | 状態 B 平均 / 最大 |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 3 | Swift 連続 | 55.1 | 25.7（25.2〜60.3） | 665,518 | 106.2 | — |
| 3 | XState 連続 | 47.0 | 139.5（127.5〜199.8） | 122,489 | 301.3 | — |
| 3 | Swift 復元 | 53.4 | 278.4（154.0〜325.6） | 61,380 | 391.4 | 57.39 / 63 |
| 3 | XState 復元 | 29.9 | 461.6（278.0〜604.5） | 37,015 | 686.0 | 122.53 / 125 |
| 3 | XState 復元・子あり | 31.1 | 637.9（542.0〜667.4） | 26,786 | 753.3 | 171.20 / 231 |
| 32 | Swift 連続 | 78.2 | 32.1（29.1〜103.7） | 531,812 | 198.2 | — |
| 32 | XState 連続 | 26.7 | 444.9（245.9〜657.8） | 38,406 | 536.7 | — |
| 32 | Swift 復元 | 43.1 | 518.5（416.5〜595.2） | 32,956 | 611.9 | 58.38 / 64 |
| 32 | XState 復元 | 41.9 | 635.3（491.9〜765.6） | 26,897 | 850.1 | 123.52 / 126 |
| 32 | XState 復元・子あり | 28.4 | 1,023.3（899.9〜1,488.5） | 16,698 | 1,102.3 | 177.85 / 232 |

子あり条件の起動は12,945回と14,742回。照合要求との差は5,100回と5,985回で、外部操作は発生していない。共用Macで他製品も検証中だった。復元処理の時間範囲は両手数で重なる。速度順位は確定せず、保存対象を小さく保つ Swift 分岐を継続する。永続化、競合書込み、受領確認、復帰後の未解決時間はホストで比較が必要。

### 起床を再配達した場合

[追加比較](../research/recovery/redelivery.py)では、wake がある2,830列を最後の wake まで残し、その wake をもう一度渡した。各手数につき、消費済み・未消費の2群で計27,960段階。復元を毎回行い、履歴検査を呼ぶ前の Swift と XState の4項目を全段階で照合した。XState での消費判定は E9 の比較用の状態機械が持つ。XState 全般の制約には一般化できない。

| 手数 | 消費済みでの余分な要求・状態変更 | 未消費と誤記したときの余分な要求 | 同じ誤記での状態変更（残数を含む） |
| ---: | ---: | ---: | ---: |
| 3 | 0 | 2,604 | 2,774 |
| 32 | 0 | 2,802 | 2,802 |

両処理系で同数。手数3で差の170件は、ちょうど最後の手数を使い切った直後に重複が届き、要求が出ないまま reconciling から paused に変わった。要求数だけではこの不整合を見落とす。以下は再配達の対象を timeout に替え、wake のない列も含めた別試験。

<a id="audit"></a>
## 変更前後の比較と適用範囲

[ResumePolicy.Replay](../Sources/NemuOki/ResumePolicy.swift) と [Product.verifyReplay](../Sources/NemuOki/Product.swift) は、1業務の成功した v1 要求・応答の列を読み取り検査する。検査の対象は最初の消費がすべて列内にある連続区間。ホストが手数補充や新操作の開始などで状態を変更した地点をまたがない。ログを改変から保護する機能、受理の証明、重複台帳の永続化は含まない。

比較では各履歴を取消の直前までに絞り（取消がない場合は最後まで）、最初の timeout と同じイベントを1件だけ足した。消費済みフラグを正しく立てた対照群と、消費記録だけを失った想定の誤り群を用意した。前者・後者とも同じ Swift 本体から1件ずつ応答を作り、既存の verifyRecordedStep が直前状態と出力全体を受理することを確認。変更後は同じ列に新検査を追加した。

| 手数 | 誤り群 | 旧検査が通した誤り | そのうち余分な照合要求あり | 新検査が通した誤り | 正常群の誤拒否 |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 3 | 4,789 | 4,789 | 4,563 | 0 | 0 / 4,789 |
| 32 | 4,789 | 4,789 | 4,761 | 0 | 0 / 4,789 |

すべて再配達を差し込んだ位置で stale。残数が尽きて何も発行しない場合も矛盾を検出した。**検査を呼んだ場合の検出件数**であり、CLIの単発出力やOSの起床回数は変わらない。外部照会の削減量も測っていない。上の処理量は履歴検査を加える前の1件遷移だけの値で、履歴検査込みの速度ではない。

- 検査中だけ、前の状態、範囲、仕事、既出イベントIDと内容を保持する。記録数に比例する走査と、異なるID数に比例する追加記憶を要する。配達済みかは判定できない。
- 応答は既存の交換検査を通す。範囲・仕事違いは denied、状態の断絶・再消費は stale、IDと内容の食い違いは invalid、最初の記録がない消費済みイベントは unavailable。版の大小や順序を推測しない。別のIDで同じ発火を表した場合まで同一扱いしない。
- 初回の防御的な上限は1件あたり既存の各メッセージ1 MiBに加え、区間全体で10,000組・要求応答合算16 MiB。全件をメモリに展開する呼出側にも入力上限が必要。超過は limit、空列は invalid。区間外の初回消費を捨てて継続する処理は設けない。
- ホストはエラー位置で適用を止め、元の記録・台帳・配達待ちを照合する。検査失敗を再送の根拠にしない。失敗した遷移自体を検査する従来の verifyRecordedStep と目的が異なる。

## 再現手順

Apple Swift 6.4.4、macOS arm64、Python 3.13.5、Node 24.22.1、XState 5.19.2。既存の隔離済み XState を読み取り利用した。再取得する場合も以下の専用領域だけに置く。根拠のない入力を混ぜないよう gzip のハッシュが変われば停止する。下の before は現行ソースから追加検査を呼ばない比較用バイナリを作る手順。今回の before は変更前の実ファイルからビルドした。判定規則と既存の単発検査は共通。

```sh
df -h /Volumes/Satechi
V=$(~/.local/bin/verify-tmp new) || exit 1
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -o pipefail -c '
  export PYENV_ROOT="$HOME/.pyenv" HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache"
  mkdir -p "$HOME" "$XDG_CACHE_HOME"
  npm install --prefix "$TMPDIR/oss" --ignore-scripts --no-audit --no-fund --no-save --no-package-lock --registry=https://registry.npmjs.org xstate@5.19.2
  export NODE_PATH="$TMPDIR/oss/node_modules"
  log="$VERIFY_LOGS"
  curl -q -fsS --max-time 45 --max-filesize 1200000 https://storage.googleapis.com/clusterdata-2011-2/task_events/part-00001-of-00500.csv.gz |
    python3 -B research/recovery/project.py > "$log/features.json"
  swiftc -swift-version 6 -O -whole-module-optimization -j 1 -module-cache-path "$TMPDIR/clang" Sources/NemuOki/*.swift research/recovery/main.swift -o "$TMPDIR/before"
  swiftc -swift-version 6 -O -whole-module-optimization -j 1 -module-cache-path "$TMPDIR/clang" Sources/NemuOki/*.swift research/recovery/main.swift -D CHECK_HISTORY -o "$TMPDIR/after"
  for b in 3 32; do
    f="$TMPDIR/traces-$b.json"
    python3 -B research/recovery/corpus.py "$b" < "$log/features.json" > "$f"
    for impl in before after; do
      "$TMPDIR/$impl" audit < "$f" > "$log/$impl-$b.json"
    done
    python3 -B research/recovery/measure.py "$TMPDIR/before" "$f" > "$log/pair-$b.json"
    python3 -B research/recovery/redelivery.py "$TMPDIR/after" "$f" > "$log/redelivery-$b.json"
  done
'
```

単体回帰は [AGENTS.md](../AGENTS.md) の Python 検証依存を用意し、同じ専用領域内で `python3 -B script/products/contracts.py`、`swift test -c release --build-system native --disable-automatic-resolution --jobs 1 --scratch-path "$VERIFY_TMP/target/swift"`、同じ指定の `swift build` に `--product nemuoki` を付けて実行する。続けて `python3 -B verify.py "$VERIFY_TMP/target/swift/release/nemuoki"` と `python3 -B script/products/recovery.py "$VERIFY_TMP/target/swift/release/nemuoki" --compare-xstate` を使う。

**回帰結果**　release の XCTest 12件（追加3件）、生成型の照合、CLI の37例と通信11件が成功。E9 の36履歴252段階で照合要求42件、復元時の子起動88件を再現した。実体パスの CLI を `python3 -B script/products/package_cli.py` に渡して ZIP と README の JSON 例を検査し、Swift 例2件も release の Modules を指定して `swiftc -typecheck` で確認した。SwiftPM の native 指定には非推奨警告が出た。遷移規則は変えておらず、既存の Lean 照合は再実行していない。新しい区間検査は有限試験まで。

専用領域 `/Volumes/Satechi/Codex/Verify/v-195cca1bb5e14505`。研究run `nemuoki-recovery-20261231-195cca1bb5e14505` の集計は `/Volumes/Satechi/Codex/Research/nemuoki-recovery-20261231-195cca1bb5e14505/results/measurement.json`。ファイルには集約件数、測定ごとの時間、ソースのハッシュを含め、個別タスクの情報は含めない。
