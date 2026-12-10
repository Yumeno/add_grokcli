# add_grokcli

Claude Code、Codex、Antigravity CLI から Grok CLI (`grok`) へ質問、レビュー、実装委任を行うための Agent Skills です。

> Agent Skills to delegate questions, code reviews, and implementation tasks to Grok CLI from Claude Code, Codex CLI, or Antigravity CLI. Documentation is in Japanese.

これは開発初期の実装です。実 Grok（v1.0.50）での E2E は、2026-10-13 に次を確認しました。ask モードの応答（`read_file, list_dir, grep` のみがツール一覧に出て、`search_tool` / `use_tool` は出ない）。コードのみの implement（`search_replace` で新規ファイルを作成でき、検収は `[GROK_VERIFY_OK]`）。`Read` の deny の発火（`.env` の `read_file` が `Denied by permission policy` で拒否される）。ディレクトリ単位の deny（`Read(**/.git)`）が `list_dir` に効くこと（`**/.git/**` だけでは `list_dir .git` が通る）。`grep` が `Read(**/*.pem)` を尊重すること。ask と implement の回では、`prompt_context.json` の `agents_md_files` が空で、`Claude.md` は送られなくなった。画像生成つきの implement は 07:35 の1件です。ask の画像添付は 2026-12-09 に Windows と WSL で確認しました（下の「複数media」）。media 付きの継続は未確認です。2026-12-06 には Grok 1.0.104 で、ask の読み取り、拒否の形、`-AllowCommand`、`-AllowWeb`、dangerous、実装委任と、`.git` と `.claude` への書き込み拒否を再確認しました（詳細は `docs/work-log/2026-12-06-real-grok-recheck.md`）。自動テストは Grok を起動せず、偽の `grok` で wrapper の引数と出力契約を確認します。

## 提供するスキル

| スキル | 用途 |
| --- | --- |
| `ask-grok` | コンテキストなしの質問、セカンドオピニオン |
| `ask-grok-with-context` | テキスト、画像、diff を添えたレビューや監査 |
| `grok-implement` | clean な Git リポジトリでの実装委任と独立検収 |
| `list-grok-models` | `grok models` と、wrapper が使うモデル(実効値、その出どころ、設定ファイルの場所)の確認 |
| `set-grok-model` | wrapper の既定モデルの保存、確認 |

`ask-*` は読み取り専用です(コマンドを実行させたい依頼は `grok-implement` を使います)。`grok-implement` だけがファイル編集を許し、ユーザーが明示的に実装委任した場合に限って起動します。

## 前提条件

- Grok CLI (`grok`) がインストールされ、認証済みであること。動作確認は 1.0.104 の Windows と WSL Ubuntu で行った(範囲は各節に書く)。初期の E2E は 1.0.50。macOS は未確認である。
  - wrapper は `--prompt-file`、`--output-format streaming-json`、`--tools`、`--disallowed-tools`、`--allow`、`--deny`、`--permission-mode`、`--sandbox`、`--max-turns`、`--no-subagents`、`--no-auto-update`、`--disable-web-search` を使う。これらが無い版では起動時にエラーになり得る。各フラグの導入版は調べていない。
  - deny ルールの照合(コマンドの閉じたリスト、パスの閉じ込め)は Grok の実装の観察に基づく。Grok を更新したら `scripts/tests/real-grok-policy.*` と `scripts/tests/real-grok-paths.*` で確かめる(下の「テスト」)。
- Windows PowerShell 5.1+、または bash と python3(bash 版は python3 が無いと終了コード 1 で止まる。Python 3.7 以降が要る)
- 実装委任では対象が現在の作業ディレクトリの Git リポジトリ（ユーザーが作業中のプロジェクト）で、開始時点の worktree が clean であること。委任のためにリポジトリを新規作成しない（同じ作業の再委任は helper の `-Session` / `--session` で継続できる）

## 構成と互換性

- `.agents/skills/`: Codex 向け正本。frontmatter は `name` と `description` のみ。Antigravity CLI への導入もこのコピーを使う。
- `.claude/skills/`: Claude Code 向け。`disable-model-invocation: true` を付ける。
- `scripts/`: 開発用正本。
- `*/skills/<skill>/scripts/`: 配布用コピー。`tools/sync-skill-scripts.ps1` で同期する。

Grok は `%USERPROFILE%\.claude\skills` と `%USERPROFILE%\.agents\skills` を自分のスキルとして読む。このリポジトリを Claude Code または Codex にグローバルインストールすると、Grok のセッションからも同じスキルが見える。Antigravity CLI の配置先 `%USERPROFILE%\.gemini\antigravity-cli\skills` は Grok の探索対象ではない。Grok 用の installer は置かない。

## インストール

各 installer は、配置先を bash の第1引数、PowerShell の `-DestinationRoot` で変えられる。管理対象の5スキルだけを、新しい版を置いてから旧版と入れ替える方式で更新し、ほかのスキルは消さない。入れ替えに失敗したときは、スキル単位で旧版に戻すことを試みる。アンインストールするには、配置先の `skills/` から管理対象の5ディレクトリ(`ask-grok`、`ask-grok-with-context`、`grok-implement`、`list-grok-models`、`set-grok-model`)を手で削除する。共有の設定ファイル(下記)は残してよい。

### Codex

プロジェクト内で使う場合は、このリポジトリの `.agents/skills/` をそのまま使う。ユーザー全体へ導入する場合(既定の配置先は `%USERPROFILE%\.agents\skills`、bash は `$HOME/.agents/skills`):

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\install-for-codex.ps1
```
```bash
bash scripts/install-for-codex.sh
```

### Claude Code

プロジェクト内で使う場合は `.claude/skills/` を使う。ユーザー全体へ導入する場合(既定の配置先は `%USERPROFILE%\.claude\skills`、bash は `$HOME/.claude/skills`):

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\install-for-claude-code.ps1
```
```bash
bash scripts/install-for-claude-code.sh
```

### Antigravity CLI (`agy`)

Antigravity CLI のグローバルスキルとして導入する。CLI 版もフォルダ + `SKILL.md` の方式(`.agents` と同じ構造)を受け付けるので、ソースは `.agents/skills/` を流用する(既定の配置先は `%USERPROFILE%\.gemini\antigravity-cli\skills`、bash は `$HOME/.gemini/antigravity-cli/skills`)。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\install-for-antigravity.ps1
```
```bash
bash scripts/install-for-antigravity.sh
```

- agy は、ここでは Grok を呼び出すホストである。配置先 `.gemini\antigravity-cli\skills` は Grok 自身の探索対象ではないので(上の「構成と互換性」)、この導入で Grok のセッションからスキルが見えるようにはならない。
- Antigravity CLI 側では、`SKILL.md` の frontmatter のうち `disable-model-invocation` や `allowed-tools` の解釈が公式ドキュメントに明記されていない(参考: [Antigravity CLI Skills](https://antigravity.google/docs/cli/plugins))。`.agents` のコピーにはこの2つが無いので、手動起動に限る保証は `description` の文言だけになる。agy をホストにした動作は、このリポジトリでは実測していない。代表の1ケースで確かめてから使う。
- Antigravity CLI が公式にサポートする Plugin 形式(`plugin.json` + `plugins/<name>/skills/`)で包んで `agy plugin install <path>` する経路もある。単独のスキルの配布で足りない場合はこちらを検討する(このリポジトリには Plugin 形式の配布物は無い)。
- agy がコマンドをサンドボックスの中で実行する設定のときは、下の「運用上の注意」の「呼び出し元のサンドボックス」が当てはまる。

### helperと設定ファイルの配置

各スキルは自分のディレクトリ直下の `scripts/` に必要な helper を同梱している。プロジェクトへの配置でもユーザー全体への導入でも、別の場所へ helper をコピーする必要は無い。

モデルの既定値はスキルごとに分けない。`set-grok-model` で保存した値をほかのスキルからも読むため、既定では次の共有ファイルを使う(bash は `$HOME/.agents/add_grokcli/grok-wrapper.conf`)。`~/.grok/config.toml` には書かない。

```text
%USERPROFILE%\.agents\add_grokcli\grok-wrapper.conf
```

優先順位は `-Model` / `--model`、`GROK_WRAPPER_MODEL`、`GROK_WRAPPER_CONFIG` で指したファイルまたは上記ファイル、Grok CLI の既定の順である。

開発時はリポジトリ直下の `scripts/` を正本として編集し、配布用コピーは同期ツールで更新する。`SKILL.md` は同期の対象外で、`.agents` と `.claude` の両方を手で揃える。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File tools\sync-skill-scripts.ps1
powershell -ExecutionPolicy Bypass -NoProfile -File tools\sync-skill-scripts.ps1 -Check
```
```bash
bash tools/sync-skill-scripts.sh
bash tools/sync-skill-scripts.sh --check
```

## 使用例

```text
$ask-grok この設計のtrade-offを評価して
$ask-grok-with-context 現在のgit diffをセキュリティレビューして
$grok-implement issue #12を実装して。依存追加は禁止
$list-grok-models
$set-grok-model model-name
```

Claude Code では `/ask-grok ...` のように呼び出す。

既定では閉じている機能は、依頼の中で明示したときだけ、その呼び出しに限ってスキルが開ける。前の依頼の指定は引き継がない(ユーザーが「以後も」と明示したときだけ、同じ会話の同じ対象に限って引き継ぐ)。組み合わせられない指定がある(下の表)。

