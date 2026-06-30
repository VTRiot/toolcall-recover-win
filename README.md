# toolcall-recover-win

A Windows-native (PowerShell) re-implementation of
[`nam-tech-studio/toolcall-recover`](https://github.com/nam-tech-studio/toolcall-recover) (MIT).
It is a Claude Code plugin that mitigates **tool-call pollution** — when a garbled tool result
causes raw tool-call markup (court-prefix tokens, `invoke`/`parameter` tags, `function_calls`
wrappers) to leak into the assistant's prose, which can spiral into repeated *malformed tool call*
loops.

> 日本語版は [README.ja.md](README.ja.md) を参照してください。

This repository is a **Windows-native re-implementation (derived from)** the original. Full credit
to the upstream project for the design and approach.

## What it solves

When a tool result is corrupted (mojibake), the model can echo raw tool-call markup into its visible
answer. Subsequent turns may keep emitting malformed tool calls, polluting the session. A
`Stop` / `SubagentStop` hook inspects the last assistant message at end-of-turn; if it detects
leaked markup, it **blocks and forces a clean regeneration**, and keeps doing so up to a configurable
limit.

**Honest limitation:** this is *after-the-fact* damage mitigation. The leak has already been
displayed once by the time the Stop hook runs — the hook is the end-of-turn safety net, not a
pre-display filter. The root cause is environment-side; this plugin reduces the blast radius.

## Why a Windows-native version

The upstream is `bash`+`jq`. On Windows-native Claude Code that path hits real problems (Claude Code
issues #21847 / #21878, missing `jq`, CRLF). This port is **PowerShell-only, no bash/jq**, and
registers its hooks in *args form* (`powershell.exe -File`) to avoid #21847 / #21878.

## Differences from upstream (3 layers)

| # | Feature | Relation to upstream | Default behavior | Status |
|---|---------|----------------------|------------------|--------|
| 1 | **Block limit** (default 100, selectable, infinite possible) | Upstream blocks **infinitely** until clean | Stops at 100 by default (upstream is infinite) | **The core change.** Shipped in the plugin body. |
| 2 | **Sensitivity knob** (`sensitive` / `tiered` / `cooccurrence`) | Upstream detects on a single signature only | **`sensitive` = upstream-equivalent** | Shipped. `tiered` / `cooccurrence` are **opt-in** false-positive reduction. |
| 3 | **Handoff / session-id** | Not present upstream | Fires only when the limit is reached (never if infinite) | **Optional add-on.** The body just generates a generic new-session handoff memo. |

- **Layer 1** is the one deliberate behavioral change: a finite, user-chosen cap instead of infinite
  blocking. Set it to `65535` or higher for upstream-identical infinite behavior.
- **Layer 2** is **upstream-equivalent by default** (`sensitive`). Opt into `tiered` or
  `cooccurrence` only if you want to suppress false positives.
- **Layer 3** is an **optional convenience**: it **works just like upstream without it**. When the
  block limit is reached it can write a generic "new-session handoff memo". `session-id` is standard
  Claude Code information; if you run an orchestration environment (e.g. a session-id-based
  auto-handoff setup), you can combine it — but nothing here depends on such an environment.

## Requirements

- Windows **PowerShell 5.1** (`powershell.exe`). No `bash`, no `jq`.

## Install (via GitHub)

```
claude plugin marketplace add VTRiot/toolcall-recover-win --scope user
claude plugin install toolcall-recover-win@toolcall-recover-win --scope user
```

## Uninstall

- **A — installed at user scope:**
  ```
  claude plugin uninstall toolcall-recover-win@toolcall-recover-win --scope user
  ```
  Optionally also `claude plugin marketplace remove toolcall-recover-win`
  (keep recorded data with `--keep-data`).
- **B — ran with `--plugin-dir`:** just start Claude Code without that flag, or run
  `/plugin uninstall` inside the session.

## Configure (block limit / sensitivity)

There are two ways. Both edit the same `config.json`.

### Recommended: the launcher (one Apply click)

```
powershell -NoProfile -ExecutionPolicy Bypass -File tools\open-config-ui.ps1
```

or just double-click **`tools\open-config-ui.bat`** (make a desktop shortcut to it for one-click
access). It serves the settings page on `http://127.0.0.1` (a secure context), auto-detects your
`config.json`, lets you change the values, and writes them when you click **Apply** — done.

> The File System Access API does **not** work from a `file://` page, so a bookmarked `file://`
> page cannot save in place. Serving over localhost is what makes one-click save reliable, which is
> why the launcher exists.

### Fallback: open the page directly (`file://`)

Bookmark and open `ui\block-limit.html` directly. Adjust the values, click **Copy PowerShell
command**, and paste it into a terminal to write `config.json`. (You can also just **Copy JSON** and
paste it into the file yourself.)

### Where is `config.json`?

Its location depends on the install method (the plugin-id differs between a user-scope install and
`--plugin-dir`). The launcher auto-detects it from `state\runtime-info.json` (`config_path`). If you
need it by hand, candidates are:

```
%USERPROFILE%\.claude\plugins\data\toolcall-recover-win-toolcall-recover-win\config.json   (user-scope install)
%USERPROFILE%\.claude\plugins\data\toolcall-recover-win-inline\config.json                 (--plugin-dir)
%USERPROFILE%\.claude\toolcall-recover\config.json                                          (default / env)
```

Schema:

```json
{ "blockLimit": 100, "sensitivity": "sensitive", "debugFireLog": true, "lang": "en" }
```

`lang` (`"en"` | `"ja"`, default `"en"`) selects the language of the hook's runtime
messages. The config UI's language radio edits this same field, so the language you
pick in the UI is the language the hook speaks. A missing or invalid `lang` falls back
to `"en"`.

## Skills

- **`run-toolcall-recover`** — recover in place when output starts leaking markup, and record notes.
- **`run-toolcall-improve`** — distill recorded notes into pattern improvements.
- **`run-toolcall-handoff`** — when the block limit is reached, generate a new-session handoff memo.

## Block limit (uint16)

Default `100` / finite max `65534` / **`65535` or higher = infinite (upstream behavior)**.
Negative / non-integer / non-numeric values fall back to `100`. The count is **consecutive blocks
per session** and resets on a clean Stop.

## Sensitivity

`sensitive` (default, blocks on a single signature — equivalent to upstream) /
`tiered` (high-confidence signatures fire alone, bare tags need co-occurrence) /
`cooccurrence` (always requires 2+ signatures). False-positive reduction is opt-in.

## Disclaimer

Provided under the MIT License, **AS IS**. Detection is after-the-fact and cannot stop a leak before
it is displayed. The underlying cause is environment-side; this plugin only mitigates the damage.

## Contributing notes (encoding)

Runtime `.ps1` files are **ASCII-only** on purpose: Windows PowerShell 5.1 reads BOM-less UTF-8 as
the system ANSI codepage, which corrupts non-ASCII string literals and can break parsing entirely
(silent failure). User-facing Japanese lives in `hooks\messages\*.txt` and is read with an explicit
UTF-8 decoder.

## Credits

- Author: **Raio@HRD** — https://x.com/Raio_aidev
- Original design: [`nam-tech-studio/toolcall-recover`](https://github.com/nam-tech-studio/toolcall-recover) (MIT)

## License

MIT — see [LICENSE](LICENSE). This project is derived from `nam-tech-studio/toolcall-recover` (MIT);
the upstream attribution is retained in `LICENSE`.
