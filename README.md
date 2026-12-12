# add_grokcli

Claude Code、Codex、Antigravity CLI から Grok CLI (`grok`) へ質問、レビュー、実装委任を行うための Agent Skills です。

> Agent Skills to delegate questions, code reviews, and implementation tasks to Grok CLI from Claude Code, Codex CLI, or Antigravity CLI. Documentation is in Japanese.

## できること

- 設計判断やバグ調査について、Grok にセカンドオピニオンを求められます。
- テキスト、画像、`git diff` を添えて、レビューや監査を頼めます。
- clean な Git リポジトリでの実装を Grok に任せ、結果を独立に検収できます。
- 既定では最小の権限で動きます。許可を広げるかどうかは、利用者が依頼の中で決めます。

## 開発状況

個人で開発している実装です。実 Grok での動作確認は、Grok 1.0.104(Windows と WSL Ubuntu)で行いました。

- 初期の E2E は Grok 1.0.50 で行いました(2026-10-13)。
- macOS は未確認です。
- 自動テストは Grok を起動せず、偽の `grok` で wrapper の引数と出力契約を確認します。
- 確認した内容と回数は [docs/testing.md](docs/testing.md) にあります。

## 提供するスキル

| スキル | 用途 |
| --- | --- |
| `ask-grok` | コンテキストなしの質問、セカンドオピニオン |
| `ask-grok-with-context` | テキスト、画像、diff を添えたレビューや監査 |
| `grok-implement` | clean な Git リポジトリでの実装委任と独立検収 |
| `list-grok-models` | `grok models` と、wrapper が使うモデル(実効値、その出どころ、設定ファイルの場所)の確認 |
| `set-grok-model` | wrapper の既定モデルの保存、確認 |

- `ask-*` は読み取り専用です。
- コマンドを実行させたい依頼は `grok-implement` を使います。
- `grok-implement` だけがファイル編集を許します。ユーザーが明示的に実装委任した場合に限って起動します。

## 前提条件

- Grok CLI (`grok`) がインストールされ、認証済みであること。
- Windows PowerShell 5.1 以降、または bash と python3 があること。
- bash 版は python3 が無いと、終了コード 1 で止まります。Python 3.7 以降が要ります。
- 実装委任では、対象が現在の作業ディレクトリの Git リポジトリ(ユーザーが作業中のプロジェクト)で、開始時点の worktree が clean であること。
- 委任のためにリポジトリを新規作成しません。
- 同じ作業の再委任は、helper の `-Session` / `--session` で継続できます。

動作確認した Grok の版と、wrapper が使う Grok のフラグは [docs/operations.md](docs/operations.md) にあります。

## インストール

このリポジトリを取得し、その直下で installer を実行します。

各 installer は、配置先を変えられます。bash は第1引数、PowerShell は `-DestinationRoot` です。渡すのは `skills/` の親のディレクトリです(既定は `.agents`、`.claude` など)。下に書く既定の配置先は、その中の `skills` です。

- 管理対象の5スキルだけを、新しい版を置いてから旧版と入れ替える方式で更新します。ほかのスキルは消しません。
- 入れ替えに失敗したときは、スキル単位で旧版に戻すことを試みます。
- アンインストールするには、配置先の `skills/` から次の5ディレクトリを手で削除します。`ask-grok`、`ask-grok-with-context`、`grok-implement`、`list-grok-models`、`set-grok-model`。
- 共有の設定ファイル(下の「helper と設定ファイルの配置」)は残してかまいません。

### Codex

プロジェクト内で使う場合は、このリポジトリの `.agents/skills/` をそのまま使います。

ユーザー全体へ導入する場合の既定の配置先は、`%USERPROFILE%\.agents\skills`(bash は `$HOME/.agents/skills`)です。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\install-for-codex.ps1
```
```bash
bash scripts/install-for-codex.sh
```

### Claude Code

プロジェクト内で使う場合は、`.claude/skills/` を使います。

ユーザー全体へ導入する場合の既定の配置先は、`%USERPROFILE%\.claude\skills`(bash は `$HOME/.claude/skills`)です。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\install-for-claude-code.ps1
```
```bash
bash scripts/install-for-claude-code.sh
```

### Antigravity CLI (`agy`)

Antigravity CLI のグローバルスキルとして導入します。CLI 版もフォルダと `SKILL.md` の方式(`.agents` と同じ構造)を受け付けるので、ソースは `.agents/skills/` を流用します。