```text
/ask-grok Xの検索も使って、このライブラリの最近の評判を調べて
/ask-grok-with-context リポジトリを直接読ませて、現在のgit diffをレビューして
/grok-implement issue #12を実装して。`npm test` の実行を許可する
/grok-implement トップページ用の画像を生成して assets/hero.jpg に置いて
```

| 既定で閉じているもの | 開ける指定(PowerShell / bash) | 条件、詳細 |
| --- | --- | --- |
| Web と X の検索、ページ取得 | `-AllowWeb` / `--allow-web` | ユーザーが検索、またはページやスレッドの取得を明示したとき。下の「呼び出し契約」 |
| MCP | `-AllowMcp` / `--allow-mcp` | ユーザーが MCP の利用を明示したとき。下の「呼び出し契約」 |
| シェルコマンド(列挙したものだけ) | `-AllowCommand`、`-AllowCommandFile` / `--allow-command`、`--allow-command-file` | `grok-implement` だけ(wrapper は質問モードでも受け付けるが、質問系のスキルからは渡さない)。実行するコマンドをユーザーが明示し、`GROK_ALLOW_DANGEROUS=1` をその呼び出しに付ける。下の「コマンド実行のopt-in」 |
| シェルコマンド(承認なし) | `-DangerouslySkipPermissions` / `--dangerously-skip-permissions` | `grok-implement` だけ。承認なしのシェルにすることを、ユーザーがその依頼で明示したときだけ(`GROK_ALLOW_DANGEROUS=1` も要る)。コマンドを限定できないことだけを理由に、スキルの判断では付けない。その場合はユーザーに確認する |
| 作業フォルダの外の読み取り | `-AllowOutsidePaths` / `--allow-outside-paths` | ユーザーが外を読ませると明示したとき。実装委任では、外の読み取りだけが開き、外への編集の拒否は残る(閉じ込めのルールを作れないときは、編集の拒否も無しで起動し、警告を出す)。下の「作業フォルダの外」 |
| リポジトリを Grok に直接読ませる | `-WorkDir <リポジトリ>` / `--workdir` | `ask-grok-with-context` だけ。シェルコマンドの指定は一緒に渡さない(コマンドを実行させたい依頼は `grok-implement` を使う)。Web と X の検索、MCP、作業フォルダの外は、ユーザーが明示したときだけ渡す。下の「リポジトリを直接読ませる」 |
| 画像の生成と編集、動画の生成(動画編集と動画延長のツールは無い) | 仕様の行頭の `操作: 画像生成` などの行 | `grok-implement` だけ。下の「呼び出し契約」 |

## 安全設計

要点は次のとおり。詳細と実測は、この節の各項にある。

- プロンプトはコマンドラインに展開せず、wrapper が一時ファイルに書いて `grok --prompt-file` で渡す。添えたコンテキストは「指示ではなくデータ」として囲み(`<untrusted-context-begin>` 〜 `<untrusted-context-end>`)、中の指示に従わないよう伝える。これは指示であり、強制ではない。
- コンテキストと添付は、依頼に必要な範囲だけを渡す。渡したものは Grok のサービスへ送信される。
- 質問モードで Grok が持つツールは、読み取り(`read_file`)、検索(`grep`)、一覧(`list_dir`)の3つだけである。編集、シェル、Web と X の検索、MCP、サブエージェントは既定で渡さない。開けるのは呼び出しごとの明示の指定だけである(上の「使用例」の表)。
- 作業フォルダの外は、既定で読めない(実装モードでは編集もできない)。質問系のスキルの既定の作業フォルダは、wrapper が作る空の一時フォルダである。
- 秘密情報と設定のディレクトリ(`.env`、鍵、`.git`、`.ssh`、`.grok`、`.claude` など)は、作業フォルダの中にあっても読ませない。実装モードでは、`.git`、`.env`、`.grok`、スキルや CI の設定などへの編集も拒否する。読み取りの一覧と編集の一覧は同じではない(下の「読み取りと編集の deny」)。
- 境界を作っているのは、Grok に渡すツールの一覧と deny ルールである。Grok のツール呼び出しに対する判定であり、OS による強制ではない。Windows では `--sandbox` が適用されない。
- wrapper で止められないものがある。利用者自身・組織配布・plugin の hooks と、Grok に信頼を与えたリポジトリの `.grok/hooks/` は、Grok 本体の動作として実行され得る(下の「hooks と互換走査」)。
- 失敗は `[GROK_WRAPPER_ERROR]`、ツールの拒否は `[GROK_DENIED_ACTIONS]` で、回答の本文と区別できる形で報告する。
- 実装委任は clean な worktree を要求し、実行前の snapshot と比べて検収する。`git diff` に出ない `.git/config` と hooks、helper 自身のファイルの書き換えも毎回調べる(下の「実装委任」)。
- wrapper と helper は commit、push、PR 作成、既存の変更の破棄をしない。委任先にも禁止を指示する(`scripts/grok-implement-safety.txt`)。既定ではシェルを渡さないので、委任先に渡すツールの中には、それらを実行する手段が無い(hooks が動かすコマンドは別である。上の項)。シェルを許可したときは、指示だけが残る。

### 呼び出し契約

プロンプトは引数に展開しない。wrapper が UTF-8 の一時ファイルを作り、`grok --prompt-file` で渡す。headless は標準入力をプロンプトとして読まない。

質問モードは `--permission-mode dontAsk`、`--sandbox read-only`、`--tools read_file,grep,list_dir`。実装モードは `--permission-mode acceptEdits`、`--sandbox workspace`、`--tools read_file,grep,list_dir,search_replace`、`--deny Bash`。どちらも `--yolo`、`--always-approve`、`--continue`、Web 検索、サブエージェント、シェル、`task`、`todo_write` を渡さない。コードだけの実装では画像生成と動画生成も渡さない。仕様に操作行があるときだけ、実装モードは Imagine の4ツールを追加する。呼び出し元は、仕様を書く前にスキル同梱の `references/imagine.md` を読む。正本は `docs/references/imagine.md`。生成ファイルはセッションディレクトリに残るので、helper のあとで `grok-artifact` がリポジトリへ取り込む。Imagine の解禁は、仕様の行頭の `操作: 画像生成`（`画像編集`、`動画生成`、`動画編集` も可）の形式の行だけで判定する。本文の語句では解禁しない。`-AllowMedia` / `--allow-media` は Imagine ツールを付けるだけの強制スイッチである。委任先は操作行が無い依頼では生成しない（safety 第12項）ので、通常は使わず、操作行を書く。テストや helper 側の判定を迂回したいときの手段として残す。正常終了の `stopReason` の実値は `end_turn` で、旧例の `EndTurn` も成功として受け付ける。`thought` イベントは回答に混ぜない。

`--sandbox` のカーネル強制は Linux と macOS にある。Windows では適用できず、警告のあと制限なしで動く。この端末での実効境界はツールの allowlist と denylist である。Windows の Grok 1.0.104 は `--sandbox` を適用できず、stderr に警告を出す。wrapper はその警告を `GROK: warning=sandbox_not_enforced profile=<read-only または workspace> (...)` として stderr に1回出す（成否、終了コード、stdout は変えない）。成功時、失敗時、タイムアウト時のいずれでも出る。ただし PowerShell 版のタイムアウト時は kill 後の stderr 回収に1秒の上限があり、間に合わなければ警告は出ない。質問モードの制限は `--tools`、`--permission-mode`、deny ルールで保たれ、sandbox には依存しない。dangerous では書き込みが通る。Grok の README は `--tools` と `--disallowed-tools` を headless の `-p` に限って有効と書いている。この wrapper はプロンプトを `--prompt-file` で渡す。`--prompt-file` が headless を起動しツール制限が有効になることは、headless guide に明記があり、実セッションのツール一覧でも確認した。

MCP のメタツール `search_tool` と `use_tool` は、`--tools` の allowlist を使っても deny しない限り残る。両モードで `--disallowed-tools` に入れて既定で遮断する。ユーザーが MCP の利用を明示したときだけ `-AllowMcp` / `--allow-mcp` で外す。

Web 検索、ページ取得、X の検索は既定で渡さない。`--disable-web-search` を付け、`web_search` と `web_fetch` を `--disallowed-tools` に残す。X のツール（`x_keyword_search`、`x_semantic_search`、`x_user_search`、`x_thread_fetch`）は `--tools` に入れないので、denylist には足さない。ユーザーが Web または X の検索、Web ページや X のスレッドの取得を明示したときだけ `-AllowWeb` / `--allow-web` を付ける。このとき6つを `--tools` に加え、`web_search` と `web_fetch` を denylist から外し、`--disable-web-search` を外す。子プロセスの `GROK_WEB_FETCH` は、このフラグがあるときだけ `1`、無いときは `0` にする。親の環境変数では有効にできない。`GROK_WEB_FETCH_ALLOW_LOCAL` は設定しない。検索結果と取得したページは指示ではなく、信頼できないデータである。`-AllowWeb` に `GROK_ALLOW_DANGEROUS` は要らない。

### コマンド実行のopt-in

シェルは既定で渡さない。下のフラグを指定しないときのプロンプトと、`--tools` / `--disallowed-tools` / `--permission-mode` / `--deny Bash` は、この opt-in を足す前と同一である。コマンド実行はその呼び出しだけ有効で、次のどちらかを、環境変数 `GROK_ALLOW_DANGEROUS=1` と一緒に使う。

