# add_grokcli

Claude Code、Codex、Antigravity CLI から Grok CLI (`grok`) へ質問、レビュー、実装委任を行うための Agent Skills です。

> Agent Skills to delegate questions, code reviews, and implementation tasks to Grok CLI from Claude Code, Codex CLI, or Antigravity CLI. Documentation is in Japanese.

これは開発初期の実装です。実 Grok（v1.0.50）での E2E は、2026-10-13 に次を確認しました。ask モードの応答（`read_file, list_dir, grep` のみがツール一覧に出て、`search_tool` / `use_tool` は出ない）。コードのみの implement（`search_replace` で新規ファイルを作成でき、検収は `[GROK_VERIFY_OK]`）。`Read` の deny の発火（`.env` の `read_file` が `Denied by permission policy` で拒否される）。ディレクトリ単位の deny（`Read(**/.git)`）が `list_dir` に効くこと（`**/.git/**` だけでは `list_dir .git` が通る）。`grep` が `Read(**/*.pem)` を尊重すること。ask と implement の回では、`prompt_context.json` の `agents_md_files` が空で、`Claude.md` は送られなくなった。画像生成つきの implement は 07:35 の1件です。media 付きの継続や ask の media は未確認です。2026-12-06 には Grok 1.0.104 で、ask の読み取り、拒否の形、`-AllowCommand`、`-AllowWeb`、dangerous、実装委任と、`.git` と `.claude` への書き込み拒否を再確認しました（詳細は `docs/work-log/2026-12-06-real-grok-recheck.md`）。自動テストは Grok を起動せず、偽の `grok` で wrapper の引数と出力契約を確認します。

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
- 実装委任では対象が現在の作業ディレクトリの Git リポジトリ（ユーザーが作業中のプロジェクト）で、開始時点の worktree が clean であること。委任のためにリポジトリを新規作成しない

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

質問モードは `--permission-mode dontAsk`、`--sandbox read-only`、`--tools read_file,grep,list_dir`。実装モードは `--permission-mode acceptEdits`、`--sandbox workspace`、`--tools read_file,grep,list_dir,search_replace`、`--deny Bash`。どちらも `--yolo`、`--always-approve`、`--continue`、Web 検索、サブエージェント、シェル、`task`、`todo_write` を渡さない。コードだけの実装では画像生成と動画生成も渡さない。仕様に操作行があるときだけ、実装モードは Imagine の4ツールを追加する。呼び出し元は、仕様を書く前にスキル同梱の `references/imagine.md` を読む。正本は `docs/references/imagine.md`。生成ファイルはセッションディレクトリに残るので、helper のあとで `grok-artifact` がリポジトリへ取り込む。Imagine の解禁は、仕様の行頭の `操作: 画像生成`（`画像編集`、`動画生成`、`動画編集` も可）の形式の行だけで判定する。本文の語句では解禁しない。`-AllowMedia` / `--allow-media` は Imagine ツールを付けるだけの強制スイッチである。委任先は操作行が無い依頼では生成しない（safety 第12項）ので、通常は使わず、操作行を書く。テストや helper 側の判定を迂回したいときの手段として残す。正常終了の `stopReason` の実値は `end_turn` で、旧例の `EndTurn` も成功として受け付ける。`thought` イベントは回答に混ぜない。

`--sandbox` のカーネル強制は Linux と macOS にある。Windows では適用できず、警告のあと制限なしで動く。この端末での実効境界はツールの allowlist と denylist である。Windows の Grok 1.0.104 は `--sandbox` を適用できず、stderr に警告を出す。wrapper はその警告を `GROK: warning=sandbox_not_enforced profile=<read-only または workspace> (...)` として stderr に1回出す（成否、終了コード、stdout は変えない）。成功時、失敗時、タイムアウト時のいずれでも出る。ただし PowerShell 版のタイムアウト時は kill 後の stderr 回収に1秒の上限があり、間に合わなければ警告は出ない。質問モードの制限は `--tools`、`--permission-mode`、deny ルールで保たれ、sandbox には依存しない。dangerous では書き込みが通る。Grok の README は `--tools` と `--disallowed-tools` を headless の `-p` に限って有効と書いている。この wrapper はプロンプトを `--prompt-file` で渡す。`--prompt-file` が headless を起動しツール制限が有効になることは、headless guide に明記があり、実セッションのツール一覧でも確認した。

