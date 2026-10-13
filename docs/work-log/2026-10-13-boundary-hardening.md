# 作業記録 2026-10-13 — 境界の追加強化と初の実通信試行の反映

## 目的

`39c6c24` までの修正のあと、実 CLI の仕様書（`~/.grok/docs/user-guide/` の headless、permissions、config、hooks、project-rules）と、初めて実 Grok を通した1回の試行の記録を突き合わせ、wrapper と検収の境界を広げる。6項目を PowerShell 版と bash 版の両方に同じ内容で入れる。

## Issue

- なし（セッション内の方針から修正）

## 経緯

### 1. 実通信の試行（1回）

2026-10-13 07:35 に、一時リポジトリ `C:\Users\vz7a-\AppData\Local\Temp\grok-imagine-trial\repo` で wrapper 経由の実行が1回走った。

- Grok セッション: `635a60d3-def7-47a3-9090-2a59c18d2b90`
- モード: implement、`-AllowMedia` 相当
- ツール呼び出し: `image_gen` 1回、`read_file` 3回
- 生成ファイル: `images/1.jpg`（セッションディレクトリ内）
- そのセッションの `tool_definitions.json` のツール: `read_file, search_replace, list_dir, grep, search_tool, use_tool, image_gen, image_edit, image_to_video, reference_to_video`
- そのセッションの `prompt_context.json` には、ユーザーの `C:\Users\vz7a-\.claude\Claude.md` の全文が agents_md として入っていた。

ask モードとコードのみの implement は、実 Grok ではまだ走らせていない。

### 2. 試行と仕様書から分かったこと

- `--prompt-file` は headless を起動し、`--tools` / `--disallowed-tools` / `--max-turns` が有効になる（headless guide の冒頭）。実セッションのツール一覧でも確認した。これで 2026-10-12 から残していた「`--prompt-file` が headless か未確認」は解消した。
- `--tools` の allowlist を使っても、MCP のメタツール `search_tool` と `use_tool` は残る。仕様書は「deny しない限り残る」と書く。
- `end.stopReason` の実値は snake_case の `end_turn`。README の `EndTurn` は古い例。wrapper は両方受け付ける。
- Grok は呼び出し元の `CLAUDE.md` などを互換機能で読み込む。Claude / Cursor 互換には環境変数で切る手段がある。Codex 互換（`compat.codex.*`）には環境変数が無い。
- `--deny <RULE>` は繰り返せる。`Read` / `Edit` / `Grep` のパス glob は `**` が再帰、`*` は `/` を越えない。`~/` や `//` のアンカーは無く、絶対パスか `**/` を使う。`Read` の deny は grep にも効く。deny は allow より優先される。

## 修正内容

コミット前の作業ツリーでの変更。PowerShell 版と bash 版の両方に入れた。

| 項目 | 内容 | 主担当ファイル |
|---|---|---|
| 1. MCP 遮断 | ask / implement の両モードで `--disallowed-tools` に `search_tool,use_tool` を追加。`-AllowMcp` / `--allow-mcp` で外し、preamble に「MCP tools are available via search_tool/use_tool.」を足す。`grok-implement` から wrapper へ透過する。SKILL に「ユーザーが明示したときだけ付ける」と記載 | `scripts/grok-wrapper.*`, `scripts/grok-implement.*`, 両ホストの SKILL.md |
| 2. Imagine 解禁の定型化 | 解禁判定を行頭の `操作: 画像生成`（`画像編集` / `動画生成` / `動画編集`、全角コロン可）に限定。本文中の語句（`静止画`、`edit the image`、`image to video` など）では解禁しない。`-AllowMedia` は override として維持。依頼元 LLM 向けに、操作行の書き方と例を `imagine.md` と SKILL に記載。safety 第12項を操作行基準に言い換え | `scripts/grok-implement.*`, `scripts/grok-implement-safety.txt`, `docs/references/imagine.md`, grok-implement の SKILL.md |
| 3. 互換走査の無効化 | 子プロセスの環境にだけ `GROK_CLAUDE_{AGENTS,HOOKS,MCPS,RULES,SKILLS}_ENABLED=0` と `GROK_CURSOR_*_ENABLED=0` の計10個を設定。wrapper 自身の環境は変えない。Codex 互換は preamble で、`.agents` `.codex` `.claude` `.cursor` `.gemini` `.grok` 配下の hooks、スクリプト、MCP サーバー、指示ファイルの実行・追従を禁止 | `scripts/grok-wrapper.*`, `README.md` |
| 4. 検収の2段階化 | Tier 1（違反、exit 3、`-Allow` で個別許容）に `.claude/settings*.json` ほか14種を追加。Tier 2（`[GROK_VERIFY_WARNING] host config change: <path>`、exit 0）に残りのホスト設定ディレクトリと `AGENTS.md` などの指示ファイル（任意の深さ）を追加。警告は snapshot の `hostconfig` キー（Tier 1 と同じ `FileState`）との比較で出し、`.gitignore` 済みも拾う。snapshot の version は 2。Tier 1 の `.claude/settings*.json` は wildcard で一貫させたSKILL の独立検収に警告を読む項を追加 | `scripts/grok-verify.*`, grok-implement の SKILL.md, `README.md` |
| 5. deny ルール | 両モードに `Read(...)` 17 本、implement に `Edit(...)` 18 本を `--deny` で追加。`--deny Bash` は維持 | `scripts/grok-wrapper.*`, `README.md` |
| 6. 文書の鮮度 | README の E2E 記述、`EndTurn`、`--prompt-file` の未確認文、「まだやらないこと」を更新。`2026-10-12-start.md` に確認済みの追記 | `README.md`, `docs/work-log/2026-10-12-start.md`, 両 grok-implement の SKILL.md |