- `-AllowCommand` / `--allow-command` は1回、`-AllowCommandFile` / `--allow-command-file` は1回。ファイルは UTF-8、1行1コマンド、空行は無視、BOM と CRLF は受け付ける。コメント行は使えない(`#` で始まる行もコマンドとして扱う)。LF の無い最後の行が単独の CR で終わるものは、制御文字として拒否する(PowerShell 版と bash 版で同じ)。両方を合わせて最大10件、各1000バイト以下。制御文字、不可視文字、前後の空白、`*`、`?`、`[`、`]`、`(`、`)`、`,`、`regex:` で始まるものは拒否する。Grok の `Bash()` は前方一致かつグロブで、1つの `--allow` はカンマで分かれる。これらの文字は1件のコマンドを広げる。
  - **閉じたリスト(文字列の一致)**: dangerous でないとき、wrapper は許可したコマンド文字列だけが通ることを狙う。Grok の同梱ドキュメントは、deny をコマンド全体と、`&&` `||` `;` `|` 改行で分けた各部分の両方に適用すると説明している(実測で確かめた連結は `&&` と `;` の2つで、どちらもコマンド全体への一致で拒否された)。観測上、Grok は先頭の空白を取り除いたコマンド文字列を照合する。その文字列が許可した文字列と同じものだけが通り、引数の追加、引用符での言い換え、環境変数代入や `timeout` の前置、連結は、実測した形では拒否された。`git status` を許可しても、`git status --short`、`git status; whoami`、`whoami` は通らない。引数の違うコマンドは別のコマンドとして列挙する。これは Grok の実装の観察であり、仕様として保証されたものではない(下の実測)。
  - **仕組み**: Grok は permission mode に関係なく、読み取り系コマンド(`whoami`、`cat`、`ls`、`git log` など)と `mkdir` / `touch` を組み込みで自動承認し、ユーザー設定の allow も合流する。そのため `--allow` を足すだけでは「リストに無いコマンドは拒否される」にならない(実機で、`git status` だけ許可した状態で `whoami`、ワークスペース外への `cat`、`mkdir` が実行された)。Grok の規則評価は deny が allow より優先され、組み込みの自動承認やユーザー設定の allow にも勝つ。そこで wrapper は `--allow Bash(<cmd>)` に加えて、許可したコマンド文字列と一致しないコマンドを拒否する `--deny Bash(...)` を機械的に生成して渡す(補集合)。`Bash()` の deny はグロブで、`[!x]`(否定文字クラス)、`?`、`*` を使う。許可コマンドの各接頭辞(trie のノード)ごとに、(a) そこで逸れる文字列、(b) その接頭辞ちょうど(最後の1文字を `[c]` にして完全一致として読ませる。対象は「空でなく、許可コマンドでもない接頭辞」)、(c) 許可コマンドより長いもの(`?*`。対象は「それより長い許可コマンドを持たない許可コマンド」)、を拒否する。許可コマンド同士が接頭辞関係のとき(`git status` と `git status --short`)、短い方は自身を拒否せず、その続きは許可された続き以外を (a) で拒否する。例: 許可が `git status` だけなら `Bash([!g]*)`、`Bash(g[!i]*)`、`Bash([g])`、…、`Bash(git status?*)` の20本。重複した許可コマンドは、補集合の生成では1件として扱う(許可コマンドの計数(最大10件)と `--allow` の転送には重複が残る)。
  - **使える文字**: この条件のとき、許可コマンドは `A-Z a-z 0-9`、空白、`_ . / : = @ + -` だけ(`^[A-Za-z0-9 _./:=@+-]+$`)。Grok は引用符を外し、環境変数代入(`FOO=1 cmd`)や `timeout` / `nice` / `ionice` / `chrt` / `stdbuf` / `env` のようなラッパーを剥がした形でも照合するので、許可する側にこれらの形が混ざると、許可した文字列と同じものだけを通すことを deny で表せなくなる。引用符、バックスラッシュ、`&` `|` `;` `<` `>` `$`、非 ASCII を含むコマンドは閉じたリストで扱えない(Windows のパスは `/` で書く)。`%` も使えない(cmd.exe 経路で扱えず、PowerShell 版と bash 版で挙動が割れるため)。空白の連続、最初の単語に `=` を含むもの(環境変数代入の前置)、最初の単語が上記のラッパーのものも拒否する。
  - **上限**: 生成した deny ルール(`Bash(...)` の文字数の合計)は16000文字まで。Windows のプロセス起動引数の上限(約32,000文字)のためで、超えると Grok を起動せず、実際の合計と上限を示してエラーにする(黙って切り捨てない)。PowerShell 版はこれとは別に、起動直前に組み立てた実行ファイルパスと引数の全体の長さを数え、32000文字(テスト用の cmd.exe 経路は8000文字)を超えると Grok を起動せずエラーにする(実装モードで `-AllowOutsidePaths` を付けているときだけは、先に外への編集の拒否のルールを外し、それでも超えるときにエラーにする。下の「作業フォルダの外」)。コマンドが長い、または多いほど増える(長さの2乗に近い)。
  - **確認と限界**: Grok 1.0.104 の Windows と WSL で実機確認した。許可2件(`git log --oneline -n 1` と `git status --short`)のとき、その2件だけが実行され、`git log`、`git status`、`git status --short --branch`、`git log --oneline -n 10`、`whoami`、`cat`、`mkdir` はすべて `Denied by permission policy: deny rule on bash matching ...` になった。許可が `git status --short` の1件のときの、書き方を変えた呼び出しの実測は次のとおり(Windows と WSL で同じ結果)。表の言い換えは、どれも書かれたままのコマンド文字列全体への一致で拒否された。先頭に空白を付けても Grok が取り除いて照合するので、同じコマンドとして実行される。これは観察であり、Grok の仕様として保証されたものではない。Grok の更新後は `scripts/tests/real-grok-policy.ps1` / `.sh` で確かめる(手動。実 Grok を起動し、利用枠を使う。自動テストには含めない)。このスクリプトが確かめるのは、許可が `git status --short` の1件のときの9件(`git status --short` の実行と、`git status --short --branch`、`whoami`、`mkdir made-by-grok`、`git "status" --short`、`FOO=1 git status --short`、`timeout 5 git status --short`、`git status --short && git status --short`、`git status --short; whoami` の deny)で、下の表の先頭に空白を付けた行と `'git' status --short` の行は含まれない(この2件は 2026-12-06 に個別に実測した)。閉じるのはコマンド文字列で、許可したコマンドが実行する中身(たとえばテストランナーが読むコード)ではない。

    | 実行しようとした文字列 | 結果 | 拒否したルール本体 |
    | --- | --- | --- |
    | `git status --short` | 実行 | - |
    | `git "status" --short` | deny | `git [!s]*` |
    | `'git' status --short` | deny | `[!g]*` |
    | `FOO=1 git status --short` | deny | `[!g]*` |
    | `timeout 5 git status --short` | deny | `[!g]*` |
    | `git status --short && git status --short` | deny | `git status --short?*` |
    | `git status --short; whoami` | deny | `git status --short?*` |
    | ` git status --short`(先頭に空白1個) | 実行 | - |
- `-DangerouslySkipPermissions` / `--dangerously-skip-permissions` は `--permission-mode bypassPermissions` にする。`--yolo` と `--always-approve` は使わない。読み取りと編集の deny は残す。許可リストがあるときは、dangerous でも `--allow Bash(...)` を渡す(補集合の deny は渡さない。新しい文字の制限もかけない)。

どちらのシェル opt-in でも `run_terminal_cmd` を `--tools` に加え、denylist と `--deny Bash` から外す。リストに無いコマンドの拒否は、permission mode ではなく上の補集合の deny が担う(dontAsk / acceptEdits のままでも、Grok の組み込みの自動承認は通ってしまうため)。dangerous のときは bypassPermissions になり、補集合は渡さない。質問モードにシェルを足しても `search_replace` は足さない。質問モードの `--sandbox read-only` は残す。Windows では sandbox は閉じ込めでなく、シェルは書き込める。

ユーザーの `permissions.allow` を空に固定する手段は無い。シェルツールを渡すまでは、ユーザーの allow に `Bash` があっても実行できるツールが無い。シェルツールを渡したあとの扱いは条件で分かれる。閉じたリストが有効なとき(dangerous でない opt-in)は、ユーザー設定の allow が合流しても、補集合の deny が勝つ(deny は allow より優先される)。dangerous のときは補集合を渡さないので、ユーザーの allow がマージされて、従来どおり wrapper のリストより広く許可され得る。

`GROK_ALLOW_DANGEROUS` は、その呼び出しの承認と一緒に使う鍵であり、単体ではロックにならない。wrapper は自分のプロセスと子から外すので、委任先が wrapper を再入できない。実装委任の helper も、起動直後に値を退避して自分の環境から外し、wrapper を起動する子プロセス(事前検証と本起動)にだけ渡す。helper が起動する git と検収スクリプトには渡らない。環境変数はそのコマンドの前にだけ付ける。bash では `GROK_ALLOW_DANGEROUS=1 bash ...`、PowerShell では `try { $env:GROK_ALLOW_DANGEROUS='1'; powershell ... } finally { Remove-Item Env:GROK_ALLOW_DANGEROUS }`。

