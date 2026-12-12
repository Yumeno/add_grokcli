# 運用上の注意とトラブルシューティングの詳細

README の「トラブルシューティング」の表の各行の詳細と、Grok 1.0.x を運用するときの注意。

## 運用上の注意(Grok 1.0.x)

### セッションの蓄積

Grok は headless の実行でも会話をセッションとして `~/.grok/sessions/` に保存する(同梱ドキュメント)。wrapper は質問のたびに新しいセッションを作り、消さない。使い続けると増える(このリポジトリの開発端末では、2026-12-09 の時点で直下に 24 項目、1,220 ファイル、約 16MB)。

同梱ドキュメントには、使用量を表示する `grok du` がある(この作業では実行していない)。まとめて削除するコマンドは、同梱ドキュメントでは確認できていない。実装委任で生成した画像や動画もセッションのディレクトリに残るので、必要なものは先に `grok-artifact import` でリポジトリへ取り込む。

### 一時ファイル

wrapper は OS の一時ディレクトリ(`%TEMP%`、bash は `$TMPDIR` または `/tmp`)に、プロンプトのファイル、既定の作業フォルダ、添付の複製を作り、成功でも失敗でも終了時に削除する。

wrapper のプロセスが強制終了されたときは残り得る(PowerShell 版の名前は `grok-prompt-*.txt`、`gk<数字12桁>`、`gm<数字12桁>`。bash 版は `grok-prompt.*`、`grok-wrapper.*`、`grok-media-*`)。プロンプトのファイルには、依頼とコンテキストの全文が入っている。

### 呼び出し元のサンドボックス

wrapper は `grok` を子プロセスとして起動する。`grok` はネットワークと `~/.grok/`(認証情報、セッション)への読み書きを必要とし、wrapper も一時ファイルを書く(「一時ファイル」の項)。呼び出し元(Codex、Claude Code、agy)がコマンドを OS のサンドボックスの中で実行していて、これらを許可していない場合、起動や認証が失敗し得る。

サンドボックスの外で wrapper を実行するのは、呼び出し元の側でユーザーがそれを許可したときだけにする。外で実行すると、wrapper で止められない hooks([security-model.md](security-model.md) の「hooks と互換走査」)が利用者の権限で、OS の制限なしに動く。Windows では Grok の `--sandbox` も適用されない。

実行の前に、読み込まれる hooks を確かめる(サンドボックスごとの挙動は実測していない)。

### Windows の `--sandbox`

Windows の Grok 1.0.104 は `--sandbox` を適用できない。wrapper は、Grok の stderr に `sandbox could not be applied` を含む行を見つけたとき、stderr に `GROK: warning=sandbox_not_enforced ...` を出す。これは既知の状態の通知で、失敗ではない([security-model.md](security-model.md) の「呼び出し契約」)。

この行が出ないことは、sandbox が適用された証拠にはならない(Grok が警告の文面を変えると検出できない)。

### Grok の更新

wrapper は `--no-auto-update` を付けるので、wrapper 経由の実行では自動更新をしない。利用者が Grok を更新したら、deny の照合が変わっていないかを `scripts/tests/real-grok-policy.*` と `scripts/tests/real-grok-paths.*` で確かめる(実 Grok を起動し、利用枠を使う)。

### 時間とターン数の上限

`-Timeout` / `--timeout` の既定は wrapper が 180 秒、`grok-implement` が 600 秒で、超えると Grok を止めて終了コード 2 で終わる(実装委任では、そのあとのガード、検収、セッションの更新が失敗すると、その終了コード(6、検収の失敗のコード、4)が優先される)。

ターン数の上限(`--max-turns`)の既定は質問モードが 12、実装モードが 40 で、wrapper の `-MaxTurns` / `--max-turns` で変えられる。

### Grok が起こしたプロセスが残る場合

Grok が終了しても、Grok が起こしたプロセス(許可したコマンドのバックグラウンド処理、hooks、MCP サーバーなど)が出力を握ったまま残ると、出力の終わりが来ない。

wrapper は、Grok の終了を確かめてから 5 秒たっても出力が閉じなければ、読むのをやめて通常の判定へ進む。そのとき stderr に `GROK: output drain cut 5s after grok exit (a leftover process may still hold the pipe)` を出す。

打ち切ったあとも、成功と失敗の条件は通常と同じである。

