# 作業記録 2026-12-06 — 4bd2538 のレビューと、実装委任の Git ガードの修正(Issue #5 の項目6)

## 目的

コミット `4bd2538`(Web/X 検索とコマンド実行の opt-in、git 改ざん検出。Grok が実装し、未レビューのまま main に入っていた)を Codex でレビューし、指摘を直す。

## 体制

- レビュー指揮、指摘の前提の確認、差分とテストの再確認、実機確認: メインループ(Fable 5.2)
- 実装: 1巡目と2巡目は Sonnet サブエージェント。3巡目と4巡目は範囲が小さいのでメインループが直接直した。
- レビュー: Codex(読み取り専用、リポジトリを `-Cd` で参照)

## レビューの結果

問題が無いと明言された範囲: wrapper の鍵(`GROK_ALLOW_DANGEROUS`)の検査、実 Grok の子プロセスへの鍵の非継承、Web / X 検索の opt-in、閉じたコマンドリスト。

指摘は、実装委任の helper(`grok-implement.ps1` / `.sh`)に集中した。

| 回 | 結果 | 主な内容 |
|---|---|---|
| 1 | Critical 0 / Major 6 / Minor 4 | 下の「直したこと」の 1〜6 |
| 2 | Critical 0 / Major 6 / Minor 4 | 1巡目で入れた「停止の印」の順序と保存先、hook の比較範囲の誤検出と見逃し |
| 3 | Critical 0 / Major 6 / Minor 2 / Nit 1 | SKILL.md の手順、hook 名の照合、空の `core.hooksPath`、`GIT_CONFIG`、bash 版のパス解決と FIFO |
| 4 | Critical 0 / Major 2 / Minor 3 | SKILL.md の手順(終了コード 6 / 7 の後の git)、bash 版の hooks パスの解決順 |

- 4回目の Major 2件は直したが、**その修正は再レビューに出していない**。どちらも指摘の内容どおりの数行の修正で、修正後に WSL のテストと実機確認を通した。
- 4回目の Minor 3件のうち、SECURITY.md の文面は直した。残り2件のうち1件は追加コミットで直し、1件(空の `core.hooksPath`)は直していない(下の「残っていること」)。
- 2回目以降は、「現実に起こり得る入力と現行の Grok / git の挙動の範囲で判定し、対象範囲を広げる提案は Minor 以下」という条件を付けた。

## 直したこと

1. **検収スクリプトを委任先が書き換えられた。** スキルは対象リポジトリの `.claude/skills/` や `.agents/skills/` に置かれるが、そこが編集禁止に入っていなかった。
   - wrapper の編集禁止と検収の Tier 1 に `.claude/skills/**` と `.agents/skills/**` を追加。
   - helper が自分のディレクトリのファイル一式の SHA-256 を委任前に記録し、Grok の終了後・検収の起動前に比べる。違えば `[GROK_HELPER_CHANGED]`、終了コード 6。検収は起動しない。