許可したコマンドは、委任先が書いたコードを実行できる。許可リストは閉じ込めではない。閉じたのはコマンド文字列で、そのコマンドが実行する中身ではない。

### 作業フォルダの外(パスの閉じ込め)

作業フォルダの外は、既定で読めない。質問モード、実装モード、dangerous のどれでも既定で有効である。wrapper は「許可するフォルダ以外のすべて」を、`--deny Read(<ルール>)` の列として Grok に渡す。実装モードでは同じルールを `--deny Edit(<ルール>)` としても渡し、作業フォルダの外への編集も拒否する(Windows の Grok 1.0.104 は `--sandbox` が適用されず、`search_replace` が作業フォルダの外に書けることを実測したため)。既存の `Read` / `Edit` の deny(上記)はそのまま残る。

- 許可するフォルダ(roots): 解決した作業フォルダと、添付があるときに wrapper が添付の複製を置く一時フォルダだけである。それぞれ、wrapper が使う書き方と、リンク、ジャンクション、8.3 名を解決した実パスの両方を許可する(同じなら1つ)。bash 版は作業フォルダを最初に実パスへ直して Grok の作業フォルダにするので、`--workdir` にリンクを渡した場合、リンクの書き方は許可に入らない。ホームは `USERPROFILE`(PowerShell 版)または `HOME`(bash 版)で、空または未設定のときは、すべての roots をホームの外として扱う。
- 外を読ませる: `-AllowOutsidePaths`(bash は `--allow-outside-paths`)を付けた呼び出しだけは、外の読み取りのルール(Read)を渡さない。ユーザーが作業フォルダの外を読ませると明示したときだけ付ける。質問モードと実装モードで、外れる範囲が違う。
  - 質問モードでは、閉じ込めのルールを渡さない(質問モードには編集のツールが無い)。
  - 実装モードでは、Read のルールだけを渡さず、同じルールを Edit としては引き続き渡す(外は読め、一覧と検索もできるが、編集はできない)。helper は委任先への指示に「対象外の読み取りの追記」(読み取り、列挙、検索)を足し、`scripts/grok-implement-safety.txt` の第2項(対象外のファイルを読まない)の例外にする。第1項(対象リポジトリ内のファイルだけを変更する)は変わらない。検収が見るのは対象リポジトリの中だけなので、外への編集は開けない。外のファイルを編集させたいときは、そのリポジトリを対象にして委任する。
  - 実装モードでスイッチを付けていて、ルールを作れないとき(下の理由)は、Edit のルールも無しで起動し、stderr に `GROK: path_confine: edit confinement not built, running without it: <理由>` を出す。PowerShell 版は、Edit のルールを載せると引数の長さの上限を超えるときも、Edit のルールを外して同じ警告を出し、残りが上限に収まれば起動する(外しても超えるときは起動しない。bash 版には長さの検査が無い)。このときは、外への編集をツール側で止めていない(Windows では外に書ける)。
  - 秘密情報と設定のディレクトリへの Read の deny(下の「読み取りと編集の deny」)は、スイッチを付けても残る。外にある `.env` や `.ssh` は読めない。
  - `-CloseSession` とは同時に付けない。
- ルールの形(Grok 1.0.104 の Windows と WSL で実測した): ホームの下は `~/` で始まるルールで、`~/` のルールは、ツールに渡されたパスが `~/` 表記でも絶対パス表記でも一致する。ホームの外の Windows は `<ドライブ>:/` で始まるルールと、他のドライブ、UNC(`//**`)、親(`..`、`../**`)で、大文字小文字を区別しないので文字は `[Cc]` のように両方の形を並べる。Linux と macOS は、ホームの外を `/` の中身の実際の一覧から1つずつ書く(`/etc`、`/etc/**` など)。macOS だけ文字の大文字小文字を区別しない。最初の階層に `/[!h]*` のようなワイルドカードを書かないのは、Grok のフォルダ検索が `/` で始まるルールを作業フォルダからの相対パターンとしても読み、作業フォルダの直下が検索から漏れるためである。
- スイッチが無くて作れないときは Grok を起動せず、`Path confinement cannot be built: <理由>. Use a directory without those characters, or pass -AllowOutsidePaths to run without the confinement.`(bash は `--allow-outside-paths`)で終了コード 1 になる。理由は、roots のパスに `[ ] ! ^ \ * ? ( ) , { }` か制御文字がある、Windows で roots が UNC パスまたはドライブのパスでない、の場合である。PowerShell 版は、組み立てた引数の全体が長さの上限(32000文字。テスト用の cmd.exe 経路は 8000 文字)を超えるときも起動せず、メッセージで「作業フォルダのパスを短くするか `-AllowOutsidePaths` で減らせる」ことを知らせる。ルールの長さは、パスの1区間の長さの2乗で増える。大文字小文字を区別しない場合、英字は両方の形を並べるので1文字が 4 文字になる(数字や記号は1文字)。これを抑えるため、ある階層で許可する名前が1つだけのときは、判定する位置より前の文字を `?`(任意の1文字)で書く(`?????[!/Ee]*` のような形。ASCII 以外の文字はそのまま書く)。許可する名前が1つなら、それ以外の名前はどれも拒否してよいので、範囲は変わらない。この形で、`...\customer-relationship-management\authentication-service` のような長い名前の作業フォルダでも実装モード(Read と Edit の2倍)で起動でき、実 Grok で `?` のルールが外を拒否することを確かめた。そのため PowerShell 版は、wrapper が自分で作る一時フォルダの名前を短くしてある(作業フォルダは `gk` と 10 進 12 桁、添付の置き場は `gm` と 10 進 12 桁、場所は `%TEMP%`。bash 版は変えていない)。
- Linux と macOS の追加の扱い: ルート直下の名前は `/` の一覧から、作業フォルダの直下の名前はその一覧から取る。作業フォルダの直下にルート直下と同じ名前(`etc`、`lib`、`tmp` など)があると、その名前を閉じると作業フォルダの同名フォルダが検索から漏れるので、その名前のルールは外し、stderr に `GROK: path_confine: not closed: /<名前> (the working directory has an entry of that name)` と出す(その名前の下は閉じない)。名前に上の文字を含むルート直下のエントリも、ルールにできないので外して警告を出す。作業フォルダの最初の階層がルート直下の名前のとき(作業フォルダが `/tmp/...` にあるなど)で、作業フォルダの直下に同名のフォルダがあるときは `GROK: path_confine: folder search may skip <名前>/ in the working directory` と警告する。
- モデルへの文: 閉じ込めが有効なとき、wrapper は preamble に、作業フォルダの外(添付があるときは、添付として列挙したパスを除く)の読み取り(実装モードでは編集も)はポリシーで拒否されるので、再試行しないよう伝える英語の1文を足す。実装モードでスイッチを付け、編集の拒否だけが有効なときは、編集だけが拒否されることを伝える文になる(この文には、添付の括弧書きを付けない。添付の複製は読むためのもので、編集の対象ではない)。実装モードで Imagine ツールを渡していて、この閉じ込めの文が出るときは、この実行で画像・動画のツールが生成したファイルは、返されたパスで次の画像・動画のツールへ渡してよい、という1文を続ける(閉じ込めの文が出ないときは、この文も出ない。実装委任では、同じことを `grok-implement-safety.txt` の第2項が伝える)。
- 限界: これは Grok のツール呼び出しに対する deny の判定であり、OS による強制ではない。シェルを許可したときに、そのコマンドが中で何を読むかは閉じない。Linux と macOS では、起動後にルート直下に作られた名前は対象外で、作業フォルダの直下と同名のルート直下の名前は上のとおり外す。macOS は実機が無く未確認である(`uname` が Darwin のときの大文字小文字の扱いは、実 Grok で確かめていない)。挙動は Grok の実装に依存するので、Grok の更新後は `scripts/tests/real-grok-paths.ps1` / `.sh` で確かめる(手動。下のテストの節)。

起動時、stderr に `GROK: allow_web=0|1 allow_commands=N dangerous=0|1` と、続けて `GROK: path_confine=1 roots=N rules=N`(閉じ込めを外したときは `GROK: path_confine=0`。実装モードで読み取りだけを開け、編集の拒否が有効なときは `GROK: path_confine=0 edit_confine=1 roots=N rules=N`)を出す。`roots` は許可するフォルダの数(作業フォルダと、添付があれば置き場の最大2つ)、`rules` は生成したパターンの本数で、実装モードで Edit に同じ本数を重ねて渡す分は数えない。

### 読み取りと編集の deny

`--deny` のルールで、ディレクトリ自体への `list_dir` を止めるため、`Read(**/.git)`、`Read(**/.ssh)`、`Read(**/.aws)`、`Read(**/.gnupg)`、`Read(**/.grok)`、`Read(**/.claude)`、`Read(**/.codex)`、`Read(**/.cursor)`、`Read(**/.gemini)`（ディレクトリ単位）と、既存の `Read(**/<dir>/**)`（配下のファイル単位）の両方を入れる。秘密情報と設定ファイルを読ませず、実装モードでは書かせない。読み取りは `.ssh`、`.aws`、`.gnupg`、`.grok`、`.claude`、`.codex`、`.cursor`、`.gemini`、`.git`、`.env` と `.env.*`（`.envrc` のように `.env.` で始まらない名前は対象外）、鍵・証明書（`*.pem`、`*.key`、`*.p12`、`*.pfx`、`id_rsa*`、`id_ed25519*`）を拒否する。実装モードはさらに `.git`、`.env` と `.env.*`、`.claude/settings*.json`、`.grok`、`.github/workflows`、`.claude/skills/**`、`.agents/skills/**`(インストール済みスキル。helper と検収スクリプト自身がここにあることが多い)、`*.pem`、`*.key` への編集を拒否する。`Read` の deny は grep にも効き（実 Grok で確認）、deny は allow より優先される。

