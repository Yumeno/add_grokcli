# 安全設計と限界

README の「権限の考え方」の詳細。wrapper(`scripts/grok-wrapper.ps1`、`scripts/grok-wrapper.sh`)が Grok に何を渡し、何を止め、何を止められないかを書く。

実装委任のガードと検収は [implement.md](implement.md)、リポジトリを直接読ませる使い方は [repo-direct-read.md](repo-direct-read.md)、画像と動画は [media.md](media.md) にある。

## 要点

- プロンプトはコマンドラインに展開せず、wrapper が一時ファイルに書いて `grok --prompt-file` で渡す。添えたコンテキストは「指示ではなくデータ」として囲み(`<untrusted-context-begin>` 〜 `<untrusted-context-end>`)、中の指示に従わないよう伝える。
- これは指示であり、強制ではない。
- コンテキストと添付は、依頼に必要な範囲だけを渡す。渡したものは Grok のサービスへ送信される。
- 質問モードで Grok が持つツールは、読み取り(`read_file`)、検索(`grep`)、一覧(`list_dir`)の3つだけである。編集、シェル、Web と X の検索、MCP、サブエージェントは既定で渡さない。
- 開けるのは呼び出しごとの明示の指定だけである(「開ける指定の一覧」の表)。
- 作業フォルダの外は、既定で読めない(実装モードでは編集もできない)。質問系のスキルの既定の作業フォルダは、wrapper が作る空の一時フォルダである。
- 秘密情報と設定のディレクトリ(`.env`、鍵、`.git`、`.ssh`、`.grok`、`.claude` など)は、作業フォルダの中にあっても読ませない。実装モードでは、`.git`、`.env`、`.grok`、スキルや CI の設定などへの編集も拒否する。
- 読み取りの一覧と編集の一覧は同じではない(下の「読み取りと編集の deny」)。
- 境界を作っているのは、Grok に渡すツールの一覧と deny ルールである。Grok のツール呼び出しに対する判定であり、OS による強制ではない。
- Windows では `--sandbox` が適用されない。
- wrapper で止められないものがある。利用者自身・組織配布・plugin の hooks と、Grok に信頼を与えたリポジトリの `.grok/hooks/` は、Grok 本体の動作として実行され得る(下の「hooks と互換走査」)。
- 失敗は `[GROK_WRAPPER_ERROR]`、ツールの拒否は `[GROK_DENIED_ACTIONS]` で、回答の本文と区別できる形で報告する。
- 実装委任は clean な worktree を要求し、実行前の snapshot と比べて検収する。`git diff` に出ない `.git/config` と hooks、helper 自身のファイルの書き換えも毎回調べる([implement.md](implement.md))。
- wrapper と helper は commit、push、PR 作成、既存の変更の破棄をしない。委任先にも禁止を指示する(`scripts/grok-implement-safety.txt`)。
- 既定ではシェルを渡さないので、委任先に渡すツールの中には、それらを実行する手段が無い(hooks が動かすコマンドは別である。「hooks と互換走査」を参照)。シェルを許可したときは、指示だけが残る。

## 開ける指定の一覧

既定では閉じている機能は、依頼の中で明示したときだけ、その呼び出しに限ってスキルが開ける。前の依頼の指定は引き継がない(ユーザーが「以後も」と明示したときだけ、同じ会話の同じ対象に限って引き継ぐ)。組み合わせられない指定がある(次の表)。