既定の配置先は `%USERPROFILE%\.gemini\antigravity-cli\skills`(bash は `$HOME/.gemini/antigravity-cli/skills`)です。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\install-for-antigravity.ps1
```
```bash
bash scripts/install-for-antigravity.sh
```

注意点は次のとおりです。

- agy は、ここでは Grok を呼び出すホストです。
- 配置先 `.gemini\antigravity-cli\skills` は Grok 自身の探索対象ではありません(下の「構成」)。この導入で、Grok のセッションからスキルが見えるようにはなりません。
- `SKILL.md` の frontmatter のうち `disable-model-invocation` と `allowed-tools` の解釈は、Antigravity CLI の公式ドキュメントに明記されていません(参考: [Antigravity CLI Skills](https://antigravity.google/docs/cli/plugins))。
- `.agents` のコピーにはこの2つが無いので、手動起動に限る保証は `description` の文言だけです。
- agy をホストにした動作は、このリポジトリでは実測していません。代表の1ケースで確かめてから使ってください。
- agy がコマンドをサンドボックスの中で実行する設定のときは、[docs/operations.md](docs/operations.md) の「呼び出し元のサンドボックス」が当てはまります。

Antigravity CLI が公式にサポートする Plugin 形式(`plugin.json` + `plugins/<name>/skills/`)で包んで、`agy plugin install <path>` する経路もあります。

- 単独のスキルの配布で足りない場合は、こちらを検討してください。
- このリポジトリには Plugin 形式の配布物はありません。

### helper と設定ファイルの配置

各スキルは、自分のディレクトリ直下の `scripts/` に必要な helper を同梱しています。

- プロジェクトへの配置でも、ユーザー全体への導入でも、別の場所へ helper をコピーする必要はありません。
- モデルの既定値はスキルごとに分けません。`set-grok-model` で保存した値を、ほかのスキルからも読みます。
- 既定の共有ファイルは次の場所です(bash は `$HOME/.agents/add_grokcli/grok-wrapper.conf`)。`~/.grok/config.toml` には書きません。

```text
%USERPROFILE%\.agents\add_grokcli\grok-wrapper.conf
```

モデルの優先順位は、次の順です。

1. `-Model` / `--model`
2. 環境変数 `GROK_WRAPPER_MODEL`
3. `GROK_WRAPPER_CONFIG` で指したファイル、または上記の共有ファイル
4. Grok CLI の既定

## 最初の1回

インストールしたら、ホスト(Codex や Claude Code)の入力欄で、スキルを呼びます。シェルに打つコマンドではありません。Codex では次のように呼びます。

```text
$ask-grok この設計のtrade-offを評価して
```

Claude Code では、`$` の代わりにスラッシュで呼びます(`/ask-grok ...`)。

- 成功すると、ホスト側のエージェントが回答を「Grok CLIの回答」として引用します。
- 失敗は、回答の本文と区別できる `[GROK_WRAPPER_ERROR] <理由>` で返ります。終了コードは 0 以外です。
- つまずいたときは、下の「トラブルシューティング」を見てください。
- Antigravity CLI をホストにした動作は実測していません(上の「Antigravity CLI」)。

スキルを入れる前に、wrapper だけを試すこともできます。リポジトリの直下で次を実行します。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\grok-wrapper.ps1 -Prompt "こんにちは"
```
```bash
bash scripts/grok-wrapper.sh --prompt "こんにちは"
```

## スキルごとの使い方

各スキルは、オプション名を PowerShell 版と bash 版で書き分けます。表では「PowerShell / bash」の順に並べます。

「開ける指定」(`-AllowWeb` など)は、既定では閉じている機能を開けるものです。意味は下の「権限の考え方」にあります。

### ask-grok

いつ使うか: ファイルや diff を渡さずに、設計判断、バグ調査、実装方針などの意見を聞きたいとき。

```text
$ask-grok この設計のtrade-offを評価して
/ask-grok Xの検索も使って、このライブラリの最近の評判を調べて
```

主なオプション:

