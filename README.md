# add_grokcli

Claude Code、Codex、Antigravity CLI から Grok CLI (`grok`) へ質問、レビュー、実装委任を行うための Agent Skills です。

> Agent Skills to delegate questions, code reviews, and implementation tasks to Grok CLI from Claude Code, Codex CLI, or Antigravity CLI. Documentation is in Japanese.

これは開発着手時点の実装です。実通信の E2E はまだ行っていません。自動テストは Grok を起動せず、偽の `grok` で wrapper の引数と出力契約を確認します。

## 提供するスキル

| スキル | 用途 |
| --- | --- |
| `ask-grok` | コンテキストなしの質問、セカンドオピニオン |
| `ask-grok-with-context` | テキスト、画像、diff を添えたレビューや監査 |
| `grok-implement` | clean な Git リポジトリでの実装委任と独立検収 |
| `list-grok-models` | `grok models` と wrapper の保存設定の確認 |
| `set-grok-model` | wrapper の既定モデルの保存、確認 |

`ask-*` は読み取り専用です。`grok-implement` だけがファイル編集を許し、ユーザーが明示的に実装委任した場合に限って起動します。

## 前提

- Grok CLI (`grok`) がインストールされ、認証済みであること
- Windows PowerShell 5.1+、または bash と python3
- 実装委任では対象が Git リポジトリで、開始時点の worktree が clean であること

## 構成

- `.agents/skills/`: Codex 向け正本。frontmatter は `name` と `description` のみ。Antigravity CLI への導入もこのコピーを使う。
- `.claude/skills/`: Claude Code 向け。`disable-model-invocation: true` を付ける。
- `scripts/`: 開発用正本。
- `*/skills/<skill>/scripts/`: 配布用コピー。`tools/sync-skill-scripts.ps1` で同期する。

Grok は `%USERPROFILE%\.claude\skills` と `%USERPROFILE%\.agents\skills` を自分のスキルとして読む。このリポジトリを Claude Code または Codex にグローバルインストールすると、Grok のセッションからも同じスキルが見える。Antigravity CLI の配置先 `%USERPROFILE%\.gemini\antigravity-cli\skills` は Grok の探索対象ではない。Grok 用の installer は置かない。

## インストール

配置先は各 installer の第1引数、または PowerShell の `-DestinationRoot` で変えられる。管理対象の5スキルだけを更新し、ほかのスキルは消さない。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\install-for-codex.ps1
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\install-for-claude-code.ps1
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\install-for-antigravity.ps1
```

```bash
bash scripts/install-for-codex.sh
bash scripts/install-for-claude-code.sh
bash scripts/install-for-antigravity.sh
```

モデル既定値は `~/.grok/config.toml` に書かない。既定の共有ファイルは次である。

```text
%USERPROFILE%\.agents\add_grokcli\grok-wrapper.conf
```

優先順位は `-Model` / `--model`、`GROK_WRAPPER_MODEL`、上記ファイル、Grok CLI の既定。

## 呼び出し契約

プロンプトは引数に展開しない。wrapper が UTF-8 の一時ファイルを作り、`grok --prompt-file` で渡す。headless は標準入力をプロンプトとして読まない。

質問モードは `--permission-mode dontAsk`、`--sandbox read-only`、`--tools read_file,grep,list_dir`。実装モードは `--permission-mode acceptEdits`、`--sandbox workspace`、`--tools read_file,grep,list_dir,search_replace`、`--deny Bash`。どちらも `--yolo`、`--always-approve`、`--continue`、Web 検索、サブエージェント、シェル、`task`、`todo_write` を渡さない。コードだけの実装では画像生成と動画生成も渡さない。仕様が画像生成、画像編集、動画生成、動画編集を含むときだけ、実装モードは Imagine の4ツールを追加する。呼び出し元は、仕様を書く前にスキル同梱の `references/imagine.md` を読む。正本は `docs/references/imagine.md`。生成ファイルはセッションディレクトリに残るので、helper のあとで `grok-artifact` がリポジトリへ取り込む。語句が無いときは `-AllowMedia` / `--allow-media` を付ける。正常終了の `stopReason` は `EndTurn` と `end_turn` の両方を成功とする。`thought` イベントは回答に混ぜない。

`--sandbox` のカーネル強制は Linux と macOS にある。Windows では適用できず、警告のあと制限なしで動く。この端末での実効境界はツールの allowlist と denylist である。Grok の README は `--tools` と `--disallowed-tools` を headless の `-p` に限って有効と書いている。この wrapper はプロンプトを `--prompt-file` で渡す。これが `-p` と同じ headless としてツール制限を有効にするかは、実 CLI では未確認である。

継続に使うセッション ID は UUID だけを受け付ける。タイトルでの `--resume` と、引数なしの `--resume` / `--continue` は使わない。

失敗は stdout の `[GROK_WRAPPER_ERROR]` で示す。ツールの開始と完了は stderr の `GROK: tool=...` 行である。

## 実装委任

Grok の headless はシェルを実行できるが、この helper はシェルを渡さない。テストは呼び出し元が実行する。helper は実行前後の Git 状態を比較し、HEAD、ブランチ、保護ファイル（`.git` の設定、index、logs、hooks、refs、`.env`、鍵）の変化を失敗にする。`.git/objects` の全走査はしない。作業ツリーの変更はロールバックしない。

## テスト

```powershell
Get-ChildItem scripts\tests\test-*.ps1 | ForEach-Object {
    powershell -ExecutionPolicy Bypass -NoProfile -File $_.FullName
}
```

bash 版の wrapper は media 添付を受け付けない。添付があるときは PowerShell 版を使う。bash 版の実装委任にはセッション lock がまだない。bash 版の自動テストはこの着手時点では回していない。

## まだやらないこと

- 認証を伴う E2E
- 画像生成物の取り込み
- bash 版の media staging
- Grok の対話 TUI への相乗り