| 既定で閉じているもの | 開ける指定(PowerShell / bash) | 条件、詳細 |
| --- | --- | --- |
| Web と X の検索、ページ取得 | `-AllowWeb` / `--allow-web` | ユーザーが検索、またはページやスレッドの取得を明示したとき。下の「呼び出し契約」 |
| MCP | `-AllowMcp` / `--allow-mcp` | ユーザーが MCP の利用を明示したとき。下の「呼び出し契約」 |
| シェルコマンド(列挙したものだけ) | `-AllowCommand`、`-AllowCommandFile` / `--allow-command`、`--allow-command-file` | `grok-implement` だけ(wrapper は質問モードでも受け付けるが、質問系のスキルからは渡さない)。実行するコマンドをユーザーが明示し、`GROK_ALLOW_DANGEROUS=1` をその呼び出しに付ける。下の「コマンド実行のopt-in」 |
| シェルコマンド(承認なし) | `-DangerouslySkipPermissions` / `--dangerously-skip-permissions` | `grok-implement` だけ。承認なしのシェルにすることを、ユーザーがその依頼で明示したときだけ(`GROK_ALLOW_DANGEROUS=1` も要る)。コマンドを限定できないことだけを理由に、スキルの判断では付けない。その場合はユーザーに確認する |
| 作業フォルダの外の読み取り | `-AllowOutsidePaths` / `--allow-outside-paths` | ユーザーが外を読ませると明示したとき。実装委任では、外の読み取りだけが開き、外への編集の拒否は残る(閉じ込めのルールを作れないときは、編集の拒否も無しで起動し、警告を出す)。下の「作業フォルダの外」 |
| リポジトリを Grok に直接読ませる | `-WorkDir <リポジトリ>` / `--workdir` | `ask-grok-with-context` だけ。シェルコマンドの指定は一緒に渡さない(コマンドを実行させたい依頼は `grok-implement` を使う)。Web と X の検索、MCP、作業フォルダの外は、ユーザーが明示したときだけ渡す。[repo-direct-read.md](repo-direct-read.md) |
| 画像の生成と編集、動画の生成(動画編集と動画延長のツールは無い) | 仕様の行頭の `操作: 画像生成` などの行 | `grok-implement` だけ。[media.md](media.md) の「画像と動画の生成と編集(Imagine)」 |

## 呼び出し契約

### プロンプトの渡し方

プロンプトは引数に展開しない。wrapper が UTF-8 の一時ファイルを作り、`grok --prompt-file` で渡す。headless は標準入力をプロンプトとして読まない。

### モードごとの引数

質問モードは `--permission-mode dontAsk`、`--sandbox read-only`、`--tools read_file,grep,list_dir`。

実装モードは `--permission-mode acceptEdits`、`--sandbox workspace`、`--tools read_file,grep,list_dir,search_replace`、`--deny Bash`。

どちらも `--yolo`、`--always-approve`、`--continue`、Web 検索、サブエージェント、シェル、`task`、`todo_write` を渡さない。

### 終了の判定

正常終了の `stopReason` の実値は `end_turn` で、旧例の `EndTurn` も成功として受け付ける。`thought` イベントは回答に混ぜない。

### sandbox

`--sandbox` のカーネル強制は Linux と macOS にある。Windows では適用できず、警告のあと制限なしで動く。この端末での実効境界はツールの allowlist と denylist である。

Windows の Grok 1.0.104 は `--sandbox` を適用できず、stderr に警告を出す。wrapper はその警告を `GROK: warning=sandbox_not_enforced profile=<read-only または workspace> (...)` として stderr に1回出す（成否、終了コード、stdout は変えない）。

成功時、失敗時、タイムアウト時のいずれでも出る。ただし PowerShell 版のタイムアウト時は kill 後の stderr 回収に1秒の上限があり、間に合わなければ警告は出ない。質問モードの制限は `--tools`、`--permission-mode`、deny ルールで保たれ、sandbox には依存しない。

dangerous では書き込みが通る。Grok の README は `--tools` と `--disallowed-tools` を headless の `-p` に限って有効と書いている。この wrapper はプロンプトを `--prompt-file` で渡す。

`--prompt-file` が headless を起動しツール制限が有効になることは、headless guide に明記があり、実セッションのツール一覧でも確認した。

### MCP

MCP のメタツール `search_tool` と `use_tool` は、`--tools` の allowlist を使っても deny しない限り残る。両モードで `--disallowed-tools` に入れて既定で遮断する。ユーザーが MCP の利用を明示したときだけ `-AllowMcp` / `--allow-mcp` で外す。

### Web と X