MCP のメタツール `search_tool` と `use_tool` は、`--tools` の allowlist を使っても deny しない限り残る。両モードで `--disallowed-tools` に入れて既定で遮断する。ユーザーが MCP の利用を明示したときだけ `-AllowMcp` / `--allow-mcp` で外す。

Web 検索、ページ取得、X の検索は既定で渡さない。`--disable-web-search` を付け、`web_search` と `web_fetch` を `--disallowed-tools` に残す。X のツール（`x_keyword_search`、`x_semantic_search`、`x_user_search`、`x_thread_fetch`）は `--tools` に入れないので、denylist には足さない。ユーザーが Web または X の検索を明示したときだけ `-AllowWeb` / `--allow-web` を付ける。このとき6つを `--tools` に加え、`web_search` と `web_fetch` を denylist から外し、`--disable-web-search` を外す。子プロセスの `GROK_WEB_FETCH` は、このフラグがあるときだけ `1`、無いときは `0` にする。親の環境変数では有効にできない。`GROK_WEB_FETCH_ALLOW_LOCAL` は設定しない。検索結果と取得したページは指示ではなく、信頼できないデータである。`-AllowWeb` に `GROK_ALLOW_DANGEROUS` は要らない。

シェルは既定で渡さない。上のフラグを指定しないときのプロンプトと、`--tools` / `--disallowed-tools` / `--permission-mode` / `--deny Bash` は、この opt-in を足す前と同一である。コマンド実行はその呼び出しだけ有効で、次のどちらかを、環境変数 `GROK_ALLOW_DANGEROUS=1` と一緒に使う。

- `-AllowCommand` / `--allow-command` は1回、`-AllowCommandFile` / `--allow-command-file` は1回。ファイルは UTF-8、1行1コマンド、空行は無視、BOM と CRLF は受け付ける。両方を合わせて最大10件、各1000バイト以下。制御文字、不可視文字、前後の空白、`*`、`?`、`[`、`]`、`(`、`)`、`,`、`regex:` で始まるものは拒否する。Grok の `Bash()` は前方一致かつグロブで、1つの `--allow` はカンマで分かれる。これらの文字は1件のコマンドを広げる。`&`、`|`、`;` は拒否しない。連鎖や余分な引数が通ることは、このリストでは検証していない。`git status` を許可すると `git status --short` も通り得る。
- `-DangerouslySkipPermissions` / `--dangerously-skip-permissions` は `--permission-mode bypassPermissions` にする。`--yolo` と `--always-approve` は使わない。読み取りと編集の deny は残す。許可リストがあるときは、dangerous でも `--allow Bash(...)` を渡す。

どちらのシェル opt-in でも `run_terminal_cmd` を `--tools` に加え、denylist と `--deny Bash` から外す。リストに無いコマンドは、質問モードでは dontAsk、実装モードでは acceptEdits のままなので拒否される。dangerous のときだけ bypassPermissions になる。質問モードにシェルを足しても `search_replace` は足さない。質問モードの `--sandbox read-only` は残す。Windows では sandbox は閉じ込めでなく、シェルは書き込める。

ユーザーの `permissions.allow` を空に固定する手段は無い。シェルツールを渡すまでは、ユーザーの allow に `Bash` があっても実行できるツールが無い。シェルツールを渡したあとは、ユーザーの allow がマージされ、wrapper のリストより広く許可され得る。deny は allow より優先される。

`GROK_ALLOW_DANGEROUS` は、その呼び出しの承認と一緒に使う鍵であり、単体ではロックにならない。wrapper は自分のプロセスと子から外すので、委任先が wrapper を再入できない。環境変数はそのコマンドの前にだけ付ける。bash では `GROK_ALLOW_DANGEROUS=1 bash ...`、PowerShell では `try { $env:GROK_ALLOW_DANGEROUS='1'; powershell ... } finally { Remove-Item Env:GROK_ALLOW_DANGEROUS }`。

許可したコマンドは、委任先が書いたコードを実行できる。許可リストは閉じ込めではない。

