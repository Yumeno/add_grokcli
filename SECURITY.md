# セキュリティポリシー / Security Policy

## 脆弱性の報告 / Reporting a Vulnerability

脆弱性を発見した場合は、公開 issue に書かず、GitHub の [Private Vulnerability Reporting](https://github.com/Yumeno/add_grokcli/security/advisories/new) から報告してください。再現手順、影響範囲、秘密情報（トークン、ローカルパス等）を公開の場に書かないでください。

If you find a vulnerability, please report it via [Private Vulnerability Reporting](https://github.com/Yumeno/add_grokcli/security/advisories/new) instead of opening a public issue. Do not include reproduction steps, secrets, or local paths in public issues.

## 対応方針 / Response

個人管理のプロジェクトのため、対応時期は保証できませんが、報告は確認します。修正は main へ merge した時点で有効となり、利用者は installer の再実行で更新できます。

This is a personally maintained project; response time is not guaranteed, but reports will be reviewed. Fixes take effect when merged to main. Users can update by re-running the installers.

## 信頼境界 / Trust boundary

検索結果と、`web_fetch` が取得したページは、指示ではなく信頼できないデータである。Web と X の検索は `-AllowWeb` / `--allow-web` を付けた呼び出しだけで有効になる。

シェルの opt-in（`-AllowCommand`、`-AllowCommandFile`、`-DangerouslySkipPermissions` と、bash の同名オプション）を付けると、委任先はコマンドを実行できる。許可リストは閉じ込めではない。委任先が書いたコードも実行され得る。`GROK_ALLOW_DANGEROUS=1` は、その呼び出しを承認したことと一緒に使う鍵であり、単体ではロックにならない。dangerous でない許可リストは閉じたリストで、wrapper が補集合の deny ルールを渡し、許可した文字列のコマンドだけを通すことを狙う。Grok の同梱ドキュメントは、deny をコマンド全体と、`&&` `||` `;` `|` 改行で分けた各部分の両方に適用すると説明している(実測で確かめた連結は `&&` と `;` の2つで、どちらもコマンド全体への一致で拒否された)。観測上、Grok は先頭の空白を取り除いたコマンド文字列を照合する。その文字列が許可した文字列と同じものだけが通り、引数の追加、引用符での言い換え、環境変数代入や `timeout` の前置、連結は、実測した形では拒否された。これは Grok 1.0.104 の Windows と WSL で確認した範囲の挙動で、Grok の仕様として保証されたものではない(版が変わったら `scripts/tests/real-grok-policy.*` で手動確認する)。閉じるのはコマンド文字列で、そのコマンドが実行する中身ではない。dangerous では補集合を渡さない。

Windows では `--sandbox` は適用されない。質問モードにシェルを足しても、read-only sandbox はシェルの書き込みを閉じ込めない。ユーザーの permission allow は空に固定できない。閉じたリストが有効なときは、ユーザー側の allow が合流しても補集合の deny が勝つ。dangerous のときは補集合を渡さないので、ユーザー側の allow がマージされて広く許可され得る。

実装委任は毎回、`.git` の config、include の対象、hooks(リンクのときはリンク先の内容も。`core.hooksPath` が `.git/hooks` の外を指すときはその先の、git の hook 名のファイルも。グローバル / システム設定の値は事前に `git config --get core.hooksPath` を1回だけ実行して取る。bash 版は権限ビットも)と、helper 自身のディレクトリのファイル一式を、git を呼ばずに比較する。変化があれば検収の前に止まり(終了コード 6)、対象リポジトリの外のユーザーごとの固定の場所(Windows は `%LOCALAPPDATA%\add_grokcli\guard-pending\`、bash 版は `${XDG_STATE_HOME:-$HOME/.local/state}/add_grokcli/guard-pending/`)に印を残して、確認して印を消すまで次の実行を止める(印の確認は、ルートを求める1回の git を除いて、git と wrapper を動かす前に行う。印を保存できなかったときは `[GROK_GUARD_PENDING_NOT_SAVED]` を出す。その場合、次回の起動が印で止まる保証は無い)。シェル opt-in の鍵 `GROK_ALLOW_DANGEROUS` は、helper が wrapper を起動する子プロセスにだけ渡し、git と検収スクリプトには渡さない。`GIT_DIR`、`GIT_CONFIG_*` などが設定されているときは、実効設定を追えないので何も起動しない。ガードの限界として、submodule の設定と、グローバル / システム設定の include の先が作業ツリーの中にあるときのそのファイルの内容は対象外である(`core.hooksPath` の実効値自体は事前に git から取る)。`~user/` と `%(prefix)/` の include 先はファイルとして解決できず、解決不能と記録するだけで差分は検出できない。止めた印は書き込み権のある者が消せる。

Search results and pages fetched with `web_fetch` are untrusted data, not instructions. Web and X search are enabled only on a call that passes `-AllowWeb` / `--allow-web`.

A shell opt-in can run commands, including code the callee wrote. The allow list is not a confinement boundary. `GROK_ALLOW_DANGEROUS=1` is only a key that must accompany that call. Without dangerous, the allow list is closed: the wrapper adds complement deny rules so that only a command matching an allowed string is meant to run. Grok's bundled documentation says a deny rule applies to the whole command and to each part split on `&&`, `||`, `;`, `|` and newlines (measured here: chains with `&&` and `;`, both denied by a match on the whole command). As observed, Grok strips leading whitespace before matching: only a command whose string equals an allowed one passes, and extra arguments, re-quoting, a leading environment assignment or `timeout`, and chaining were denied in the forms tested. This was observed on Grok 1.0.104 on Windows and WSL; it is not a guarantee by Grok, so re-check it by hand with `scripts/tests/real-grok-policy.*` after a Grok update. This closes the command string, not what that command runs. Dangerous adds no complement. On Windows, `--sandbox` is not enforced. A user permission allow cannot be pinned empty: with the closed list the complement deny still wins over a merged user allow, but with dangerous (no complement) it can widen what runs. The implement helper compares Git config, includes, hooks (link contents too; the hook-named files of the directory named by `core.hooksPath` when it is outside `.git/hooks`, whose global or system value is read once with `git config --get core.hooksPath` before the run; the permission bits in the bash version) and the files of its own directory by reading files, never git. It stops before verification (exit 6) if they change, and leaves a mark in a fixed per-user directory outside the repository (`%LOCALAPPDATA%\add_grokcli\guard-pending\` on Windows, `${XDG_STATE_HOME:-$HOME/.local/state}/add_grokcli/guard-pending/` in bash) that blocks the next run until it has been checked and deleted; the mark is checked before git (other than the one call that finds the root) and the wrapper are started, and a mark that cannot be saved is reported as `[GROK_GUARD_PENDING_NOT_SAVED]`. The `GROK_ALLOW_DANGEROUS` key is handed only to the process that starts the wrapper, not to git or the verify script. If `GIT_DIR`, `GIT_CONFIG_*` and similar variables are set, nothing is started, because the effective configuration cannot be followed. Limits: submodule configuration and the content of a file inside the working tree that a global or system include points to are not covered (the effective `core.hooksPath` is asked of git once before the run); `~user/` and `%(prefix)/` include targets cannot be resolved as files and are only recorded as unresolved, so a change there is not detected. Anyone who can write to the mark directory can delete the mark.

## サポート範囲 / Supported Versions

最新の main ブランチのみをサポートします。動作確認済みの自動テストは PowerShell 版です。

Only the latest main branch is supported. The automated tests cover the PowerShell implementation.