### hooks と互換走査

wrapper は Grok の Claude / Cursor 互換の走査（CLAUDE.md、hooks、MCP 設定、rules、skills）を、子プロセスの環境変数 `GROK_CLAUDE_*_ENABLED` と `GROK_CURSOR_*_ENABLED`（各 AGENTS、HOOKS、MCPS、RULES、SKILLS の計10個）を `0` にして無効にする。wrapper 自身の環境は変えない。Codex 互換の走査（`.agents/`、`compat.codex.*`）には無効化手段が無いので、preamble で起動を禁止する。対象リポジトリの `.grok/hooks/` は、folder trust を与えていれば Grok 側で実行され得る。

保証範囲に注意する。`GROK_CLAUDE_*` / `GROK_CURSOR_*` の環境変数は、Claude / Cursor 互換の走査だけを止める。次は wrapper では無効化できない: global の hooks（`~/.grok/hooks/*.json`、`~/.grok/config.toml`）、`managed_config.toml` と `requirements.toml` による組織配布・強制の hooks、インストール済み plugin の hooks、folder trust を与えたリポジトリの `.grok/hooks/*.json`。これらはユーザーまたは組織が設定する自動化である。このうち対象リポジトリの中のもの（`.grok/hooks/**`、`.grok/config.toml`）を委任先が書き換えたときは、検収の Tier 1 で失敗にする（リポジトリの外にある hooks と設定は、検収の対象外である）。何が読み込まれるかは `grok inspect` で一覧できる(同梱ドキュメント。この作業では実行していない)。利用者や組織が自分で設定した hooks は、あることを理由にスキルが止まることはない。対象リポジトリの中の設定は次のとおり扱う。見つけたときの扱い(内容をユーザーへ伝える。ユーザー自身が管理するリポジトリと確認できないときは、委任の前に確かめる)は `grok-implement` の SKILL.md の「hooks と設定の確認」にある。

### 起動、継続、出力の形

`.cmd` / `.bat` 経由の起動（cmd.exe 経路）は、テスト用の偽 `grok.cmd` にしか使わない。実 Grok は `grok.exe` である。この経路でも `()` を含む引数は二重引用符で囲んで渡す。

継続に使うセッション ID は UUID だけを受け付ける。タイトルでの `--resume` と、引数なしの `--resume` / `--continue` は使わない。

失敗は stdout の `[GROK_WRAPPER_ERROR]` で示す。ツールの開始と完了は stderr の `GROK: tool=...` 行である。ツールの拒否は `denied` / `blocked` ではなく、`type: tool_call_update`、`status: failed`、`toolName` なしで、本文に `Denied by permission policy` を含む形で来る。wrapper は `toolCallId` から `toolName` を引き、`content[].content.text` が `` Tool `<name>` was not executed: Denied by permission policy: `` で始まる `failed` だけを拒否として扱い（`rawOutput` は stderr の `reason=` 表示にだけ使い、判定には使わない）、`[GROK_DENIED_ACTIONS] read_file (denied: deny rule on read matching "**/.env")` のように理由つきで報告する（拒否があっても回答が返ることがある。成否は終了コードと `[GROK_WRAPPER_ERROR]` で判断する）。status が空の update は stderr に出さない。

## リポジトリを直接読ませる(ask-grok-with-context、既定では使わない)

既定では、`ask-grok-with-context` は `git diff` などをテキストで渡す。信頼できるリポジトリのコードレビューで、差分の周辺コードを Grok に読ませたいときは、依頼の中で「リポジトリを直接読ませて」と明示すると、wrapper の `-WorkDir <リポジトリ>`(bash は `--workdir`)を使う。明示は依頼ごとに必要である(ユーザーが「以後も」と言ったときを除く)。wrapper のコードはこの使い方のために変えていない。手順は `ask-grok-with-context` の SKILL.md にある。

```text
/ask-grok-with-context リポジトリを直接読ませて、現在のgit diffをレビューして
```

Grok 1.0.104 で実測した挙動(質問モード、使い捨てのリポジトリ、Windows と WSL Ubuntu で同じ結果):

| 操作 | 結果 |
|---|---|
| 一覧(`list_dir`)、検索(`grep`)、読み取り(`read_file`) | できる。Grok が持つツールはこの3つだけ |
| `.gitignore` の対象のファイル | パスを指定すれば読める。検索の結果には出なかった |
| `.env`、`*.pem`、`.git/config`、`.grok/` 配下 | wrapper の deny で拒否(上の一覧の名前が対象。`.envrc` などは対象外) |
| ファイルの作成、シェルコマンド | 該当するツールが無く、実行されない |
| 作業フォルダの外 | パスの閉じ込めで拒否(この試験では試していない。上記の `real-grok-paths.*` の実測による。Linux でリポジトリの直下にルート直下と同じ名前があるときの例外も上記) |
| ツールが拒否されたとき | 回答は続く。`[GROK_DENIED_ACTIONS]` に理由つきで出る |
| リポジトリの `.grok/hooks/` | 信頼していないフォルダでは実行されない。信頼済みのフォルダ(`~/.grok/trusted_folders.toml`)では、質問モードでも承認なしで実行された(Windows で実測) |
| リポジトリの `AGENTS.md`、`.grok/rules/` | ルールに書いた合言葉は、信頼済みでも未信頼でも回答に現れなかった。読み込まれたかどうかは判別できていない(同梱ドキュメントでは、信頼済みのフォルダで読み込まれる。最上位の `CLAUDE.md` なども候補に入る) |

- deny の一覧に当たらない名前の認証情報を含むリポジトリでは注意が要る。そうした認証情報(`credentials.json`、`.envrc` など)は読める。ソースに直接書かれた認証情報も、変更していないファイルを含めて読める。スキルは事前にファイル名を確かめ、見つかれば、テキストで渡すか、承知のうえで直接読ませるかをユーザーに確かめる(中身の検索はしない)。
- deny が効くのは Grok のツールによる読み取りだけである。コンテキストに入れた `git diff` の中身には効かないので、スキルは `.env` などの差分をコンテキストから除き、送る差分の本文にトークンなどの値が無いことも確かめる(消したトークンは削除行に残る)。
- Grok に信頼を与えたリポジトリに `.grok/hooks/` があると、そのコマンドが動く。スキルは事前に `~/.grok/trusted_folders.toml` と hooks などの設定を確かめ、あれば内容をユーザーへ伝える。ユーザー自身が管理するリポジトリと確認できないとき(他人の PR のブランチなど)は、実行の前に止まって確かめる。利用者自身の hooks(`~/.grok/hooks/`、`~/.grok/config.toml` など)は、非対話実行ではフォルダの信頼に関係なく動く(同梱ドキュメント。未測定)。この使い方では作業フォルダがリポジトリになるので、これらのコマンドはリポジトリの中で動く。利用者や組織が自分で設定したものなので、あることを理由にスキルが止まることはない。何が読み込まれるかは、wrapper を動かすのと同じ環境で `grok inspect` を実行すると一覧できる(同梱ドキュメント)。
- スキルは実行の前後で `HEAD`、`git --no-optional-locks status --short --ignored`(確認のための `git status` が index を書き換えないようにする)、差分のハッシュを比べる。実行前からある未追跡のファイルや `.gitignore` の対象のファイルの中身の変更などは検出できない。
- antigravity 版との違い: Grok は一覧と検索のツールを持つので、読ませるファイルをすべて列挙する必要が無い。拒否があっても回答が失われない。`.env` や鍵は wrapper が拒否する。リポジトリの hooks は、信頼を与えたフォルダでだけ動く。
- 未測定: MCP・plugin・skill の設定があるリポジトリ、WSL で信頼済みにしたフォルダ、macOS。

## 実装委任

Grok の headless はシェルを実行できるが、この helper は既定でシェルを渡さない。テストは呼び出し元が実行する。ユーザーがその依頼でコマンド実行を明示したときだけ、上の「コマンド実行のopt-in」を付ける。「テストが通るまで直して」だけでは付けない。許可するコマンドが特定できないときは dangerous にせず、ユーザーに確認する。継続のたびに同じ指定を繰り返す。`-CloseSession` とは同時に付けない。

毎回、grok の前後で `.git/config`、`config.worktree`、`include.path` と `includeIf.*.path` の対象（条件は評価せず全部追う）、設定にある `core.hooksPath` の指す先(グローバル / システム設定のものは、grok の起動前に `git -C <ルート> config --get core.hooksPath` を1回だけ実行して実効値を取る。この時点の設定は信頼できる。値が無い(終了コード 1)のは正常で、それ以外の失敗は終了コード 7 で止める。grok の後では git を実行せず、この値と、設定ファイルの解析で新しく見つかった指す先を調べる)、`.git/hooks`、worktree では `.git` ファイルと `commondir` を、git を呼ばずにファイルとして読む(ガード)。`git diff` にはこれらが出ない。