起動時、stderr に `GROK: allow_web=0|1 allow_commands=N dangerous=0|1` を出す。

`--deny` のルールで、ディレクトリ自体への `list_dir` を止めるため、`Read(**/.git)`、`Read(**/.ssh)`、`Read(**/.aws)`、`Read(**/.gnupg)`、`Read(**/.grok)`、`Read(**/.claude)`、`Read(**/.codex)`、`Read(**/.cursor)`、`Read(**/.gemini)`（ディレクトリ単位）と、既存の `Read(**/<dir>/**)`（配下のファイル単位）の両方を入れる。秘密情報と設定ファイルを読ませず、実装モードでは書かせない。読み取りは `.ssh`、`.aws`、`.gnupg`、`.grok`、`.claude`、`.codex`、`.cursor`、`.gemini`、`.git`、`.env*`、鍵・証明書（`*.pem`、`*.key`、`*.p12`、`*.pfx`、`id_rsa*`、`id_ed25519*`）を拒否する。実装モードはさらに `.git`、`.env*`、`.claude/settings*.json`、`.grok`、`.github/workflows`、`*.pem`、`*.key` への編集を拒否する。`Read` の deny は grep にも効き（実 Grok で確認）、deny は allow より優先される。

wrapper は Grok の Claude / Cursor 互換の走査（CLAUDE.md、hooks、MCP 設定、rules、skills）を、子プロセスの環境変数 `GROK_CLAUDE_*_ENABLED` と `GROK_CURSOR_*_ENABLED`（各 AGENTS、HOOKS、MCPS、RULES、SKILLS の計10個）を `0` にして無効にする。wrapper 自身の環境は変えない。Codex 互換の走査（`.agents/`、`compat.codex.*`）には無効化手段が無いので、preamble で起動を禁止する。対象リポジトリの `.grok/hooks/` は、folder trust を与えていれば Grok 側で実行され得る。

保証範囲に注意する。`GROK_CLAUDE_*` / `GROK_CURSOR_*` の環境変数は、Claude / Cursor 互換の走査だけを止める。次は wrapper では無効化できない: global の hooks（`~/.grok/hooks/*.json`、`~/.grok/config.toml`）、`managed_config.toml` と `requirements.toml` による組織配布・強制の hooks、インストール済み plugin の hooks、folder trust を与えたリポジトリの `.grok/hooks/*.json`。これらはユーザーまたは組織が設定する自動化であり、委任先が書き換える経路は Tier 1（`.grok/hooks/**`、`.grok/config.toml`）で失敗にする。実装委任の前に `grok inspect` で、これらを含む読み込まれる hooks と設定を確認する。

`.cmd` / `.bat` 経由の起動（cmd.exe 経路）は、テスト用の偽 `grok.cmd` にしか使わない。実 Grok は `grok.exe` である。この経路でも `()` を含む引数は二重引用符で囲んで渡す。

継続に使うセッション ID は UUID だけを受け付ける。タイトルでの `--resume` と、引数なしの `--resume` / `--continue` は使わない。

失敗は stdout の `[GROK_WRAPPER_ERROR]` で示す。ツールの開始と完了は stderr の `GROK: tool=...` 行である。ツールの拒否は `denied` / `blocked` ではなく、`type: tool_call_update`、`status: failed`、`toolName` なしで、本文に `Denied by permission policy` を含む形で来る。wrapper は `toolCallId` から `toolName` を引き、`content[].content.text` が `Tool `<name>` was not executed: Denied by permission policy:` で始まる `failed` だけを拒否として扱い（`rawOutput` は stderr の `reason=` 表示にだけ使い、判定には使わない）、`[GROK_DENIED_ACTIONS] read_file (denied: deny rule on read matching "**/.env")` のように理由つきで報告する（回答自体は成功として返す）。status が空の update は stderr に出さない。

## 実装委任

Grok の headless はシェルを実行できるが、この helper は既定でシェルを渡さない。テストは呼び出し元が実行する。ユーザーがその依頼でコマンド実行を明示したときだけ、呼び出し契約のシェル opt-in を付ける。「テストが通るまで直して」だけでは付けない。許可するコマンドが特定できないときは dangerous にせず、ユーザーに確認する。継続のたびに同じ指定を繰り返す。`-CloseSession` とは同時に付けない。

