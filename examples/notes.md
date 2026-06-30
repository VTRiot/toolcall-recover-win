# run-toolcall-recover — インシデント記録（記入見本）

復旧のたびに1件追記する。フォーマット: 日付 / 症状 / 推定原因 / 効いた手 / 予防策。
本体（SKILL.md / hook）への反映は run-toolcall-improve が行う（改善履歴は同スキルの history.md）。

> これは**書き方の見本**。実際の記録は `skills/run-toolcall-recover/notes.md` に追記する。

---

## 2026-06-09 — 初回（このスキルを作る契機になった崩壊）

- **症状**: 返信の地の文に `court` という語＋invoke タグ・parameter タグがそのまま出力された。「Your tool call was malformed and could not be parsed」が複数回連続。Edit/Write が適用されず（grep で未反映を確認）、同じ編集を何度も出し直す事態に。
- **推定原因**: 直前のツール結果が文字化け（file-state メッセージの混線・コマンドのエコーバック・無関係タグの混入）し、文脈が汚染された。その結果、次トークン生成が正規の function-call 前置ではなく、壊れた前置トークン `court` を吐く方向に脱線した。malformed なのでパーサが弾き、残骸が地の文に表示された。
- **効いた手**:
  1. ツール呼び出しを**正規 function-call 形式で出し直す**（`court` や生タグを付けない）。これが通れば即復旧。
  2. 推論前提が化けた結果に依存していた箇所は、`grep`/単一 `Read` など**最小のクリーンな呼び出し**で ground truth を取り直す。
  3. 大量出力や連続ツール呼び出しを避け、1コマンドずつ確認しながら進める。
- **予防策（判明分）**:
  - 地の文に invoke/parameter タグを手書きしない（常に正規チャネル）。
  - 化けた結果を根拠に推論を続けない。まず最小再確認。
  - `Stop`/`SubagentStop` hook で最終メッセージの生マークアップを検出し block→再生成（block 上限まで粘る）。
- **未解決**: 根本原因の「ツール結果文字化け」は環境側の事象でスキル/hook では防げない。検知・粘り強い復旧で被害を抑えるのみ。

## 2026-06-10 — hook 検証と「表示前検知」の限界（Windows / PowerShell 版）

- **検証結果**: `detect-toolcall-leak.ps1` を合成 transcript で確認。回帰テスト 43/43 PASS（nam 6パターン + 除外強化 + block 上限 + ∞ + race）。
- **テスト時の罠（PS 版固有）**:
  1. **BOM**: Windows PowerShell 5.1 は BOM 無し UTF-8 を ANSI(cp932) と誤読し、日本語文字列リテラルが壊れてパース不能になる（silent fail）。→ ランタイム .ps1 は ASCII-only にし、日本語は `hooks/messages/*.txt` へ外部化。テストの日本語 fixture は `tools/ensure-bom.ps1` で BOM を付ける。
  2. **List のアンロール**: 関数が `List` を返すと StrictMode 下で単一要素時に scalar 化する。呼び出し側は `@(...)` で配列化して `.Count` を取る（カンマ演算子は使わない＝@() が包んで Count が常に 1 になる）。
- **設計上の確定事項（重要）**: 「ユーザー表示前」に hook で止めることはできない。漏れは malformed tool call で、パース失敗ゆえ PreToolUse は発火せず、テキストは既にストリーム表示済み。Stop/SubagentStop が最速の捕捉点（事後）。この限界を「直す」変更は提案しない。
