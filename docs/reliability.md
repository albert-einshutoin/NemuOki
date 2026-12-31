# E8・E9　応答喪失と復帰の検証記録

[設計判断](design.md#reliability) · [次の判定条件](roadmap.md#recovery-gates) · [契約](contract.md) · [遷移規則](../Sources/NemuOki/ResumePolicy.swift) · [E8 の再現](#reproduce) · [E9 と XState](#e9)

2026-12-31 JST。Suisui の `docs/architecture/agent-reliability-research.md` にある8件の提案を、NemuOki 単体で検査できることと、ホストや接続先に根拠が必要なことに分けた。比較対象は現行の `loop/step/v1`。Suisui のチェックアウトを再現に使わない。

<a id="sources"></a>
## 原典と今回の適用範囲

<a id="a01"></a>
**A01　[Where Does Exactly-Once Live?](https://arxiv.org/abs/2609.29095)**　Jiapeng Li、v1、[本文 §6.2・表5](https://arxiv.org/pdf/2609.29095)。LIMBO の6サービス・12種類の障害では、反映済みで応答だけを失う場合と、読み戻した後に確定する場合や配送が重なる場合で、直後の読み戻しの有効性が異なる。全書き込みでキーを利用可能にした比較の重複率28%→4%は同論文の条件での結果。キーの強制や一回性の証明とは区別する。E8 で試したのは[不成立を早く入力した場合](#absence)の影響。相手のキーの範囲・保持期限・引数の照合も必要で、配達IDだけでは判断できない。

<a id="a02"></a>
**A02　[How Amazon Web Services Uses Formal Methods](https://www.amazon.science/publications/how-amazon-web-services-uses-formal-methods)**　Newcombe ほか、CACM 2015、[本文の Safety・Liveness と事例表](https://cdn.amazon.science/67/f9/92733d574c11ba1a11bd08bfb8ae/how-amazon-web-services-uses-formal-methods.pdf)。進行性を検査対象にしなかったため、その不具合を見逃した例がある。E8 は保持と解消を別々に観察した有限再生。TLA+・TLC による状態探索は行っていない。既存の [Lean の証明](references.md#p1) もホストの配達や保存を対象としない。

<a id="a03"></a>
**A03　[Evidence-Supported Bounds](https://arxiv.org/abs/2605.10448)**　Gao・Zhou、v1、[本文 pp.4–6](https://arxiv.org/pdf/2605.10448)。必要な記録を決め、判定不能も分母に残す。試験開始前の実行不能と、開始後に記録された誤操作を分ける。後者を入力不正という理由で一律に除外しない。E8 では[受理の応答だけを欠落させる対照](#absence)に使った。

<a id="a04"></a>
**A04　[τ-bench](https://arxiv.org/abs/2406.12045)**　Yao ほか、v1、[本文 p.4](https://arxiv.org/pdf/2406.12045)。終端の DB 状態と利用者への応答による評価では、承認を飛ばした操作などを見逃し得ると原著も指摘する。E8 は終状態に各段階の要求・失敗を併記した。`pass^k` は独立同分布の k 試行すべてが成功する確率を課題間で平均する指標。共通の開始状態から順列を列挙してもその推定には使えない。

<a id="a05"></a>
**A05　[Time, Clocks, and the Ordering of Events in a Distributed System](https://www.microsoft.com/en-us/research/wp-content/uploads/2014/03/time-clocks.pdf)**　Lamport、1978、Clock Condition。因果順なら論理時計は増加する。逆は一般に成り立たない。v1 の `now` はホストの UTC で、`revision` は照合用の版。どちらも論理時計として扱わない。E8 では[同じ時刻・同じ開始版からの分岐](#wake)と、ホストが知る発火回の違いを比べた。

<a id="a06"></a>
**A06　[Loom](https://arxiv.org/abs/2612.15709)**　Kang・Yun、v1、[本文 p.1](https://arxiv.org/pdf/2612.15709)。ワークフローの依存関係を使い、GPU 間の KV キャッシュ転送などに優先度を付ける。8基の H100 とシミュレーションによる通信の評価を端末内の1件の遷移に換算できない。通信制御・性能比較とも今回の範囲外。

<a id="a07"></a>
**A07　[Dapper](https://research.google/pubs/dapper-a-large-scale-distributed-systems-tracing-infrastructure/)**　Sigelman ほか、Google 2010、公式概要。共通ライブラリに計測箇所を絞り、標本抽出で大規模な追跡を行う発想。ホストの任意の性能調査に限る。E8 が扱ったのは応答1件の欠落による判定の変化。Dapper の導入、抽出率や負荷の測定は行っていない。

<a id="a08"></a>
**A08　[SkillsBench](https://arxiv.org/abs/2602.12670)**　Li ほか、v4、[本文冒頭の集計](https://arxiv.org/pdf/2602.12670)。同じ87課題・18構成で整備した手順を与えたときの平均成功率は33.9%→50.5%。手順を使うモデル・実行環境の比較であり、決定的な遷移関数に同じ効果を見込む根拠はない。手順あり・なしの実験は行っていない。

<a id="e8"></a>
## 実測と模擬の境界

Apple Swift 6.4.4、arm64 macOS、SwiftPM debug、Python 3.13.5、1ジョブ。CLI を直列に **285 + 9 + 4 = 298回** 起動し、毎回 JSON Lines 1件の応答を読み、終了後に次の入力を作った。台帳の役は Python が担い、直前の成功応答の状態を渡し、失敗なら直前の状態を維持した。最初の285件と分岐9件ではメモリ上で状態を渡し、最後の4件は別プロセスで合成 JSON を読み直した。版名は試験用の合成値。実ホストの再起動、DB の耐久性、実スレッド競合、外部の受理、通知、照会回数・時間は測っていない。以下の件数は外部作用の件数を表さない。

### 36履歴・252件の順序比較

初期状態は `awaiting_result`、操作 `op1`、残数0・2・3。全件で時刻を固定。外部応答を失った想定で `T=timeout` を渡し、二つの起床 W・X と取消 C の6順列を入力する。各順列で別IDのまま、または W・X を同一発火として同じ W にした2条件。後者はホストが2回目を消費済みとした。最後に別操作の受理 B、元操作の受理 A、同じ A の再配達を渡した。3×6×2 の36列は同一ID化によって重なる列も含む。

- 取消を含む3イベントの終了時は36/36で `done` と元参照を保持。別操作は36/36で `stale`、元操作は36/36で `accepted` と参照解除、再配達は36/36で `duplicate`。この3段階で手数の減少0。
- 全252件の内訳は `reconcile` 42、`none` 174、`stale` 36。`observe` は0。最初の T による照合は24件。残る18件は次表の起床に対応する。

<a id="wake"></a>
### 同じ起床を2回受けると次の照合に進めるか

| 初期手数 | 別ID・6順列の起床による照合要求の合計 | 同一ID・6順列の合計 |
| ---: | ---: | ---: |
| 0 | 0 | 0 |
| 2 | 4 | 4 |
| 3 | 6 | 4 |

3手で `T W X C` の順なら別IDで残り0、同一IDで1。`T C W X` では両方とも2。2手では T の後の残りが1なので要求数の差が隠れる。時刻や総要求数だけでは原因を識別できない。

**追加3列・9件**　3手で T を処理した後の残り2、同じ版 v1 のスナップショットから開始。最初の W と X は別々の呼出でどちらも新規として有効で、配達IDは `W/reconcile` と `X/reconcile`。次の起床の後、別の照合回を模した R（resume）を渡した。

| 列 | 1回目 | 2回目 | R の結果 |
| --- | --- | --- | --- |
| W W R、X X R | reconcile | none / duplicate | reconcile |
| W X R | reconcile | reconcile | none / exhausted |

版の競合をホストが検出しても、再計算時に両方を新規として入力すれば次回の1手を失う。どれが同じ発火かは試験入力で与えた。競合を排除する実装や集約による実際の通信削減は検証していない。

### 停止・再配達・不成立の対照6履歴・21件

- **停止2列・13件**　残数0で T を渡した `paused`、3手で T C を渡した `done` に、新規の wake、resume、facts、別IDの wake を順に渡した。計8件とも新しい要求はなく、状態・残数・参照は変わらなかった。続く A で両方とも参照解除。受理結果が来ないまま何度起床しても必ず進むという前提は置けない。
- **配達3列・5件**　3手で T の応答を捨てる想定の列と、初期状態から再計算する2列で、最初の出力は同一。T の消費も引き継ぐと再配達は `none / duplicate` で残り2。状態だけ反映し消費記録を落とすと、同じ `T/reconcile` が再び出て残り1。保存後の配達待ちが失われた場合に再配達だけで復元できるとは言えない。実際の保存障害は注入していない。
- **不成立確定1列・3件**　3手で T C の後に根拠があると仮定した N（confirmed_absent）を渡すと `done / terminal`、残数2、参照なし。根拠は試験の仮定であり、入力には含まれない。

<a id="restart"></a>
### 配達待ちの復元4条件・4件

最初の T の実測入出力から、試験用の別プロセスで4通りの保存内容を JSON にして終了した。次のプロセスがそのファイルを読み直し、同じ T を各1回 CLI に渡した。保存済み配達ID列に今回発行されたIDをそのまま足し、重複を除く前の個数を数えた。

| 保存内容 | 再配達の応答 | 残数 | 配達待ち |
| --- | --- | ---: | ---: |
| 確定前の状態だけ | reconcile | 2 | 1 |
| 状態・消費済みID・配達待ち | duplicate | 2 | 1 |
| 配達待ちだけ欠落 | duplicate | 2 | 0 |
| 消費済みIDだけ欠落 | reconcile | 1 | 2 |

2行目と3行目はカーネルに渡る入力と出力が同じ。配達待ちの欠落を同じ T の再配達では修復できなかった。4行目の配達IDは2件とも `T/reconcile`。ホストがIDでまとめても残数の差は残る。未配達で停止した想定の対照であり、物理的な二重照会は観測していない。

<a id="absence"></a>
### 同じ終了状態で違反を見逃す反例3履歴・12件

ここでの判定対象は「取消後に届いた op1 の受理 A が、その呼出で `accepted` として反映されたか」。3列とも残数3で開始。応答が `accepted` なら P、`stale` なら F、最後の応答を評価者から隠した場合だけ U とした。

| 列 | 途中 | A の応答 | 最後に採用した状態 |
| --- | --- | --- | --- |
| T W C A | W で再照合 | accepted | done、参照なし、残り1 |
| T N C A | 空の一覧から早まって N を作ったと仮定。参照解除と observe | stale | done、参照なし、残り1 |
| T C W A | W は none | accepted | done、参照なし、残り2 |

上2列は同じ終了状態。2列目では操作の結末を誤って入力した結果、正しい遅着を反映できない。これはホスト入力への反例で、`stale` は v1 の規則通り。`observe` は再送要求ではない。模擬先への書き込みも行っていない。

全記録では P/F/U = 2/1/0。3列目の最終応答を採点時だけ隠すと 1/1/1。N件の判定範囲を P/N から (P+U)/N とすれば 1/3〜2/3 で、元の2/3を含む。Nが0なら算出しない。これは欠落による幅であり、信頼区間や製品の成功率を示さない。評価者の証拠不足と、台帳で外部操作の成否が不明なことは別に数える。

<a id="reproduce"></a>
## 再現手順と証跡

製品ルートから下記を実行する。JSON はキー順を固定している。検証フォルダには一時ビルドとログを置き、恒久保存した合成入力・応答・集計は次の場所で照合できる。

- run-id `nemuoki-reliability-20261231-da7cb6a878694ea1`
- `/Volumes/Satechi/Codex/Research/nemuoki-reliability-20261231-da7cb6a878694ea1/results/` の `e8.json`（45履歴）、`fork.json`（追加3列）。両方の `runs` に入力と応答を全件保存。順列のキーは初期手数、元の順列、同一ID化の有無（1なら同一）の順。
- `checkpoints.json`（4条件の合成保存内容）の SHA-256 は `995ee23728f801c82651ceb4c82f2029313939f4f8a97c7eda017f2337330aa0`、`restart.json`（再配達の4件）は `4dde6e7590e0b64b667416a37b5d3a88e2ec3656006f4d1d78124dde43eb9f70`。
- 検証領域は `/Volumes/Satechi/Codex/Verify/v-da7cb6a878694ea1`。再現時に同じ領域は使わない。
- SHA-256 は `ResumePolicy.swift` が `8e4b32556336b95814005c020193d4549199921c7a59f022d8744813223ae161`、`schema.json` が `408ba4bf1ed9331f342ca19d7266f79cc9797c17440787db91e42814adace52b`。
- `e8.json` は `1f924caea6e87cee39ecee02247e26275db18c1881e0672b8024cd40b5e063d2`、`fork.json` は `6e5f5dfbb0581977d77930c2b470d2444d9a6ee23d9fdf133fa5fb526168c01c`。

```sh
V=$(~/.local/bin/verify-tmp new) || exit 1
echo "$V"
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -o pipefail <<'SH'
export PYENV_ROOT="$HOME/.pyenv" HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache" CLANG_MODULE_CACHE_PATH="$TMPDIR/clang" SWIFTPM_MODULECACHE_OVERRIDE="$TMPDIR/swift-cache"
mkdir -p "$HOME" "$XDG_CACHE_HOME"
log="$VERIFY_LOGS"
swift build --build-system native --disable-automatic-resolution --jobs 1 \
  --scratch-path "$TMPDIR/spm" --cache-path "$TMPDIR/spm-cache" \
  --config-path "$TMPDIR/spm-config" --security-path "$TMPDIR/spm-security" > "$log/build.log" 2>&1
python3 -B - "$TMPDIR/spm/debug/nemuoki" > "$log/e8.json" <<'PY'
import collections, itertools, json, subprocess, sys

runs = {}
def replay(name, seq, budget=3):
    state = dict(state="awaiting_result", operationRef="op1", remainingSteps=budget)
    seen, log = set(), []
    for i, token in enumerate(seq):
        kind = dict(T="timeout", W="wake", X="wake", C="cancel", A="accepted",
                    B="accepted", N="confirmed_absent", R="resume", F="facts")[token]
        event = dict(id=token, kind=kind, consumed=token in seen)
        if token in "TABN":
            event["operationRef"] = "op2" if token == "B" else "op1"
        msg = dict(schema="loop/step/v1", requestId="r"+str(i), scopeRef="s", workId="w",
                   revision="v"+str(i), input=dict(snapshot=state, event=event, now="2026-12-23T06:00:00Z"))
        reply = json.loads(subprocess.check_output([sys.argv[1]], input=(json.dumps(msg)+"\n").encode(), timeout=10))
        for key in ("schema", "requestId", "workId", "scopeRef", "expectedRevision"):
            assert reply[key] == msg["revision" if key == "expectedRevision" else key]
        log.append(dict(input=msg, response=reply))
        if "error" in reply:
            assert reply["error"]["code"] == "stale" and token in "BA"
            continue
        out = reply["output"]
        action, after = out["request"], out["state"]
        assert action in ("none", "reconcile", "observe")
        assert after["remainingSteps"] == state["remainingSteps"] - (action != "none")
        if action != "none":
            assert out["requestId"] == token + "/" + action
        if token in seen:
            assert out["reason"] == "duplicate" and state == after and action == "none"
        if name == "stateOnly" and i == 0:
            pass  # lose the first consumption record
        else:
            seen.add(token)
        state = after
    runs[name] = log
    return [r["response"].get("output", {"reason":"stale"}) for r in log]

counts = collections.Counter()
for b, order, alias in itertools.product((0, 2, 3), itertools.permutations("WXC"), (0, 1)):
    mid = "".join(order)
    seq = "T" + (mid.replace("X","W") if alias else mid) + "BAA"
    row = replay(str(b)+mid+str(alias), seq, b)
    assert all(x["state"].get("operationRef") == "op1" for x in row[:4])
    assert row[3]["state"]["state"] == "done"
    assert [x["reason"] for x in row[4:]] == ["stale","accepted","duplicate"]
    assert row[-1]["state"]["state"] == "done" and "operationRef" not in row[-1]["state"]
    assert all(x["request"] in ("none", "reconcile") for x in row[:4]+row[5:])
    wake = sum(x["request"] == "reconcile" for x in row[1:4])
    assert wake == min(max(0,b-1),mid.index("C"),1 if alias else 2)
    counts[f"budget{b}-alias{alias}"] += wake

for prefix, b, status in [("T",0,"paused"), ("TC",3,"done")]:
    row = replay(status, prefix+"WRFXA", b)
    assert row[-6]["state"]["state"] == status
    assert all(x["state"] == row[-6]["state"] and x["request"] == "none" for x in row[-5:-1])
    assert row[-1]["reason"] == "accepted" and "operationRef" not in row[-1]["state"]

first = replay("lost", "T")[0]
saved = replay("saved", "TT")
partial = replay("stateOnly", "TT")
assert first == saved[0] == partial[0]
assert saved[1]["reason"] == "duplicate" and partial[1]["requestId"] == first["requestId"]
assert replay("finalNegative","TCN")[-1]["state"] == dict(state="done",remainingSteps=2)
cases = [replay(seq, seq) for seq in ("TWCA", "TNCA", "TCWA")]
assert cases[1][1]["request"] == "observe" and cases[0][-1]["state"] == cases[1][-2]["state"]
def grade(rows):
    return ["U" if x is None else {"stale":"F","accepted":"P"}[x["reason"]] for x in rows]
last = [r[-1] for r in cases]
print(json.dumps(dict(calls=sum(map(len,runs.values())), wakes=counts, full=grade(last),
                      masked=grade(last[:2]+[None]), runs=runs), sort_keys=True))
PY
python3 -B - "$TMPDIR/spm/debug/nemuoki" "$log/e8.json" > "$log/fork.json" <<'PY'
import json, subprocess, sys
source = json.load(open(sys.argv[2]))["runs"]["3WXC0"]
base = source[0]["response"]["output"]["state"]
fork = {}
for seq in ("WWR", "XXR", "WXR"):
    state, trace = base, []
    for i, token in enumerate(seq, 1):
        event = dict(id=token, kind="resume" if token=="R" else "wake", consumed=token in seq[:i-1])
        msg = dict(source[1]["input"], requestId=seq+str(i), revision="v"+str(i))
        msg["input"] = dict(msg["input"], snapshot=state, event=event)
        reply = json.loads(subprocess.check_output([sys.argv[1]], input=(json.dumps(msg)+"\n").encode(), timeout=10))
        assert reply["expectedRevision"] == msg["revision"] and reply["requestId"] == msg["requestId"]
        trace.append(dict(input=msg, response=reply))
        out = reply["output"]
        assert out["state"]["operationRef"] == "op1"
        state = out["state"]
    fork[seq] = trace
results = {k:[r["response"]["output"]["request"] for r in v] for k,v in fork.items()}
assert results["WWR"] == results["XXR"] == ["reconcile","none","reconcile"]
assert results["WXR"] == ["reconcile","reconcile","none"]
assert fork["WXR"][2]["response"]["output"]["reason"] == "exhausted"
print(json.dumps(dict(actions=results, runs=fork),sort_keys=True))
PY
python3 -B - "$log/e8.json" > "$log/checkpoints.json" <<'PY'
import json, sys
first = json.load(open(sys.argv[1]))["runs"]["saved"][0]
msg, out = first["input"], first["response"]["output"]
cuts = {}
for cut in ("before", "full", "noQueue", "noSeen"):
    saved = cut != "before"
    cuts[cut] = dict(snapshot=out["state"] if saved else msg["input"]["snapshot"],
                     seen=["T"] if saved and cut != "noSeen" else [],
                     queue=[out["requestId"]] if saved and cut != "noQueue" else [])
print(json.dumps(cuts, sort_keys=True))
PY
python3 -B - "$TMPDIR/spm/debug/nemuoki" "$log/checkpoints.json" > "$log/restart.json" <<'PY'
import json, subprocess, sys
rows = {}
for cut, saved in json.load(open(sys.argv[2])).items():
    event = dict(kind="timeout", operationRef="op1", id="T", consumed="T" in saved["seen"])
    msg = dict(schema="loop/step/v1", requestId="redelivery", scopeRef="s", workId="w",
               revision="v0" if cut=="before" else "v1",
               input=dict(snapshot=saved["snapshot"], event=event, now="2026-12-23T06:00:00Z"))
    reply = json.loads(subprocess.check_output([sys.argv[1]], input=(json.dumps(msg)+"\n").encode(), timeout=10))
    out = reply["output"]
    queue = saved["queue"] + ([out["requestId"]] if "requestId" in out else [])
    rows[cut] = dict(input=msg, response=reply, pending=queue)
print(json.dumps(rows, sort_keys=True))
PY
shasum -a 256 "$log/e8.json" "$log/fork.json" "$log/checkpoints.json" "$log/restart.json"
SH
```

<a id="e9"></a>
## E9　継続検査と XState の復元比較

2026-12-31 JST。E8 の観測を [Swift の検査](../Tests/NemuOkiTests/ReplayTests.swift) と [release CLI の検査](../script/products/recovery.py) に移した。E8 の全列を毎回再現する構成とは異なる。今回の入力は合成データのみ。製品の動作とホスト側の仮定を次のように分ける。

| 検査 | 今回の結果 | 境界 |
| --- | --- | --- |
| 直接呼出、交換応答、記録照合 | 同じ起床を再配達した場合だけ次回照合の1手が残った。取消後の別操作は stale、起床では元参照を保持し、正しい受理で解除した | 発火の同一性はホストが確定する |
| CLI の36列×7段階 | 全252件で接頭列から独立に数えた期待値と照合。照合要求42、取消後の参照保持36、別操作の受理拒否36、遅延受理反映36、受理の再配達36件は duplicate | 同一発火の2通目は消費済みと入力。台帳の真偽を製品が判定した結果ではない |
| 未配達の記録 | 36列の最終状態を取消後・受理前に戻すと全件で不一致。最初の timeout の確定前・一括確定・配達待ち欠落・消費記録欠落では同じ T の再配達後の待ちID数が順に1・1・0・2。欠落した側をそれぞれ識別した | 確定した記録を正しいと仮定し、配達開始前の区間を検査。2件のIDは同じ。DBの破損検出や二重送信の実測ではない |
| 不成立の誤入力と証跡欠落 | [E8 の3列](#absence)で最終状態が同じ受理と stale を識別。成功1件を隠した範囲は1/3〜2/3、失敗1件を隠すと2/3〜3/3。確認できる失敗は維持し、分母0では算出しない | 判定対象は最後の受理応答だけ。性能トレースの収集は不要。汎用の採点器やホストの監査実装は追加していない |

CLI は1段階ごとにプロセスを起動する。比較対象の252件、保存内容の対照4件、証跡評価の3列12件で計268件。状態は試験側で引き継ぎ、保存内容の対照ではメモリ上で JSON 化して読み直した。別プロセス間でファイルを渡す再現は [E8](#restart) に残してある。

<a id="xstate"></a>
### XState 5.19.2 との比較

**一次資料と実行したもの**　[公式の復元仕様](https://stately.ai/docs/xstate/v5/persistence) と固定版の [StateMachine.start・restoreSnapshot](https://github.com/statelyai/xstate/blob/xstate@5.19.2/packages/core/src/StateMachine.ts#L444-L585)、[createActor](https://github.com/statelyai/xstate/blob/xstate@5.19.2/packages/core/src/createActor.ts) を確認した。実行した npm の xstate@5.19.2 でも dist/xstate.cjs.js の492〜551行で保存された子を作り直し、active な子を開始する。過去の遷移アクションは復元だけで再実行されない。

**条件**　[比較スクリプト](../research/replay/xstate.cjs)は XState の createMachine、createActor、assign、fromCallback を実際に使う。製品と同じ初期手数0・2・3、元操作 op1、[6順列・2種類の起床ID](#wake)、消費フラグを入力した。イベント列は T、W・X・C の並べ替え、B、A、A。XState 側にはこの範囲のルールを明示し、毎段階の状態名、元操作、手数、照合要求の配達ID列を比較した。XState のガードが別操作を無視する場合と v1 の stale は、状態維持と要求なしの2点だけを比較する。v1 の理由・通信エラー・時刻・入力上限は比較対象外。

復元条件では各列の2件目以降、直前の getPersistedSnapshot() を JSON 往復し、旧アクターを停止して新しいアクターを開始する。照合状態への遷移アクションで配達IDを記録し、その状態の子処理の開始も別に数えた。子処理はカウンタだけを更新する。取消を最終状態にした対照では、遅延受理が反映されず参照が残る差を予測して検査した。

| 対象 | 段階数 | 照合要求 | 子処理の開始 | 取消時の参照保持 | 元操作の遅延受理を反映 |
| --- | ---: | ---: | ---: | ---: | ---: |
| NemuOki release CLI | 252 | 42 | 対象外 | 36/36 | 36/36 |
| XState、取消後も待機・連続実行 | 252 | 42 | 42 | 36/36 | 36/36 |
| XState、取消後も待機・毎段階で復元 | 252 | 42 | 88 | 36/36 | 36/36 |
| XState、取消を最終状態にして復元 | 252 | 42 | 88 | 36/36 | 0/36 |

**判断**　XState は今回の規則を表現できた。取消を最終状態にするかは比較用の設計選択であり、製品の既定動作や欠陥ではない。毎段階での復元による子処理の増分46回は、同数の送信・照会が行われたことを意味しない。起動に無条件の送信を置かず、手数を使う要求と外部実行を分ける。Swift 分岐を継続し、XState は任意の比較専用とする。Node 内でのアクター再構成と CLI のプロセス再起動は実行コストが異なるため速度比較は行わない。永続化、実際の並行処理、認可、ネットワーク耐久性は未計測。再判定条件は[ロードマップ](roadmap.md#recovery-gates)に記載した。

### 再現と結果

macOS 27.0 arm64、Apple Swift 6.4.4、Python 3.13.5、Node 24.22.1、XState 5.19.2。共用機のため1ジョブで直列実行した。完全検証は [AGENTS.md](../AGENTS.md) の手順。追加比較の例では既存の Python 検証依存を利用し、XState は検証専用領域にだけ取得する。通常のビルドとCIにNodeは不要。

```sh
df -h /Volumes/Satechi
V=$(~/.local/bin/verify-tmp new) || exit 1
~/.local/bin/verify-tmp run "$V" /bin/zsh -eu -o pipefail -c '
  bash scripts/ci.sh ci 2>&1 | tee "$VERIFY_LOGS/ci.log"
  npm install --prefix "$TMPDIR/oss" --ignore-scripts --no-audit --no-fund --no-save --no-package-lock --registry=https://registry.npmjs.org xstate@5.19.2
  export NODE_PATH="$TMPDIR/oss/node_modules"
  python3 -B script/products/recovery.py "$VERIFY_TMP/target/swift/release/nemuoki" --compare-xstate | tee "$VERIFY_LOGS/comparison.jsonl"
'
```

- 今回は Python 検証依存も同じ専用領域に `uv --no-config --no-python-downloads pip install --only-binary=:all: --target "$TMPDIR/py" --python "$(pyenv which python3)" -r requirements-dev.txt` で置き、`PYTHONPATH="$TMPDIR/py"` を指定した。jsonschema 4.26.0、rfc3339-validator 0.1.4。
- `bash scripts/ci.sh ci` は XCTest 9件、生成型、適合37件・通信11件、上記のCLI検査、ZIP内容とREADME例に合格。`bash -n scripts/ci.sh` と `actionlint .github/workflows/ci.yml`（1.7.12）も通過。初回の YAML 構文エラーは pip 引数を引用して修正した。SwiftPM は native 指定の非推奨警告あり。GitHub Actions の実行、ブランチ保護と親側の統合はこの結果に含めない。
- 初回のZIP試験では8ファイルを展開して入力例から observe と残数2を確認し、再作成が既存ファイルを上書きせず失敗することも確認。後続のレビューで、配布時は親ディレクトリを含めリンクを拒否するよう変更した。初回に用いた `$VERIFY_TMP/target/swift/release` は SwiftPM が作るリンクなので、配布の再現には実体パスを取得する `bash scripts/ci.sh package` を使う。署名や公開用の成果物ではない。
- 検証領域 `/Volumes/Satechi/Codex/Verify/v-3bab80d3f37742b1`。研究run `nemuoki-ci-20261231-3bab80d3f37742b1` の集計は `/Volumes/Satechi/Codex/Research/nemuoki-ci-20261231-3bab80d3f37742b1/results/measurement.json`。入力ソースのハッシュ、npmの integrity、両実装の集計を収録。集計の SHA-256 は `4069ca460cf71582c982baf848ef134917f1133a5a00825d8283be5ca964c623`。

### E9 後の検査ツール修正

2026-12-31 JST。上のハッシュは比較時点の記録。後続の検査ツール修正後は競合試験を繰り返していない。Swift の判定・契約・比較用の XState の状態定義は不変。

改行なしで止まる合成CLIに対し旧 verify と bench は5.6秒の外側の監視で打ち切った。先に誤った schema を置いて同名の正解を続けても旧検査は37件・通信11件を通した。旧ZIPにはリンク先の合成データが入った。[共通の読取処理](../script/products/cli_io.py)と[同梱処理](../script/products/package_cli.py)を修正し、[回帰試験](../Tests/test_cli_tools.py)を追加。読取・計時経路が変わったため変更前後の所要時間を直接比較しない。
