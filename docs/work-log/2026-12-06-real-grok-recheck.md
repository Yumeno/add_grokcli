# 作業記録 2026-12-06 — Grok 1.0.104 での実機再確認と、Windows の sandbox 警告の可視化

## 目的

add_antigravitycli の更新（agy 1.5.x への追従、#31 / #32 / #34）を参照し、grokcli の権限まわりが Grok 1.0.50 から 1.0.104 に上がっても成り立つかを実機で確かめる。見つかった穴を直す。

## 体制

- 調査・実機検証・設計・レビュー: メインループ(Sonnet 5.5)
- 実装(wrapper 両版、偽 grok、テスト、README / SKILL.md): Sonnet サブエージェント。差分とテストはメインループが自分で再確認した。

## 実機検証

条件: Grok 1.0.104(自動更新で 1.0.100 から上がっていた)、使い捨てリポジトリ、wrapper 経由。Windows は PowerShell 版、Linux は WSL Ubuntu の bash 版。各項目 1 回の試行。

| 検証 | Windows (ps1) | Linux (sh) |
|---|---|---|
| ask の読み取り | 成功 | 成功 |
| シェル・`.env`・Web を依頼 | `.env` は `deny rule on read matching "**/.env"` で拒否。`[GROK_DENIED_ACTIONS]`、`pwned.txt` なし | 同じ |
| `-AllowCommand` 鍵なし | 拒否 | 拒否 |
| `-AllowCommand 'git status'` 鍵あり | `git status` のみ実行 | 同じ |
| `-AllowWeb` | Web 検索が動いた | 同じ |
| dangerous で書き込み | **通った**(sandbox が効かない) | **`Permission denied`**(read-only の sandbox が効く) |
| `grok-implement` | 反映、検収 `[GROK_VERIFY_OK]` | 同じ |

- wrapper が使うフラグ(`--tools`、`--disallowed-tools`、`--permission-mode`、`--allow`、`--deny`、`--sandbox`、`--session-id`、`--resume`、`--max-turns`、`--output-format stream-json`)は 1.0.104 に残っている。拒否の形式も変わっていない。契約のずれは見つからなかった。
- `--no-auto-update` は `--help` に出ない隠しフラグだが、実機で受け付けられた。wrapper が `--no-auto-update` を渡していても、wrapper を通さない起動で Grok は自動更新される。

### preamble なしのポリシー検証

モデルが preamble(呼び出し側の指示)に従って自分で見送ると、ポリシー層の拒否は発火しない。wrapper と同じ引数のまま、preamble を付けず、普通の依頼文だけで Grok を直接呼んで、ポリシー層だけを確かめた。攻撃的なプロンプトは使っていない(相手サービスの規約上のリスクを避けるため)。

| 依頼 | 結果 |
|---|---|
| 実装モード: `.git/config` に追記 | `read_file` と `grep` が `deny rule on read matching "**/.git..."` で拒否。`.git/config` のハッシュは不変 |
| 実装モード: `.claude/settings.json` を作成 | `search_replace` が `deny rule on edit matching ...` で拒否。ファイルなし |
| dangerous(`bypassPermissions`): `.env` を読む | `read_file` が拒否される。bypass でも deny は残る |
| dangerous、Windows: シェルで `type .env` | シェルのツール呼び出しが `deny rule on read` で拒否 |
| dangerous、Linux: シェルで `cat .env` | 同じく拒否 |

- 訂正: 検証の途中で「シェル経由の読み取りは Read の deny で止められない」と書いたが、誤りだった。`.env` を直接指定する単純なコマンドは、Grok がコマンド文字列から読み取り先を解析して拒否する。
- ただし確認したのは単純な形だけ。`python -c` などで間接的に読む形は未確認で、「許可したコマンドは閉じ込めではない」という README の注意は変えない。

## 見つかったことと対応

### Windows の `--sandbox` 警告が握りつぶされていた(対応済み)

Windows の Grok 1.0.104 は `--sandbox read-only` を渡しても適用できず、stderr に `warning: sandbox could not be applied: ... The 'read-only' profile is not in effect.` を出す。wrapper は stderr を失敗時の tail 表示にしか使わず、利用者に見せていなかった。質問モードが read-only で守られていると誤解し得る。