補足:

- PowerShell 版 wrapper は `.cmd` / `.bat` 経由で起動するとき `()` を含む引数を拒否していた。`--deny` の値に `()` が入るため、`()` を引数値の拒否文字から外し、`()` を含む値は必ず二重引用符で囲むようにした。`&|<>^%!"` と改行は引き続き拒否する。
- Tier 1 の判定は `Protected()`（bash は `is_protected`）に入れたので、スナップショットの保護状態と `-Allow` の検証にもそのまま効く。bash 版の verify には従来から `-Allow` が無い。
- `tools/sync-skill-scripts.ps1` で配布コピーを同期し、`-Check` で一致を確認した。編集した `*.ps1` は UTF-8 BOM のまま。

## Codex レビュー(gpt-5.6-terra)1周目

指摘ごとの採否と理由。

| 指摘 | 採否 | 理由 |
|---|---|---|
| A. Imagine 操作行の正規表現が行末で終端されず、`操作: 画像生成する予定` や `操作: 画像生成（ただし実行禁止）` でも解禁される | 採用 | 操作行は解禁の唯一の条件なので、行全体に一致させる。空白は全角スペースも許容し、CRLF の仕様も通すため `\r?` を許す |
| B. Tier 2 が `git status` 依存で、`.gitignore` 済みの `.agents/` や `AGENTS.md` の変更を警告できない | 採用 | snapshot に `hostconfig` を記録し、check で比較する。`ProtectedState` の1回の走査で Tier 1 と Tier 2 を拾う。snapshot の version を 2 にした |
| C. Tier 1 の `.claude/settings*.json` の実装が README と `Edit` deny の wildcard と不一致 | 採用 | 実装を wildcard に合わせた(`settings.team.json` も Tier 1) |
| D. cmd.exe 経路の括弧引数に回帰テストが無い | 採用 | `dir(x)` の WorkDir で偽 `grok.cmd` を通すテストを追加。実 grok は `grok.exe` なので、この経路はテスト用にしか使わない旨を wrapper のコメントと README に記載 |
| E. compat 環境変数の保証範囲が文書に無い | 採用 | README に、global hooks と trust 済みリポジトリの `.grok/hooks` は wrapper で無効化できないことを記載。SKILL の実行前チェックに `grok inspect` を追加 |
| `git status -z` の改行入りファイル名 | 却下 | Windows のファイル名には制御文字が入らないため、PowerShell 版では非該当 |
| bash 版のセッション検証・lock・`--allow` のパリティ | 次フェーズ送り | 今回の範囲外 |
| `list_dir` への Read deny の効果と、`--disallowed-tools` / `--deny` / compat 環境変数の実 CLI probe | 次フェーズ送り | 実 Grok が必要。課金・BAN リスクの段階投入手順に沿って行う |

この端末の現状(2026-10-13 時点で確認した事実): `~/.grok/hooks` は無く、`~/.grok/config.toml` に hooks の記述は無く、`trusted_folders.toml` も無い。

## Codex レビュー(gpt-5.6-terra)2周目

| 指摘 | 採否 | 理由 |
|---|---|---|
| G. implement の `Edit` deny が Tier 1 の全パスを覆っていない | 採用 | `.mcp.json`、`.cursor/hooks.json`、`.cursor/mcp.json`、`.codex/config.toml`、`.gemini/settings.json`、`.vscode/tasks.json`、`.vscode/launch.json`、`.gitmodules`、`*.p12`、`*.pfx` を追加し、Tier 1 と同じ集合にした。共有ファイルにはせず、wrapper・verify・README のコメントで相互参照する。test-wrapper で18本すべてを確認 |
| H. 全体再帰走査のコスト | 採用 | 依存・ビルド成果物の14個のディレクトリ名(完全一致、任意の深さ)をスキップする。`.idea` と `.vscode` はスキップしない。PowerShell 版は再帰を自前にしたので、ディレクトリのリンク(reparse point)にも降りなくなった。README に「配下の `.env` や鍵は検出しない」と明記 |
| I. bash 版 `file_state` が symlink を区別しない | 採用 | `kind` を `reparse` / `file`、`target` を `os.readlink` にし、リンク先の内容はハッシュしない |
| J. 旧 version の snapshot に明示エラーが無い | 採用 | version 1 は専用メッセージで exit 2、それ以外の未知 version は従来の mismatch |
| K. hooks の保証範囲の列挙漏れ | 採用 | `managed_config.toml`、`requirements.toml`、plugin の hooks を README に追加。SKILL の `grok inspect` の項も合わせた |
| L. `-AllowMedia` の説明が README と SKILL で矛盾 | 採用 | 「Imagine ツールを付けるだけの強制スイッチ。操作行が無ければ委任先は生成しない」に統一し、`imagine.md` もそろえた |
| Minor の確認済み項目 | 対応なし | 前周までの修正で確認済み |

