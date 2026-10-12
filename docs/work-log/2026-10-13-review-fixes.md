# 作業記録 2026-10-13 — Codex レビューと境界の修正

## 目的

初期実装 `0a98920`（2026-10-12、private リポジトリ https://github.com/Yumeno/add_grokcli の `main`）を Codex CLI（gpt-5.6-terra）でレビューし、確認できた Critical と Major を1回で直す。

## Issue

- なし（セッション内のレビューから修正）

## 経緯

### 1. 読み取り専用サンドボックスではリポジトリを読めなかった

`ask-codex-with-context` の wrapper を `-Model gpt-5.6-terra`、`-Cd` をこのリポジトリ、sandbox は既定の `read-only` で呼んだ。Codex は起動したが、リポジトリの読み取りと `rg`、PowerShell、cmd の起動がポリシーで拒否された、と返した。`[CODEX_WRAPPER_ERROR]` は出ていない。この回はレビューとして採用しない。

プロンプトへ JSON の引用符を埋め込んだ再呼び出しは、PowerShell が `-Timeout` の値を取り違えて wrapper の引数変換で失敗した。Codex は起動していない。

### 2. ソースを貼って再レビュー

`scripts/` の正本、installer、テスト、両ホストの SKILL.md、README、SECURITY、それにローカル Grok README の `streaming-json` 契約を UTF-8 のコンテキスト（約 121KB）にして再依頼した。ディスクは読ませない旨を書いた。モデルは gpt-5.6-terra。sandbox は `read-only`。ファイルは変更させていない。

Codex の指摘は次のとおり。行番号はレビュー時点（`0a98920`）のものである。

- Critical: 正常終了の `stopReason` が契約では `EndTurn` なのに、wrapper は `end_turn` だけを成功にしている。偽 grok も `end_turn` を既定にしており、欠陥を隠している。`scripts/grok-wrapper.ps1`、`scripts/grok-wrapper.sh`、`scripts/tests/fake-grok.ps1`。
- Major: 実装モードが `--tools` を渡さない。文書にある `task` と `todo_write` が残る。`--deny Bash` はツールの除去ではない。Windows では sandbox が強制されないので、実装モードも allowlist にすべき。
- Major: `--prompt-file` が `-p` の headless として `--tools` / `--disallowed-tools` / `--max-turns` を有効にするかは、提示した契約だけでは証明できない。
- Major: 検収が `.git/index` と `.git/logs` を見ていない。index を書き換えても、HEAD と列挙済みの保護ファイルが不変なら通過する。
- Minor: `Read-SessionStrict` は `ConvertFrom-Json` のあとで重複キーを見るので、パーサが畳んだ重複は検出できない。
- bash 固有: media 添付の拒否と、セッション lock がないことは既知の未実装。installer と同期スクリプトに Major / Critical は見当たらない。

ローカルの Grok README にある終端例は `{"type":"end","stopReason":"EndTurn",...}` で、`--tools` は allowlist と書かれている。Critical と、実装モードの allowlist、index / logs の3件はこの契約と一致するので採用した。`--prompt-file` が headless か、セッション JSON の重複キー、bash の未実装は、この回では直していない。

## 修正内容

修正コミットは `39c6c24`（2026-10-13 06:16 +0900）。35 files、+206 / -88。

| Pri | 項目 | 主担当ファイル |
|---|---|---|
| Critical | `EndTurn` と `end_turn` の両方を成功にする。偽 grok の既定を `EndTurn` にする | `scripts/grok-wrapper.ps1`, `scripts/grok-wrapper.sh`, `scripts/tests/fake-grok.ps1` |
| Major | 実装モードに `--tools read_file,grep,list_dir,search_replace` を追加する。質問と実装の denylist に `task` と `todo_write` を加える | `scripts/grok-wrapper.ps1`, `scripts/grok-wrapper.sh` |
| Major | 検収の保護対象に `.git/index` と `.git/logs/**` を加える。`.git/objects` は走査しない | `scripts/grok-verify.ps1`, `scripts/grok-verify.sh` |
| — | bash 版の検収が hooks / refs を保護対象と書きながら走査していなかったので、index、hooks、refs、logs を走査する | `scripts/grok-verify.sh` |
| — | 実装モードの許可ツールと、`--prompt-file` が未確認であることを README と両方の `grok-implement` SKILL に書く | `README.md`, `.claude/skills/grok-implement/SKILL.md`, `.agents/skills/grok-implement/SKILL.md` |

`tools/sync-skill-scripts.ps1` でスキル同梱分へコピーした。編集した `*.ps1` は UTF-8 BOM を付け直した。

## テスト

偽の `grok.cmd` に対する PowerShell 単体テストを、この修正のあと個別に実行した。

| テスト | 結果 |
|---|---|
| `scripts/tests/test-wrapper.ps1` | OK 18（`end turn aliases` を追加） |
| `scripts/tests/test-verify.ps1` | OK 5（index の `git add` と `.git/logs/HEAD` の改変を追加） |
| `scripts/tests/test-implement.ps1` | OK 4 |
| `scripts/tests/test-install.ps1` | OK 3 |
| `scripts/tests/test-skill-bundles.ps1` | skill scripts are in sync |

実通信の E2E はしていない。bash 版の自動テストも実行していない。

## 未対応 / 残課題

- `--prompt-file` が `-p` と同じ headless としてツール制限を有効にするかは未確認。有効でない場合、Windows では allowlist も denylist も効かない。
- セッション JSON の重複キーは検出できない。
- bash 版は media 添付を拒否し、セッション lock がない。自動テストは未実行。
- `.git/objects` の全走査はしない。
- 実装モードの編集ツールは文書にある `search_replace` に限る。別の作成用ツールが必要かは E2E で見ていない。