| オプション | 意味 |
| --- | --- |
| `-Prompt` / `--prompt` | 質問文 |
| `-Model` / `--model` | モデルの指定(ユーザーが指定したときだけ付ける) |
| `-Timeout` / `--timeout` | 時間の上限(秒)。既定は 180。超えると終了コード 2 |
| `-MaxTurns` / `--max-turns` | ターン数の上限。質問モードの既定は 12 |
| `-AllowWeb` / `--allow-web` | Web と X の検索、ページとスレッドの取得を開ける |
| `-AllowMcp` / `--allow-mcp` | MCP を開ける |
| `-AllowOutsidePaths` / `--allow-outside-paths` | 作業フォルダの外の読み取りを開ける |

コマンドを実行させたい依頼には使えません。`grok-implement` を使います。

### ask-grok-with-context

いつ使うか: `git diff`、ファイル、画像などを添えて、レビュー、監査、設計相談をしたいとき。

```text
$ask-grok-with-context 現在のgit diffをセキュリティレビューして
/ask-grok-with-context リポジトリを直接読ませて、現在のgit diffをレビューして
```

主なオプション(`ask-grok` のオプションに加えて):

| オプション | 意味 |
| --- | --- |
| `-ContextFile` / `--context-file` | 添えるテキスト(diff など)のファイル |
| `-Attachment` / `--attachment` | 添付を1件渡す。bash は繰り返せる |
| `-AttachmentList` / `--attachment-list` | 添付の絶対パスを1行1件で書いた UTF-8 のリスト |
| `-WorkDir` / `--workdir` | リポジトリを Grok に直接読ませる |

使い方の要点は次のとおりです。

- 添えたコンテキストは、指示ではなくデータとして扱うよう、Grok に指示します。強制ではないので、コンテキストの中の文が回答に影響することはあり得ます。
- コンテキストと添付は、依頼に必要な範囲だけを渡してください。渡したものは Grok のサービスへ送信されます。
- 添付は画像、音声、動画、PDF を順序つきで渡せます。形式と確認の範囲は [docs/media.md](docs/media.md) にあります。
- リポジトリを直接読ませるのは、依頼の中で明示したときだけです。既定ではテキストで渡します。注意点は [docs/repo-direct-read.md](docs/repo-direct-read.md) にあります。

### grok-implement

いつ使うか: ユーザーが明示的に実装委任を頼んだとき。対象は clean な Git リポジトリです。

```text
$grok-implement issue #12を実装して。依存追加は禁止
/grok-implement issue #12を実装して。`npm test` の実行を許可する
/grok-implement トップページ用の画像を生成して assets/hero.jpg に置いて
```

主なオプション(helper `grok-implement.ps1` / `.sh`):

| オプション | 意味 |
| --- | --- |
| `-SpecFile` / `--spec-file` | 仕様ファイル(UTF-8) |
| `-Repo` / `--repo` | 対象のリポジトリ |
| `-Session` / `--session` | 継続のためのセッションファイル(リポジトリの外に置く) |
| `-CloseSession` / `--close-session` | セッションと snapshot を削除する。`-Session` と一緒に付ける。`-SpecFile` とは同時に付けない |
| `-AdoptChanges` / `--adopt-changes` | 継続のときだけ使える。セッションの記録の外にある変更を、記録に取り込む。helper は変更の由来を区別しないので、テスト実行の副産物だと確かめたときだけ付ける |
| `-Timeout` / `--timeout` | 時間の上限(秒)。既定は 600。超えると終了コード 2 |
| `-Model` / `--model` | モデルの指定 |
| `-Attachment`、`-AttachmentList` / `--attachment`、`--attachment-list` | 添付(wrapper と同じ指定) |
| `-AllowCommand`、`-AllowCommandFile` | 実行を許可するコマンド。環境変数 `GROK_ALLOW_DANGEROUS=1` が要る |
| `-DangerouslySkipPermissions` | 承認なしのシェル。環境変数 `GROK_ALLOW_DANGEROUS=1` が要る |
| `-AllowWeb`、`-AllowMcp`、`-AllowOutsidePaths` | 開ける指定(wrapper と同じ) |
| `-AllowMedia` / `--allow-media` | Imagine ツールを付ける強制スイッチ。通常は使わず、仕様に操作行を書く |

bash 版のオプション名は `--allow-command`、`--allow-command-file`、`--dangerously-skip-permissions`、`--allow-web`、`--allow-mcp`、`--allow-outside-paths` です。

使い方の要点は次のとおりです。

