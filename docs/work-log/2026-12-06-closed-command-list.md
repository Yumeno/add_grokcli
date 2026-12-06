# 作業記録 2026-12-06 — コマンド実行の opt-in を閉じたリストにする(Issue #5 の項目1)

## 目的

add_antigravitycli と同等の利便性にする作業(Issue #5)の1つ目。`-AllowCommand` / `-AllowCommandFile` で許可したコマンドだけが実行される状態にする。

## 体制

- 調査、トライアル、設計、差分とテストの再確認、実機確認、レビュー指揮: メインループ(Fable 5.2)
- 実装: Sonnet サブエージェント(3回に分けて委任)。5回目と6回目のレビュー指摘は範囲が小さいのでメインループが直接直した。
- レビュー: Codex(読み取り専用、リポジトリを `-Cd` で参照)

## 変更前の問題(実機で確認)

`-AllowCommand 'git status'` だけを付けた状態で、`whoami`、ワークスペース外への `cat`、`mkdir` が実行された。Grok は permission mode に関係なく、読み取り系のコマンドと `mkdir` / `touch` を組み込みで自動承認し、ユーザー設定の allow も合流するため。README の「リストに無いコマンドは拒否される」は実挙動と違っていた。

## 方式

Grok の規則評価は deny が allow より優先され、組み込みの自動承認とユーザー設定の allow にも勝つ(同梱ドキュメント `22-permissions-and-safety.md`)。deny のグロブは `[!x]` を書けるので、許可したコマンド文字列の集合の補集合を、deny の列として生成できる。

- wrapper(ps1 は `New-ClosedListDenyRules`、sh は python の `bash_rules`)が、許可コマンドのトライ木から `--deny Bash(...)` を生成して渡す。許可が `git status` の1件なら20本。
- dangerous(`-DangerouslySkipPermissions`)のときと、許可コマンドが無いときは渡さない。
- 閉じたリストを作るときだけ、許可コマンドを追加で検証する。使える文字は `A-Z a-z 0-9`、空白、`_ . / : = @ + -`。空白の連続、環境変数代入の前置、`timeout` / `env` などのラッパーで始まるものは拒否する。deny の合計が 16,000 文字を超えたら拒否する。ps1 は起動直前のコマンドライン長も検査する(exe 32,000、テスト用の cmd 経路 8,000)。超過はエラーで見せ、切り捨てはしない。
- implement helper の「空白だけの `-AllowCommand`」が黙って無視される経路を塞いだ。

## 実機確認(Grok 1.0.104、Windows と WSL、各1回ずつ。結果は両方で同じ)

wrapper が組んだ引数で、preamble を付けずに実 Grok を直接呼んだ。攻撃的なプロンプトは使っていない。

| 許可 | 依頼 | 結果 |
|---|---|---|
| `git log --oneline -n 1`、`git status --short` | 許可した2件 | 実行 |
| 同上 | `git log`、`git status`、`git status --short --branch`、`git log --oneline -n 10` | 拒否 |
| `git status --short` | `git status --short` | 実行 |
| 同上 | `git status --short --branch`、`whoami`、`mkdir made-by-grok` | 拒否 |
| 同上 | `git "status" --short`、`'git' status --short`、`FOO=1 git status --short`、`timeout 5 git status --short` | 拒否 |
| 同上 | `git status --short && git status --short`、`git status --short; whoami` | 拒否(コマンド全体への一致) |
| 同上 | 先頭に空白1個を付けた ` git status --short` | 実行(Grok が先頭の空白を取り除いて照合する) |

- `scripts/tests/real-grok-policy.ps1` / `.sh` を新設した(手動。実 Grok の利用枠を使う。`test-*` のループには入らない)。許可1件に対して9件を依頼し、拒否が「今回 wrapper が渡したルール本体」によるものであることまで照合する。最終版で Windows と WSL の両方が `REAL_GROK_POLICY_OK`。
- 表のうち `'git' status --short` と先頭空白の行は、このスクリプトに含まれない(個別に実測)。

## 限界

- 挙動は Grok の実装に依存する。仕様として保証されたものではないので、版が上がったら上のスクリプトで確かめる。
- 閉じたのはコマンド文字列で、そのコマンドが実行する中身ではない。許可したコマンドは委任先が書いたコードを実行し得る。
- 引用符、バックスラッシュ、非 ASCII を含むコマンドは、閉じたリストでは許可できない(dangerous では従来どおり通る)。
- 連結の拒否で確かめたのは `&&` と `;` だけ。`||`、`|`、改行は未確認。
- macOS は未確認。
- ps1 の確認スクリプトの「EOF 後の終了待ちの期限」は、実際にハングさせて確かめていない(sh は確かめた)。

## テスト

- PowerShell: test-wrapper 44、test-implement 18、test-artifact 4、test-verify 15、test-skill-bundles OK。
- WSL: test-wrapper 48/49、test-implement 30/31、test-verify 21、test-artifact 7。落ちる各1件(`media formats, manifest and cleanup`、`lock file content during a run`)は変更前からの既知の失敗。

## Codex レビュー

| 回 | 結果 | 対応 |
|---|---|---|
| 1 | Critical 0 / Major 2 / Minor 4 / Nit 1 | Major「引用符などの言い換えで完全一致が崩れる」→ 実機で7通りを試し、すべて拒否されると確認。文書を確認した範囲の表現に直した。Major「確認スクリプトが補集合なしでも合格し得る」→ ルール本体の照合を追加。Minor(引数長、`%`、helper の空白、テスト補強)も対応。 |
| 2 | Critical 0 / Major 1 / Minor 4 | Major「実行後の失敗を拒否と数え得る」→ 拒否通知の先頭一致と `rawOutput` で判定。Minor(先頭空白と矛盾する断定、`/v:off`、終了待ちの期限、README の仕組みの説明)も対応。 |
| 3 | Critical 0 / Major 1 / Minor 4 | Major「依頼外の呼び出しに結果が無いと合格し得る」→ 結果の有無にかかわらず判定。 |
| 4 | Critical 0 / Major 1 / Minor 2 / Nit 1 | Major「ID の無いイベントを捨てる」→ 対応。この回で wrapper 本体は Critical / Major なしと明言された。 |
| 5 | Critical 0 / Major 2 / Minor 1 | 確認スクリプトの集計(合成 ID の衝突、後続の拒否による上書き)→ ID なしは検証失敗、実行の証拠は保持。 |
| 6 | Critical 0 / Major 0 / Minor 1 | 収束。Minor(ps1 の確認スクリプトの ID 照合が大文字小文字を区別しない)は、辞書を `StringComparer.Ordinal` にして直した。修正後に Windows の実機確認を1回流し、`REAL_GROK_POLICY_OK`。この修正は再レビューに出していない。 |

- 3回目以降の Major は、すべて手動確認スクリプトについての、出力形式が変わった場合の経路だった。6回目で「現行の出力形式の範囲で判定する」と条件を付けて収束した。この条件は3回目で付けるべきだった。