- 本文と終了の印を受け取っていて、ほかの失敗の条件(Grok の終了コード、`error` イベント、`stopReason`)に当たらなければ成功になる。
- 終了の印が無ければ `grok stream ended without an end event` などの失敗になる。

時間の上限(`-Timeout`)が 5 秒の枠より先に来たときは、Grok が終了していれば、その時点までに届いた行で同じ判定へ進む(このとき、打ち切りの行は出ないことがある)。

PowerShell 版は、Grok の stderr も同じ枠で待ち、閉じなければ `GROK: stderr drain cut (kept nothing)` を出して、stderr の内容(sandbox の警告を含む)は捨てる。残ったプロセスは止めない。

残ったプロセスは、wrapper を呼んだ側の出力も握り得るので、呼び出し側の作りによっては、そのプロセスが終わるまで呼び出しが返らないことがある。この行が出たら、残っているプロセスが無いかを確かめる。偽の Grok で確かめた挙動で、実 Grok でこの状況が起きるかは確かめていない。

### 同時実行

同じリポジトリへの実装委任を同時に走らせない([implement.md](implement.md))。

## 失敗の読み方

wrapper の失敗は stdout の `[GROK_WRAPPER_ERROR] <理由>` と、0 以外の終了コードで示す。Grok 自身の失敗のときは、多くの場合、理由の後ろに Grok の stderr(末尾の数行、または全文)を付ける。

README の表で再実行を伴う対処(時間やターン数の上限を上げる、原因を直す)は、同じ依頼につき1回までにする。リポジトリを直接読ませていたときは、どの行でも、再実行の前に前後比較を行い、変化があれば再実行せずに報告する(`ask-grok-with-context` の SKILL.md の「失敗したとき」)。実装委任が途中で止まったときは、変更が作業ツリーに残っていることがある。

残っていれば、最初からやり直さない。同じ `-Session` で続けるのは、終了コードが 2(時間切れ)で、ガードと検収が失敗していないときだけにする(`[GROK_SESSION]` の行は、検収が失敗した回にも出る)。それ以外は、失敗の理由と残った変更を確かめて、ユーザーが扱いを決める。

### grok が見つからない

出力: `'grok' CLI not found in PATH.`

`grok` が PATH に無い。WSL では、非ログインシェルの PATH に `~/.local/bin` が入っていないことがある(この端末では `export PATH="$HOME/.local/bin:$PATH"` が要った)。環境変数 `GROK_BIN` に実行ファイルの絶対パスを入れても指定できる。

### python3 が無い(bash 版)

出力: `bash wrapper requires python3 ...`

bash 版は python3 を使う。入れるか、PowerShell 版を使う。

### Grok の失敗

出力: `grok reported an error: ...`、`grok returned unparseable or empty output.`

Grok が失敗した。後ろに付く stderr の末尾を読む。未認証のときの出力の形は実測していない。

認証は `grok login`、ブラウザの無い環境では `grok login --device-auth` か環境変数 `XAI_API_KEY` を使う(同梱ドキュメント)。認証が要る実行を自動で繰り返さない。

### 時間切れ

出力: `grok timed out after <N>s`(終了コード 2)

時間切れ。`-Timeout` / `--timeout` を延ばすか、依頼を分ける。リポジトリを直接読ませていたときは、再実行の前に前後比較を行い、変化があれば再実行せずに報告する(`ask-grok-with-context` の SKILL.md の「失敗したとき」)。

### stopReason

出力: `grok stopped with stopReason <値>`

正常終了(`end_turn`)以外で止まった。ターン数の上限に達した場合は、wrapper を直接呼ぶ質問系では `-MaxTurns` / `--max-turns` を上げる(`grok-implement` の helper にはこの引数が無い。上限に達したときの `stopReason` の値は実測していない)。

### 拒否の報告

出力: 回答の後ろに `[GROK_DENIED_ACTIONS] ...`

Grok が deny の対象(秘密情報、設定のディレクトリ、作業フォルダの外、許可していないコマンド)に触れようとして拒否された。終了コードが 0 で `[GROK_WRAPPER_ERROR]` が無ければ、回答は成功として返っている(失敗で終わった回にもこの行は付くので、成否は終了コードと `[GROK_WRAPPER_ERROR]` で判断する)。

回答がその情報を前提にしていないかを確かめる。

### 拒否のあとで回答が空

出力: `grok produced no response because a tool call was denied or blocked.`

