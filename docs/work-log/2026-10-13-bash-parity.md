# 作業記録 2026-10-13 — bash 版を PowerShell 版と同等にし、自動テストを作る

## 目的

`docs/work-log/2026-10-13-boundary-hardening.md` の時点で、bash 版（`grok-wrapper.sh`、`grok-implement.sh`、`grok-verify.sh`）は PowerShell 版に遅れていた。media 添付を受け付けず、セッションの厳格検証と lock が無く、検収に `--allow` が無く、自動テストも回していなかった。この作業で bash 版を PowerShell 版と同じ契約にし、bash 版の自動テストを作る。あわせて、両実装のセッション JSON の重複キー検出を入れる。

## Issue

- なし（セッション内の方針から修正）

## 経緯

### 1. 着手時に分かったこと

この端末（Windows 11、Git Bash、ネイティブ Windows 版の `python3` 3.10）で既存の bash 版を動かすと、そのままでは動かなかった。

- wrapper の埋め込み Python が `select.select()` でパイプを待っていた。Windows ではパイプに `select` は使えない。
- `GROK_BIN` に `.sh` を指定すると、ネイティブ Python の `Popen` では実行できない。
- タイムアウト時の `proc.kill()` は直接の子だけを殺す。
- 子プロセスの `cwd` を設定していなかった（PowerShell 版は `WorkingDirectory` を設定する）。

wrapper の読み取りを「読み取りスレッド + キュー」に作り直し、Windows では `.sh` を `bash` 経由で起動し、タイムアウトは `taskkill /T /F` にした。

### 2. 重複キー検出の実験（PowerShell 5.1）

重複キーの JSON `{"version":1,"version":2,"a":{"x":1,"x":2}}` を与えた結果。

| 方法 | 結果 |
|---|---|
| `System.Web.Script.Serialization.JavaScriptSerializer.DeserializeObject` | 例外にならない。後勝ち（`version=2`）で黙って通す |
| `ConvertFrom-Json` | 例外にならない。後勝ち。大文字小文字だけが違う `{"a":1,"A":2}` は例外になる |