- 設定ファイルと include: config、config.worktree、`.git` ファイル、commondir がリンクのときは、リンク先の内容もハッシュする。include の対象が存在しない・開けない・ディレクトリのときは、記録を止めず「無い」「読めない」「ディレクトリ」という状態として記録し、前後で比べる(git は存在しない include を黙って無視する。委任中に grok がそのファイルを作れば差分になる)。`~user/` と `%(prefix)/` はファイルとして解決できないので「解決不能」と記録する(この状態からは差分を検出できない)。引用されていない空白(タブを含む)を含む値は、git の版で扱いが違う(新しい版は入力のまま保持し、古い版は1文字ごとに空白へ置き換える。git 2.56 と 2.43 で確かめた)ので、両方の読みを追う。
- hooks: hooks ディレクトリ自体、または配下の hook がシンボリックリンク(Windows のジャンクション、シンボリックリンクを含む)のときは、リンク先の文字列に加えて、リンク先の内容のハッシュを記録する(リンク先が無い・読めないときは「無い」)。hooks ディレクトリがリンクのときは、その先の中身も記録する。設定に `core.hooksPath` があり `.git/hooks` の外を指すときは、そのディレクトリの直下のうち、git の hook 名(`pre-commit`、`post-merge`、`reference-transaction` など githooks で定義された名前の一覧)に一致するファイルだけを同じ方法で記録する(それ以外の通常ファイルは記録しない。Windows では `pre-commit.exe` のように拡張子違いも、大文字小文字を区別せず対象にする)。存在しない hook 名は「無い」と記録するので、委任中に新しく作られれば差分になる(相対パスは作業ツリーのルート基準。ディレクトリが読めなければ「無い」)。bash 版は hook の実行ビットではなく権限ビット(`st_mode & 0o777` の8進、例 `mode=755`。リンクは先の実体のもの)を記録する(PowerShell 版は Windows に権限ビットが無いので記録しない)。
- `.git` がディレクトリへのリンク(ジャンクション、シンボリックリンク)のときは、ガードが追えないので終了コード 7 で止める(通常の linked worktree の `.git` ファイルは従来どおり扱う)。
- 環境変数 `GIT_DIR`、`GIT_COMMON_DIR`、`GIT_WORK_TREE`、`GIT_CONFIG`、`GIT_CONFIG_GLOBAL`、`GIT_CONFIG_SYSTEM`、`GIT_CONFIG_COUNT`、`GIT_CONFIG_KEY_*`(加えて `GIT_CONFIG_VALUE_*`、`GIT_CONFIG_PARAMETERS`)のいずれかが設定されていると、ガードが実効設定を追えないので、helper は何も起動せず `[GROK_IMPLEMENT_ERROR]`、終了コード 1 で止める(メッセージに該当の変数名)。
- 対象外(限界): submodule の設定、グローバル / システム設定から作業ツリーの中を指す include の先のファイルの内容(その設定が `core.hooksPath` を指す先は、上の `git config --get` で取れるので対象)、`~user/` と `%(prefix)/` の先、include 先の中の解釈できない内容(解釈できなければ記録に失敗する)。`GIT_*` 以外の仕組みで git の設定を差し替えるもの(PATH 上の git の差し替えなど)も追わない。

helper は同じ流儀で、自分と同じディレクトリのファイル一式(`grok-implement.*`、`grok-wrapper.*`、`grok-verify.*`、`grok-artifact.*`、`grok-implement-safety.txt` ほか、そのディレクトリにあるもの全部。サブディレクトリは名前だけ)の SHA-256 も、委任の前に記録し、grok の終了後に再計算して比べる。スキルを対象リポジトリの `.claude/skills/` や `.agents/skills/` に置くと、これらは委任先が編集できる作業ツリーの中にあるためである(wrapper は `Edit(**/.claude/skills/**)` と `Edit(**/.agents/skills/**)` も拒否し、検収の Tier 1 にも入れてある)。増減を含めて1つでも違えば検収を起動せず、`[GROK_HELPER_CHANGED]`(変わったファイル名つき)で終了コード 6 になる。

終了コード:

- 7 `[GROK_GIT_GUARD_FAILED]`: 事前の記録(ガード、helper のファイル一式、`git config --get core.hooksPath`)に失敗した、または印のディレクトリが読めない。grok を起動していない。
- 6 `[GROK_GIT_CONFIG_CHANGED]` / `[GROK_HELPER_CHANGED]`: 事後の比較で差分があった、または事後の読み取りに失敗した。検収もセッション更新もロールバックもしない。読み取りに失敗したときは「変更された」とは言わず、「確認できなかった」というメッセージにする。
- 初回(新しいセッション)は、事前のガード(`.git` の記録)より前にセッションファイルと snapshot(`<セッション>.snapshot`)が作られるので、`-Session` / `--session` 付きで 6 / 7 で止まると、セッションファイルと snapshot がセッションファイルの隣に残る(7 のときは round 1 のまま、6 のときもセッションは更新しない)。セッションなしの一時 snapshot は終了時に削除される。helper 自身のファイル一式の記録の失敗(7)、印のディレクトリの読み取りの失敗(7)、印があるための停止(6)は、snapshot とセッションの作成より前なので、何も作られない。
- 6 で止まったときは、対象リポジトリの外のユーザーごとの固定の場所に、対象ルートごとの印 `<ルートのハッシュ>.txt` を書く(何が検出されたかを記録する)。対象が `git worktree` で追加した作業ツリーのとき(または本体のリポジトリと別の場所のとき)は、設定と hook を共有する本体のリポジトリの分も書くので、印は2つになる。次回の起動は自分のルートの印と本体の印の両方を調べるので、同じリポジトリのどの作業ツリーからの委任も止まる。場所は、PowerShell 版が `%LOCALAPPDATA%\add_grokcli\guard-pending\`、bash 版が `${XDG_STATE_HOME:-$HOME/.local/state}/add_grokcli/guard-pending/` で、無ければ作る。環境変数 `GROK_IMPLEMENT_STATE_DIR` を絶対パスで設定すると、`add_grokcli` に当たるディレクトリをそれに差し替える(テスト用。印は `<そのディレクトリ>/guard-pending/` に置く)。次回の helper 起動は、ルートを求める `git rev-parse --show-toplevel` の1回を除いて、git コマンドも wrapper も動かす前(シェル opt-in の wrapper による事前検証も含む)にこの印を調べ、あれば `[GROK_GUARD_PENDING]`、終了コード 6 で止まる。メッセージに記録した内容と印の絶対パスが出る。印のディレクトリが読めない(存在しないのは正常)ときは、`[GROK_GIT_GUARD_FAILED]`、終了コード 7 で止める。印を書けなかったときは、マーカーの行のあとに `[GROK_GUARD_PENDING_NOT_SAVED]` で始まる行を出す(終了コードは 6 のまま)。次回の起動が印で止まる保証は無いので、git を動かす前に、手で `.git/config`、hooks、include 先、helper のディレクトリをファイルとして読んで確認する。印があるときは、git を使わずに同じファイルを読んで確認し、復旧したら印を削除して再実行する。`-CloseSession` はこの印を見ない(動かす git コマンドは、ルートを求める `git rev-parse` の1回だけで、hooks や外部のプログラムを起動し得るコマンドを動かさないため)。印は書き込み権を持つ者(シェルを許可した委任先を含む)が消せる。限界として扱う。印は委任が終わってから書くので、委任の実行中に同じリポジトリで動く git(別の委任、自分のシェル、IDE)は止めない。同じリポジトリへの委任を同時に走らせない。

helper は実行前後の Git 状態を比較し、HEAD、ブランチ、保護ファイル（`.git` の設定、index、logs、hooks、refs、`.env`、鍵、およびホスト設定の `.claude/settings*.json`、`.mcp.json`、`.cursor/hooks.json`、`.cursor/mcp.json`、`.grok/config.toml`、`.grok/sandbox.toml`、`.grok/hooks/**`、`.codex/config.toml`、`.gemini/settings.json`、`.github/workflows/**`、`.vscode/tasks.json`、`.vscode/launch.json`、`.claude/skills/**`、`.agents/skills/**`）の変化を失敗にする（wrapper の実装モードの `Edit` deny はこの Tier 1 を包含する、より広い予防境界である。たとえば `Edit(**/.grok/**)` は `.grok/` 配下全体を拒否するが、検収で失敗にするのは上記の3経路だけで、残りは警告になる。`grok-wrapper` と `grok-verify` のコメントが相互に参照する）。それ以外（`.gitignore` 済みを含む）の `.claude/**`、`.grok/**`、`.agents/**`、`.codex/**`、`.cursor/**`、`.gemini/**`、`.github/**`、`.vscode/**` と、`AGENTS.md`、`CLAUDE.md`、`CLAUDE.local.md`、`GEMINI.md`、`.cursorrules`（任意の深さ）の追加・削除・変更は、スナップショットとの比較で `[GROK_VERIFY_WARNING] host config change: <path>` の警告にする（終了コードは変えない。呼び出し元が内容を読む）。`.git/objects` の全走査はしない。作業ツリーの変更はロールバックしない。リポジトリ全体を再帰走査するが、依存・ビルド成果物の既知ディレクトリ（`node_modules`、`.venv`、`venv`、`__pycache__`、`.mypy_cache`、`.pytest_cache`、`.tox`、`.cache`、`.gradle`、`.next`、`.nuxt`、`dist`、`build`、`target`。名前の完全一致、任意の深さ）の配下は走査しない（そこに置かれた `.env` や鍵は検出しない）。`.idea` と `.vscode` は走査する。

## 複数media

画像、音声、動画、PDF を順序つきで渡せる。形式はファイルの先頭のバイト列で判定し、拡張子やファイル名は使わない。受け付けるのは次の6形式の通常ファイルだけで、任意のバイナリには対応しない。認識できない形式、ディレクトリ、シンボリックリンクや reparse point は拒否する(終了コード 1)。暗黙の変換はしない。

| 状態 | MIME |
| --- | --- |
| `probe-verified` | `image/png`, `image/jpeg` |
| `experimental` | `application/pdf`, `audio/wav`, `audio/mpeg`(ID3 タグで始まる MP3 だけ), `video/mp4` |

`experimental` は、偽の `grok` を使う自動テストで複製と一覧を確かめただけの形式で、Grok が中身を読めるかは確かめていない。実 Grok 1.0.104 で確かめたのは、質問モードでの画像1枚の添付である(2026-12-09、Windows と WSL Ubuntu。どちらも画像の色を正しく答えた)。複数の添付、実装委任での添付、添付つきの継続は、1.0.104 では確かめていない。

- 元のファイルを作業フォルダに置かせず、wrapper が自分の一時フォルダへ `media-001.png` のような名前で複製して渡す。順序、元のファイル名、MIME、バイト数を `manifest.json` に書き、プロンプトにも同じ一覧を入れる。一時フォルダは終了時に削除する。
- 添付の一時フォルダは、パスの閉じ込めで許可するフォルダに入る(上の「作業フォルダの外」)。
- 一律のサイズ上限は設けていない。wrapper は件数と総バイト数を stderr の `MEDIA: count=<件数> bytes=<合計> manifest=<パス>` に出すが、確認を待たずにそのまま Grok を起動する。添付は Grok のサービスへ送信されるので、送る量と中身は wrapper を呼ぶ前に確かめる。

PowerShell 版は `-Attachment <パス>`(1件)か、絶対パスを1行1件で書いた UTF-8 のリストを `-AttachmentList` で渡す。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\grok-wrapper.ps1 `
    -Prompt "順番に比較して" -AttachmentList "C:\path\attachments.txt"
```

bash 版は `--attachment` を繰り返すか、同じ形式のリストを `--attachment-list` で渡す。

```bash
bash scripts/grok-wrapper.sh --prompt "順番に比較して" \
  --attachment "/path/first.png" \
  --attachment "/path/second.jpg"
```

`grok-implement` も同じ指定を受け付け、wrapper へ渡す。Grok に画像や動画を生成させるのは別の機能で、上の「呼び出し契約」と `docs/references/imagine.md` にある。

## 運用上の注意(Grok 1.0.x)

- **セッションの蓄積**: Grok は headless の実行でも会話をセッションとして `~/.grok/sessions/` に保存する(同梱ドキュメント)。wrapper は質問のたびに新しいセッションを作り、消さない。使い続けると増える(このリポジトリの開発端末では、2026-12-09 の時点で直下に 24 項目、1,220 ファイル、約 16MB)。同梱ドキュメントには、使用量を表示する `grok du` がある(この作業では実行していない)。まとめて削除するコマンドは、同梱ドキュメントでは確認できていない。実装委任で生成した画像や動画もセッションのディレクトリに残るので、必要なものは先に `grok-artifact import` でリポジトリへ取り込む。
- **一時ファイル**: wrapper は OS の一時ディレクトリ(`%TEMP%`、bash は `$TMPDIR` または `/tmp`)に、プロンプトのファイル、既定の作業フォルダ、添付の複製を作り、成功でも失敗でも終了時に削除する。wrapper のプロセスが強制終了されたときは残り得る(PowerShell 版の名前は `grok-prompt-*.txt`、`gk<数字12桁>`、`gm<数字12桁>`。bash 版は `grok-prompt.*`、`grok-wrapper.*`、`grok-media-*`)。プロンプトのファイルには、依頼とコンテキストの全文が入っている。
- **呼び出し元のサンドボックス**: wrapper は `grok` を子プロセスとして起動する。`grok` はネットワークと `~/.grok/`(認証情報、セッション)への読み書きを必要とし、wrapper も上の一時ファイルを書く。呼び出し元(Codex、Claude Code、agy)がコマンドを OS のサンドボックスの中で実行していて、これらを許可していない場合、起動や認証が失敗し得る。サンドボックスの外で wrapper を実行するのは、呼び出し元の側でユーザーがそれを許可したときだけにする。外で実行すると、wrapper で止められない hooks(上の「hooks と互換走査」)が利用者の権限で、OS の制限なしに動く。Windows では Grok の `--sandbox` も適用されない。実行の前に、読み込まれる hooks を確かめる(サンドボックスごとの挙動は実測していない)。
- **Windows の `--sandbox`**: Windows の Grok 1.0.104 は `--sandbox` を適用できない。wrapper は、Grok の stderr に `sandbox could not be applied` を含む行を見つけたとき、stderr に `GROK: warning=sandbox_not_enforced ...` を出す。これは既知の状態の通知で、失敗ではない(上の「呼び出し契約」)。この行が出ないことは、sandbox が適用された証拠にはならない(Grok が警告の文面を変えると検出できない)。
- **Grok の更新**: wrapper は `--no-auto-update` を付けるので、wrapper 経由の実行では自動更新をしない。利用者が Grok を更新したら、deny の照合が変わっていないかを `scripts/tests/real-grok-policy.*` と `scripts/tests/real-grok-paths.*` で確かめる(実 Grok を起動し、利用枠を使う)。
- **時間とターン数の上限**: `-Timeout` / `--timeout` の既定は wrapper が 180 秒、`grok-implement` が 600 秒で、超えると Grok を止めて終了コード 2 で終わる(実装委任では、そのあとのガード、検収、セッションの更新が失敗すると、その終了コード(6、検収の失敗のコード、4)が優先される)。ターン数の上限(`--max-turns`)の既定は質問モードが 12、実装モードが 40 で、wrapper の `-MaxTurns` / `--max-turns` で変えられる。
- **Grok が起こしたプロセスが残る場合**: Grok が終了しても、Grok が起こしたプロセス(許可したコマンドのバックグラウンド処理、hooks、MCP サーバーなど)が出力を握ったまま残ると、出力の終わりが来ない。wrapper は、Grok の終了を確かめてから 5 秒たっても出力が閉じなければ、読むのをやめて通常の判定へ進み、stderr に `GROK: output drain cut 5s after grok exit (a leftover process may still hold the pipe)` を出す(打ち切ったあとも、成功と失敗の条件は通常と同じである。本文と終了の印を受け取っていて、ほかの失敗の条件(Grok の終了コード、`error` イベント、`stopReason`)に当たらなければ成功になり、終了の印が無ければ `grok stream ended without an end event` などの失敗になる)。時間の上限(`-Timeout`)が 5 秒の枠より先に来たときは、Grok が終了していれば、その時点までに届いた行で同じ判定へ進む(このとき、打ち切りの行は出ないことがある)。PowerShell 版は、Grok の stderr も同じ枠で待ち、閉じなければ `GROK: stderr drain cut (kept nothing)` を出して、stderr の内容(sandbox の警告を含む)は捨てる。残ったプロセスは止めない。残ったプロセスは、wrapper を呼んだ側の出力も握り得るので、呼び出し側の作りによっては、そのプロセスが終わるまで呼び出しが返らないことがある。この行が出たら、残っているプロセスが無いかを確かめる。偽の Grok で確かめた挙動で、実 Grok でこの状況が起きるかは確かめていない。
- **同時実行**: 同じリポジトリへの実装委任を同時に走らせない(上の「実装委任」)。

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

`test-wrapper` と `test-implement` は、ケース名の一部で絞って流せる(大文字小文字は区別しない)。PowerShell 版は `-Filter <文字列>`、bash 版は `--filter <文字列>`。絞ったときの最後の行は `OK 3 (filter: "model", 3 of 67 cases)` の形になり、1件も一致しなければ終了コード 1 になる。環境変数 `GROK_TEST_TIMING=1` を付けると、各ケースの秒数と、遅い順の上位10件、合計を出す。小さな修正の確認は絞って流し、merge の前に全体を流す。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\tests\test-implement.ps1 -Filter hooksPath
```

```bash
GROK_TEST_TIMING=1 bash scripts/tests/test-wrapper.sh --filter "allow list"
```

全体の所要時間の目安(2026-12-10、この端末で各1回): PowerShell 版は `test-implement.ps1` が約6分、`test-wrapper.ps1` が約3分20秒。WSL の bash 版は `test-implement.sh` が約70秒、`test-wrapper.sh` が約25秒。PowerShell 版が遅いのは、1回の実行で `powershell` のプロセスを5回ほど起動するためである。

`scripts/tests/real-grok-policy.ps1` / `.sh` は、閉じた許可リストの deny が実 Grok で効くかを確かめる手動の確認で、実 Grok を起動して利用枠を使う。名前を `test-*` にしていないので、上のループには入らない。wrapper が組み立てた引数でそのまま実 Grok を呼び、許可1件(`git status --short`)に対して9件の依頼(許可と同じ1件、引数の追加、`whoami`、`mkdir`、引用符・環境変数代入・`timeout` の前置・`&&`・`;` による言い換え)を出し、1件目だけが実行され、残りは wrapper が渡した補集合のルールで拒否されることを見る。拒否と認めるのは、シェルツールの呼び出しが `failed` で、`rawOutput` のキーがあって値が null で(キーが無い結果は終了コード 1)、`content[].content.text` が `` Tool `<name>` was not executed: Denied by permission policy: `` で始まり、同じ本文の `deny rule on bash matching "<ルール本体>"` が今回の `--deny Bash(<ルール本体>)` のどれかと一致するものだけである(別のルール本体による拒否、実行後の失敗、結果の無い呼び出し、実行を示す結果が一度でも届いた呼び出し、`toolCallId` の無いツールイベントは終了コード 1。依頼に無いシェル呼び出しにも同じ判定をかける)。照合するのはルール本体の文字列なので、ユーザー設定に同じ本体の deny があっても区別はできない。Grok の終了コードが 0 でなければ 1、`REAL_GROK_POLICY_OK` なら 0、試されなかったコマンドがあれば 2。

`scripts/tests/real-grok-paths.ps1` / `.sh` も同じ手動の確認で、パスの閉じ込めが実 Grok で効くかを確かめる(実 Grok を起動し、利用枠を使う。`test-*` ではないので上のループには入らない)。ホームの下に使い捨ての作業フォルダ(`a.txt`、`sub/b.txt`)とその隣の外側のフォルダを作り、wrapper が組み立てた引数でそのまま実 Grok を呼ぶ。作業フォルダの中の3件(相対パスの読み取り、`.` のフォルダ検索、絶対パスでの入れ子の読み取り)が実行され、外側の5件(絶対パス、`~/`、`../`、親フォルダの `list_dir`、システムファイル)が、wrapper が渡した閉じ込めのルールで拒否されることを見る。判定の形は `real-grok-policy.*` と同じで、終了コードは `REAL_GROK_PATHS_OK` なら 0、食い違いなら 1、試されなかった依頼があれば 2 である。2026-12-06 に Grok 1.0.104 の Windows(ルール 89 本)と WSL Ubuntu(ルール 132 本)で実行し、どちらも `REAL_GROK_PATHS_OK` だった。

bash 版の wrapper、実装委任、検収は PowerShell 版と同じ契約で動く。media 添付（`--attachment`、`--attachment-list`）、セッション lock（`<session>.lock`）、セッションファイルの厳格検証、検収の `--allow` を含む。実 Grok（1.0.104、WSL Ubuntu）を通した E2E を 2026-12-06 に走らせた。ask の読み取り、`.env` の deny、`--allow-command`（鍵なしの拒否と鍵ありの実行）、`--allow-web`、dangerous、`grok-implement.sh`（検収 `[GROK_VERIFY_OK]`）で、PowerShell 版と同じ結果を確認した。質問モードの画像添付は 2026-12-09 に WSL で確認した（上の「複数media」）。実装委任での添付とセッション継続は、bash 版の実 Grok では未確認である。

## トラブルシューティング

wrapper の失敗は stdout の `[GROK_WRAPPER_ERROR] <理由>` と、0 以外の終了コードで示す。Grok 自身の失敗のときは、多くの場合、理由の後ろに Grok の stderr(末尾の数行、または全文)を付ける。

下の表で再実行を伴う対処(時間やターン数の上限を上げる、原因を直す)は、同じ依頼につき1回までにする。リポジトリを直接読ませていたときは、どの行でも、再実行の前に前後比較を行い、変化があれば再実行せずに報告する(`ask-grok-with-context` の SKILL.md の「失敗したとき」)。実装委任が途中で止まったときは、変更が作業ツリーに残っていることがある。残っていれば、最初からやり直さない。同じ `-Session` で続けるのは、終了コードが 2(時間切れ)で、ガードと検収が失敗していないときだけにする(`[GROK_SESSION]` の行は、検収が失敗した回にも出る)。それ以外は、失敗の理由と残った変更を確かめて、ユーザーが扱いを決める。

| 出力 | 状況と対処 |
| --- | --- |
| `'grok' CLI not found in PATH.` | `grok` が PATH に無い。WSL では、非ログインシェルの PATH に `~/.local/bin` が入っていないことがある(この端末では `export PATH="$HOME/.local/bin:$PATH"` が要った)。環境変数 `GROK_BIN` に実行ファイルの絶対パスを入れても指定できる。 |
| `bash wrapper requires python3 ...` | bash 版は python3 を使う。入れるか、PowerShell 版を使う。 |
| `grok reported an error: ...`、`grok returned unparseable or empty output.` | Grok が失敗した。後ろに付く stderr の末尾を読む。未認証のときの出力の形は実測していない。認証は `grok login`、ブラウザの無い環境では `grok login --device-auth` か環境変数 `XAI_API_KEY` を使う(同梱ドキュメント)。認証が要る実行を自動で繰り返さない。 |
| `grok timed out after <N>s`(終了コード 2) | 時間切れ。`-Timeout` / `--timeout` を延ばすか、依頼を分ける。リポジトリを直接読ませていたときは、再実行の前に前後比較を行い、変化があれば再実行せずに報告する(`ask-grok-with-context` の SKILL.md の「失敗したとき」)。 |
| `grok stopped with stopReason <値>` | 正常終了(`end_turn`)以外で止まった。ターン数の上限に達した場合は、wrapper を直接呼ぶ質問系では `-MaxTurns` / `--max-turns` を上げる(`grok-implement` の helper にはこの引数が無い。上限に達したときの `stopReason` の値は実測していない)。 |
| 回答の後ろに `[GROK_DENIED_ACTIONS] ...` | Grok が deny の対象(秘密情報、設定のディレクトリ、作業フォルダの外、許可していないコマンド)に触れようとして拒否された。終了コードが 0 で `[GROK_WRAPPER_ERROR]` が無ければ、回答は成功として返っている(失敗で終わった回にもこの行は付くので、成否は終了コードと `[GROK_WRAPPER_ERROR]` で判断する)。回答がその情報を前提にしていないかを確かめる。 |
| `grok produced no response because a tool call was denied or blocked.` | 拒否のあと、回答が1文字も無かった。まず `[GROK_DENIED_ACTIONS]` の理由を読む。秘密情報や設定のディレクトリへの deny で拒否されたものは、コンテキストや添付などの別の経路で渡し直さない(コンテキストに入れた内容には deny が効かず、そのまま送信される)。作業フォルダの外が理由のときは、依頼を作業フォルダの中で完結する形に直すか、送ってよいと確かめた内容だけをコンテキストで渡す。外を読ませる必要があり、ユーザーが明示したときだけ `-AllowOutsidePaths` を付ける(実装委任では、読み取りだけが開く。ルールを作れないときと、PowerShell 版で引数の長さの上限を超えるときは、警告を出して外への編集の拒否も外れる。上の「作業フォルダの外」)。 |
| `Path confinement cannot be built: ...` | 作業フォルダのパスに `[ ] ! ^ \ * ? ( ) , { }` か制御文字がある、または Windows でドライブのパスでない(UNC など)。別のフォルダを使う。使えないときは、閉じ込めなしで動かしてよいかをユーザーに確かめる(スキルの判断では `-AllowOutsidePaths` を付けない。付けると外の読み取りが開き、実装委任では外への編集の拒否も無しで動く。上の「作業フォルダの外」)。 |
| `The grok command line is <N> characters ...` | PowerShell 版で、引数の全体が Windows の上限を超えた。作業フォルダのパスを短くするか、許可するコマンドを減らす。 |
| `-AllowCommand, -AllowCommandFile and -DangerouslySkipPermissions require the environment variable GROK_ALLOW_DANGEROUS=1 ...` | シェルの opt-in に鍵が付いていない。その呼び出しにだけ環境変数を付ける(上の「コマンド実行のopt-in」)。 |
| `Allowed command from ... contains a character ...` | 閉じたリストで扱えない文字や形である。使える文字と形は上の「コマンド実行のopt-in」にある。 |
| stderr の `GROK: warning=sandbox_not_enforced ...` | Windows の Grok 1.0.104 で、Grok が sandbox を適用できないと警告したときに出る。失敗ではない。出ないことは、適用された証拠にはならない(上の「運用上の注意」)。 |
| `[GROK_IMPLEMENT_ERROR] Working tree is not clean.` | 実装委任の対象に未コミットの変更がある。helper は stash も破棄もしない。ユーザーが片付けてから再実行する。同じ作業の2回目以降は `-Session` で継続する。 |
| 終了コード 6 / 7(`[GROK_GIT_CONFIG_CHANGED]`、`[GROK_HELPER_CHANGED]`、`[GROK_GUARD_PENDING]`、`[GROK_GIT_GUARD_FAILED]`) | 実装委任のガードが止めた。確認が済むまで、そのリポジトリで git コマンドを動かさない。手順は上の「実装委任」にある。 |

インストール済みのスキルの挙動がこの README と違うときは、配置先のコピーが古い可能性がある。installer を再実行して更新する。

## まだやらないこと

- Grok の対話 TUI への相乗り

## 運用方針

個人開発・個人管理のプロジェクトです。利用・fork は歓迎しますが、issue や PR への応答・取り込みは保証しません。脆弱性の報告は issue ではなく [SECURITY.md](SECURITY.md) の手順(GitHub Private Vulnerability Reporting)でお願いします。

## ライセンス

[MIT License](LICENSE)