拒否のあと、回答が1文字も無かった。まず `[GROK_DENIED_ACTIONS]` の理由を読む。秘密情報や設定のディレクトリへの deny で拒否されたものは、コンテキストや添付などの別の経路で渡し直さない(コンテキストに入れた内容には deny が効かず、そのまま送信される)。

作業フォルダの外が理由のときは、依頼を作業フォルダの中で完結する形に直すか、送ってよいと確かめた内容だけをコンテキストで渡す。

外を読ませる必要があり、ユーザーが明示したときだけ `-AllowOutsidePaths` を付ける(実装委任では、読み取りだけが開く。ルールを作れないときと、PowerShell 版で引数の長さの上限を超えるときは、警告を出して外への編集の拒否も外れる。[security-model.md](security-model.md) の「作業フォルダの外」)。

### 閉じ込めのルールを作れない

出力: `Path confinement cannot be built: ...`

作業フォルダのパスに `[ ] ! ^ \ * ? ( ) , { }` か制御文字がある、または Windows でドライブのパスでない(UNC など)。別のフォルダを使う。

使えないときは、閉じ込めなしで動かしてよいかをユーザーに確かめる(スキルの判断では `-AllowOutsidePaths` を付けない。付けると外の読み取りが開き、実装委任では外への編集の拒否も無しで動く。[security-model.md](security-model.md) の「作業フォルダの外」)。

### コマンドラインが長すぎる(PowerShell 版)

出力: `The grok command line is <N> characters ...`

PowerShell 版で、引数の全体が Windows の上限を超えた。作業フォルダのパスを短くするか、許可するコマンドを減らす。

### シェルの opt-in に鍵が無い

出力: `-AllowCommand, -AllowCommandFile and -DangerouslySkipPermissions require the environment variable GROK_ALLOW_DANGEROUS=1 ...`

シェルの opt-in に鍵が付いていない。その呼び出しにだけ環境変数を付ける([security-model.md](security-model.md) の「コマンド実行のopt-in」)。

### 許可コマンドの文字

出力: `Allowed command from ... contains a character ...`

閉じたリストで扱えない文字や形である。使える文字と形は[security-model.md](security-model.md) の「コマンド実行のopt-in」にある。

### sandbox の警告

出力: stderr の `GROK: warning=sandbox_not_enforced ...`

Windows の Grok 1.0.104 で、Grok が sandbox を適用できないと警告したときに出る。失敗ではない。出ないことは、適用された証拠にはならない(「運用上の注意」の「Windows の `--sandbox`」)。

### worktree が clean でない

出力: `[GROK_IMPLEMENT_ERROR] Working tree is not clean.`

実装委任の対象に未コミットの変更がある。helper は stash も破棄もしない。ユーザーが片付けてから再実行する。

同じ作業の2回目以降は `-Session` で継続する。

### 終了コード 6 / 7

出力: 終了コード 6 / 7(`[GROK_GIT_CONFIG_CHANGED]`、`[GROK_HELPER_CHANGED]`、`[GROK_GUARD_PENDING]`、`[GROK_GIT_GUARD_FAILED]`)

実装委任のガードが止めた。確認が済むまで、そのリポジトリで git コマンドを動かさない。手順は [implement.md](implement.md) にある。

## 配置先のコピーが古いとき

インストール済みのスキルの挙動がこの README と違うときは、配置先のコピーが古い可能性がある。installer を再実行して更新する。

## 前提の詳細(Grok の版とフラグ)

### 動作確認した版

Grok CLI (`grok`) がインストールされ、認証済みであること。動作確認は 1.0.104 の Windows と WSL Ubuntu で行った(範囲は各節に書く)。初期の E2E は 1.0.50。

macOS は未確認である。

### wrapper が使うフラグ

wrapper は `--prompt-file`、`--output-format streaming-json`、`--tools`、`--disallowed-tools`、`--allow`、`--deny`、`--permission-mode`、`--sandbox`、`--max-turns`、`--no-subagents`、`--no-auto-update`、`--disable-web-search` を使う。

これらが無い版では起動時にエラーになり得る。各フラグの導入版は調べていない。

### deny の照合

deny ルールの照合(コマンドの閉じたリスト、パスの閉じ込め)は Grok の実装の観察に基づく。Grok を更新したら `scripts/tests/real-grok-policy.*` と `scripts/tests/real-grok-paths.*` で確かめる([testing.md](testing.md))。