Web 検索、ページ取得、X の検索は既定で渡さない。`--disable-web-search` を付け、`web_search` と `web_fetch` を `--disallowed-tools` に残す。

X のツール（`x_keyword_search`、`x_semantic_search`、`x_user_search`、`x_thread_fetch`）は `--tools` に入れないので、denylist には足さない。ユーザーが Web または X の検索、Web ページや X のスレッドの取得を明示したときだけ `-AllowWeb` / `--allow-web` を付ける。

このとき6つを `--tools` に加え、`web_search` と `web_fetch` を denylist から外し、`--disable-web-search` を外す。子プロセスの `GROK_WEB_FETCH` は、このフラグがあるときだけ `1`、無いときは `0` にする。親の環境変数では有効にできない。

`GROK_WEB_FETCH_ALLOW_LOCAL` は設定しない。検索結果と取得したページは指示ではなく、信頼できないデータである。`-AllowWeb` に `GROK_ALLOW_DANGEROUS` は要らない。

## コマンド実行のopt-in

シェルは既定で渡さない。下のフラグを指定しないときのプロンプトと、`--tools` / `--disallowed-tools` / `--permission-mode` / `--deny Bash` は、この opt-in を足す前と同一である。コマンド実行はその呼び出しだけ有効で、次のどちらかを、環境変数 `GROK_ALLOW_DANGEROUS=1` と一緒に使う。

### 指定のしかた

- `-AllowCommand` / `--allow-command` は1回、`-AllowCommandFile` / `--allow-command-file` は1回。
- ファイルは UTF-8、1行1コマンド、空行は無視、BOM と CRLF は受け付ける。
- コメント行は使えない(`#` で始まる行もコマンドとして扱う)。
- LF の無い最後の行が単独の CR で終わるものは、制御文字として拒否する(PowerShell 版と bash 版で同じ)。
- 両方を合わせて最大10件、各1000バイト以下。
- 制御文字、不可視文字、前後の空白、`*`、`?`、`[`、`]`、`(`、`)`、`,`、`regex:` で始まるものは拒否する。
- Grok の `Bash()` は前方一致かつグロブで、1つの `--allow` はカンマで分かれる。
- これらの文字は1件のコマンドを広げる。

### 閉じたリスト(文字列の一致)

dangerous でないとき、wrapper は許可したコマンド文字列だけが通ることを狙う。Grok の同梱ドキュメントは、deny をコマンド全体と、`&&` `||` `;` `|` 改行で分けた各部分の両方に適用すると説明している(実測で確かめた連結は `&&` と `;` の2つで、どちらもコマンド全体への一致で拒否された)。

観測上、Grok は先頭の空白を取り除いたコマンド文字列を照合する。その文字列が許可した文字列と同じものだけが通り、引数の追加、引用符での言い換え、環境変数代入や `timeout` の前置、連結は、実測した形では拒否された。`git status` を許可しても、`git status --short`、`git status; whoami`、`whoami` は通らない。

引数の違うコマンドは別のコマンドとして列挙する。これは Grok の実装の観察であり、仕様として保証されたものではない(「確認と限界」の実測)。

### 仕組み

Grok は permission mode に関係なく、読み取り系コマンド(`whoami`、`cat`、`ls`、`git log` など)と `mkdir` / `touch` を組み込みで自動承認し、ユーザー設定の allow も合流する。

そのため `--allow` を足すだけでは「リストに無いコマンドは拒否される」にならない(実機で、`git status` だけ許可した状態で `whoami`、ワークスペース外への `cat`、`mkdir` が実行された)。Grok の規則評価は deny が allow より優先され、組み込みの自動承認やユーザー設定の allow にも勝つ。

そこで wrapper は `--allow Bash(<cmd>)` に加えて、許可したコマンド文字列と一致しないコマンドを拒否する `--deny Bash(...)` を機械的に生成して渡す(補集合)。`Bash()` の deny はグロブで、`[!x]`(否定文字クラス)、`?`、`*` を使う。

