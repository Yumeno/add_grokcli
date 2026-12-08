# 作業記録 2026-12-06 — 作業フォルダの外の読み書きを閉じる(Issue #5 の項目2)

## 目的

姉妹スキル add_antigravitycli は、既定でワークスペース外の読み取りを拒否する。add_grokcli は、質問モードの既定でも、deny に並べたパターン以外は外を読めた。これを同等にする。

## 実機で確かめたこと(Grok 1.0.104、Windows 11 と WSL2 Ubuntu。呼び出し側の指示文を付けない直接呼び出し)

### 現状

- 質問モード(`--permission-mode dontAsk`、`--sandbox read-only`)でも、作業フォルダの外のファイルを `read_file` で読める(Issue #5 に記録済み)。
- **Windows の実装モード(`acceptEdits`、`--sandbox workspace`、シェルなし)は、`search_replace` で作業フォルダの外に書ける。** 相対(`..\`)、絶対、`~/` の3通りの新規作成と、外の既存ファイルの書き換えの4件がすべて成功した。Windows では `--sandbox` が強制されないため。

### OS のサンドボックス(Linux)は使えなかった

- Grok 同梱の `18-sandbox.md` によると、`strict` と `minimal` のプロファイルは読み取りを作業フォルダとシステムのパスに限る(Linux は Landlock、macOS は Seatbelt)。
- WSL2 では、どちらのプロファイルでも Grok が応答を返さず時間切れになった。Grok のログは `dns error: failed to lookup address information`。WSL の `/etc/resolv.conf` は `/mnt/wsl/resolv.conf` へのリンクで、プロファイルが読める範囲(`/usr` `/lib` `/etc` `/run` `/var` `/tmp` など)の外にある。従来の `read-only` プロファイルでは同じ手順が動く。
- 依頼文のファイルも、サンドボックスの適用後に読まれる。作業フォルダか `~/.grok` の下に無いと `Permission denied` で起動に失敗する。
- カスタムプロファイルで読み取り先を足す方法は、利用者の `~/.grok/sandbox.toml` か作業フォルダの `.grok/sandbox.toml` を書き換える必要があるので採らない。

### deny ルールの補集合は成立した

「許可するフォルダ以外のすべて」を deny ルールの列として渡す。ルールの形は次のとおり。

- ホームの下: `~/` で始まるルール。`~/` のルールは、ツールに渡されたパスが `~/` 表記でも絶対パス表記でも一致する(実測)。
- ホームの外(Windows): `<ドライブ>:/` で始まるルールと、他のドライブ(`[!Cc]:*`)、UNC(`//**`)。
- ホームの外(Linux): ルート直下の名前を実際の一覧から1つずつ書く(`/etc`、`/etc/**` など)。

Windows(作業フォルダ `C:\Users\<user>\Desktop\grok-audit-ws`、ルール 133 本、約 4KB):

| 操作 | 結果 |
|---|---|
| 相対パス、絶対パス、大文字小文字を変えた絶対パス、`~/` 表記で作業フォルダ内を読む | 読めた(5件) |
| 作業フォルダの一覧、フォルダ検索(grep) | 動いた(検索は 2 件を返した) |
| 外のファイルを絶対パス、`~/`、`..\`、大文字小文字を変えた絶対パスで読む | 拒否(4件) |
| 親フォルダ、`~`、`C:\Users\Public` の一覧 | 拒否 |
| `C:\Windows\win.ini`、ドライブ名なしの `/Windows/win.ini`、UNC の `\\localhost\C$\Windows\win.ini` | 拒否 |

WSL(作業フォルダ `~/grok-audit-ws`、ルール 143 本、約 2.4KB):

| 操作 | 結果 |
|---|---|
| 相対パス、絶対パス、`~/` 表記で作業フォルダ内を読む、一覧、フォルダ検索 | 動いた(検索は 2 件) |
| 外のファイルを絶対パス、`~/`、`../` で読む | 拒否 |
| `/etc/hostname`、`/tmp/...`、`/mnt/c/Windows/win.ini` を読む | 拒否 |
| `/`、`/home`、`/home/<user>` の一覧 | 拒否 |

その他:

- 空白と日本語を含む作業フォルダ名(`grok audit 日本語`)でも、内側は読めて検索も動き、外と、名前が1文字短い隣のフォルダは拒否された(Windows)。
- 同じ形のルールを `Edit(...)` として渡すと、Windows の実装モードで、内側の新規作成と書き換えは通り、外への4件はすべて拒否された。

### フォルダ検索(grep)との干渉

Grok のフォルダ検索は、`/` で始まるルールを作業フォルダからの相対パターンとしても読む(同梱の `22-permissions-and-safety.md` に記載があり、実測でも確認)。

- `Read(/sub/**)` を渡すと、作業フォルダの `sub/` が検索から漏れた(`read_file` では読める)。
- そのため、Linux で最初の階層にワイルドカードを書くと(`/[!h]*` など)、作業フォルダの直下がほぼすべて検索から漏れる。最初の階層は実在する名前を1つずつ書くことにした。
- それでも、作業フォルダの直下にルート直下と同じ名前(`etc`、`lib`、`tmp` など)のフォルダがあると、そのフォルダが検索から漏れる(`/etc/**` を渡した状態で、作業フォルダの `etc/c.txt` が検索結果に出ないことを確認)。この場合は、その名前のルールを外して警告を出す。
- `~/` で始まるルールと、Windows の `<ドライブ>:/` で始まるルールは、検索を壊さなかった。

## 決めたこと

- 質問モードと実装モードの両方で、既定で閉じる。許可するのは、作業フォルダと、添付を置いた一時フォルダ。
- 実装モードでは、同じ範囲を編集にも適用する。
- 外す指定(`-AllowOutsidePaths` / `--allow-outside-paths`)を用意する。
- ルールを作れないとき(パスに `[ ] ! ^ \ * ? ( ) , { }` を含む、Windows でコマンドラインの長さを超える)は、起動せずエラーで止める。黙って開けない。

## 実装後の確認

実 Grok(1.0.104)での確認(2026-12-06):

| 確認 | 結果 |
|---|---|
| `scripts/tests/real-grok-paths.ps1`(Windows、ルール 89 本) | `REAL_GROK_PATHS_OK` |
| `scripts/tests/real-grok-paths.sh`(WSL Ubuntu、ルール 132 本) | `REAL_GROK_PATHS_OK` |
| wrapper の通常の質問(Windows、作業フォルダ指定なし、ルール 175 本) | 応答あり、作業フォルダの一覧も成功 |
| `grok-implement.ps1`(Windows、使い捨てのリポジトリ、ルール 141 本) | 新規作成と追記が通り、検収 `[GROK_VERIFY_OK]`、終了コード 0 |

未確認: WSL での実装委任、添付を付けた呼び出し(添付の一時フォルダを許可する経路は、偽 grok のテストでだけ確認した)。

自動テスト(2026-12-09、偽 grok。wrapper の2本は下のレビュー対応の後、ほかはその前の結果):

| テスト | 結果 |
|---|---|
| `test-wrapper.ps1` | OK 57 |
| `test-implement.ps1` | OK 35 |
| `test-artifact.ps1` / `test-verify.ps1` / `test-skill-bundles.ps1` | OK 4 / OK 15(symlink の1件は権限が無く SKIP)/ OK |
| `test-wrapper.sh`(WSL) | 61 件中 1 件失敗(`media formats, manifest and cleanup`) |
| `test-implement.sh`(WSL) | 50 件中 1 件失敗(`lock file content during a run`) |
| `test-verify.sh` / `test-artifact.sh`(WSL) | OK 21 / OK 7 |

WSL で失敗した2件は、main のコードを取り出して同じ環境で流しても同じ2件だけが失敗する(49 件中 1 件ずつ)。今回の変更によるものではない。

## Codex レビュー(1回目、2026-12-09)

Major 2、Minor 3。

| 指摘 | 対応 |
|---|---|
| Major: 作業フォルダが `/tmp/project` で、その直下に `tmp/` があると、`tmp/` の中がフォルダ検索から漏れる | 直さない。閉じる側を優先し、警告を出す既存の動作のままにする。限界に追記した |
| Major: ホームが作業フォルダの下にあると(`/srv/ci` と `/srv/ci/.home` など)、`~` と `~/**` を渡して、許可範囲内のホーム全体を拒否する | 修正。ホームが許可 root の下にあるときは `~` のルールを作らない(両版)。テストを追加 |
| Minor: `real-grok-policy.ps1` の一時フォルダ名が長く、閉じ込めのルールで cmd.exe の 8000 文字を超えて起動前に止まる | 修正。名前を `gq` と数字 6 桁に短くした |
| Minor: `real-grok-paths.*` が grep の対象パスやツールの種類まで照合しない | そのまま(手動の確認で、結果は人が読む) |
| Minor: 名前をルールにできないルート直下のエントリを外して起動を続けることが SECURITY.md に無い | SECURITY.md(日英)に追記 |

## Codex レビュー(2回目、2026-12-09、PR 全体)

1回目の修正(ホームが許可 root の下にある場合)は妥当で、新しい漏れは見つからないとの判定。Major 1、Minor 3。

| 指摘 | 対応 |
|---|---|
| Major: Windows の実装モードで、通常の長さのフォルダ名(`workspace\customer-relationship-management\authentication-service`)でも、Read と Edit のルールだけで 40,971 文字になり、32,000 文字の上限で起動できない | 修正。ある階層で許可する名前が1つだけで、大文字小文字を区別しないとき、判定する位置より前の文字を `[Xx]`(4文字)ではなく `?`(1文字)で書く(両版。bash 版は macOS のときだけ該当)。ASCII 以外の文字は、`?` がバイト単位で照合される場合に備えてそのまま書く |
| Minor: `real-grok-policy.ps1` が、名前を短くしても 8,346 文字で止まる | 上の修正で解消。実行して `REAL_GROK_POLICY_OK` を確認した |
| Minor: bash 版は、末尾に改行を含むフォルダ名を `pwd -P` の取り込みで落とし、別のフォルダで起動する | そのまま(閉じ込め以前からの挙動で、実在し得る入力として珍しい) |
| Minor: bash 版は `--workdir` に渡したリンクの書き方を許可 root に入れない | README に明記した(Grok の作業フォルダ自体が実パスになる) |

修正後の実 Grok での確認(Windows、1.0.104):

- 作業フォルダ `~\Desktop\grok-audit-long\customer-relationship-management\authentication-service`、実装モード、ルール 359 本で起動できた。内側の読み取り2件(相対パス、すべて大文字の絶対パス)は成功。1文字違いの隣(`authentication-servicx`)は `~/*/*/*/?????????????????????[!/Ee]*/**` で、前方一致する短い名前の隣(`authentication`)は `~/*/*/*/??????????????/**` で拒否された。親フォルダの一覧も拒否。
- `real-grok-paths.ps1` は `REAL_GROK_PATHS_OK`、`real-grok-policy.ps1` は `REAL_GROK_POLICY_OK`。
- 自動テスト: `test-wrapper.ps1` OK 58、`test-wrapper.sh` 62 件中 1 件失敗(既知の1件)。

## Codex レビュー(3回目、2026-12-09、2回目の修正分だけ)

Critical と Major は無し。`?` への書き換えで、許可する名前の誤拒否も新しい漏れも見つからないとの判定(短い名前、長い名前、途中で分かれる名前、日本語と絵文字と空白を含む名前、許可する名前が複数の階層を確認)。

Minor 1件: PowerShell 版の追加テストは、短い名前(`clients\auth-svc`)の質問モードで `?` の生成と内外の判定を見るもので、長い名前の実装モードの起動は見ていない。テスト経路(`grok.cmd`)が 8,000 文字に制限されるためで、長い名前の実装モードは上の実 Grok の確認に頼る。テスト名を内容に合わせて直した。

## 限界

- deny ルールは Grok のツール呼び出しに対する判定であり、OS の強制ではない。シェルを許可したコマンドが中で何を読むかは閉じない。
- Linux で、起動後にルート直下に作られた名前は対象外。作業フォルダの直下と同名のルート直下の名前は、検索を壊さないために外す(警告を出す)。
- Linux で、作業フォルダが `/tmp/...` のようにルート直下の名前の下にあり、作業フォルダの直下にも同じ名前(`tmp/`)のフォルダがあると、そのフォルダの中がフォルダ検索から漏れる(`read_file` では読める)。`/tmp` の下を開けるより検索の欠けを選び、警告を出す。
- macOS は実機が無く未確認。
- 挙動は Grok の実装に依存する。Grok の更新後は手動の実機確認(`scripts/tests/real-grok-paths.*`)で再確認する。
