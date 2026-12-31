# E11　長期の申請記録とSQLiteでの復帰試験

2026-12-31 JST · [設計](design.md#担当と連携) · [次の条件](roadmap.md#recovery-gates) · [前回 E10](recovery.md)

**採用範囲**　Swift の読み取り検査を拡張した。同じ起床に複数のイベントIDが付き得るホストでは、発火を予約した時点のIDと、消費記録・配達待ちの同時保存を使う。SQLite のホストと受け手は本試験専用。v1 の1件処理やCLIは自動で発火を識別しない。

## 実業務の観測値

[B. van Dongen, BPI Challenge 2012](https://research.tue.nl/p/en/datasets/bpi-challenge-2012)（[DOI](https://doi.org/10.4121/uuid:3926db30-f712-4394-aebc-75976070e91f)）は金融機関の申請履歴。[TU/e の説明](https://conformancechecking.win.tue.nl/cc_book/in-the-lab/in-the-lab-chapter-12/)に匿名化について記載がある。4TUの直接取得が HTTP 429 だったため、[公開ミラーのXES](https://raw.githubusercontent.com/ERamaM/ProcessMiningDatasets/master/XES/BPI_Challenge_2012.xes.gz)を使った。圧縮3,342,406 B、SHA-256 `5cd9cc16b9bcb20bd4aae45666a5d87479ddbf47e6371618b6ad217174cecdf3`。元配布バイナリとの同一性は未確認。

[抽出器](../research/durable/project.py)はメモリで処理し、イベント種別と時刻から経過日数・区分別の件数だけを残す。申請ID、担当者、金額、絶対時刻や元ファイルは保存しない。A_SUBMITTED から A_ACTIVATED・A_CANCELLED・A_DECLINED のいずれかまでを集計した。終端のない列では最後のイベントまでを観測期間とする。開始が1件、終端が最大1件であることを検査し、タイムゾーン込みの差を24時間単位で切り上げた。終端は調査側が選んだ基準で、取消・否決を含む。実際の承認率や送金成功率を表さない。

| 観測対象 | 全件 | 有効化 | 取消 | 否決 | 終端の記録なし |
| --- | ---: | ---: | ---: | ---: | ---: |
| 全262,200イベントの申請 | 13,087 | 2,246 | 2,807 | 7,635 | 399 |
| 終端または最終観測が14日超 | 3,330 | 1,160 | 1,504 | 414 | 252 |
| 上の長期群の60日以内の終端 | 3,039 | 1,152 | 1,478 | 409 | — |

全期間の終端観測は12,688/13,087（96.95%）。長期群で終端を観測した3,078件のうち、1,725件は14日超〜30日、1,314件は30日超〜60日、39件は60日超。最長92日。長期群は観測期間で選別している。14日前に記録が切れた未解決の申請は含まれず、未観測の結果を不成立と断定できない。

## 共通の反実仮想と実行条件

- 長期群の集計を件数どおりに展開。受け手の独立したDBに、合成の仕事番号・終端日の区分・結果を入れた。ホストの照会に対してその日までに観測できた結果だけを返す。採点は元の集計からも独立に再計算する。両DBは同一Macで、外部サービスの受領証明はない。
- 仮想の0日目に結果不明の操作を置き、0・14・30・60日目の最大4回、読み取り照会だけを許可する。全件で14日目の発火を別イベントIDで1回追加した。応答喪失、再配達、予算、照会日、権限、中断は試験条件。現実の重複頻度や当事者の行動は復元していない。実際の60日間を待たず時計を進める。
- `accepted` は照会対象の終端記録を受け取った印。取消の終端なら `cancel` の後に `accepted` を渡す。各段階で外枠、要求、理由、配達ID、状態、操作参照、残数を検査する。外部の許可判断・申請・承認・送信は行わない。誤確定は根拠のない解除、確認漏れは照会期限までに記録された結果の保留と定義した。
- 両方に[同じPythonホスト](../research/durable/host.py)を使う。比較前はイベントID単位で消費し E10 の `verifyReplay` で検査。改善後は同じ発火の別IDにも消費済みを渡し、E11 の `verifyRecovery` で台帳を検査する。長期比較は両条件とも同じrelease CLI。旧検査は変更前にビルドした。単発規則に変更はない。
- Swiftは実際のCLI。[XState 5.19.2](https://stately.ai/docs/xstate/v5/persistence) は [E9 の状態機械](../research/replay/xstate.cjs)に照合中から受理できる遷移を足した。[比較アダプター](../research/durable/worker.cjs)で各段階ごとに保存済みスナップショットから再生成する。子処理の自動送信はない。共通のチェックポイントに加えてXStateは内部状態も保持する。XState側の出力をv1へ投影し、両系で同じSwift検査を実行する。XState自体がv1の不正入力をすべて検査するとは言えない。
- Python 3.13.5・SQLite 3.54.0・Apple Swift 6.4.4・Node 24.22.1、macOS arm64。実ファイル2個で [WAL](https://www.sqlite.org/wal.html) と [synchronous=FULL](https://www.sqlite.org/pragma.html#pragma_synchronous) を使う。最大128件ずつ、版が一致する場合のみ状態・手数・履歴・消費・配達待ちを一括確定。確定後、受け手は仕事と配達IDの組を一意にして照会結果を保存。ホストはその記録を確認して未配達を解消する。一覧を読み直すときも受け手の確認記録を別に突き合わせる。
- 1条件3回、各回新規プロセスとDBで直列実行。処理系の先行順は Swift、XState、Swift。時刻表・JSON入力・予算・確認範囲・保存設定は共通。全体の子プロセス上限120秒、監査60秒、CLIの1応答5秒・一括30秒。後述の完結は、照会で独立の終端記録が得られ、元操作の参照を解除し、結果が一致した件数。

## 実測した品質と費用

| 両処理系で同じ結果 | 完結 / 3,330 | 確認漏れ | 根拠どおり保留 | 誤確定 | 読取配達 | 段階 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| イベントID単位 | 1,725（51.80%） | 1,314 | 291 | 0 | 13,320 | 17,063 |
| 発火ID単位 | 3,039（91.26%） | 0 | 291 | 0 | 11,595 | 19,442 |

改善後は期限内に結果のある3,039件を全件確認した。残りは期限後39件と終端なし252件で、全件に操作参照が残った。両条件で未配達の残数は0。改善前は重複に1手使い、30日目で予算が尽きる。改善後は60日目の照会が可能になり、取消を含めた終端処理も増えた。**改善の要因はホストの発火識別**。検査だけでは照会の再配達を防げない。

| 処理系・消費単位 | 全体秒 中央値（最小〜最大） | 監査秒 中央値 | 完結1件の経過 ms | 同CPU ms | 同DB B | ホスト / 子 RSS MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Swift イベント | 9.52（7.01〜10.21） | 4.71 | 5.52 | 2.16 | 7,097 | 68.63 / 7.92 |
| Swift 発火 | 7.88（6.03〜11.90） | 2.33 | 2.59 | 1.32 | 4,326 | 72.58 / 8.08 |
| XState イベント | 8.63（6.60〜8.95） | 3.52 | 5.00 | 1.99 | 7,368 | 69.50 / 82.69 |
| XState 発火 | 6.63（4.69〜9.58） | 2.75 | 2.18 | 1.24 | 4,484 | 73.16 / 82.80 |

全体はプロセス起動・入力展開・DB準備・全遷移・配達・記録再検査・整合検査・終了まで。データ取得・ビルド・一時領域の削除を除外。監査はDBからの読出し、受領記録の確認とSwift検査の合計。各列を個別に集計。CPUはPythonの `getrusage` で自分と終了済み子の user + system、RSSは各区分の最大値で同時ピークの合計は不明。DBは WAL 切詰め後の2ファイル合計。ピーク時の一時容量や書込量は未計測。

3回の中央値を完結数で割った費用には未完結分も含む。読取配達は完結あたり7.72件から3.82件。Swiftで総DB容量は12,242,944 Bから13,148,160 Bに増えた。改善後はXStateの経過・CPU中央値が小さく、Swiftの子RSS・DB量が小さい。共有負荷で時間の範囲は重なる。エンジンだけの差とはみなせない。試験中に課金先や外部APIを呼んだ回数は0。機材・電力・人件費の単価がなく金額換算はしていない。[Temporal の公表値](recovery.md)は別構成のサービス処理量で、今回の完結単価とは比較しない。

## 実ファイルからの復帰

[試験プロセス](../research/durable/trial.py)を `os._exit(73)` で止める。DBの正常終了を待たず、[親](../research/durable/run.py)が終了コードを確認し、新しいプロセスでファイルを開き直す。業務用のサービスや端末の電源断を伴わない。日数・結果順の長期群から210件ごとに選んだ16件。1回の中断を16件で共有する。各地点5回、各処理系20回で、独立した業務を640件観測したわけではない。

| 停止地点 | 停止直後の14日目の消費 / 未配達 / 受け手記録 | Swift 復帰中央値 ms | XState 復帰中央値 ms |
| --- | ---: | ---: | ---: |
| 一括保存の途中 | 0 / 0 / 0 | 192.4 | 208.1 |
| 確定後・配達前 | 16 / 16 / 0 | 105.7 | 209.4 |
| 受け手で確定後・ホストの確認前 | 16 / 16 / 16 | 200.2 | 317.3 |
| DBを開き直して履歴検査後・配達再開前 | 16 / 16 / 0 | 370.9 | 299.3 |

- 再起動開始から、DBの照合、未配達分の受け手との確認、14日目の別ID配達の処理と保存が済むまで。中断から再起動を決めるまでの待機時間は含めない。全20回の中央値・p95・p99 は Swift **197.1 / 419.9 / 447.3 ms**、XState **258.9 / 461.6 / 515.4 ms**。上側の分位は昇順の19番目と20番目で、p99は最大値に等しい。運用SLOの推定には不足。
- 40回とも、60日目までの再生終了時に12件完結・4件保留・誤確定0・確認漏れ0・未配達0、受け手で一意な読取58件。同じ配達IDで受け手の保存結果を再取得できる設定。受け手の確定後に停止した場合、同じIDの読取を再度渡している。試行が一度限りという保証はない。
- [別途停止して内容を検査](../research/durable/inspect_cuts.py)した8ファイル組で表の件数を確認。欠けた初回の消費を正規の初回処理で補い、14日目の別IDに再び1手費やす誤りを加えた。同じ128列を旧検査は全件通し、新検査は全件が3段階目で stale。実運用での誤りの発生率は不明。
- 別の試験で、同じ版の2つの計画を別接続で順方向と逆方向に確定した。両処理系計4試行で後の古い計画をすべて拒否。消費・未配達・確認済み受領証を1つずつ除いた計12条件はすべて拒否。受領証の欠落はホスト側で検出した。順序を制御した試験で同時書込みの網羅性はない。

## 検査の境界

[Swift API](../Sources/NemuOki/Product.swift) と [検査本体](../Sources/NemuOki/ResumePolicy.swift)は読み取り専用。同じ業務と範囲の連続した成功記録に対し、発火IDごとに種別と操作参照を一致させ、同じイベントIDの別発火への付け替えを拒否する。最後の状態と実際の保存状態、発火の集合と消費記録、生成した配達IDの集合と未配達・確認済みの重複のない和集合を照合する。区間開始前の消費を必要とする入力は unavailable。[使用例](../README.md#再起動時に台帳と突き合わせる)に上限と停止条件を記載した。

ホストが虚偽の発火IDを付けた場合、記録全部を一貫して改変した場合、配達IDを証拠なく確認済み側に移した場合は、単体の検査だけでは検出できない。保存版と権限の確認、発火IDの発行、受け手との照合はホストの責任。v1の遷移、契約、実行権限は変えていない。既存のLean照合は対象規則が不変のため再実行しておらず、今回の検査とSQLiteについての形式証明はない。

## 再現手順

リポジトリのルートで [AGENTS.md](../AGENTS.md) の検証依存を用意し、次の専用領域で実行する。今回XStateとPythonの依存は前回の隔離領域から読み取り利用した。再現時は XState 5.19.2 を下記のように隔離する。旧検査の呼出は `LEGACY` で選ぶ。現在のコードからは従来のイベントID単位の検査を再現できる。今回の旧検査バイナリ自体は変更前にビルドした。

```sh
df -h /Volumes/Satechi
V=$(~/.local/bin/verify-tmp new) || exit 1
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -o pipefail -c '
  export PYENV_ROOT="$HOME/.pyenv" HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache"
  mkdir -p "$HOME" "$XDG_CACHE_HOME"
  log="$VERIFY_LOGS"
  npm install --prefix "$TMPDIR/oss" --ignore-scripts --no-audit --no-fund --no-save --no-package-lock --registry=https://registry.npmjs.org xstate@5.19.2
  export NODE_PATH="$TMPDIR/oss/node_modules"
  curl -q -fsSL --max-time 45 --max-filesize 6000000 --proto "=https" https://raw.githubusercontent.com/ERamaM/ProcessMiningDatasets/master/XES/BPI_Challenge_2012.xes.gz |
    python3 -B research/durable/project.py > "$log/days.json"
  swiftc -swift-version 6 -O -whole-module-optimization -j 1 -module-cache-path "$TMPDIR/clang" Sources/NemuOki/*.swift research/durable/main.swift -D LEGACY -o "$TMPDIR/old-audit"
  swiftc -swift-version 6 -O -whole-module-optimization -j 1 -module-cache-path "$TMPDIR/clang" Sources/NemuOki/*.swift research/durable/main.swift -o "$TMPDIR/audit"
  args=(-c release --build-system native --disable-automatic-resolution --jobs 1 --scratch-path "$VERIFY_TMP/target/swift")
  swift test "${args[@]}"
  swift build "${args[@]}" --product nemuoki
  cli="$(swift build "${args[@]}" --show-bin-path)/nemuoki"
  for group in faults full resume; do
    python3 -B research/durable/run.py "$group" "$log/days.json" "$cli" "$TMPDIR/audit" "$TMPDIR/old-audit" > "$log/$group.jsonl"
  done
  python3 -B research/durable/inspect_cuts.py "$log/days.json" "$cli" "$TMPDIR/audit" "$TMPDIR/old-audit" > "$log/inspect.jsonl"
  python3 -B research/durable/report.py "$log" > "$log/metrics.json"
'
```

[集計器](../research/durable/report.py)は件数・終端の種類・確認漏れ・保留・照会回数を元の集計と照合する。異なる実装間でも結果が一致しない場合は停止する。計測対象のホストDB、受け手DBと合成入力は一時的にのみ使用する。

**回帰確認**　release XCTest 14件（新規2件）、`python3 -B script/products/contracts.py`、`python3 -B verify.py "$cli"` の37例・通信11件、`python3 -B script/products/recovery.py "$cli" --compare-xstate` の36履歴252段階、`python3 -B script/products/package_cli.py "$cli"` と公開モジュールに対するREADMEのSwift例3件の型検査に成功。SwiftPMの native 指定には非推奨警告がある。

専用領域 `/Volumes/Satechi/Codex/Verify/v-fba68c2d6c894f3a`。測定の集計と使用ファイルのハッシュは `/Volumes/Satechi/Codex/Research/nemuoki-durable-20261231-fba68c2d6c894f3a/results/measurement.json` に保存した。