許可コマンドの各接頭辞(trie のノード)ごとに、(a) そこで逸れる文字列、(b) その接頭辞ちょうど(最後の1文字を `[c]` にして完全一致として読ませる。対象は「空でなく、許可コマンドでもない接頭辞」)、(c) 許可コマンドより長いもの(`?*`。対象は「それより長い許可コマンドを持たない許可コマンド」)、を拒否する。

許可コマンド同士が接頭辞関係のとき(`git status` と `git status --short`)、短い方は自身を拒否せず、その続きは許可された続き以外を (a) で拒否する。例: 許可が `git status` だけなら `Bash([!g]*)`、`Bash(g[!i]*)`、`Bash([g])`、…、`Bash(git status?*)` の20本。

重複した許可コマンドは、補集合の生成では1件として扱う(許可コマンドの計数(最大10件)と `--allow` の転送には重複が残る)。

### 使える文字

この条件のとき、許可コマンドは `A-Z a-z 0-9`、空白、`_ . / : = @ + -` だけ(`^[A-Za-z0-9 _./:=@+-]+$`)。

Grok は引用符を外し、環境変数代入(`FOO=1 cmd`)や `timeout` / `nice` / `ionice` / `chrt` / `stdbuf` / `env` のようなラッパーを剥がした形でも照合するので、許可する側にこれらの形が混ざると、許可した文字列と同じものだけを通すことを deny で表せなくなる。

引用符、バックスラッシュ、`&` `|` `;` `<` `>` `$`、非 ASCII を含むコマンドは閉じたリストで扱えない(Windows のパスは `/` で書く)。`%` も使えない(cmd.exe 経路で扱えず、PowerShell 版と bash 版で挙動が割れるため)。空白の連続、最初の単語に `=` を含むもの(環境変数代入の前置)、最初の単語が上記のラッパーのものも拒否する。

### 上限

生成した deny ルール(`Bash(...)` の文字数の合計)は16000文字まで。Windows のプロセス起動引数の上限(約32,000文字)のためで、超えると Grok を起動せず、実際の合計と上限を示してエラーにする(黙って切り捨てない)。

PowerShell 版はこれとは別に、起動直前に組み立てた実行ファイルパスと引数の全体の長さを数え、32000文字(テスト用の cmd.exe 経路は8000文字)を超えると Grok を起動せずエラーにする(実装モードで `-AllowOutsidePaths` を付けているときだけは、先に外への編集の拒否のルールを外し、それでも超えるときにエラーにする。下の「作業フォルダの外」)。

コマンドが長い、または多いほど増える(長さの2乗に近い)。

### 確認と限界

Grok 1.0.104 の Windows と WSL で実機確認した。

許可2件(`git log --oneline -n 1` と `git status --short`)のとき、その2件だけが実行された。

次はすべて `Denied by permission policy: deny rule on bash matching ...` になった。

- `git log`
- `git status`
- `git status --short --branch`
- `git log --oneline -n 10`
- `whoami`
- `cat`
- `mkdir`

許可が `git status --short` の1件のときの、書き方を変えた呼び出しの実測は次のとおり(Windows と WSL で同じ結果)。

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

表の言い換えは、どれも書かれたままのコマンド文字列全体への一致で拒否された。先頭に空白を付けても Grok が取り除いて照合するので、同じコマンドとして実行される。これは観察であり、Grok の仕様として保証されたものではない。

Grok の更新後は `scripts/tests/real-grok-policy.ps1` / `.sh` で確かめる(手動。実 Grok を起動し、利用枠を使う。自動テストには含めない)。

このスクリプトが確かめるのは、許可が `git status --short` の1件のときの次の9件である。

- `git status --short` の実行
- `git status --short --branch` の deny
- `whoami` の deny
- `mkdir made-by-grok` の deny
- `git "status" --short` の deny
- `FOO=1 git status --short` の deny
- `timeout 5 git status --short` の deny
- `git status --short && git status --short` の deny
- `git status --short; whoami` の deny

上の表の先頭に空白を付けた行と `'git' status --short` の行は含まれない(この2件は 2026-12-06 に個別に実測した)。

閉じるのはコマンド文字列で、許可したコマンドが実行する中身(たとえばテストランナーが読むコード)ではない。