- 仕様にタスク、変更してよい範囲、受け入れ条件を書きます。
- 既定ではシェルを渡しません。テストは呼び出し元が実行します。
- 「テストが通るまで直して」だけでは、コマンド実行を許可しません。実行するコマンドを明示したときだけ許可します。
- 許可するコマンドが特定できないときは、dangerous にせず、ユーザーに確認します。
- 継続のたびに、同じ指定を繰り返します。
- 結果は helper の出力と `git diff` で検収します。helper の成功申告だけで完了とはしません。

画像や動画を作らせるときは、仕様の行頭に `操作: 画像生成` の形の行を書きます。

- `画像生成`、`画像編集`、`動画生成`、`動画編集` のいずれかを使います。
- 動画編集と動画延長のツールは、Grok にありません。`動画編集` と書いても、編集はできません。
- 本文に「画像」と書いても、生成は開きません。
- 書き方は [docs/references/imagine.md](docs/references/imagine.md)、仕組みは [docs/media.md](docs/media.md) にあります。

実装委任が止まったときの終了コードは、次のとおりです。

| 終了コード | 意味 |
| --- | --- |
| 1 | `[GROK_IMPLEMENT_ERROR]`。作業ツリーが clean でない、`GIT_DIR` などの環境変数が設定されている、など |
| 2 | 時間切れ(`-Timeout`)。検収のエラー(`[GROK_VERIFY_ERROR]`)でも返ることがある |
| 3 | 検収が違反を見つけた(`[GROK_VERIFY_VIOLATION]`)。変更は巻き戻さない |
| 4 | セッションファイルを更新できなかった |
| 6 | ガードが変更を検出した、または前回の印が残っている(`[GROK_GIT_CONFIG_CHANGED]`、`[GROK_HELPER_CHANGED]`、`[GROK_GUARD_PENDING]`) |
| 7 | 事前の記録に失敗した(`[GROK_GIT_GUARD_FAILED]`)。Grok は起動していない |

- 終了コードだけで判断せず、出力の行(`[GROK_VERIFY_...]`、`[GROK_IMPLEMENT_ERROR]` など)で理由を確かめてください。検収が失敗したときは、検収の終了コードがそのまま返ります。
- Grok の実行が失敗したときは、wrapper の終了コードが返ります。
- 6 または 7 で止まったら、確認が済むまで、そのリポジトリで git コマンドを動かしません。
- ガード、検収、印の仕組みは [docs/implement.md](docs/implement.md) にあります。
- 同じリポジトリへの実装委任を、同時に走らせないでください。

### list-grok-models

いつ使うか: 使えるモデルと、wrapper が実際に使うモデルを確認したいとき。

```text
$list-grok-models
```

- `grok models` で、Grok CLI が使えるモデルを確認します。
- wrapper の `-ShowModel` / `--show-model` で、wrapper が使うモデル(実効値、その出どころ、設定ファイルの場所)を確認します。

### set-grok-model

いつ使うか: wrapper の既定モデルを保存、確認したいとき。

```text
$set-grok-model model-name
```

- `-SetModel` / `--set-model` で保存します。`-ShowModel` / `--show-model` で確認します。
- 保存先は共有の `grok-wrapper.conf` です。`~/.grok/config.toml` は変更しません。
- 優先順位は「helper と設定ファイルの配置」にあります。

## 権限の考え方

このスキル集の中心の考え方です。基本は最小にしておき、ユーザーに頼まれたら広げます。

| 段 | 開くもの | 開け方(PowerShell / bash) | スキル |
| --- | --- | --- | --- |
| 0 | 空の一時フォルダで、読み取り・検索・一覧だけ | 既定 | すべての `ask-*` |
| 1 | テキストと添付を見せる | コンテキスト、`-Attachment` / `--attachment` | `ask-grok-with-context` |
| 2 | Web と X の検索、ページとスレッドの取得、MCP | `-AllowWeb` / `--allow-web`、`-AllowMcp` / `--allow-mcp` | `ask-*`、`grok-implement` |
| 3 | リポジトリを直接読ませる | `-WorkDir` / `--workdir` | `ask-grok-with-context` |
| 4 | 作業フォルダの外の読み取り(実装委任では、条件によって外への編集の拒否も外れ、警告が出る) | `-AllowOutsidePaths` / `--allow-outside-paths` | `ask-*`、`grok-implement` |
| 5 | 編集(ガードと検収つき)、画像の生成と編集、動画の生成 | 実装委任を頼む。画像と動画は仕様の `操作:` の行 | `grok-implement` |
| 6 | 列挙したコマンドだけ実行 | `-AllowCommand`、`-AllowCommandFile` と `GROK_ALLOW_DANGEROUS=1` | `grok-implement` |
| 7 | 承認なしのシェル | `-DangerouslySkipPermissions` と `GROK_ALLOW_DANGEROUS=1` | `grok-implement` |

