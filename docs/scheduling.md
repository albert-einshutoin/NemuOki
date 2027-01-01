# E15　時計変更、結果照会と中断からの復帰

2027-01-01 JST。NemuOki 単体、macOS arm64、Swift 6.4.4、Lean 4.37.1、Python 3.13.5、SQLite 3.54.0。すべて合成入力。[設計](design.md)・[採用の条件](roadmap.md#checks)。時計・起床・排他・永続化・外部実行を持つ試験ホストと、時計を読まない Swift の判定を分けた。

## 追加した内部判定

未照合の外部操作について、読み取り専用の結果照会が一時的に失敗した場合にだけ、ホストが次の候補までの秒数を計算できる。送信・業務操作は再試行しない。既存の判定に自動で組み込まない。

```swift
let state = ResumePolicy.State(state: "reconciling", remainingSteps: 2, operationRef: "op")
let delay = try ResumePolicy.nextReadDelay(
    for: state, operationRef: "op", failedReads: 2, attemptLimit: 8,
    initialSeconds: 16, capSeconds: 64, minimumSeconds: 0,
    remainingSeconds: 300, sample: 15
)
precondition(delay == 31)
```

[実装](../Sources/NemuOki/ResumePolicy.swift)と[単体試験](../Tests/NemuOkiTests/SchedulingTests.swift)。`failedReads` はこの操作で既に失敗した照会回数、`attemptLimit` は初回を含む上限。1以上とする。初回の待ち上限を正の初期秒数とし、回ごとに倍増、指定した最大値で飽和する。下限は1秒、当該上限の半分（切捨て）、受け手が求める最短間隔の最大。受け手の下限が当該上限を超える場合はその下限まで待つ。設定上の最大値を超えた場合は保留。両端を含む秒数幅で非負の標本を剰余化し、下限に加える。標本を決めるのはホストで、同じ入力は同じ結果になる。

- reconciling 以外、手数切れ、照会回数上限、候補が残り時間以上の場合は nil。保留して元の参照は残す。上限やIDの不正は invalid、照合中の参照違いは stale。戻り値から予約や承認は発生しない。
- ホストが事前に照会権限、失敗種別、範囲、版、停止中の経過、実行に必要な余裕を確かめる。残り時間はその余裕を除いた非負秒数。見積もれない場合は予約しない。標本は案件・回ごとに分け、一度選んだ待ちと一緒に確定する。同一標本の使い回し、同じ Retry-After 下限による集中、剰余の偏りは残り得る。複数箇所で再試行しない。
- 到来前には照会イベントを渡さない。v1 は未解決参照をタイマーより優先する。起床時に取消や遅着を先に取り込み、同じ操作・回の重複を排除する。キャンセル後の未照合と、手数0の確定結果は引き続き扱える。

[AWS の上限と責任箇所](https://aws.amazon.com/builders-library/timeouts-retries-and-backoff-with-jitter/)と[分散方法の比較](https://aws.amazon.com/blogs/architecture/exponential-backoff-and-jitter/)を参照。AWS が比較した競合書込みと本試験では終了条件が異なる。[RFC 9110 §10.2.3](https://www.rfc-editor.org/rfc/rfc9110.html#section-10.2.3)の日時・秒数の解釈はホストが行う。最短時間を短縮しないのは本製品の設計判断。

## 分散と手数の比較

[delay.swift](../research/scheduling/delay.swift)で、時刻0の失敗後に1,000件が一斉に再照会を待つ。最大追加7回、期限300秒。固定32秒、指数16→32→64秒、指数上限の1秒から全域、上限の後半を比較した。毎秒の最大件数は初回を除く。回復後は最初の照会で成功と仮定し、容量制限やネットワーク遅延は加えていない。標本は seed 47 で固定。各欄は **解消数 / 追加照会数 / 解消例の遅延p95秒**。

| 方式 | 45秒で回復 | 120秒で回復 | 210秒で回復 | 最大件数/秒 |
| --- | --- | --- | --- | ---: |
| 固定 | 1000 / 2000 / 19 | 1000 / 4000 / 8 | 1000 / 7000 / 14 | 1000 |
| 指数 | 1000 / 2000 / 3 | 1000 / 4000 / 56 | 1000 / 5000 / 30 | 1000 |
| 全域に分散 | 1000 / 3372 / 50 | 947 / 5526 / 47 | 287 / 6924 / 44 | 112 |
| 後半に分散 | 1000 / 2932 / 55 | 1000 / 4202 / 48 | 1000 / 6148 / 50 | 124 |

同時集中を抑えながら遅い回復を見落とさなかった後半分散を限定採用。比較用の式から製品の実装に置き換え、全12行の数値が一致した。最短遅延を保証する方式ではない。例の秒数を既定値にはしない。

## 時計とチェックポイント

- [zoneinfo の fold](https://docs.python.org/3/library/zoneinfo.html)を使い、America/New_York の 2026-03-08 02:30 はUTC往復で有効な候補が0、11-01 01:30 は 05:30Z と 06:30Z の2件。どちらかを暗黙に選ばない。ユーザーの暦上の予定からUTCを決めるのはホスト。v1 は秒単位の UTC のみ受理する。
- [期限試験](../research/scheduling/deadlines.py)で古い同一状態に早い側と遅い側を2度渡すと early、wake が2度出た。消費済みなら時計が戻っても duplicate。同じ発火IDを早着時に消費しておくと本来の期限でも duplicate になるため、早着確認は本来の発火から分離する。相対待ちは[単調時計](https://docs.python.org/3/library/time.html#time.monotonic)の差を使い、再起動後に古い基準値を再利用しない。
- [ReplayTests](../Tests/NemuOkiTests/ReplayTests.swift)では、消費済み再配達1件を除く、位置をずらす、異なる起床を逆転する3例は末尾状態と台帳が同じ。孤立した `verifyRecovery` は3例を通し、信頼できる旧版を添えた `verifyContinuation` は全て stale。既存の検査を再利用する。独立記録を取る前の欠損や全記録の同時巻戻しは判別できない。
- [Lean](../research/replay/Replay.lean) の `replay_from_checkpoint` は任意の前半と後半の分割で最終状態と判定タグ列が一致（propext）。`history_budget` は残数と要求数の合計が初期手数に等しく、`terminal_absorbs` は終了後の各段階も終了を保ち要求が出ない（両方とも propext、Classical.choice、Quot.sound）。従来の7定理と合わせて公理の一覧を照合。Swift とモデルは8,255履歴・10,175段階で一致。正規化モデルの定理と実装の有限テストを区別し、保存の耐久性、時計の正確性、追加の待ち時間計算は証明に含めない。

## 障害注入と複数書き手

[paired.py](../research/scheduling/paired.py) は [E11 の試験ホスト](../research/durable/host.py)を使い、正常と中断の1万組を比較した。1組は仕事1件の履歴。125件をまとめ、保存中、確定直後、模擬受け手の記録直後、起動時の照合直後で子プロセスを各20回終了。計80回の終了で、1万回の独立したクラッシュではない。状態と発火消費、要求、模擬受領は隔離したSQLiteに保存した。発火の別ID再配達と次回の照会を分け、受領直後の2,500件は確定証拠を突き合わせて再配達を回避した。

両系でそれぞれ5万段階の要求と応答、最終状態、配達待ち台帳、受け手の記録が一致。各3万件の論理照会に対し、模擬先への配達と受領は各3万件。余分な配達、未配達残り、誤った解消は各0件。未確定2,500件の参照を維持した。確定受領より前の外部効果、物理電源断、実機間の分断は含まない。受け手が証拠を返せない場合は不明のまま保持する。

既存 [E11](durable.md)・[E12](replicas.md) も E13 の合成条件で再実行した。二重消費128件を拒否し、2ストアの競合36試行で受け手の版とリースを検査、別途プロセス中断12試行とWAL加工24例を検査。2ストアとも同じMac上の試験用である。

## 大量待機

SQLite WAL、synchronous=FULL、同じ既存release CLIを使用。[SQLite の検索・整列](https://www.sqlite.org/queryplanner.html)に従い、期限・仕事ID順の索引と全件走査を比較した。仕事を逆順で投入し、同一期限100件を7回選択。各回同じ100件をCLIに渡し、状態・消費・要求の確定を1件または25件単位で行う。最初はDB再接続とCLI起動を含む最初の確定。以後の600件は仮想の期限に選択を開始してから各取引の確定までの実時間。OSの予定時刻からの起床遅延は含まない。

| 件数 | 索引 | 確定単位 | 初回 ms | p95 ms | 最大 ms | DB MiB | ホスト / CLI 最大RSS MiB |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1万 | 無 | 1 | 21.12 | 41.52 | 62.34 | 0.73 | 22.22 / 7.33 |
| 1万 | 有 | 1 | 23.92 | 53.80 | 57.40 | 1.40 | 22.89 / 7.36 |
| 1万 | 有 | 25 | 21.78 | 13.98 | 14.47 | 1.40 | 22.86 / 7.33 |
| 1万 | 無 | 25 | 21.63 | 6.81 | 6.87 | 0.73 | 22.16 / 7.31 |
| 10万 | 無 | 1 | 24.46 | 134.06 | 184.05 | 6.75 | 28.70 / 7.33 |
| 10万 | 有 | 1 | 23.27 | 82.19 | 99.99 | 13.79 | 36.41 / 7.36 |
| 10万 | 有 | 25 | 21.44 | 9.43 | 9.75 | 13.79 | 36.44 / 7.34 |
| 10万 | 無 | 25 | 31.03 | 17.83 | 18.42 | 6.75 | 28.94 / 7.36 |

最終版の数値。並行負荷のある同じMac上で順番に各条件1回。版照合を整える前の初回測定では10万件・索引なし・1件確定のp95は45.23 msで、ばらつきが大きい。索引付き25件は初回測定8.08 ms。10万件での選択時間と保存時間から、索引と上限付き一括確定をホスト候補にする。容量が増え、1万件では逆転もある。普遍的な性能優位や本番の達成は主張しない。

別途、1,000件を同じ期限で休止後に再開する試験では、25件ずつ読み、最初の保存16.84 ms、全件147.65 ms、欠落と重複0件。期限を一度取り消して同じ期限に戻した別の書き手に対し、期限一致だけでは旧候補1件が残り、版を検査すると旧版の確定0件。30分の仮想無入力区間は次回期限1件を読み、発火0件。実時間のOS起床数と電力は未計測。

## 再現手順

[単体検証依存](../AGENTS.md)と Lean 4.37.1 を用意する。下記は製品ルート、macOS arm64 の例。SwiftPM の native 指定には非推奨警告が出る。XState 5.19.2 を使う従来の追加試験は [E13](reentry.md) と同じ手順。追加のサービス接続は不要。

```sh
df -h /Volumes/Satechi
V=$(~/.local/bin/verify-tmp new) || exit 1
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -o pipefail -c '
  export PYENV_ROOT="$HOME/.pyenv" HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache"
  mkdir -p "$HOME" "$XDG_CACHE_HOME"
  log="$VERIFY_LOGS"
  bash scripts/ci.sh ci
  /bin/zsh research/replay/check.zsh
  bin="$VERIFY_TMP/target/swift/arm64-apple-macosx/release"
  cli="$bin/nemuoki"
  swiftc -swift-version 6 -j 1 -O -whole-module-optimization -parse-as-library -module-cache-path "$TMPDIR/clang" Sources/NemuOki/{ResumePolicy,ResumePolicyContract,ProductWire}.swift research/scheduling/delay.swift -o "$TMPDIR/delay"
  "$TMPDIR/delay" > "$log/delay.jsonl"
  { echo "import NemuOki"; cat research/durable/main.swift; } | swiftc -swift-version 6 -j 1 -target arm64-apple-macosx14.0 -I "$bin/Modules" "$bin"/NemuOki.build/*.swift.o - -o "$TMPDIR/audit"
  python3 -B research/scheduling/paired.py "$cli" "$TMPDIR/audit" 80 > "$log/paired.json"
  python3 -B research/scheduling/deadlines.py "$cli" > "$log/wait-final.jsonl"
  python3 -B research/scheduling/deadlines.py "$cli" offline > "$log/offline.json"
'
```

集計は Satechi の研究 run `nemuoki-recovery-20270101-2f7747fdc8e74d39/results/measurement.json`。既存の境界と[合格・撤回条件](roadmap.md#checks)に従い、Suisui での採用や実運用の確認とは分ける。