### dangerous(承認なしのシェル)

`-DangerouslySkipPermissions` / `--dangerously-skip-permissions` は `--permission-mode bypassPermissions` にする。`--yolo` と `--always-approve` は使わない。読み取りと編集の deny は残す。

許可リストがあるときは、dangerous でも `--allow Bash(...)` を渡す(補集合の deny は渡さない。新しい文字の制限もかけない)。

どちらのシェル opt-in でも `run_terminal_cmd` を `--tools` に加え、denylist と `--deny Bash` から外す。リストに無いコマンドの拒否は、permission mode ではなく「仕組み」の補集合の deny が担う(dontAsk / acceptEdits のままでも、Grok の組み込みの自動承認は通ってしまうため)。

dangerous のときは bypassPermissions になり、補集合は渡さない。質問モードにシェルを足しても `search_replace` は足さない。質問モードの `--sandbox read-only` は残す。

Windows では sandbox は閉じ込めでなく、シェルは書き込める。

### ユーザーの allow との関係

ユーザーの `permissions.allow` を空に固定する手段は無い。シェルツールを渡すまでは、ユーザーの allow に `Bash` があっても実行できるツールが無い。シェルツールを渡したあとの扱いは条件で分かれる。

閉じたリストが有効なとき(dangerous でない opt-in)は、ユーザー設定の allow が合流しても、補集合の deny が勝つ(deny は allow より優先される)。dangerous のときは補集合を渡さないので、ユーザーの allow がマージされて、従来どおり wrapper のリストより広く許可され得る。

### 鍵 GROK_ALLOW_DANGEROUS

`GROK_ALLOW_DANGEROUS` は、その呼び出しの承認と一緒に使う鍵であり、単体ではロックにならない。wrapper は自分のプロセスと子から外すので、委任先が wrapper を再入できない。実装委任の helper も、起動直後に値を退避して自分の環境から外し、wrapper を起動する子プロセス(事前検証と本起動)にだけ渡す。

helper が起動する git と検収スクリプトには渡らない。環境変数はそのコマンドの前にだけ付ける。

bash では `GROK_ALLOW_DANGEROUS=1 bash ...`、PowerShell では `try { $env:GROK_ALLOW_DANGEROUS='1'; powershell ... } finally { Remove-Item Env:GROK_ALLOW_DANGEROUS }`。

### 許可リストの限界

許可したコマンドは、委任先が書いたコードを実行できる。許可リストは閉じ込めではない。閉じたのはコマンド文字列で、そのコマンドが実行する中身ではない。

## 作業フォルダの外

作業フォルダの外は、既定で読めない。質問モード、実装モード、dangerous のどれでも既定で有効である。wrapper は「許可するフォルダ以外のすべて」を、`--deny Read(<ルール>)` の列として Grok に渡す。

実装モードでは同じルールを `--deny Edit(<ルール>)` としても渡し、作業フォルダの外への編集も拒否する(Windows の Grok 1.0.104 は `--sandbox` が適用されず、`search_replace` が作業フォルダの外に書けることを実測したため)。既存の `Read` / `Edit` の deny(「読み取りと編集の deny」)はそのまま残る。

### 許可するフォルダ(roots)

解決した作業フォルダと、添付があるときに wrapper が添付の複製を置く一時フォルダだけである。それぞれ、wrapper が使う書き方と、リンク、ジャンクション、8.3 名を解決した実パスの両方を許可する(同じなら1つ)。bash 版は作業フォルダを最初に実パスへ直して Grok の作業フォルダにするので、`--workdir` にリンクを渡した場合、リンクの書き方は許可に入らない。

ホームは `USERPROFILE`(PowerShell 版)または `HOME`(bash 版)で、空または未設定のときは、すべての roots をホームの外として扱う。

### 外を読ませる

`-AllowOutsidePaths`(bash は `--allow-outside-paths`)を付けた呼び出しだけは、外の読み取りのルール(Read)を渡さない。ユーザーが作業フォルダの外を読ませると明示したときだけ付ける。質問モードと実装モードで、外れる範囲が違う。

