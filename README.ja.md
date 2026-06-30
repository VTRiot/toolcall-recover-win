# toolcall-recover-win

[`nam-tech-studio/toolcall-recover`](https://github.com/nam-tech-studio/toolcall-recover)（MIT）の
**Windows ネイティブ（PowerShell）再実装**。ツール結果の文字化けで生のツール呼び出しマークアップ
（court 前置トークン / `invoke`・`parameter` タグ / `function_calls` ラッパ）が地の文へ漏れる
**ツールコール汚染**（→ *malformed tool call* の連発ループ）の**被害を抑制**する Claude Code プラグイン。

> English: see [README.md](README.md).

本リポジトリは本家の設計に基づく **Windows ネイティブ再実装（derived from）** です。設計・着想は
本家プロジェクトに全面的な敬意を表します。

## 何を解決するか

ツール結果が壊れる（文字化けする）と、モデルが生のツール呼び出しマークアップを可視の回答へ
吐き出すことがある。以降のターンでも malformed なツール呼び出しを出し続け、セッションが汚染される。
`Stop` / `SubagentStop` hook がターン末に直近のアシスタント発話を検査し、漏れを検知したら
**block して綺麗な再生成を促す**。これを設定した上限まで繰り返す。

**正直な限界**：これは**事後**の被害抑制です。Stop hook が走る時点で漏れは一度表示済み＝hook は
ターン末の網であり、表示前フィルタではありません。根因は環境側で、本プラグインは被害範囲を狭めるだけです。

## なぜ Windows ネイティブ版が要るか

本家は `bash`+`jq`。Windows ネイティブの Claude Code では実問題（Claude Code issue #21847 / #21878、
`jq` 不在、CRLF）に当たる。本実装は **PowerShell のみ・bash/jq 非依存**で、hook を *args 形式*
（`powershell.exe -File`）で登録して #21847 / #21878 を回避する。

## 本家からの変更点（3層整理）

| # | 機能 | 本家との関係 | デフォルト挙動 | 扱い |
|---|------|------|------|------|
| 1 | **block 上限**（既定100・選択式・∞も可） | 本家はクリーンまで**無限 block** | 既定100で打ち切り（本家は∞） | **本家から変えた核**。公開本体。 |
| 2 | **検知感度ノブ**（`sensitive` / `tiered` / `cooccurrence`） | 本家は単独署名検知のみ | **`sensitive`＝本家同等** | 公開本体。`tiered` / `cooccurrence` は**オプトイン**の誤検知低減。 |
| 3 | **handoff / session-id 連携** | 本家に無し | 上限到達時のみ発動（∞なら無発動） | **オプション付加**。本体は汎用の引き継ぎメモ生成のみ。 |

- **層1** が唯一の意図的な挙動変更：無限 block ではなく有限・ユーザー選択の打ち切り。`65535` 以上に
  すれば本家同等の∞挙動。
- **層2** は**既定で本家同等**（`sensitive`）。誤検知を絞りたいときだけ `tiered` / `cooccurrence` を
  **オプトイン**で選ぶ。
- **層3** は**オプションの利便機能**：**無くても本家同様に動く**。上限到達時に汎用の「新セッション
  引き継ぎメモ」を書ける。`session-id` は Claude Code が標準で持つ情報。session-id ベースの自動引き継ぎ
  環境があれば組み合わせて使えるが、**本体はそうした環境に一切依存しない**。

## 動作要件

- Windows **PowerShell 5.1**（`powershell.exe`）。`bash` / `jq` 不要。

## 導入（GitHub 経由）

```
claude plugin marketplace add VTRiot/toolcall-recover-win --scope user
claude plugin install toolcall-recover-win@toolcall-recover-win --scope user
```

## 撤退（アンインストール）

- **A — user scope install:**
  ```
  claude plugin uninstall toolcall-recover-win@toolcall-recover-win --scope user
  ```
  任意で `claude plugin marketplace remove toolcall-recover-win`（記録保持は `--keep-data`）。
- **B — `--plugin-dir` 起動:** そのフラグを付けずに起動するだけ／セッション内 `/plugin uninstall`。

## 設定（block 上限 / 検知感度）

方法は2通り。どちらも同じ `config.json` を編集する。

### 推奨：ランチャ（[適用] クリックで完結）

```
powershell -NoProfile -ExecutionPolicy Bypass -File tools\open-config-ui.ps1
```

もしくは **`tools\open-config-ui.bat`** をダブルクリック（デスクトップショートカットを作れば1クリック）。
`http://127.0.0.1`（secure context）で設定ページを配信し、`config.json` を自動検出。値を変えて
**[適用]** を押すと書き込まれて完了。

> File System Access API は `file://` ページでは動かないため、ブックマークした `file://` ページでは
> その場保存ができません。localhost 配信が1クリック保存を確実にする鍵で、これがランチャの存在理由です。

### フォールバック：ページを直接開く（`file://`）

`ui\block-limit.html` をブックマークして直接開く。値を変え、**[PowerShell コマンドをコピー / Copy
PowerShell command]** を押し、端末に貼って実行すると `config.json` に書き込める。（**JSON をコピー**して
自分で貼り付けてもよい。）

### `config.json` はどこ？

場所は導入方式で変わる（user scope install と `--plugin-dir` で plugin-id が異なる）。ランチャは
`state\runtime-info.json` の `config_path` から自動検出する。手で探すなら候補は：

```
%USERPROFILE%\.claude\plugins\data\toolcall-recover-win-toolcall-recover-win\config.json   （user scope install）
%USERPROFILE%\.claude\plugins\data\toolcall-recover-win-inline\config.json                 （--plugin-dir）
%USERPROFILE%\.claude\toolcall-recover\config.json                                          （既定 / 環境変数）
```

スキーマ：

```json
{ "blockLimit": 100, "sensitivity": "sensitive", "debugFireLog": true, "lang": "en" }
```

`lang`（`"en"` | `"ja"`、既定 `"en"`）は hook が実行時に出すメッセージの言語を選びます。
設定 UI の言語ラジオはこの同じフィールドを編集するため、UI で選んだ言語がそのまま hook の
メッセージ言語になります。`lang` が無い／不正な値のときは `"en"` にフォールバックします。

## スキル

- **`run-toolcall-recover`** — 出力が崩れ始めたその場で復旧し、notes を記録。
- **`run-toolcall-improve`** — 記録した notes をパターン改善へ蒸留。
- **`run-toolcall-handoff`** — block 上限到達時に新セッション引き継ぎメモを生成。

## block 上限（uint16）

既定 `100` / 有限の最大 `65534` / **`65535` 以上 = ∞（無制限・本家挙動）**。負数・非整数・非数は
`100` に丸める。カウントは**セッション単位の連続 block**で、クリーン Stop でリセット。

## 検知感度

`sensitive`（既定・単独署名で block＝本家同等）／`tiered`（高信頼署名は単発・裸タグは共起）／
`cooccurrence`（常に2署名以上）。誤検知低減はオプトイン。

## 免責

MIT ライセンス・**AS IS**。検知は事後であり、表示前に漏れを止めることはできません。根因は環境側で、
本プラグインは被害抑制のみを行います。

## 貢献者向けメモ（エンコーディング）

ランタイム `.ps1` は意図的に **ASCII-only**。Windows PowerShell 5.1 は BOM 無し UTF-8 を ANSI
コードページとして読み、非 ASCII 文字列リテラルを壊して**パース不能（サイレント停止）**になり得る。
ユーザー向け日本語は `hooks\messages\*.txt` に置き、明示 UTF-8 デコーダで読む。

## クレジット

- 作者: **Raio@HRD** — https://x.com/Raio_aidev
- オリジナル設計: [`nam-tech-studio/toolcall-recover`](https://github.com/nam-tech-studio/toolcall-recover)（MIT）

## ライセンス

MIT — [LICENSE](LICENSE) 参照。本プロジェクトは `nam-tech-studio/toolcall-recover`（MIT）に由来し、
本家の帰属表示は `LICENSE` に保持している。
