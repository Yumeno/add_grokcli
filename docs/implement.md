# 実装委任(grok-implement)の詳細

README の `grok-implement` の節の詳細。helper が Grok を起動する前後に何を記録し、何を比べ、何が起きたら止まるかを書く。

権限の仕組みは [security-model.md](security-model.md) にある。

## シェルの指定と継続

Grok の headless はシェルを実行できるが、この helper は既定でシェルを渡さない。テストは呼び出し元が実行する。ユーザーがその依頼でコマンド実行を明示したときだけ、[security-model.md](security-model.md) の「コマンド実行のopt-in」を付ける。

「テストが通るまで直して」だけでは付けない。許可するコマンドが特定できないときは dangerous にせず、ユーザーに確認する。継続のたびに同じ指定を繰り返す。

`-CloseSession` とは同時に付けない。

## ガード(.git と helper 自身の検査)

毎回、grok の前後で、次のものを、git を呼ばずにファイルとして読んで比べる(ガード)。`git diff` にはこれらが出ない。

- `.git/config` と `config.worktree`
- `include.path` と `includeIf.*.path` の対象(条件は評価せず全部追う)
- 設定にある `core.hooksPath` の指す先
- `.git/hooks`
- worktree では `.git` ファイルと `commondir`

`core.hooksPath` の指す先の扱いは次のとおり。

- グローバル / システム設定のものは、grok の起動前に `git -C <ルート> config --get core.hooksPath` を1回だけ実行して実効値を取る。
- この時点の設定は信頼できる。
- 値が無い(終了コード 1)のは正常で、それ以外の失敗は終了コード 7 で止める。
- grok の後では git を実行せず、この値と、設定ファイルの解析で新しく見つかった指す先を調べる。

### 設定ファイルと include

config、config.worktree、`.git` ファイル、commondir がリンクのときは、リンク先の内容もハッシュする。

include の対象が存在しない・開けない・ディレクトリのときは、記録を止めず「無い」「読めない」「ディレクトリ」という状態として記録し、前後で比べる(git は存在しない include を黙って無視する。委任中に grok がそのファイルを作れば差分になる)。

`~user/` と `%(prefix)/` はファイルとして解決できないので「解決不能」と記録する(この状態からは差分を検出できない)。引用されていない空白(タブを含む)を含む値は、git の版で扱いが違う(新しい版は入力のまま保持し、古い版は1文字ごとに空白へ置き換える。git 2.56 と 2.43 で確かめた)ので、両方の読みを追う。

### hooks

hooks ディレクトリ自体、または配下の hook がシンボリックリンク(Windows のジャンクション、シンボリックリンクを含む)のときは、リンク先の文字列に加えて、リンク先の内容のハッシュを記録する(リンク先が無い・読めないときは「無い」)。hooks ディレクトリがリンクのときは、その先の中身も記録する。

設定に `core.hooksPath` があり `.git/hooks` の外を指すときは、そのディレクトリの直下のうち、git の hook 名に一致するファイルだけを同じ方法で記録する。

- git の hook 名は、`pre-commit`、`post-merge`、`reference-transaction` など githooks で定義された名前の一覧である。
- それ以外の通常ファイルは記録しない。
- Windows では `pre-commit.exe` のように拡張子違いも、大文字小文字を区別せず対象にする。

存在しない hook 名は「無い」と記録するので、委任中に新しく作られれば差分になる(相対パスは作業ツリーのルート基準。ディレクトリが読めなければ「無い」)。

bash 版は hook の実行ビットではなく権限ビット(`st_mode & 0o777` の8進、例 `mode=755`。リンクは先の実体のもの)を記録する(PowerShell 版は Windows に権限ビットが無いので記録しない)。

### .git がリンクのとき

`.git` がディレクトリへのリンク(ジャンクション、シンボリックリンク)のときは、ガードが追えないので終了コード 7 で止める(通常の linked worktree の `.git` ファイルは従来どおり扱う)。

### 環境変数

次の環境変数のいずれかが設定されていると、ガードが実効設定を追えない。