#### 質問モード

質問モードでは、閉じ込めのルールを渡さない(質問モードには編集のツールが無い)。

#### 実装モード

実装モードでは、Read のルールだけを渡さず、同じルールを Edit としては引き続き渡す(外は読め、一覧と検索もできるが、編集はできない)。helper は委任先への指示に「対象外の読み取りの追記」(読み取り、列挙、検索)を足し、`scripts/grok-implement-safety.txt` の第2項(対象外のファイルを読まない)の例外にする。

第1項(対象リポジトリ内のファイルだけを変更する)は変わらない。検収が見るのは対象リポジトリの中だけなので、外への編集は開けない。外のファイルを編集させたいときは、そのリポジトリを対象にして委任する。

#### ルールを作れないとき(実装モード)

実装モードでスイッチを付けていて、ルールを作れないとき(「ルールを作れないとき」の節の理由)は、Edit のルールも無しで起動し、stderr に `GROK: path_confine: edit confinement not built, running without it: <理由>` を出す。

PowerShell 版は、Edit のルールを載せると引数の長さの上限を超えるときも、Edit のルールを外して同じ警告を出し、残りが上限に収まれば起動する(外しても超えるときは起動しない。bash 版には長さの検査が無い)。このときは、外への編集をツール側で止めていない(Windows では外に書ける)。

#### 秘密情報と設定のディレクトリ

秘密情報と設定のディレクトリへの Read の deny(下の「読み取りと編集の deny」)は、スイッチを付けても残る。外にある `.env` や `.ssh` は読めない。

#### -CloseSession との組み合わせ

`-CloseSession` とは同時に付けない。

### ルールの形

Grok 1.0.104 の Windows と WSL で実測した。

ホームの下は `~/` で始まるルールで、`~/` のルールは、ツールに渡されたパスが `~/` 表記でも絶対パス表記でも一致する。ホームの外の Windows は `<ドライブ>:/` で始まるルールと、他のドライブ、UNC(`//**`)、親(`..`、`../**`)で、大文字小文字を区別しないので文字は `[Cc]` のように両方の形を並べる。

Linux と macOS は、ホームの外を `/` の中身の実際の一覧から1つずつ書く(`/etc`、`/etc/**` など)。macOS だけ文字の大文字小文字を区別しない。最初の階層に `/[!h]*` のようなワイルドカードを書かないのは、Grok のフォルダ検索が `/` で始まるルールを作業フォルダからの相対パターンとしても読み、作業フォルダの直下が検索から漏れるためである。

### ルールを作れないとき

スイッチが無くて作れないときは Grok を起動せず、`Path confinement cannot be built: <理由>. Use a directory without those characters, or pass -AllowOutsidePaths to run without the confinement.`(bash は `--allow-outside-paths`)で終了コード 1 になる。

理由は、roots のパスに `[ ] ! ^ \ * ? ( ) , { }` か制御文字がある、Windows で roots が UNC パスまたはドライブのパスでない、の場合である。

PowerShell 版は、組み立てた引数の全体が長さの上限(32000文字。テスト用の cmd.exe 経路は 8000 文字)を超えるときも起動せず、メッセージで「作業フォルダのパスを短くするか `-AllowOutsidePaths` で減らせる」ことを知らせる。ルールの長さは、パスの1区間の長さの2乗で増える。

大文字小文字を区別しない場合、英字は両方の形を並べるので1文字が 4 文字になる(数字や記号は1文字)。これを抑えるため、ある階層で許可する名前が1つだけのときは、判定する位置より前の文字を `?`(任意の1文字)で書く(`?????[!/Ee]*` のような形。ASCII 以外の文字はそのまま書く)。許可する名前が1つなら、それ以外の名前はどれも拒否してよいので、範囲は変わらない。

この形で、`...\customer-relationship-management\authentication-service` のような長い名前の作業フォルダでも実装モード(Read と Edit の2倍)で起動でき、実 Grok で `?` のルールが外を拒否することを確かめた。

