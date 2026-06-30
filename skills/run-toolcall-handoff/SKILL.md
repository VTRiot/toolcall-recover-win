---
name: run-toolcall-handoff
description: ツールコール汚染で block 上限に到達した（hook が「上限到達・引っ越し推奨」を通知した）とき、または汚染で同一セッション継続が危険なときに発動。新セッションが検討/実装をシームレス再開できる「引っ越しセット」を生成する。
user-invocable: true
allowed-tools: Bash, Read, Write, Task
---

# run-toolcall-handoff — 引っ越しセット生成

block 上限到達＝**セッション文脈が汚染されている前提**。同一セッションで粘り続けても
脱線が増えるだけなので、**新セッションへ引っ越す**。本スキルは、新セッションが
**検討/実装をシームレスに再開**できる構造化ハンドオフ（引っ越しセット）を生成する。

## いつ発動するか

- detect hook が block 上限到達で `additionalContext`「上限到達・引っ越し推奨」を通知したとき
- 汚染が酷く、同一セッション継続が危険と判断したとき（手動起動）

## ハードルール（必読）

- **汚染/malformed 出力を一切引用しない**（priming-loop-recovery 準拠）。
- **推測で埋めない**。不確実は「未確定」と明記。
- **会話の生ログを貼らない**。正典は**ファイルへのパス参照**。
- 引っ越しセットには **発生元 CC 識別子（cc_session_id 等）を含める**（cc_session_id は CC が標準で
  持つ情報。新セッションの復帰を助ける任意項目）。これらは hook が cap-hit 時に記録した
  `state/cap-hits/<session>.jsonl` から**決定的に取得**する（推測しない）。

## 手順（orchestrated。実ファイル書込はサブエージェントへ隔離委譲）

### 1. 識別子付き骨格を生成（決定的）

同梱の生成スクリプトを実行する。最新の cap-hit 記録 + 環境から CC 識別子を埋めた骨格を
`<OutDir>`（既定 `<ProjectRoot>\handoff\`）に `handoff-<timestamp>-<sid8>.md` として出力する：

```
powershell -NoProfile -ExecutionPolicy Bypass -File skills\run-toolcall-handoff\new-handoff.ps1 -ProjectRoot "<プロジェクトルート>"
```

出力先を変えたい場合は `-OutDir "<パス>"` を付ける（既定は `<ProjectRoot>\handoff\`）。

出力された `HANDOFF_SKELETON: <path>` が引っ越しセットのパス。frontmatter の
cc_session_id / cc_project_root / cc_transcript_path / cc_host / cc_os_user は埋め済み。

### 2. 本文をクリーンな記憶から埋める（サブエージェントへ委譲）

骨格の本文プレースホルダ（目的 / 現在地 / 完了済み / 次操作 / 重要コンテキスト / 落とし穴 /
参照成果物）を埋める。**汚染文脈の暴走を避けるため、実編集は Task（general-purpose）へ委譲**する。
委譲指示に必ず含めること：

- 対象ファイルの絶対パス（手順1の出力）
- 埋める内容（各セクションに何を書くか）を**クリーンに要約して渡す**
- **制約**: 汚染/malformed 出力を引用しない／推測で埋めない／成果物は本文でなくパス参照／frontmatter の識別子は改変しない
- 完了後に変更点の要約を返すこと

### 3. 検証

- 出力ファイルを読み直し、frontmatter に **cc_session_id 等の識別子が埋まっている**ことを確認。
- 本文に汚染出力の引用が無いことを確認。
- 参照成果物のパスが実在することを確認。

### 4. 引っ越し

ユーザーに引っ越しセットのパスを報告し、新セッション起動を促す：

- `claude --resume <cc_session_id>`（同セッション復帰を試す場合）
- またはプロジェクトルートで新規 `claude` 起動 → 引っ越しセットを最初に読ませる

## Files in this skill

- `new-handoff.ps1` — 識別子付き骨格の生成（ASCII-only。cap-hit 記録 + 環境から決定的に取得）
- `handoff-template.md` — 引っ越しセットのテンプレート（UTF-8。フォーマット本体）

## Additional resources

- 復旧スキル: 同梱の `run-toolcall-recover`
- 検知 hook: `hooks/detect-toolcall-leak.ps1`（cap-hit を `state/cap-hits/<session>.jsonl` に記録）