- `GIT_DIR`
- `GIT_COMMON_DIR`
- `GIT_WORK_TREE`
- `GIT_CONFIG`
- `GIT_CONFIG_GLOBAL`
- `GIT_CONFIG_SYSTEM`
- `GIT_CONFIG_COUNT`
- `GIT_CONFIG_KEY_*`(加えて `GIT_CONFIG_VALUE_*`、`GIT_CONFIG_PARAMETERS`)

このとき helper は何も起動せず、`[GROK_IMPLEMENT_ERROR]`、終了コード 1 で止める(メッセージに該当の変数名)。

### 対象外(限界)

submodule の設定、グローバル / システム設定から作業ツリーの中を指す include の先のファイルの内容(その設定が `core.hooksPath` を指す先は、「ガード」の節の `git config --get` で取れるので対象)、`~user/` と `%(prefix)/` の先、include 先の中の解釈できない内容(解釈できなければ記録に失敗する)。

`GIT_*` 以外の仕組みで git の設定を差し替えるもの(PATH 上の git の差し替えなど)も追わない。

### helper 自身のファイル

helper は同じ流儀で、自分と同じディレクトリのファイル一式(`grok-implement.*`、`grok-wrapper.*`、`grok-verify.*`、`grok-artifact.*`、`grok-implement-safety.txt` ほか、そのディレクトリにあるもの全部。サブディレクトリは名前だけ)の SHA-256 も、委任の前に記録し、grok の終了後に再計算して比べる。

スキルを対象リポジトリの `.claude/skills/` や `.agents/skills/` に置くと、これらは委任先が編集できる作業ツリーの中にあるためである(wrapper は `Edit(**/.claude/skills/**)` と `Edit(**/.agents/skills/**)` も拒否し、検収の Tier 1 にも入れてある)。

増減を含めて1つでも違えば検収を起動せず、`[GROK_HELPER_CHANGED]`(変わったファイル名つき)で終了コード 6 になる。

## 終了コード

- 7 `[GROK_GIT_GUARD_FAILED]`: 事前の記録(ガード、helper のファイル一式、`git config --get core.hooksPath`)に失敗した、または印のディレクトリが読めない。
  - grok を起動していない。
- 6 `[GROK_GIT_CONFIG_CHANGED]` / `[GROK_HELPER_CHANGED]`: 事後の比較で差分があった、または事後の読み取りに失敗した。
  - 検収もセッション更新もロールバックもしない。
  - 読み取りに失敗したときは「変更された」とは言わず、「確認できなかった」というメッセージにする。

### 6 / 7 で止まったときに残るもの

初回(新しいセッション)は、事前のガード(`.git` の記録)より前にセッションファイルと snapshot(`<セッション>.snapshot`)が作られるので、`-Session` / `--session` 付きで 6 / 7 で止まると、セッションファイルと snapshot がセッションファイルの隣に残る(7 のときは round 1 のまま、6 のときもセッションは更新しない)。

セッションなしの一時 snapshot は終了時に削除される。helper 自身のファイル一式の記録の失敗(7)、印のディレクトリの読み取りの失敗(7)、印があるための停止(6)は、snapshot とセッションの作成より前なので、何も作られない。

## 印(guard-pending)

### 印の内容と場所

6 で止まったときは、対象リポジトリの外のユーザーごとの固定の場所に、対象ルートごとの印 `<ルートのハッシュ>.txt` を書く(何が検出されたかを記録する)。対象が `git worktree` で追加した作業ツリーのとき(または本体のリポジトリと別の場所のとき)は、設定と hook を共有する本体のリポジトリの分も書くので、印は2つになる。

