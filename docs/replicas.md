# E12　2ストアの同時再開、切断と保存中断

2026-12-31 JST · [設計判断](design.md#担当と連携) · [採用範囲](roadmap.md#recovery-gates) · [前回の1ストア試験](durable.md)

## 何を追加したか

**単体の変更**　[Product.verifyContinuation](../Sources/NemuOki/Product.swift) は同じ仕事・同じ連続区間の確定済み記録と候補を、それぞれ既存の `verifyRecovery` に通す。両方に合格した記録だけを [Replay.firstConflict](../Sources/NemuOki/ResumePolicy.swift) で比較する。確定済みの全段階が候補の先頭に同じ順で存在し、確認済み配達がすべて残ることを要求する。内容比較は発火ID・要求の識別子・版・入力全体を含む。v1の成功応答は各段階で決定的な遷移と照合済みなので、JSONの空白やキー順の差で拒否しない。

[Swift利用例](../README.md#別端末から受け取った履歴の検査)。上限は片側ごとに1〜10,000組、要求と応答の合計16 MiB、各メッセージと最終状態はそれぞれ1 MiB。両側の既存の入力検査を維持した。履歴の分岐・短縮は差が出た0始まりの位置、確認済み配達の後退は候補の記録数を `ReplayFailure.index` として `stale` を返す。記録単体の不整合は元の検査理由を優先する。呼出側は失敗で適用を止め、両方の記録を保持する。

**境界**　履歴が長い側や現地時刻が新しい側を自動で正本にしない。先頭部分が同一の2候補がともに正しく追記されていても、比較だけで勝者は決まらない。ホストが別途確定版を特定し、版の条件付き更新と受け手でのリース照合を行う。状態の手動変更や予算補充、区間の圧縮をまたぐ比較は対象外。受領証の真正性、リースの発行と失効、保存、配達もホストの責任。v1、CLI、起床や外部権限に変更はない。

## 実測1　同時に同じ仕事を進めた場合

[2ストアの生成器](../research/replicas/cuts.py)で、1件の結果不明操作を手数4で開始。最初の照会を確認済みにした状態から、同じ発火 `alarm` に端末AとBが別々のイベントIDを与えた。両方が同じ残り2手で、片方の配達待ちは `a/reconcile`、もう片方は `b/reconcile`。**変更前の実バイナリによる単独検査は両方に合格**した。1件の内部整合と、共有された業務での確定を分けて判定する必要がある。

- [競合試験](../research/replicas/race.py)は同一Mac上に2つの独立したSQLiteファイルを作成。接続できない間に読み取り照会の候補を各々保存し、接続を閉じて再読込。隔離中は配達しない。ネットワークの切断は受け手の処理を呼ばないことで模擬した。
- [模擬の受け手](../research/replicas/authority.py)は1つの範囲・仕事専用。第3のSQLiteファイルに独立した2接続で同時にリースを要求し、`BEGIN IMMEDIATE` で直列化する。先着した所有者だけが5仮想時間単位のリースを得る。端末側の時計は使わない。受け手で観測した時計の後退も拒否する。経過時間の単位は運用上の設定値を意味しない。
- 有効期限の境界は失効扱い。要求の予約と模擬読取の確定の両方で、所有者・単調増加する世代・期限・確定版を照合する。新所有者は既に確定した配達待ちを同じIDで引き継ぐ。先に受け手で確定していれば受領記録を読む。発火ごとに受領を一意にし、応答が失われても読取の再作成を防ぐ。[Kleppmann の fencing token の説明](https://martin.kleppmann.com/2016/02/08/how-to-do-distributed-locking.html)を参考にした。分散合意基盤は実装していない。
- 対照では単体検査を通った2件を配達IDだけで登録。改善側は同じ入力で、受け手での確定と履歴照合を併用した。切断地点は最初の確定前、配達待ちの確定後、受け手の確定後に応答を失った時点。再接続時に古い両候補を隔離し、確定版を両ストアに反映して再読込する。同じ発火の消費済み再配達、取消後の遅着、次の独立した照会も検査する。
- Swift release CLI と XState 5.19.2 に同じ段階を与える。XState は [E11 のアダプター](../research/durable/worker.cjs)で状態を復元し共通のv1出力に投影する。両者とも同じ検査器、保存、読取権限、予算、仮想時計。3地点×6回×2処理系。処理系の先行順を交替し、リース取得の2スレッド以外は直列。待ち合わせ5秒、SQLite待機3秒、停止試験の子20秒、検査器は1応答5秒。

| 最終試行 | Swift | XState |
| --- | ---: | ---: |
| 獲得競合の試行 | 18 | 18 |
| A / B の獲得 | 8 / 10 | 7 / 11 |
| 対照の同じ発火の配達件数 | 36 | 36 |
| 改善後の同じ発火の配達件数 | 18 | 18 |
| 古い・不一致のリースを拒否 | 90 | 90 |
| 古い版の拒否 | 18 | 18 |
| 正当な次回照会を反映 | 18 | 18 |
| 確定状態にそろったストア | 36 | 36 |

各回のリース拒否は期限到達、時計の巻き戻し、旧所有者の古い世代、現所有者の古い世代、異なる所有者の現世代の5件。次回の正当な要求を失わず、同じ発火の二重配達は計36件から0件になった。端末側の候補作成は2件のまま。効果は両処理系が共有するホスト設計に由来する。

| 第2のリース取得後、最初の発火の確定確認まで | Swift ms 中央値（最小〜最大） | XState ms 中央値（最小〜最大） |
| --- | ---: | ---: |
| 確定前に切断 | 22.17（12.88〜23.99） | 19.16（13.47〜24.64） |
| 配達待ち確定後 | 13.24（11.44〜16.96） | 13.01（8.75〜14.94） |
| 応答喪失 | 6.53（4.48〜8.10） | 6.19（4.59〜7.35） |

この区間は、保存済みの候補に対する3つの拒否試験とDB更新・確認を含む。候補の生成、リースの待機、受け手の再起動と独立記録の照合、両端末への書戻しは含まない。処理系自体の速度、端末間通信の遅延、E11 の再起動時間と比較できない。

## 実測2　SQLiteのプロセス停止と模擬した電源断

[障害試験](../research/replicas/power.py)はSQLite 3.54.0の使い捨てDBを使用。[WAL](https://www.sqlite.org/fileformat2.html#walformat)、`synchronous=FULL`、[fullfsync=ON](https://www.sqlite.org/pragma.html#pragma_fullfsync) の設定を接続上で読み返した。チェックポイントで初期状態を確定し、自動チェックポイントを切った試験用接続で1回の取引を加えた。実際に媒体が同期要求を守ったかは測れない。

1. **実際のプロセス終了**　配達待ちの生成、確認済みへの移動、取消後の受理反映の3種類について、取引の途中または確定直後に書き手を `os._exit(73)` で止めた。2処理系の12試行で、未確定6件は直前の状態、確定済み6件は新しい状態と台帳を復元した。プロセス終了時の電力は維持された。
2. **ファイルによる模擬**　確定直後の6取引の各20,632 BのWALについて、消失・先頭1フレームだけ残存・末尾1バイト欠落・末尾1バイト変更を別々に作った。停止後のDBと加工したWALだけを新しい一時パスへ置き、共有メモリ索引は再生成。全24件でSQLiteの `integrity_check` と E11 の単体検査は通り、1つ前の整合した状態が返った。確定済みの独立記録を基準にすると新検査は24件すべてを stale と判定。古い側が正しい先頭部分であることも確認し、試験側で確定版を再保存して再読込した。独立記録は試験の既知の正解から別ファイルへ保存したもので、複製の成功を検証したものではない。
3. **受け手自身の巻き戻し**　世代1から2への確定後にプロセスを終了。WALを欠落させた別画像で同じ所有者に再発行すると、期限を過ぎた世代2と同じ組が再び有効になった。履歴だけを比較しても発見できず、2処理系で各1件の誤受理を再現した。

## 復帰を保留する条件

試験用の受け手では、書込みを有効にする前に別のSQLiteに保持した確定時点と照合する。最初に世代・版・状態・履歴だけで試すと、受領記録のみを削った例を2件とも通した。そこで所有者、世代、期限、時計、版、履歴、配達確認に加え、発火IDと受領した配達IDの対応を照合するよう変更した。最終試験で両処理系とも次を確認した。

- 完全な確定記録がある場合だけ進め、世代3で古い世代2の要求を拒否する。巻き戻った場合の誤受理は計2件から0件。
- 到達不能・記録なし・別記録の更新遅れ・受領記録のみの消失は停止する。停止が続けば再開も遅れる。再送や全件の消費解除で補わない。
- 同一Mac・同一ボリューム上の別ファイルを使った。確定記録自体が古く、両側が同時に同じ状態まで戻る場合は発見できない。原子的な複製や多数決、独立した障害領域、実際の電源断、複数の物理端末、ネットワーク分断、外部サービスの一回性は未検証。受け手が世代を検査できない場合はこの安全性を主張できない。

## 再現手順

macOS arm64、Apple Swift 6.4.4、Python 3.13.5、Node 24.22.1。今回は既存の隔離済み依存を読み取りで再利用した。新規の検証領域では [AGENTS.md](../AGENTS.md) のPython依存と下記のXStateだけで再現できる。旧検査は変更前にビルドした。現行ソースでもE11の公開関数を呼ぶ経路を残している。

```sh
df -h /Volumes/Satechi
V=$(~/.local/bin/verify-tmp new) || exit 1
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -o pipefail -c '
  export PYENV_ROOT="$HOME/.pyenv" HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache"
  mkdir -p "$HOME" "$XDG_CACHE_HOME"
  npm install --prefix "$TMPDIR/oss" --ignore-scripts --no-audit --no-fund --no-save --no-package-lock --registry=https://registry.npmjs.org xstate@5.19.2
  export NODE_PATH="$TMPDIR/oss/node_modules"
  log="$VERIFY_LOGS"
  swiftc -swift-version 6 -O -whole-module-optimization -j 1 -module-cache-path "$TMPDIR/clang" Sources/NemuOki/*.swift research/durable/main.swift -o "$TMPDIR/single-audit"
  swiftc -swift-version 6 -O -whole-module-optimization -j 1 -module-cache-path "$TMPDIR/clang" Sources/NemuOki/*.swift research/replicas/main.swift -o "$TMPDIR/continuation"
  args=(-c release --build-system native --disable-automatic-resolution --jobs 1 --scratch-path "$VERIFY_TMP/target/swift")
  swift test "${args[@]}"
  swift build "${args[@]}" --product nemuoki
  cli="$(swift build "${args[@]}" --show-bin-path)/nemuoki"
  python3 -B research/replicas/cuts.py "$cli" "$TMPDIR/single-audit" > "$log/before.jsonl"
  python3 -B research/replicas/race.py "$cli" "$TMPDIR/single-audit" "$TMPDIR/continuation" > "$log/verified.jsonl"
  python3 -B research/replicas/power.py "$cli" "$TMPDIR/single-audit" "$TMPDIR/continuation" > "$log/power.jsonl"
'
```

`resolutionNs` は各行の区間時間。処理系と `cut` で分けて各6件の中央値・最小・最大を集計する。初回の競合36件と、起動時の独立記録照合を追加した後の36件を分け、表には後者のみ使用。保存中断の12試行と加工画像の24例は初回の結果を使い、受け手の再発行・照合部分だけを更新後に再試験した。

**回帰**　release XCTest 16件、`python3 -B -m unittest discover -s Tests -p "test_*.py"` 5件、`python3 -B script/products/contracts.py`、`python3 -B verify.py "$cli"` の37例と通信11件、`python3 -B script/products/recovery.py "$cli" --compare-xstate` の36履歴252段階、`python3 -B script/products/package_cli.py "$cli"`、READMEの公開Swift例4件の型検査に成功。SwiftPMの native 指定には非推奨警告。既存の遷移規則は変更していないためLeanは再実行しておらず、新しい履歴検査は有限の試験まで。

専用領域 `/Volumes/Satechi/Codex/Verify/v-102006afe4774904`。集計とファイルのハッシュは `/Volumes/Satechi/Codex/Research/nemuoki-replicas-20261231-102006afe4774904/results/measurement.json`。