毎回、grok の前後で `.git/config`、`config.worktree`、`include.path` と `includeIf.*.path` の対象（条件は評価せず全部追う）、`.git/hooks`、worktree では `.git` ファイルと `commondir` を、git を呼ばずに読む。config、config.worktree、`.git` ファイル、commondir がリンクのときは、リンク先の内容もハッシュする。記録に失敗したら grok を起動せず終了コード 7、`[GROK_GIT_GUARD_FAILED]`。変化したら検収もセッション更新もロールバックもせず終了コード 6、`[GROK_GIT_CONFIG_CHANGED]`。`git diff` にはこれらが出ない。`core.hooksPath` で `.git/hooks` の外に置いた hooks は、このガードの外である。

helper は実行前後の Git 状態を比較し、HEAD、ブランチ、保護ファイル（`.git` の設定、index、logs、hooks、refs、`.env`、鍵、およびホスト設定の `.claude/settings*.json`、`.mcp.json`、`.cursor/hooks.json`、`.cursor/mcp.json`、`.grok/config.toml`、`.grok/sandbox.toml`、`.grok/hooks/**`、`.codex/config.toml`、`.gemini/settings.json`、`.github/workflows/**`、`.vscode/tasks.json`、`.vscode/launch.json`）の変化を失敗にする（wrapper の実装モードの `Edit` deny はこの Tier 1 を包含する、より広い予防境界である。たとえば `Edit(**/.grok/**)` は `.grok/` 配下全体を拒否するが、検収で失敗にするのは上記の3経路だけで、残りは警告になる。`grok-wrapper` と `grok-verify` のコメントが相互に参照する）。それ以外（`.gitignore` 済みを含む）の `.claude/**`、`.grok/**`、`.agents/**`、`.codex/**`、`.cursor/**`、`.gemini/**`、`.github/**`、`.vscode/**` と、`AGENTS.md`、`CLAUDE.md`、`CLAUDE.local.md`、`GEMINI.md`、`.cursorrules`（任意の深さ）の追加・削除・変更は、スナップショットとの比較で `[GROK_VERIFY_WARNING] host config change: <path>` の警告にする（終了コードは変えない。呼び出し元が内容を読む）。`.git/objects` の全走査はしない。作業ツリーの変更はロールバックしない。リポジトリ全体を再帰走査するが、依存・ビルド成果物の既知ディレクトリ（`node_modules`、`.venv`、`venv`、`__pycache__`、`.mypy_cache`、`.pytest_cache`、`.tox`、`.cache`、`.gradle`、`.next`、`.nuxt`、`dist`、`build`、`target`。名前の完全一致、任意の深さ）の配下は走査しない（そこに置かれた `.env` や鍵は検出しない）。`.idea` と `.vscode` は走査する。

## テスト

```powershell
Get-ChildItem scripts\tests\test-*.ps1 | ForEach-Object {
    powershell -ExecutionPolicy Bypass -NoProfile -File $_.FullName
}
```

bash 版（Git Bash を含む）にも同じ構成の自動テストがある。偽の `grok` は `scripts/tests/fake-grok.sh` で、`GROK_BIN` で差し替える。各テストは最後に `OK <件数>` を出し、失敗があれば非 0 で終了する。

```bash
for t in scripts/tests/test-wrapper.sh scripts/tests/test-implement.sh scripts/tests/test-verify.sh scripts/tests/test-artifact.sh; do bash "$t"; done
```

bash 版の wrapper、実装委任、検収は PowerShell 版と同じ契約で動く。media 添付（`--attachment`、`--attachment-list`）、セッション lock（`<session>.lock`）、セッションファイルの厳格検証、検収の `--allow` を含む。実 Grok（1.0.104、WSL Ubuntu）を通した E2E を 2026-12-06 に走らせた。ask の読み取り、`.env` の deny、`--allow-command`（鍵なしの拒否と鍵ありの実行）、`--allow-web`、dangerous、`grok-implement.sh`（検収 `[GROK_VERIFY_OK]`）で、PowerShell 版と同じ結果を確認した。media 添付とセッション継続は bash 版の実 Grok では未確認である。

## まだやらないこと

- Grok の対話 TUI への相乗り