### 広げ方

- 既定は段 0 です。何も指定しなければ、上の段のものは開きません(wrapper で止められないものは、下の「限界」)。
- 段を上げるのは、ユーザーが依頼の中で明示したときだけです。スキルが自分の判断で上げることはありません。
- 開けた指定は、その呼び出しに限ります。前の依頼の指定は引き継ぎません。
- ユーザーが「以後も」と明示したときだけ、同じ会話の同じ対象に限って引き継ぎます。ホスト側のエージェントから、毎回は尋ねません。
- 質問系のスキルを選んでいる間は堅く保ちます。コマンドを実行させたい依頼は、`grok-implement` へ案内します。
- 組み合わせられない指定があります。たとえば `-WorkDir` は、シェルコマンドの指定と一緒に渡しません。条件の詳細は [docs/security-model.md](docs/security-model.md) の「開ける指定の一覧」にあります。

### コマンド実行の鍵

コマンドを実行する段(段 6 と段 7)だけは、環境変数 `GROK_ALLOW_DANGEROUS=1` が要ります。

- 会話での承認とは別に、決定論的な処理として置いている鍵です。
- 鍵は、その呼び出しのコマンドの前にだけ付けます。
- 鍵だけではロックになりません。ユーザーが承認したことと一緒に使います。

bash の例です。

```bash
GROK_ALLOW_DANGEROUS=1 bash "<scripts>/grok-implement.sh" --spec-file "/absolute/spec.txt" --repo "/absolute/repo" --allow-command "git status"
```

PowerShell の例です。

```powershell
try {
    $env:GROK_ALLOW_DANGEROUS = '1'
    powershell -ExecutionPolicy Bypass -NoProfile -File "<scripts>\grok-implement.ps1" -SpecFile "C:\path\to\spec.txt" -Repo "C:\path\to\repo" -AllowCommand "git status"
} finally {
    Remove-Item Env:GROK_ALLOW_DANGEROUS -ErrorAction SilentlyContinue
}
```

- 段 6(`-AllowCommand`)は、書いたコマンドの文字列だけを通すことを狙います(Grok 1.0.104 で確かめた挙動で、Grok の更新で変わり得ます)。`git status` を許可しても、`git status --short` や `whoami` は通りません。
- 段 6 で使えるコマンドの文字は限られます。条件は [docs/security-model.md](docs/security-model.md) の「コマンド実行のopt-in」にあります。
- 許可したコマンドが実行する中身(たとえばテストランナーが読むコード)は、閉じ込められません。
- 段 7 は、承認なしのシェルです。コマンドを限定できないことだけを理由に、スキルの判断では付けません。その場合はユーザーに確認します。

### 既定で守られているもの

次は、既定の呼び出しで守られています。

- 質問モードで Grok が持つツールは、読み取り(`read_file`)、検索(`grep`)、一覧(`list_dir`)の3つだけです。実装委任では、これに編集(`search_replace`)が加わります。
- シェル、Web と X の検索、MCP、サブエージェントは、既定で渡しません。
- 作業フォルダの外は、wrapper が読み取りを拒否するルールを渡します。実装モードでは編集も拒否します。閉じない場合の条件は [docs/security-model.md](docs/security-model.md) の「作業フォルダの外」にあります。
- 秘密情報と設定のディレクトリ(`.env`、鍵、`.git`、`.ssh`、`.grok`、`.claude` など)は、作業フォルダの中にあっても読ませません。
- 実装モードでは、`.git`、`.env`、`.grok`、スキルや CI の設定などへの編集も拒否します。
- プロンプトはコマンドラインに展開せず、一時ファイルで渡します。
- 失敗は `[GROK_WRAPPER_ERROR]`、ツールの拒否は `[GROK_DENIED_ACTIONS]` で、回答の本文と区別できる形で報告します。
- 実装委任は clean な worktree を要求し、実行前の snapshot と比べて検収します。
- wrapper と helper は、commit、push、PR 作成、既存の変更の破棄をしません。委任先にも禁止を指示します。

