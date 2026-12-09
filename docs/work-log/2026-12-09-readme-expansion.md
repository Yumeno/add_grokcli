# README を add_antigravitycli と同じ粒度に拡充する(Issue #5 項目5、Issue #3)

日付: 2026-12-09

## 目的

姉妹リポジトリ add_antigravitycli の README にあって、このリポジトリの README に無かった節を足す。wrapper と helper のコードは変えない。

## 変えたこと

| 節 | 内容 |
| --- | --- |
| 前提条件 | 動作確認した Grok の版(1.0.104、Windows と WSL Ubuntu)、wrapper が使うフラグ、bash 版の python3 を書いた |
| インストール | Codex、Claude Code、Antigravity CLI の小見出しに分けた。installer の入れ替え方式、アンインストール、既定の配置先を書いた。Antigravity CLI の小見出しに、frontmatter の解釈が公式に明記されていないこと、Plugin 形式の経路があること、agy をホストにした動作は実測していないことを書いた(Issue #3) |
| helperと設定ファイルの配置 | 共有の設定ファイル、`GROK_WRAPPER_CONFIG`、同期ツールの使い方 |
| 使用例 | 5スキルの呼び出し例と、既定で閉じている機能を開ける指定の一覧 |
| 安全設計 | 旧「呼び出し契約」を「安全設計」の下に移し、要点の一覧を先頭に置いた。本文は小見出し(呼び出し契約、コマンド実行のopt-in、作業フォルダの外、読み取りと編集の deny、hooks と互換走査、起動・継続・出力の形)に分けただけで、文は変えていない(参照先の言い換え2か所と、「上のフラグ」を「下のフラグ」に直した1か所を除く) |
| 複数media | 受け付ける6形式、`probe-verified` と `experimental` の区別、複製と manifest、実測の範囲 |
| 運用上の注意 | セッションの蓄積、一時ファイル、呼び出し元のサンドボックス、Windows の `--sandbox`、Grok の更新、時間とターン数の上限 |
| トラブルシューティング | wrapper と helper が出すメッセージごとの状況と対処 |
| 運用方針、ライセンス | add_antigravitycli と同じ文面 |

あわせて直した古い記述:

- 冒頭と「テスト」の節の「ask の media は未確認」「bash 版の media 添付は未確認」。質問モードの画像添付は 2026-12-09 に Windows と WSL で確かめてある(`2026-12-06-path-confinement.md`)。
- `SECURITY.md` の「動作確認済みの自動テストは PowerShell 版です」。bash 版にも自動テストがある。

## 根拠

- installer の動作、既定の配置先: `scripts/install-for-*.ps1` / `.sh` を読んだ。
- 添付の形式と `probe-verified` / `experimental` の区別、一時ファイルの名前、既定の時間とターン数: `scripts/grok-wrapper.ps1` / `.sh`、`scripts/grok-implement.ps1` を読んだ。
- エラーメッセージ: `scripts/grok-wrapper.ps1` の `Fail` の呼び出しを読んだ。
- セッションの保存先、`grok du`、認証の方法: Grok 1.0.104 の同梱ドキュメント(`01-getting-started.md`、`14-headless-mode.md`、`17-sessions.md`)。
- セッションの量: 2026-12-09 に、この端末の `%USERPROFILE%\.grok\sessions` を数えた(直下 24 項目、1,220 ファイル、約 16MB)。

## 実測していないこと(README にもそう書いた)

- 未認証のときの wrapper の出力の形。
- ターン数の上限に達したときの `stopReason` の値。
- `grok du` の実行、セッションをまとめて削除する方法。
- agy をホストにした動作、呼び出し元のサンドボックスごとの挙動。
- `experimental` の4形式(PDF、WAV、MP3、MP4)を Grok が読めるか。複数の添付、実装委任での添付、添付つきの継続(1.0.104)。
- wrapper が使うフラグの導入版。

## Codex レビュー

依頼の条件: 現実に起こり得る入力と、現行の Grok 1.0.104 / git の挙動の範囲で判定する。将来の仕様変更の仮定、限界や未実測として既に書いてある事項、対象範囲を広げる提案、珍しい構成、文体、テスト網羅性は Minor 以下。

| 回 | 結果 | 指摘と対応 |
| --- | --- | --- |
| 1 | Critical なし、Major 3、Minor 4 | Major はどれも新しく書いた案内が安全側でなかった点。(1) 拒否されたあと「必要な内容をコンテキストで渡す」と案内していた。deny の対象を別の経路で渡し直さない、と直した。(2) `MEDIA:` の行で送る量を確かめる、と書いていた。wrapper は確認を待たないので、呼ぶ前に確かめる、と直した。(3) 呼び出し元のサンドボックスの外での実行を一律に案内していた。ユーザーの許可と hooks の確認を条件にした。Minor(要点一覧の deny の範囲、Python 3.7 以降、sandbox 警告の検出条件、stderr と終了コードの例外)も反映した |
| 2 | Critical なし、Major 2、Minor 2 | 1回目の Major 3件は解消。(1) 使用例の表が、dangerous を「コマンドを限定できないときだけ」と案内していて、実装委任の節(その場合はユーザーに確認する)と矛盾していた。ユーザーが承認なしのシェルを明示したときだけ、と直した。(2) `-AllowOutsidePaths` の条件が「外を読ませると明示」だけで、実装モードでは編集の拒否も外れることが条件に入っていなかった(既存の文)。編集を含めて明示されたときだけ、と直した。Minor(タイムアウト時に優先される終了コード、sandbox 警告の表の断定)も反映した |
| 3 | Critical なし、Major 1、Minor なし | 2回目の Major 2件と Minor 2件は解消。残りは、トラブルシューティングの `-AllowOutsidePaths` の案内に、実装モードでは編集を含めて明示されたときだけ、という条件が抜けていた1か所。同じ条件を追記した。README の `-AllowOutsidePaths` の案内は、使用例の表、「作業フォルダの外」、トラブルシューティングの3か所で、どれも同じ条件になった。この1か所の追記のあとは、再レビューしていない |
| 4 | Critical なし、Major 2、Minor 1 | 3回目の Major は解消。(1) `-AllowOutsidePaths` の条件が、`grok-implement` の SKILL.md(「外へのアクセス」)と SECURITY.md(「外を読ませる」)では README と揃っていなかった。「外は参照だけ」という依頼でも編集の拒否が外れる。両方の SKILL.md と SECURITY.md(日本語と英語)に、外への編集も含めて明示されたときだけ、と書いた。(2) 使用例の表に、リポジトリを直接読ませる使い方ではシェル、MCP、作業フォルダの外の指定を一緒に渡さないこと(SKILL.md の決まり)が無かった。表に書いた。Minor(README の前後比較の `git status` に `--no-optional-locks` が無い)も SKILL.md に揃えた |
| 5 | Critical なし、Major 1、Minor 1 | 4回目の3件は解消。Major: トラブルシューティングの `-AllowOutsidePaths` の案内に、リポジトリを直接読ませる使い方では付けない、という例外が無く、使用例の表と矛盾していた。追記した。Minor: 前後比較の `git status` は、`core.fsmonitor` に外部コマンドが設定された環境ではそれを起動し得る。レビュー側が「目的に対して過剰の可能性あり」と付けた指摘で、直していない(ユーザーの判断待ち) |
| 6 | Critical なし、Major 1、Minor なし | 5回目の Major は解消。Major: 実装委任で `-AllowOutsidePaths` を使う条件(「外への編集も明示されたとき」)が、helper が委任先に渡し続ける指示(`grok-implement-safety.txt` の第1項・第2項。リポジトリ内だけ変更、対象外を読まない)と食い違っていた。2〜4回目に足した条件の文が、ツールの目指していない使い方(実装委任で外を編集させる)を案内していた。姉妹スキル(Codex 版、agy 版、Claude 版)を読み比べ、外を開けるスイッチを持つものは無く、外の資料はテキスト・添付・取り込みで渡すのが定石であることを確かめたうえで、実装委任でのこのスイッチを「ルールを作れないときに、ユーザーの了解を得て閉じ込めなしで動かす逃げ道」と位置づけ直した(コードは変えていない)。README、両ツリーの `grok-implement` の SKILL.md、SECURITY.md(日本語と英語)を書き換えた。 |
| 7 | Critical なし、Major 2、Minor 3 | 6回目の Major は解消。Major: (1) 実装委任で外の資料を添付で渡す案内が、safety 第2項(対象外を読まない。例外は CLI 内部の処理だけ)と衝突していた。添付そのものは以前からある機能で、文面の側が追いついていなかった。`scripts/grok-implement-safety.txt` の第2項に、列挙された添付の複製の読み取りを例外として足した(この PR で唯一、文書以外の変更。同梱コピーも同期)。(2) `grok inspect` を実行できないときに、hooks を確認しないまま委任へ進める手順だった。同じ実行ファイル(`GROK_BIN`)で実行し、確認できなければ委任の前に止まる、と直した。Minor: コンテキスト用の `git diff` の例に `--no-ext-diff --no-textconv` を付けた。検収の結果を、保護ファイルは `[GROK_VERIFY_VIOLATION]`、それ以外は警告、`.git` はガード、と書き分けた。呼び出し元の時間の上限に、後処理の余裕を取る旨を足した。 |
| 8 | Critical なし、Major 2、Minor 3 | 7回目の Major 2件は解消。Major: (1) 事前に確かめた hooks が呼ぶスクリプトの書き換えを「差分で確かめる」と書いていたが、`.gitignore` の対象のスクリプトは差分に出ない。委任の前後でファイルそのものを比べる、と直した。(2) `--no-ext-diff --no-textconv` で「差分のための外部プログラムが起動されない」と書いていたのは広すぎた(`clean` / `process` フィルターは止まらない)。止まるのは外部の diff ドライバーと textconv の2つ、と直した(PR #10 で入れた前後比較の説明も同じ)。Minor: 秘密ファイルを除く `git diff` の例にも同じオプションを付けた。添付は見せる経路で、画像編集の入力はリポジトリの中に置く、と足した。時間切れのあとの終了コードにセッションの更新の失敗(4)を足した。 |
| 9 | Critical なし、Major 1、Minor 1 | 8回目の5件は解消。Major: 時間切れのときに上限を延ばして再実行する案内に、リポジトリを直接読ませているときは先に前後比較を行う、という条件が無かった(信頼済みのフォルダでは質問モードでも hook がファイルを作ることを実測済み)。「失敗したとき」に従う、と添えた。Minor: README のトラブルシューティングの `-MaxTurns` の対処は wrapper を直接呼ぶ場合だけ、と添えた。 |

## SKILL.md の見直し(6回目のあと)

ホスト側のエージェントが読むのは README ではなく SKILL.md である。姉妹スキルと「期待される使い方」に照らして読み直し、次を直した(両ツリー)。

- `grok-implement`: `-AllowOutsidePaths` の位置づけ(上の6回目)。ルールを作れないときの扱い(自分の判断で付けず、ユーザーに判断を求める)を足した。
- `grok-implement`: 「`grok inspect` で確認する」の1行だけだった hooks の確認を、「hooks と設定の確認」の節にした。フォルダの信頼、利用者と組織の hooks、見つけたときの扱い(伝える。ユーザー自身のリポジトリと確認できないときは確かめる)、検収で見ること。事実は `ask-grok-with-context` の SKILL.md と README の「hooks と互換走査」にあるものだけを使った。実装モードでの hooks の実行は実測していないので、そう書いた。
- `grok-implement`: Git リポジトリかどうかを git コマンドなしで確かめる方法、`-Timeout`(既定 600 秒)、報告に書くこと(使った opt-in)、一時ファイルの削除。
- `ask-grok-with-context`: bash の手順の「添付が無いときは」という古い記述を直し、添付の例を足した。集めるもの、回答を自分でも確かめること、一時ファイルの削除を足した。
- `ask-grok`、`ask-grok-with-context`: `-Timeout`(既定 180 秒)と `-MaxTurns`(質問モードの既定 12)の案内を足した。

見送ったもの: 質問の継続(`-Resume` / `-SessionId`)の案内。動作を実測してから書く。5回目の Minor(前後比較の `git status` と `core.fsmonitor`)は未対応のまま。