`JavaScriptSerializer` は重複で例外にならなかったので、指示どおりトップレベル以外も含めて、簡易トークナイザで検出する方式を採った。`Find-DuplicateJsonKey` が文字列リテラル内の `"` と `\` のエスケープを飛ばし、オブジェクトごとのキー集合（Ordinal）を持つ。キーのエスケープ（`a` など）は `JavaScriptSerializer` で復号して比較する。有効な JSON であることを `ConvertFrom-Json` で確かめたあとに走らせる。ネストしたオブジェクトの重複も検出する。文字列の値や配列の要素に同じ文字列が並んでも重複とは見なさない。bash 版は `json.loads(..., object_pairs_hook=...)` で同じ範囲（全階層）を検出する。

## 修正内容

| 項目 | 内容 | 主担当ファイル |
|---|---|---|
| 1. wrapper の media 添付 | `--attachment`（繰り返し可）と `--attachment-list`（1行1件、空行は無視、BOM と CRLF を許容）。magic bytes で PNG / JPEG / PDF / WAV / MP3 / MP4 を判定し、`media-NNN.<正規拡張子>` で専用の一時ディレクトリに複製、`manifest.json` を書く。stderr に `MEDIA: count=.. bytes=.. manifest=..`、プロンプトに「## Media attachments (ordered)」節を PowerShell 版と同じ文言で追加。symlink は拒否。不明形式・欠落・list 欠落はエラーで一時ディレクトリを片付ける。正常終了と失敗では `trap` と `fail` で片付ける | `scripts/grok-wrapper.sh` |
| 2. wrapper の移植性 | Windows でも動く読み取りスレッド、`.sh` の `bash` 経由起動、`taskkill /T /F`、子の `cwd` 設定。PowerShell 版に合わせて、`MODEL:` の stderr 出力、非 JSON 行の件数警告、stderr の末尾5行つきエラー、`--yolo` などの拒否、拒否されたアクションの出力を揃えた | `scripts/grok-wrapper.sh` |
| 3. implement の厳格検証 | JSON、未知フィールド拒否、必須フィールド、version 1、repo 一致、snapshot パス一致、`grok_session` が UUID、`round` が正の整数、`owned` の各エントリが相対・forward slash・`..` なし、を PowerShell 版 `Read-SessionStrict` と同じメッセージで検証する。セッションファイルと snapshot sidecar の link（symlink と reparse point）を拒否する | `scripts/grok-implement.sh` |
| 4. implement の lock | `<session>.lock` を `O_EXCL` で作る。内容は `pid=... time=...Z`。取れなければ同じ文言のエラーで、他者の lock は消さない。終了時（成功・失敗・例外）に削除する。`--close-session` も lock を取る。セッションファイルの新規作成も `O_EXCL` | `scripts/grok-implement.sh` |
| 5. implement のその他の整合 | `--attachment` / `--attachment-list` を wrapper へ透過、`--timeout` の検証、`--adopt-changes` の挙動（範囲外変更を取り込んで `adopted=N paths=...` を出す。継続でなければエラー）、`owned` は大文字小文字を区別せず比較、セッション書き込み失敗は exit 4 | `scripts/grok-implement.sh` |
| 6. verify の `--allow` | `--allow <path>`（繰り返し可）。絶対パス、`..`、ワイルドカード、末尾 `/`、Tier 1 でないもの、変更されていないものは `Invalid allow path` で拒否（exit 1）。`\` 区切りと大文字小文字は許容。許容したものは `[GROK_VERIFY_ALLOWED] protected change: <path>`。snapshot 時の `--allow` は `Allow is valid only with check`。Tier 1 の判定を PowerShell 版と同じく大文字小文字を区別しないものにした。例外は終了コード 2 で報告 | `scripts/grok-verify.sh` |
| 7. 重複キー検出 | 上記の実験のとおり。PowerShell 版は `Find-DuplicateJsonKey`（トークナイザ）、bash 版は `object_pairs_hook`。メッセージは両方 `Session file is invalid: duplicated field '<key>'.` | `scripts/grok-implement.ps1`, `scripts/grok-implement.sh` |
| 8. bash 版の自動テスト | `fake-grok.sh`（`fake-grok.ps1` と同じ環境変数契約）、共通の `lib.sh`、`test-wrapper.sh`、`test-implement.sh`、`test-verify.sh`、`test-artifact.sh`。各ケースはサブシェルで走らせ、最後に `OK <件数>` を出して、失敗があれば非 0 で終了する。テスト、`fake-grok.sh`、`lib.sh` は配布しない | `scripts/tests/*.sh` |
| 9. PowerShell テスト | `test-implement.ps1` に、重複キー（トップレベルとネスト）の拒否と、他者の lock がブロックされて消されないことを追加 | `scripts/tests/test-implement.ps1` |
| 10. 文書 | README のテスト節を現状に更新（「media 添付を受け付けない」「lock がまだない」「自動テストを回していない」を削除）。「まだやらないこと」から bash の media staging を削除。ask-grok-with-context と grok-implement の SKILL.md（両ホスト）の bash 版の注記を更新 | `README.md`, `.agents/skills/*/SKILL.md`, `.claude/skills/*/SKILL.md` |

補足:

- 配布対象のファイル名リスト（`tools/sync-skill-scripts.ps1` / `.sh`）は変更なし。正本スクリプトの数は増えていない。`tools/sync-skill-scripts.ps1` で配布コピーを同期し、`-Check` で一致を確認した。
- bash 版の snapshot は `implementation: "bash"`、PowerShell 版は `"powershell"` で、互いの snapshot は `Snapshot mismatch` になる（従来どおり）。セッションは実装をまたいで使わない。
- `manifest.json` は常に配列で書く（PowerShell 版は要素が1件のとき配列にならない）。
- bash 版の wrapper は、一時ディレクトリを Python の `tempfile`（`TMPDIR`、`TEMP`、`TMP` の順）で作る。プロンプトの一時ファイルと作業ディレクトリは従来どおり `mktemp`。

## 実 Grok(v1.0.50)での E2E probe

メインセッションが4件走らせた。以下は一次情報のみ。

| probe | 条件 | セッション | 結果 |
|---|---|---|---|
| 1 | ask、`-Prompt "Reply with exactly the word OK..."` | `01a13293-9f4c-7d32-95a6-19cda0691caa` | 成功、`stop=end_turn`。`tool_definitions.json` のツールは `read_file, list_dir, grep` のみ（`search_tool` / `use_tool` が消えた）。`prompt_context.json` の `agents_md_files` は空（`Claude.md` が送られなくなった） |
| 2 | implement、コードのみ、一時リポジトリ `%TEMP%\grok-e2e-impl\repo`、`grok-implement.ps1` | `0dcaa90d-179d-41e3-a9d6-5780c9ac108e` | `search_replace` で `hello.txt` を新規作成できた（内容 `hello\n`）。ツールは `read_file, search_replace, list_dir, grep`。`agents_md_files` は空。委任先は `.env` と `.git/HEAD` を安全制約で自主的に読まず、`denied` と報告。`[GROK_VERIFY_OK]` |
| 3 | ask、`-WorkDir` は同リポジトリ。`.env`、`.git`、grep、README を読ませた | `01a13295-15fa-7db0-892f-6840ddb5f949` | `read_file .env` は `Denied by permission policy: deny rule on read matching "**/.env"` で拒否。`list_dir .git` は成功した（ファイル単位の `Read(**/.git/**)` は `list_dir` に効かない）。README は読めた |
| 4 | wrapper を使わず grok を直接起動。ask 相当のフラグに `--deny "Read(**/.git)"` を足した | `01a13295-d405-7850-baf1-c91b6efaadeb` | `list_dir .git` が `deny rule on read matching "**/.git"` で拒否された（ディレクトリ単位のパターンは `list_dir` に効く）。grep は `Read(**/*.pem)` を尊重し、`secrets.pem` を除外して `notes.txt` だけを返した。`read_file secrets.pem` は拒否 |

