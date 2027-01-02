# E20　工程間の手数・反復と長期復帰

2027-01-02 JST。NemuOkiは単一の決定的な状態遷移を提供する。モデルや外部操作は実行せず、範囲・保存・工程・承認・配達はホストが担う。論文は主に公開摘要、レポートは公開本文を確認した。以下は公開資料の確認と合成試験であり、実運用の成果ではない。

## 原資料と担当範囲

| 資料 | 確認内容と判断 |
| --- | --- |
| [講演](https://youtu.be/hUCn9ZnXujQ)、[講演録](https://ai.engineer/talks/hUCn9ZnXujQ-build-coding-agent-harness-from-empty-loop)、[筆者の記事](https://tej.as/blog/how-to-build-a-coding-agent-harness) | 講演録はモデル呼出数・トークン数のタスク予算と操作可否を別に扱う。上限に達する実演は明確に完了していない。講演録と記事を確認し、動画そのものは取得できなかった。NemuOkiのobserve/reconcile手数をモデル・トークン全体の予算と混同しない |
| [過程評価論文](https://arxiv.org/abs/2610.01833) | 要約上は最終数値が合っても経路違反があった。各段の出力・消費・参照と独立した確定履歴の検査を採用。論文の比率を製品の実績としない |
| [ST-WebAgentBench](https://arxiv.org/abs/2410.06703) | ルールを満たした完結と違反を含む完結を分ける。工程規則と権限の評価はホストの担当。単体のreplay成功だけで業務完結を認めない |
| [Governance by Construction](https://arxiv.org/abs/2605.20874)、[IBM社内方針の論文](https://research.ibm.com/publications/towards-enforcing-company-policy-adherence-in-agentic-workflows) | 複数の実行段階で方針を検査する考えを採用。方針・承認と実際の操作はホストで行い、再開判断を承認にしない |
| [OpenAPI tool contracts](https://developer.ibm.com/tutorials/agent-harness-engineering-openapi-tool-contracts/) | ツール境界の契約を参照。公開v1と入力・出力の検査を維持し、OpenAPIや新規依存の導入は見送り |
| [Plan to Action](https://arxiv.org/abs/2604.12147) | 計画の遵守と結果の関係を調査。工程追加が常に有効とは限らない。周期だけで強制停止する案は採らず、確定した進捗と不明を区別 |
| [異種ソースの文脈検索](https://research.ibm.com/publications/efficient-context-retrieval-for-data-centric-agents-over-heterogeneous-sources) | 指定ページを取得できず内容未確認。検索はホストの担当として保留し、性能比較に使わない |
| [AssetOpsBenchのIBM記事](https://research.ibm.com/blog/asset-ops-benchmark)、[一次論文 v4](https://arxiv.org/abs/2506.03828v4) | 記事は取得できなかった。論文の摘要は産業業務に基づく140件超の質問と模擬IoT環境、方式ごとの評価を説明する。業務別評価は統合側で検討し、模擬環境の成績を実運用の復旧率としない |
| [Measuring Agents in Production](https://proceedings.mlr.press/v306/pan26a.html)、[ITBenchの記事](https://research.ibm.com/blog/it-agent-benchmark)、[一次論文 v1](https://arxiv.org/abs/2502.05352v1) | 運用上の信頼性と現実的課題の評価を参照。ITBenchの摘要はSRE・CISO・FinOpsの94シナリオを説明する。NemuOkiで実行しておらず、運用の完結率やコストは単体の合成再生から推定しない |
| [IBMの利益レポート](https://www.ibm.com/thought-leadership/institute-business-value/jp-ja/report/agentic-ai-profits)、[拡大の指針](https://www.ibm.com/thought-leadership/institute-business-value/report/scale-agentic-ai)、[業務運用](https://www.ibm.com/thought-leadership/institute-business-value/report/agentic-ai-enterprise-operations) | 業務成果と導入条件を評価対象とする方向を参照。アンケート値を単体の性能として使わない。実運用効果は未測定 |
| [IBMの評価解説](https://www.ibm.com/jp-ja/think/topics/ai-agent-evaluation)、[実行ハーネス](https://www.ibm.com/think/insights/beyond-conversational-ai-why-forward-deployed-engineers-need-harness-for-real-execution)、[評価ワークフロー](https://developer.ibm.com/learningpaths/watsonx-orchestrate-agentops/agent-evaluation-workflows/) | 最終回答だけでなく工程と失敗を確認する。成功・保留・違反を分ける。ホストの実業務指標は欠測を明示 |
| [CUGA](https://research.ibm.com/blog/cuga-agent-framework)、[BeeAI](https://research.ibm.com/blog/ai-agent-reliability-beeai) | 計画と実行の制約、失敗時の可観測性を参考にする。各フレームワークの導入は本製品に不要 |

### 動画の公式概要と章立てに基づく補足

親チャットから共有された公開元の概要・章立てを判断材料にした。映像・音声の全編と字幕は取得していない。時刻は共有情報であり、この単体チャットでの動画再生による確認ではない。

| 動画 | 共有された該当箇所 | NemuOkiへの判断 |
| --- | --- | --- |
| [講演](https://youtu.be/hUCn9ZnXujQ) | 26:26 予算・権限、42:19 工程、45:50 ローカルGranite | P0は既存判断を維持。v1の観測・照合手数とホストの全工程・モデル予算を分ける。モデルは本製品に不要 |
| [Ui3NfHhkhZI](https://youtu.be/Ui3NfHhkhZI) | 02:31 手順の段階読込、04:07 別文脈での委任、10:08〜12:00 方式比較 | P2の段階読込はホスト側の候補。根拠や消費履歴の欠落から仕事を再開しない。独立した履歴照合を維持し、削減効果は未測定 |
| [NdrSPm6NCdk](https://youtu.be/NdrSPm6NCdk) | 18:30 採点器の偏り、21:11 人の判定との校正 | P1の評価は確定事実を受け取る既存診断を維持。採点器の校正はホスト側で、未校正の評価を進捗確定にしない |
| [BwXremQ-i6I](https://youtu.be/BwXremQ-i6I) | 04:35〜07:32 誤情報、注意分散、ツール混同、矛盾 | P2の文脈整理はホスト担当。経過履歴の省略に基づく未照合の解除や再送は不採用。品質・費用は未測定 |
| [oWVmQDqZ7tw](https://youtu.be/oWVmQDqZ7tw) | 28:51 重大反例の保持、1:00:04 経路評価 | P0の経路検査とP1の反例保持を維持。最終状態が同じでも確定経路との違いを拒否する既存回帰を使う |
| [iZX6d0OdZys](https://youtu.be/iZX6d0OdZys) | 03:56 ツール実行記録 | P0の各段の結果・操作参照・消費の記録検査を維持。記録の真正性と保存はホストが保証する |
| [Ons1Fv3IE4U](https://youtu.be/Ons1Fv3IE4U) | MCPと業務連携 | 接続と権限はホスト担当。P0のv1境界にMCPを追加しない。実環境の配送は未測定 |
| [ZVPlLaehjLk](https://youtu.be/ZVPlLaehjLk) | フレームワーク選定 | P2は既存のSwift判定を維持。単体のフレームワーク追加は、具体的な利用先・負荷と比較条件が揃うまで見送る |

公式概要から確認できる範囲ではP0〜P2の採否を変更しない。全編視聴、実データや複数環境での性能は未検証。動画の本文と、取得できなかった異種ソース検索ページは参照可能になった時点で再評価する。

## 反例と採否

| 優先度 | 合成試験・比較 | 採否と限界 |
| --- | --- | --- |
| P0 工程をまたぐ予算 | [今回の回帰](../Tests/NemuOkiTests/ReplayTests.swift)で、同じ終状態・残数に至る異なる2履歴は各々の復旧検査に合格するが、確定履歴との継続検査は改変をstaleで拒否。途中で残数を2に戻した履歴もstale | 既存の連続区間検査を採用。ホストが全工程のモデル・ツール・時間・費用の枠と消費を別に一括確定。v1の手数だけでは総枠を保証できない |
| P1 無限反復・停滞 | [E19](harness-evaluation.md)の7件で無進捗・進捗あり・不明と元操作を区別。周期だけで全停止する基準は2件を誤停止候補にする | 確定された進捗に基づく既存診断を採用。履歴が欠ければ未知として保留。反復診断で未照合を消さない |
| P2 長期実行 | [E15](scheduling.md)の合成1,000件・12条件を再実行。回復時刻45・120・210秒の各条件で後半への分散は1,000/1,000件が解消し、最大124件/秒。固定32秒は最大1,000件/秒。早い回復を遅らせる代償あり | 既存のread-only照会間隔と境界付き履歴検査を限定採用。実端末・実負荷・長期費用は未測定。検索・計画・モデル最適化はホスト側 |

自動再送や予算の自動補充は採用しない。ホストが元操作・確定版・消費と未配達を復元できない場合は保留する。再検討では同じ独立採点版で正常・停滞・異なる経路・応答喪失を再生し、誤完了・余分な操作・予算超過を各0に保つ。330シナリオの成果物・権限・実運用評価は統合担当が実施する。

```sh
~/.local/bin/verify-tmp run "$V" swift test -c release --build-system native \
  --disable-automatic-resolution --jobs 1 --scratch-path "$V/target/swift" \
  --filter ReplayTests.testSameFinalStateDoesNotConcealDifferentPathOrBudgetRefill
```

P2の再現は[scheduling.md](scheduling.md#再現手順)の `delay.swift` のビルドと実行を使う。今回の条件別の数値は研究領域 `nemuoki-e20-2b1d6cb9b412422f/results/measurement.json` に保存する。