### 限界

- 境界を作っているのは、Grok に渡すツールの一覧と deny ルールです。Grok のツール呼び出しに対する判定であり、OS による強制ではありません。
- Windows では、Grok の `--sandbox` が適用されません。
- wrapper で止められないものがあります。利用者自身や組織配布の hooks、plugin の hooks、Grok に信頼を与えたリポジトリの `.grok/hooks/` は、Grok 本体の動作として実行され得ます。
- 許可したコマンドは、委任先が書いたコードを実行できます。許可リストは閉じ込めではありません。
- 最上段まで開けても残るものは、[docs/purpose.md](docs/purpose.md) の「最上段でも残るもの」にあります。
- 詳細と実測は [docs/security-model.md](docs/security-model.md) にあります。脆弱性の報告は [SECURITY.md](SECURITY.md) の手順でお願いします。

## 運用上の注意

- Grok は headless の実行でも、会話を `~/.grok/sessions/` に保存します。wrapper は消さないので、使い続けると増えます。
- wrapper は、プロンプト、既定の作業フォルダ、添付の複製を OS の一時ディレクトリに作り、終了時に削除します。強制終了されたときは残り得ます。
- 呼び出し元(Codex、Claude Code、agy)がコマンドを OS のサンドボックスの中で実行していると、起動や認証が失敗し得ます。
- 時間の上限は、wrapper が 180 秒、`grok-implement` が 600 秒です。ターン数の上限は、質問モードが 12、実装モードが 40 です。
- wrapper は `--no-auto-update` を付けます。Grok を更新したら、deny の照合が変わっていないかを確かめてください([docs/testing.md](docs/testing.md))。
- 同じリポジトリへの実装委任を、同時に走らせないでください。

詳細は [docs/operations.md](docs/operations.md) にあります。

## トラブルシューティング

wrapper の失敗は、stdout の `[GROK_WRAPPER_ERROR] <理由>` と、0 以外の終了コードで示します。Grok 自身の失敗のときは、多くの場合、理由の後ろに Grok の stderr を付けます。

| 出力 | 状況と対処 |
| --- | --- |
| `'grok' CLI not found in PATH.` | `grok` が PATH に無い。環境変数 `GROK_BIN` に実行ファイルの絶対パスを入れてもよい。WSL では `~/.local/bin` が PATH に無いことがある |
| `bash wrapper requires python3 ...` | python3 を入れるか、PowerShell 版を使う |
| `grok reported an error: ...`、`grok returned unparseable or empty output.` | Grok が失敗した。後ろの stderr を読む。認証は `grok login`(ブラウザの無い環境では `grok login --device-auth` か `XAI_API_KEY`) |
| `grok timed out after <N>s`(終了コード 2) | 時間切れ。`-Timeout` / `--timeout` を延ばすか、依頼を分ける |
| `grok stopped with stopReason <値>` | `end_turn` 以外で止まった。ターン数の上限なら、質問系で `-MaxTurns` / `--max-turns` を上げる |
| 回答の後ろに `[GROK_DENIED_ACTIONS] ...` | deny の対象に触れて拒否された。終了コードが 0 で `[GROK_WRAPPER_ERROR]` が無ければ、回答は成功として返っている |
| `grok produced no response because a tool call was denied or blocked.` | 拒否のあと回答が空だった。まず `[GROK_DENIED_ACTIONS]` の理由を読む |
| `Path confinement cannot be built: ...` | 作業フォルダのパスに使えない文字がある、または Windows でドライブのパスでない。別のフォルダを使う |
| `The grok command line is <N> characters ...` | PowerShell 版で引数が Windows の上限を超えた。作業フォルダのパスを短くするか、許可するコマンドを減らす |
| `-AllowCommand, -AllowCommandFile and -DangerouslySkipPermissions require the environment variable GROK_ALLOW_DANGEROUS=1 ...` | シェルの opt-in に鍵が無い。その呼び出しにだけ環境変数を付ける |
| `Allowed command from ... contains a character ...` | 閉じたリストで扱えない文字や形。使える文字は [docs/security-model.md](docs/security-model.md) にある |
| stderr の `GROK: warning=sandbox_not_enforced ...` | Windows の Grok 1.0.104 の既知の通知。失敗ではない |
| `[GROK_IMPLEMENT_ERROR] Working tree is not clean.` | 実装委任の対象に未コミットの変更がある。片付けてから再実行する。stash も破棄もしない |
| 終了コード 6 / 7 | 実装委任のガードが止めた。確認が済むまで、そのリポジトリで git コマンドを動かさない。手順は [docs/implement.md](docs/implement.md) |