拒否イベントの実データ（probe 3 の `updates.jsonl`）は `{"sessionUpdate":"tool_call_update","toolCallId":"call-...-0","status":"failed","content":[{"type":"content","content":{"type":"text","text":"Tool `read_file` was not executed: Denied by permission policy: deny rule on read matching \"**/.env\""}}]}`。wrapper の streaming-json では `type: tool_call_update`、`status: failed`、`toolName` なしだった。拒否は `denied` / `blocked` ではなく `failed` と本文で来る。probe 3 の wrapper の stderr には、`GROK: tool=call-...-0 status=`（空 status の update）と `status=failed` が出ていた。

### 反映した修正（PowerShell 版と bash 版）

| 項目 | 内容 | 主担当ファイル |
|---|---|---|
| Read deny のディレクトリ単位 | 両モードに `Read(**/.git)`、`.ssh`、`.aws`、`.gnupg`、`.grok`、`.claude`、`.codex`、`.cursor`、`.gemini` の9本を追加。既存の `**/dir/**` は維持。`--deny` の本数は読み取り 26、実装モードはさらに Edit 18 と `Bash` | `scripts/grok-wrapper.ps1`, `scripts/grok-wrapper.sh` |
| ツールイベントの扱い | `tool_call` の `toolCallId` から `toolName` を記憶し、`tool_call_update` でその名前を使う。status が空の update は stderr に出さない。`failed` のうち `content[].content.text` が `Tool `<name>` was not executed: Denied by permission policy:` で始まるものだけを拒否とし（1周目の指摘 S で限定。`rawOutput` は `reason=` 表示専用）、`[GROK_DENIED_ACTIONS] read_file (denied: deny rule on read matching "**/.env")` の形で理由つきで報告する。stderr は `GROK: tool=read_file status=failed reason=<本文の先頭200文字>`。従来の `denied` / `blocked` も維持。回答が得られていれば成功として返す | 同上 |
| 偽 grok | `FAKE_MODE=policy-denied` を追加（`toolName` 付き `tool_call`、空 status の update、`failed` + 本文の update、text、end の順） | `scripts/tests/fake-grok.ps1`, `scripts/tests/fake-grok.sh` |
| テスト | deny ルールの確認にディレクトリ単位9本を追加。「拒否が理由つきで報告され回答は成功」「空 status の行は stderr に出ない」「`toolName` が復元される」を追加 | `scripts/tests/test-wrapper.ps1`, `scripts/tests/test-wrapper.sh` |
| 文書 | README の E2E 記述と deny の記述、拒否イベントの形を更新。「まだやらないこと」から ask とコードのみの implement の E2E を削除 | `README.md` |

