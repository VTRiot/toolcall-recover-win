# run-toolcall-improve — 改善履歴台帳（記入見本）

本体（recover SKILL.md / hooks の detect+lib / messages / このスキル）への反映を1件ずつ記録する。
手順1で読み、反映済みの教訓を二重反映しないための台帳。インシデント自体の記録は
`skills/run-toolcall-recover/notes.md`（純インシデントログ）にある。

> これは**書き方の見本**。実際の改善は `skills/run-toolcall-improve/history.md` に追記する。

---

## 2026-06-29 — Windows ネイティブ（PowerShell）再実装

nam-tech-studio/toolcall-recover（bash+jq）を Windows ネイティブで動かすため PowerShell へ移植。
主な改変:

- **hook 登録を args/exec 形式**に変更（`powershell.exe` を明示起動）。shell-form の `${CLAUDE_PLUGIN_ROOT}` バックスラッシュ崩壊（#21878）と `.sh` ファイル関連付け（#21847）を回避。
- **bash/jq 非依存**: transcript の JSONL 解析・最終 assistant text 抽出・block 判定を PowerShell に移植（`ConvertFrom-Json` の per-line try/catch で壊れた行をスキップ）。
- **block 上限（uint16）**を追加: 既定 100 / 有限最大 65534 / 65535=∞。連続 block をセッション単位でカウントし、上限到達で解放+記録+通知。
- **誤検知低減**: コードフェンス（```/~~~）・インラインコード除外を堅牢化（`lib/strip-fences.ps1`）。感度ノブ（sensitive/tiered/cooccurrence）を config 化。
- **race 安全**: 状態を session ごとファイル分割 + 排他ロック + atomic write。並走 CC でロストアップデートしない。
- **引っ越しセット**（`run-toolcall-handoff`）を追加: 上限到達時、発生元 CC 識別子付きの引っ越しセットを生成。
- **ASCII-only 規律**: ランタイム .ps1 は ASCII-only、日本語は `hooks/messages/*.txt` へ外部化（PS5.1 の BOM 無し UTF-8 誤読対策）。