2. **終了コード 6 の後の再実行で、改変された設定のまま git が動いた。**
   - 6 で止めたとき、ユーザーごとの固定の場所に印を残す(Windows は `%LOCALAPPDATA%\add_grokcli\guard-pending\`、bash 版は `${XDG_STATE_HOME:-$HOME/.local/state}/add_grokcli/guard-pending/`)。
   - 次回は、ルートを求める `git rev-parse` の直後、wrapper の事前検証と `git status` より前に `[GROK_GUARD_PENDING]`、終了コード 6 で止める。
   - 印を保存できなかったときは `[GROK_GUARD_PENDING_NOT_SAVED]` を出す。
   - SKILL.md の手順から、helper より前の `git status` を外した。6 / 7 の後は git を動かさず、独立検収にも進まない手順にした。
3. **鍵が helper の git と検収スクリプトに引き継がれた。** helper が起動直後に鍵を自分の環境から消し、wrapper を起動する子にだけ渡す。
4. **ガードが実効設定を追えない状況があった。** `GIT_DIR`、`GIT_COMMON_DIR`、`GIT_WORK_TREE`、`GIT_CONFIG`、`GIT_CONFIG_*` が設定されていたら、何も起動せず終了コード 1。include パスのタブは git の版で扱いが違う(Windows の git 2.56 は保持、WSL の git 2.43 は空白に置換)ので、両方の読みを追う。
5. **hook の変化の見逃し。** リンク先の内容、bash 版の権限ビット、`.git/hooks` の外を指す `core.hooksPath`(グローバル設定の値を含む。委任前に git へ1回問い合わせる)を記録する。外のディレクトリでは git の hook 名のファイルだけを比べる(通常ファイルの編集で止めないため)。
6. **正常な構成で止まる誤検出。** 読めない include 先、空の `core.hooksPath` では止めず、状態として記録する。

その他: 終了コード 6 / 7 の説明を実装に合わせた。許可コマンドファイルの末尾の単独 CR の扱いを両版で揃えた。`.git` がディレクトリへのリンクのときは両版とも 7。bash 版の EXIT trap が終了コードを 1 に上書きしていたバグを直した。

## 利用者から見て変わること

- 終了コード 6 で止まった後は、確認して印のファイルを消すまで、同じリポジトリへの委任は止まる。
- `GIT_DIR` などの環境変数を設定した状態では、実装委任がエラーで止まる。
- 委任中にスキルのスクリプトを更新すると、helper の変更として検出されて 6 になる。
- `.claude/skills/` と `.agents/skills/` の変更は、検収で警告ではなく違反になる(wrapper が編集を拒否するので、通常は起きない)。

## 残っていること

- ガードは、委任先による git 制御ファイルの改変を検出する補助であり、閉じ込めではない。対象外: submodule の設定、グローバル / システム設定の include の先が作業ツリー内にあるときのそのファイルの内容、`~user/` と `%(prefix)/` の先。
- 印は、書き込み権のある者が消せる(シェルを許可した委任先を含む)。
- 空の `core.hooksPath` のとき、Git for Windows 2.56.1 は hook のパスを `/pre-commit` と解決する。ガードは空の値を対象なしとして扱うので、ルート直下に hook がある構成では記録から漏れる(Codex 4回目の Minor)。
- (対応済み)bash 版の `.git` ファイルと `commondir` の読み取りに、通常ファイルかの確認が無かった(Codex 4回目の Minor)。PR #7 の追加コミットで、通常ファイルだけを開く共通処理に置き換えた。委任中に `commondir` を FIFO に差し替える偽 grok で、待ち続けず終了コード 6(確認できなかった)になり、印が残ることを WSL で確かめた。この修正は再レビューに出していない。
- ps1 の「標準出力が閉じた後の終了待ち」など、孫プロセスがパイプを握る状況の実測(Issue #5 の項目4)は未着手。

## テストと実機確認

- PowerShell: test-wrapper 44、test-implement 33、test-artifact 4、test-verify 15、test-skill-bundles OK。
- WSL: test-wrapper 48/49、test-implement 47/48、test-verify 21、test-artifact 7。落ちる各1件(`media formats, manifest and cleanup`、`lock file content during a run`)は変更前からの既知の失敗。
- PowerShell 版のテストは bash 版の最後の修正(hooks パスの解決順)より前に実行した。その修正は `.sh` だけで、`.ps1` は変えていない。
- 実 Grok 1.0.104 で、通常の実装委任を Windows(ps1)と WSL(sh)で各1回通した。どちらも反映、`[GROK_VERIFY_OK]`、終了コード 0。WSL はリンクと `..` を含む `core.hooksPath` を設定した状態で実行した。
- 実 Grok で 6 / 7 の経路(委任先が実際に制御ファイルを書き換える状況)は試していない。偽 grok のテストで確認した。