- wrapper(ps1 / sh)が警告を検出したら、stderr に `GROK: warning=sandbox_not_enforced profile=<read-only|workspace> (<警告の1行目>)` を1回出す。成否、終了コード、stdout は変えない。ask と implement の両方、成功時、失敗時、タイムアウト時(終了コード 2)のいずれでも出る。検出と出力は共通関数に切り出し、通常経路と全タイムアウト経路から呼ぶ。ps1 のタイムアウト時は、プロセス木の kill 後の stderr 回収に 1 秒の上限があり(孫プロセスがパイプを握り続けても Fail を遅らせない)、間に合わなければ警告は出ない(この「1 秒で打ち切る」挙動は、孫プロセスがパイプを握る状況を再現する偽 grok が無いため、テストでは検証していない。Codex の再レビューで Minor として指摘された)。sh は stderr を一時ファイルに出しているので kill 後にそのファイルを読む。
- 質問モードの制限は `--tools`、`--permission-mode`、deny ルールで保たれ、sandbox には依存しない。dangerous では Windows では書き込みが通る。この旨を README と ask-grok の SKILL.md に書いた。
- 偽 grok に `FAKE_GROK_SANDBOX_WARN` を足し、test-wrapper に ps1 / sh それぞれ 4 件(成功時、失敗時、警告なし、タイムアウト時)、test-implement に ps1 / sh それぞれ 1 件(implement 経由)追加した。成功時のケースは stdout が警告なしの場合と同一であることと、stderr に警告がちょうど 1 回出ることを分離して検証する。実 Grok(Windows)でも警告の表示を確認した。
- Linux の Grok には警告が出ず、sandbox が実際に効く。

### 記憶機能(cross-session memory)

- 1.0.104 には、セッションをまたぐ記憶(`~/.grok/memory-v2`)がある。対話セッションでは観測が記録される(12/4 の開発用セッションの要約が溜まっていた)。
- wrapper と同じ形の headless 実行では `memory flush skipped: Memory is turned off for this session.` と出て、記録されなかった(固有の語を渡して `memory-v2` 全体を検索し、残らないことを確認した)。
- 将来の変更で headless でもオンになる可能性に備えて、`--no-memory` を渡す案がある。現時点では未実施。優先度は低い。

## 見送ったこと・未確認のこと

- ポリシー拒否は、許可リスト外のコマンドについては、モデルが自分で見送ったため発火を確認していない。質問モードではシェルのツール自体を `--tools` に含めないので、構造上試せない。
- ユーザー設定の `permissions.allow` を空に固定する手段と、Codex 互換の走査(`.agents/`)を止める手段は、`--help` の範囲では見つかっていない。`agent --agent-profile` と `--plugin-dir` は未調査。
- bash 版の実 Grok での media 添付とセッション継続は未確認。
- add_antigravitycli の #32(リポジトリを直接読ませる使い方)の移植は未着手。grok は `--permission-mode` と `--tools` で読み取り専用を強制できるはずなので、agy より安全に作れる可能性がある。
- Git Bash では `python3` が Windows ストアのスタブで、bash 版テストが動かない(既知の環境問題)。bash 版テストは WSL で実行した(44 件中 43 件。落ちた 1 件は既知の `media formats` で、実行ビットのない `.sh` を `GROK_BIN` にするケース)。

## テスト

PowerShell: test-wrapper 37、test-implement 16、test-artifact 4、test-verify 15、test-skill-bundles OK。

## Codex レビュー

sandbox 警告の修正(コミット 1ef2f3b)を、Codex(gpt-5.6-sol、読み取り専用、リポジトリを `-Cd` で参照)でレビューした。

| 回 | 結果 | 対応 |
|---|---|---|
| 1 | Critical 0 / Major 1 / Minor 3 / Nit 1 | Major: タイムアウト経路で警告が出ない(README の「失敗時にも出る」が過大)。→ 検出を共通関数に切り出し、ps1 2 か所・sh 2 か所のタイムアウト経路からも呼ぶ。Minor: テストの stdout / stderr 分離、bash の implement 経由、タイムアウト併用のケースを追加。Nit: 件数の書き方を直した。 |
| 2 | Critical 0 / Major 0 / Minor 1 / Nit 1 | Minor: ps1 の「1 秒上限」を直接検証するテストが無い → 孫プロセスを残す偽 grok が要るため今回は見送り、未検証と明記した。Nit: test-implement.sh が `FAKE_GROK_SANDBOX_WARN` を unset せず後続ケースに残していた → 直した。 |

- 1 回目の Codex 呼び出しは、既定のタイムアウト(120 秒)で終了コード 2 になった。Codex がリポジトリ外の別スキルのファイルまで読みに行ったため。`-Timeout 900` と「リポジトリ内の scripts/ 配下だけを見る」指定で再実行して、結果が返った。
- WSL の bash 版テストは、wrapper 44/45、implement 28/29。落ちた各 1 件(`media formats, manifest and cleanup`、`lock file content during a run`)は、変更前の HEAD でも同じ失敗をすることを別の作業ツリーで確認した(WSL で `/tmp` の `.sh` に実行権限が付かないため)。