再実行のしかたは次のとおりです。

- 再実行を伴う対処(時間やターン数の上限を上げる、原因を直す)は、同じ依頼につき1回までにします。
- リポジトリを直接読ませていたときは、再実行の前に前後比較を行い、変化があれば再実行せずに報告します。
- 実装委任が途中で止まると、変更が作業ツリーに残ることがあります。残っていれば、最初からやり直しません。
- 同じ `-Session` で続けるのは、終了コードが 2(時間切れ)で、ガードと検収が失敗していないときだけです。
- それ以外は、失敗の理由と残った変更を確かめて、ユーザーが扱いを決めます。

各行の詳細は [docs/operations.md](docs/operations.md) にあります。

インストール済みのスキルの挙動がこの README と違うときは、配置先のコピーが古い可能性があります。installer を再実行して更新してください。

## テスト

自動テストは偽の `grok` を使い、実 Grok は起動しません。PowerShell 版の全体は次のとおりです。

```powershell
Get-ChildItem scripts\tests\test-*.ps1 | ForEach-Object {
    powershell -ExecutionPolicy Bypass -NoProfile -File $_.FullName
}
```

- bash 版の流し方、ケース名で絞る方法、所要時間は [docs/testing.md](docs/testing.md) にあります。
- 実 Grok を使う手動の確認(`scripts/tests/real-grok-policy.*`、`scripts/tests/real-grok-paths.*`)も、同じ文書にあります。
- Grok を更新したら、この手動の確認で deny の照合を確かめてください。

## 構成

- `.agents/skills/`: Codex 向けの正本です。frontmatter は `name` と `description` のみです。Antigravity CLI への導入もこのコピーを使います。
- `.claude/skills/`: Claude Code 向けです。`disable-model-invocation: true` を付けます。
- `scripts/`: 開発用の正本です。
- `*/skills/<skill>/scripts/`: 配布用のコピーです。`tools/sync-skill-scripts.ps1` で同期します。
- `docs/`: 目的([docs/purpose.md](docs/purpose.md))と詳細文書です。

Grok と Antigravity CLI の関係は次のとおりです。

- Grok は `%USERPROFILE%\.claude\skills` と `%USERPROFILE%\.agents\skills` を、自分のスキルとして読みます。
- このリポジトリを Claude Code または Codex にグローバルインストールすると、Grok のセッションからも同じスキルが見えます。
- Antigravity CLI の配置先 `%USERPROFILE%\.gemini\antigravity-cli\skills` は、Grok の探索対象ではありません。
- Grok 用の installer は置きません。

開発時の同期ツールの使い方は [docs/testing.md](docs/testing.md) にあります。

## 詳細文書

| 文書 | 内容 |
| --- | --- |
| [docs/purpose.md](docs/purpose.md) | このスキル集の目的と、レビューの基準 |
| [docs/security-model.md](docs/security-model.md) | 安全設計と限界。開ける指定の条件、コマンド実行、作業フォルダの外、deny、hooks |
| [docs/implement.md](docs/implement.md) | 実装委任のガード、終了コード、印、検収 |
| [docs/repo-direct-read.md](docs/repo-direct-read.md) | リポジトリを直接読ませる使い方 |
| [docs/media.md](docs/media.md) | 添付(画像、音声、動画、PDF)と、画像・動画の生成 |
| [docs/operations.md](docs/operations.md) | 運用上の注意、トラブルシューティングの詳細、前提の詳細 |
| [docs/testing.md](docs/testing.md) | テスト、実 Grok での確認の記録、同期ツール |

## まだやらないこと

- Grok の対話 TUI への相乗り

## 運用方針

個人開発・個人管理のプロジェクトです。利用・fork は歓迎しますが、issue や PR への応答・取り込みは保証しません。脆弱性の報告は issue ではなく [SECURITY.md](SECURITY.md) の手順(GitHub Private Vulnerability Reporting)でお願いします。

## ライセンス

[MIT License](LICENSE)