そのため PowerShell 版は、wrapper が自分で作る一時フォルダの名前を短くしてある(作業フォルダは `gk` と 10 進 12 桁、添付の置き場は `gm` と 10 進 12 桁、場所は `%TEMP%`。bash 版は変えていない)。

### Linux と macOS の追加の扱い

ルート直下の名前は `/` の一覧から、作業フォルダの直下の名前はその一覧から取る。

作業フォルダの直下にルート直下と同じ名前(`etc`、`lib`、`tmp` など)があると、その名前を閉じると作業フォルダの同名フォルダが検索から漏れる。

そのため、その名前のルールは外し、stderr に `GROK: path_confine: not closed: /<名前> (the working directory has an entry of that name)` と出す(その名前の下は閉じない)。

名前に `[ ] ! ^ \ * ? ( ) , { }` か制御文字を含むルート直下のエントリも、ルールにできないので外して警告を出す。作業フォルダの最初の階層がルート直下の名前のとき(作業フォルダが `/tmp/...` にあるなど)で、作業フォルダの直下に同名のフォルダがあるときは `GROK: path_confine: folder search may skip <名前>/ in the working directory` と警告する。

### モデルへの文

閉じ込めが有効なとき、wrapper は preamble に、作業フォルダの外(添付があるときは、添付として列挙したパスを除く)の読み取り(実装モードでは編集も)はポリシーで拒否されるので、再試行しないよう伝える英語の1文を足す。

実装モードでスイッチを付け、編集の拒否だけが有効なときは、編集だけが拒否されることを伝える文になる(この文には、添付の括弧書きを付けない。添付の複製は読むためのもので、編集の対象ではない)。

実装モードで Imagine ツールを渡していて、この閉じ込めの文が出るときは、この実行で画像・動画のツールが生成したファイルは、返されたパスで次の画像・動画のツールへ渡してよい、という1文を続ける(閉じ込めの文が出ないときは、この文も出ない。実装委任では、同じことを `grok-implement-safety.txt` の第2項が伝える)。

### 限界

これは Grok のツール呼び出しに対する deny の判定であり、OS による強制ではない。シェルを許可したときに、そのコマンドが中で何を読むかは閉じない。Linux と macOS では、起動後にルート直下に作られた名前は対象外で、作業フォルダの直下と同名のルート直下の名前は上のとおり外す。

macOS は実機が無く未確認である(`uname` が Darwin のときの大文字小文字の扱いは、実 Grok で確かめていない)。挙動は Grok の実装に依存するので、Grok の更新後は `scripts/tests/real-grok-paths.ps1` / `.sh` で確かめる(手動。[testing.md](testing.md))。

### 起動時の stderr

起動時、stderr に `GROK: allow_web=0|1 allow_commands=N dangerous=0|1` と、続けて `GROK: path_confine=1 roots=N rules=N`(閉じ込めを外したときは `GROK: path_confine=0`。実装モードで読み取りだけを開け、編集の拒否が有効なときは `GROK: path_confine=0 edit_confine=1 roots=N rules=N`)を出す。

`roots` は許可するフォルダの数(作業フォルダと、添付があれば置き場の最大2つ)、`rules` は生成したパターンの本数で、実装モードで Edit に同じ本数を重ねて渡す分は数えない。

## 読み取りと編集の deny

`--deny` のルールで、秘密情報と設定ファイルを読ませない。実装モードでは書かせない。

### ディレクトリの指定

ディレクトリ自体への `list_dir` を止めるため、次の2つの形を両方入れる。

- ディレクトリ単位: `Read(**/.git)`、`Read(**/.ssh)`、`Read(**/.aws)`、`Read(**/.gnupg)`、`Read(**/.grok)`、`Read(**/.claude)`、`Read(**/.codex)`、`Read(**/.cursor)`、`Read(**/.gemini)`
- 配下のファイル単位: 既存の `Read(**/<dir>/**)`

### 読み取りを拒否するもの