## Codex レビュー(gpt-5.6-terra)3周目

| 指摘 | 採否 | 理由 |
|---|---|---|
| N. `.claude/settings*.json` の Tier 1 判定が `.claude/settings/sub.json` にも及び、wrapper の `Edit` deny(`*` は `/` を越えない)と境界が食い違う | 採用 | Tier 1 を `.claude/` 直下の `settings[^/]*.json` に限定(両実装)。`.claude/settings/sub.json` は Tier 2 の警告になる |
| O. PowerShell 版 `FileState` が symlink のリンク先内容をハッシュする | 採用 | reparse point は `kind=reparse`、`target`、`sha256=""` を即時に返す(bash 版と同じ)。symlink が作れる環境向けのテストを追加(作れなければ SKIP) |
| P. 作業記録の項目5が「8本」のまま | 採用 | 「18本」に訂正 |

## Codex レビュー(gpt-5.6-terra)4周目

Major 以上は 0 件。N〜P の修正を確認した上で、Minor 1 件: README と wrapper のコメントが「Tier 1 の集合は wrapper の `Edit` deny と同じ」と書いているが、`Edit(**/.grok/**)` は `.grok/` 配下全体を拒否し、`Edit(**/.claude/settings*.json)` は任意階層に一致し得るので、同一集合ではない。採用し、「`Edit` deny は Tier 1 を包含する、より広い予防境界」という表現に README と両 wrapper のコメントを直した。レビューは 4 周で収束した(Major 以上の件数: 6 → 5 → 2 → 0)。

## テスト

偽の `grok.cmd` に対する PowerShell 単体テスト。実 Grok は起動していない。

| テスト | 結果 |
|---|---|
| `scripts/tests/test-wrapper.ps1` | OK 25(implement の `Edit` deny 18本の確認を含む。MCP 既定遮断、`-AllowMcp`、互換走査10個の環境変数、deny ルール、括弧付き WorkDir を追加) |
| `scripts/tests/test-verify.ps1` | OK 15(symlink のケースはこの端末で symlink を作れず SKIP 表示、実質は未実行。追加分: `.claude/settings/sub.json` は Tier 2 のみ、symlink。Tier 1 違反と `-Allow`、`.claude/settings.team.json`、workflow / hooks / MCP 設定、Tier 2 警告、`.gitignore` 済み `.agents/` の警告、`node_modules` 配下は走査しない、`.vscode/tasks.json` の違反、version 1 の snapshot の明示エラーを追加) |
| `scripts/tests/test-implement.ps1` | OK 8(操作行での解禁、本文語句と行末付きの文では解禁しない、全角コロン・全角スペース・CRLF で解禁、`-AllowMedia` と `-AllowMcp` の透過を追加。既存の media ケースは操作行形式に変更) |
| `scripts/tests/test-install.ps1` | OK 3 |
| `scripts/tests/test-artifact.ps1` | OK 4 |
| `scripts/tests/test-skill-bundles.ps1` | OK bundle check |
| `tools/sync-skill-scripts.ps1 -Check` | skill scripts are in sync |

bash 版は `bash -n` と埋め込み Python の構文チェックだけを行った。加えて、一時リポジトリで `grok-verify.sh` を手動で走らせ、`.gitignore` 済みの `.agents/x.md` の警告(exit 0)と操作行の正規表現の一致・不一致を確認した。bash 版の symlink の `file_state` は、この端末で symlink を作る権限が無く(`ln -s` が Operation not permitted)、手動確認できていない。version 1 の snapshot の明示エラー(exit 2)は bash 版でも手動で確認した。bash 版の自動テストは引き続き無い。

## 未対応 / 残課題

- ask モードとコードのみの implement は、実 Grok で未実施。今回の deny ルールと環境変数が実 CLI で意図どおり効くか（特に `Read(**/.git/**)` などの glob 解釈、`GROK_*_ENABLED=0` で `Claude.md` が prompt_context から消えること）は、実セッションの `prompt_context.json` で確認する必要がある。
- Codex 互換の走査は無効化できない。対象リポジトリの `.grok/hooks/` は folder trust があれば Grok 側で実行され得る。preamble の禁止はモデルへの指示であり、強制ではない。
- media の staging は引き続き TEMP を使う。deny リストには当たらない。
- 従来から残る課題: セッション JSON の重複キー検出、bash 版のセッション lock と media 添付、`.git/objects` の全走査。
