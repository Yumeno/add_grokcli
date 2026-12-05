# 作業記録 2026-12-04 — Web/X 検索の opt-in と、自己責任のコマンド実行、git 改ざん検出

## 目的

add_grokcli の権限を、マージ済みの [add_antigravitycli#38](https://github.com/Yumeno/add_antigravitycli/pull/38) と同じ形にする。既定は「検索しない、シェルを渡さない」のままにする。Web と X の検索は、ユーザーが明示した呼び出しだけ有効にする（[add_grokcli#4](https://github.com/Yumeno/add_grokcli/issues/4)）。コマンド実行は、その呼び出しだけの自己責任 opt-in にする。実装委任では、毎回 `.git` の実行制御ファイルを git を呼ばずに比較する。

## Issue

- add_grokcli #4（Web と X の検索を、指定したときだけ使えるようにする）
- 対応関係: add_antigravitycli #34 / PR #38

## 判断

- オプションを指定しないときのプロンプトと、`--tools` / `--disallowed-tools` / `--permission-mode` / `--deny Bash` は従来と同一にする。X のツール名は既定の denylist に足さない。
- `-AllowWeb` / `--allow-web` は通常の opt-in であり、`GROK_ALLOW_DANGEROUS` は要らない。有効になるのは `web_search`、`web_fetch`、`x_keyword_search`、`x_semantic_search`、`x_user_search`、`x_thread_fetch`。子の `GROK_WEB_FETCH` は、このフラグがあるとき `1`、無いとき `0`。`GROK_WEB_FETCH_ALLOW_LOCAL` は設定しない。
- シェル opt-in は `-AllowCommand` / `-AllowCommandFile` と `-DangerouslySkipPermissions`（bash は同名の `--`）。どちらもその呼び出しの `GROK_ALLOW_DANGEROUS=1` が必要。wrapper は自分と子からこの環境変数を外す。
- Grok の `Bash()` は前方一致かつグロブで、カンマでルールが分かれる。`*` `?` `[` `]` `(` `)` `,` と `regex:` は拒否する。完全一致とは書かない。dangerous のときも許可リストの `--allow` は渡す。モードは `bypassPermissions` で、`--yolo` は使わない。
- ユーザーの permission allow を空に固定する手段は無い。シェルツールを渡すまでは実行できるツールが無く、渡したあとはユーザーの allow がマージされ得る。
- git ガードは毎回。記録失敗は終了 7 `[GROK_GIT_GUARD_FAILED]`、変化は終了 6 `[GROK_GIT_CONFIG_CHANGED]`（検収もセッション更新もしない）。config、config.worktree、`.git` ファイル、commondir がリンクのときはリンク先の内容もハッシュする。`core.hooksPath` で `.git/hooks` の外にある hooks は対象外。
- シェル opt-in は grok-implement のスキルにだけ書く。Web/X は ask-grok、ask-grok-with-context、grok-implement に書く。付けるのはユーザーが明示したときだけ。
- 実 Grok での X 検索確認は、この作業では走らせていない。

## 確認

PowerShell の `test-wrapper.ps1`（34件）と `test-implement.ps1`（15件）は、偽の `grok.cmd` で全部成功した。

bash 版の同じケースは WSL の bash で成功した。WSL では、実行ビットの無い `.sh` を `GROK_BIN` にする既存の2件（media の snoop、lock の snoop）が Linux の python3 では失敗する。Git Bash 側の python3 は、この端末では Store スタブ（終了コード 49）だったので、そちらではスイート全体は確認していない。実 Grok での X 検索は走らせていない。