- `.ssh`、`.aws`、`.gnupg`、`.grok`、`.claude`、`.codex`、`.cursor`、`.gemini`、`.git`
- `.env` と `.env.*`(`.envrc` のように `.env.` で始まらない名前は対象外)
- 鍵・証明書: `*.pem`、`*.key`、`*.p12`、`*.pfx`、`id_rsa*`、`id_ed25519*`

### 編集を拒否するもの(実装モード)

実装モードはさらに、次への編集を拒否する。

- `.git`
- `.env` と `.env.*`
- `.claude/settings*.json`
- `.grok`
- `.github/workflows`
- `.claude/skills/**` と `.agents/skills/**`(インストール済みスキル。helper と検収スクリプト自身がここにあることが多い)
- `*.pem`、`*.key`

### 効き方

`Read` の deny は grep にも効き(実 Grok で確認)、deny は allow より優先される。

## hooks と互換走査

wrapper は Grok の Claude / Cursor 互換の走査（CLAUDE.md、hooks、MCP 設定、rules、skills）を、子プロセスの環境変数 `GROK_CLAUDE_*_ENABLED` と `GROK_CURSOR_*_ENABLED`（各 AGENTS、HOOKS、MCPS、RULES、SKILLS の計10個）を `0` にして無効にする。

wrapper 自身の環境は変えない。Codex 互換の走査（`.agents/`、`compat.codex.*`）には無効化手段が無いので、preamble で起動を禁止する。対象リポジトリの `.grok/hooks/` は、folder trust を与えていれば Grok 側で実行され得る。

### 保証範囲

`GROK_CLAUDE_*` / `GROK_CURSOR_*` の環境変数は、Claude / Cursor 互換の走査だけを止める。

次は wrapper では無効化できない。

- global の hooks(`~/.grok/hooks/*.json`、`~/.grok/config.toml`)
- `managed_config.toml` と `requirements.toml` による組織配布・強制の hooks
- インストール済み plugin の hooks
- folder trust を与えたリポジトリの `.grok/hooks/*.json`

これらはユーザーまたは組織が設定する自動化である。

このうち対象リポジトリの中のもの（`.grok/hooks/**`、`.grok/config.toml`）を委任先が書き換えたときは、検収の Tier 1 で失敗にする（リポジトリの外にある hooks と設定は、検収の対象外である）。

何が読み込まれるかは `grok inspect` で一覧できる(同梱ドキュメント。この作業では実行していない)。利用者や組織が自分で設定した hooks は、あることを理由にスキルが止まることはない。対象リポジトリの中の設定は次のとおり扱う。

見つけたときの扱い(内容をユーザーへ伝える。ユーザー自身が管理するリポジトリと確認できないときは、委任の前に確かめる)は `grok-implement` の SKILL.md の「hooks と設定の確認」にある。

## 起動、継続、出力の形

`.cmd` / `.bat` 経由の起動（cmd.exe 経路）は、テスト用の偽 `grok.cmd` にしか使わない。実 Grok は `grok.exe` である。この経路でも `()` を含む引数は二重引用符で囲んで渡す。

継続に使うセッション ID は UUID だけを受け付ける。タイトルでの `--resume` と、引数なしの `--resume` / `--continue` は使わない。

失敗は stdout の `[GROK_WRAPPER_ERROR]` で示す。ツールの開始と完了は stderr の `GROK: tool=...` 行である。

ツールの拒否は `denied` / `blocked` ではなく、`type: tool_call_update`、`status: failed`、`toolName` なしで、本文に `Denied by permission policy` を含む形で来る。

wrapper は `toolCallId` から `toolName` を引く。

`content[].content.text` が `` Tool `<name>` was not executed: Denied by permission policy: `` で始まる `failed` だけを拒否として扱う(`rawOutput` は stderr の `reason=` 表示にだけ使い、判定には使わない)。

拒否は理由つきで報告する。例: `[GROK_DENIED_ACTIONS] read_file (denied: deny rule on read matching "**/.env")`

拒否があっても回答が返ることがある。成否は終了コードと `[GROK_WRAPPER_ERROR]` で判断する。

status が空の update は stderr に出さない。