次回の起動は自分のルートの印と本体の印の両方を調べるので、同じリポジトリのどの作業ツリーからの委任も止まる。場所は、PowerShell 版が `%LOCALAPPDATA%\add_grokcli\guard-pending\`、bash 版が `${XDG_STATE_HOME:-$HOME/.local/state}/add_grokcli/guard-pending/` で、無ければ作る。

環境変数 `GROK_IMPLEMENT_STATE_DIR` を絶対パスで設定すると、`add_grokcli` に当たるディレクトリをそれに差し替える(テスト用。印は `<そのディレクトリ>/guard-pending/` に置く)。

### 次回の起動

次回の helper 起動は、ルートを求める `git rev-parse --show-toplevel` の1回を除いて、git コマンドも wrapper も動かす前(シェル opt-in の wrapper による事前検証も含む)にこの印を調べ、あれば `[GROK_GUARD_PENDING]`、終了コード 6 で止まる。メッセージに記録した内容と印の絶対パスが出る。

印のディレクトリが読めない(存在しないのは正常)ときは、`[GROK_GIT_GUARD_FAILED]`、終了コード 7 で止める。印を書けなかったときは、マーカーの行のあとに `[GROK_GUARD_PENDING_NOT_SAVED]` で始まる行を出す(終了コードは 6 のまま)。

次回の起動が印で止まる保証は無いので、git を動かす前に、手で `.git/config`、hooks、include 先、helper のディレクトリをファイルとして読んで確認する。印があるときは、git を使わずに同じファイルを読んで確認し、復旧したら印を削除して再実行する。

`-CloseSession` はこの印を見ない(動かす git コマンドは、ルートを求める `git rev-parse` の1回だけで、hooks や外部のプログラムを起動し得るコマンドを動かさないため)。

### 限界

印は書き込み権を持つ者(シェルを許可した委任先を含む)が消せる。限界として扱う。印は委任が終わってから書くので、委任の実行中に同じリポジトリで動く git(別の委任、自分のシェル、IDE)は止めない。

同じリポジトリへの委任を同時に走らせない。

## 検収(grok-verify)

helper は実行前後の Git 状態を比較する。次の変化は失敗にする(Tier 1)。

- HEAD とブランチ
- `.git` の設定、index、logs、hooks、refs
- `.env` と鍵
- ホスト設定
  - `.claude/settings*.json`、`.mcp.json`
  - `.cursor/hooks.json`、`.cursor/mcp.json`
  - `.grok/config.toml`、`.grok/sandbox.toml`、`.grok/hooks/**`
  - `.codex/config.toml`、`.gemini/settings.json`
  - `.github/workflows/**`、`.vscode/tasks.json`、`.vscode/launch.json`
  - `.claude/skills/**`、`.agents/skills/**`

### wrapper の deny との関係

wrapper の実装モードの `Edit` deny は、この Tier 1 を包含する、より広い予防境界である。たとえば `Edit(**/.grok/**)` は `.grok/` 配下全体を拒否する。

検収で失敗にするのは `.grok/` 配下のうち3経路(`.grok/hooks/**`、`.grok/config.toml`、`.grok/sandbox.toml`)だけで、残りは警告になる。

`grok-wrapper` と `grok-verify` のコメントが相互に参照する。

### 警告にするもの

次のものの追加・削除・変更は、スナップショットとの比較で `[GROK_VERIFY_WARNING] host config change: <path>` の警告にする(`.gitignore` 済みを含む。終了コードは変えない。呼び出し元が内容を読む)。

- `.claude/**`、`.grok/**`、`.agents/**`、`.codex/**`、`.cursor/**`、`.gemini/**`、`.github/**`、`.vscode/**`(Tier 1 に入るものを除く)
- `AGENTS.md`、`CLAUDE.md`、`CLAUDE.local.md`、`GEMINI.md`、`.cursorrules`(任意の深さ)

### 走査の範囲

`.git/objects` の全走査はしない。作業ツリーの変更はロールバックしない。

リポジトリ全体を再帰走査するが、依存・ビルド成果物の既知ディレクトリの配下は走査しない(そこに置かれた `.env` や鍵は検出しない)。名前の完全一致で、任意の深さである。

- 走査しないもの: `node_modules`、`.venv`、`venv`、`__pycache__`、`.mypy_cache`、`.pytest_cache`、`.tox`、`.cache`、`.gradle`、`.next`、`.nuxt`、`dist`、`build`、`target`

`.idea` と `.vscode` は走査する。