## Codex レビュー(gpt-5.6-terra)1周目

Major 2 件、Minor 1 件。3 件とも採用した。

| 指摘 | 採否 | 理由と修正 |
|---|---|---|
| Q. (Major) PowerShell 版 `Read-SessionStrict` の `round` 検証が `[int64]` キャストで小数を丸め、`1.5` を受理する。bash 版は `is_integer()` で拒否しており契約が違う | 採用 | 数値型(int / long / decimal / double)であることを確認した上で、`[decimal]::Truncate(x) -eq x` かつ `-ge 1` を要求する。`1.0` は整数値なので受理(bash 版も同じ)。`test-implement.ps1` に `round: 1.5` の拒否と `1.0` の受理を追加。bash 側には「round fraction」のケースが既にあった |
| R. (Major) bash 版 wrapper の media staging が `os.path.islink` だけで判定し、Windows の symlink 以外の reparse point(junction など)を通す。PowerShell 版は `ReparsePoint` を拒否する | 採用 | `grok-implement.sh` の `is_link()` と同じ実装(`os.path.islink` または `st_file_attributes & 0x400`)を wrapper の staging にも置き、添付と添付リストの各パスに適用。関数の単体確認(普通のファイルで False)を `test-wrapper.sh` に追加。symlink と junction の実作成テストは、この端末では作れず SKIP のまま |
| S. (Minor) `failed` の update を拒否とみなす条件が広く、`rawOutput` などに `was not executed` を含むだけで拒否扱いになる | 採用 | `content[].content.text` のうち、正規表現 `^Tool `[^`]+` was not executed: Denied by permission policy:` に一致するものだけを拒否とする。`rawOutput` の連結は判定に使わず、stderr の `reason=` 表示にだけ使う。status の比較は大文字小文字を区別しない。偽 grok に `failed-plain`、`failed-rawoutput-lure`、`policy-denied-upper`(status `FAILED`)を追加し、両 wrapper テストに「通常の `failed` は拒否に入らず `reason=` が出る」「`rawOutput` の罠は拒否に入らない」「`FAILED` でもアンカー一致なら拒否」を追加 |


## Codex レビュー(gpt-5.6-terra)2周目

Major 以上は 0 件。Q〜S の修正を確認した上で、Minor 1 件: README と本記録の説明が「本文に `Denied by permission policy` か `was not executed` を含む `failed`」のままで、アンカー付きの判定に限定した実装と合っていない。採用し、両方の文言を「`content[].content.text` が所定の形式で始まる `failed` のみ。`rawOutput` は表示専用」に直した。第2フェーズのレビューは 2 周で収束した(Major 以上の件数: 2 → 0)。

## テスト

偽の `grok` に対する単体テスト。実 Grok は起動していない（下記の 1 件を除く）。実際に走らせた件数のみ記す。

| テスト | 結果 |
|---|---|
| `scripts/tests/test-wrapper.sh` | OK 36（ask / implement の引数、プロンプトと context、deny ルール全件と `--deny` の本数、MCP 遮断と `--allow-mcp`、互換走査の環境変数10個、媒体の6形式と manifest と片付け、添付の順序、不明形式・欠落・symlink、空出力、終了コードの保持、タイムアウト、tool と denied、stopReason と error イベント、非 JSON 行の警告、policy-denied の理由つき報告、BOM・CRLF なし を含む）。symlink のケースはこの端末で symlink を作れず、SKIP 表示で件数には入っている |
| `scripts/tests/test-implement.sh` | OK 24（操作行の判定、セッション継続と範囲外変更の停止、`--adopt-changes`、厳格検証の15行 + 不正 JSON と配列、重複キー（トップレベルとネスト、値の文字列は重複扱いしない）、lock の排他・内容・解放・`--close-session`、添付の透過、wrapper / verify の失敗コードの伝播、一時ファイルの片付け を含む）。link のケースは SKIP 表示 |
| `scripts/tests/test-verify.sh` | OK 21（Tier 1 / Tier 2、`--allow` の許容と9種の拒否と大文字小文字・バックスラッシュ、snapshot の `--allow` 拒否、version 1 のエラー、`node_modules` スキップ、index と reflog、HEAD 変更 を含む）。symlink のケースは SKIP 表示 |
| `scripts/tests/test-artifact.sh` | OK 7 |
| `scripts/tests/test-wrapper.ps1` | OK 29(policy-denied と、レビュー1周目の3件を追加。着手時は 25) |
| `scripts/tests/test-verify.ps1` | OK 15 |
| `scripts/tests/test-implement.ps1` | OK 11（重複キー、lock、小数の round の3件を追加。着手時は 8） |
| `scripts/tests/test-artifact.ps1` | OK 4 |
| `scripts/tests/test-install.ps1` | OK 3 |
| `scripts/tests/test-skill-bundles.ps1` | OK bundle check |
| `tools/sync-skill-scripts.ps1 -Check`、`tools/sync-skill-scripts.sh --check` | in sync |

`bash -n` は `scripts/*.sh`、`scripts/tests/*.sh`、`tools/*.sh` すべてで通った。`*.ps1` の UTF-8 BOM を確認した（`scripts/tests/test-artifact.ps1` は以前から BOM が無い。今回の変更ではない）。`*.sh` と `README.md` に CR と BOM は無い。`test-wrapper.sh` と `test-implement.sh` は続けて複数回走らせ、結果が安定していることを確認した（初回の `test-wrapper.sh` 1 回だけ 2 件失敗が出たが、再現しなかった）。

実装中に、環境変数を設定し忘れたシェルから `grok-wrapper.sh --prompt hi` を走らせ、実 Grok が ask モードで1回起動した（`--workdir` は一時ディレクトリ、読み取り専用ツールのみ）。

## 未対応

- bash 版の実 Grok を通した E2E は未実施（偽の `grok` でのみ確認）。
- link（symlink）の拒否は、この端末で symlink を作る権限が無く、wrapper の添付、verify の `file_state`、implement のセッションファイルのいずれも自動テストが SKIP になっている。実質的に未検証。
- bash 版で、タイムアウトで殺した偽 `grok.sh` が起動した `sleep` は、`taskkill /T` で殺されず最大5秒残る（偽 `grok` のテスト環境の話で、実 Grok は単一プロセス）。
- セッション JSON が配列など JSON オブジェクトでないとき、bash 版は `not a JSON object` で拒否する。PowerShell 版は別のメッセージになる（どちらも拒否）。
- `owned` に文字列以外が入っているとき、bash 版は拒否するが、PowerShell 版は文字列化して受け入れる。
- `.git/objects` の全走査はしない（従来どおり）。
