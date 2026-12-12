# テストと開発時の手順

README の「テスト」の詳細。

## 自動テスト

```powershell
Get-ChildItem scripts\tests\test-*.ps1 | ForEach-Object {
    powershell -ExecutionPolicy Bypass -NoProfile -File $_.FullName
}
```

bash 版（Git Bash を含む）にも同じ構成の自動テストがある。偽の `grok` は `scripts/tests/fake-grok.sh` で、`GROK_BIN` で差し替える。各テストは最後に `OK <件数>` を出し、失敗があれば非 0 で終了する。

```bash
for t in scripts/tests/test-wrapper.sh scripts/tests/test-implement.sh scripts/tests/test-verify.sh scripts/tests/test-artifact.sh; do bash "$t"; done
```

### 絞って流す

`test-wrapper` と `test-implement` は、ケース名の一部で絞って流せる(大文字小文字は区別しない)。PowerShell 版は `-Filter <文字列>`、bash 版は `--filter <文字列>`。絞ったときの最後の行は `OK 3 (filter: "model", 3 of 67 cases)` の形になり、1件も一致しなければ終了コード 1 になる。

環境変数 `GROK_TEST_TIMING=1` を付けると、各ケースの秒数と、遅い順の上位10件、合計を出す。小さな修正の確認は絞って流し、merge の前に全体を流す。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\tests\test-implement.ps1 -Filter hooksPath
```

```bash
GROK_TEST_TIMING=1 bash scripts/tests/test-wrapper.sh --filter "allow list"
```

### 所要時間

全体の所要時間の目安(2026-12-10、この端末で各1回): PowerShell 版は `test-implement.ps1` が約6分、`test-wrapper.ps1` が約3分20秒。WSL の bash 版は `test-implement.sh` が約70秒、`test-wrapper.sh` が約25秒。

PowerShell 版が遅いのは、1回の実行で `powershell` のプロセスを5回ほど起動するためである。

## 実 Grok を使う手動の確認

### real-grok-policy

`scripts/tests/real-grok-policy.ps1` / `.sh` は、閉じた許可リストの deny が実 Grok で効くかを確かめる手動の確認で、実 Grok を起動して利用枠を使う。名前を `test-*` にしていないので、上のループ(PowerShell 版の `test-*.ps1`)には入らない。

wrapper が組み立てた引数でそのまま実 Grok を呼び、許可1件(`git status --short`)に対して9件の依頼(許可と同じ1件、引数の追加、`whoami`、`mkdir`、引用符・環境変数代入・`timeout` の前置・`&&`・`;` による言い換え)を出し、1件目だけが実行され、残りは wrapper が渡した補集合のルールで拒否されることを見る。

拒否と認めるのは、次の条件をすべて満たすものだけである。

- シェルツールの呼び出しが `failed` である。
- `rawOutput` のキーがあって値が null である(キーが無い結果は終了コード 1)。
- `content[].content.text` が `` Tool `<name>` was not executed: Denied by permission policy: `` で始まる。
- 同じ本文の `deny rule on bash matching "<ルール本体>"` が、今回の `--deny Bash(<ルール本体>)` のどれかと一致する。

次のものは終了コード 1 である。

- 別のルール本体による拒否
- 実行後の失敗
- 結果の無い呼び出し
- 実行を示す結果が一度でも届いた呼び出し
- `toolCallId` の無いツールイベント

依頼に無いシェル呼び出しにも同じ判定をかける。

照合するのはルール本体の文字列なので、ユーザー設定に同じ本体の deny があっても区別はできない。Grok の終了コードが 0 でなければ 1、`REAL_GROK_POLICY_OK` なら 0、試されなかったコマンドがあれば 2。

### real-grok-paths

`scripts/tests/real-grok-paths.ps1` / `.sh` も同じ手動の確認で、パスの閉じ込めが実 Grok で効くかを確かめる(実 Grok を起動し、利用枠を使う。`test-*` ではないので上のループ(PowerShell 版の `test-*.ps1`)には入らない)。

ホームの下に使い捨ての作業フォルダ(`a.txt`、`sub/b.txt`)とその隣の外側のフォルダを作り、wrapper が組み立てた引数でそのまま実 Grok を呼ぶ。

作業フォルダの中の3件(相対パスの読み取り、`.` のフォルダ検索、絶対パスでの入れ子の読み取り)が実行され、外側の5件(絶対パス、`~/`、`../`、親フォルダの `list_dir`、システムファイル)が、wrapper が渡した閉じ込めのルールで拒否されることを見る。

判定の形は `real-grok-policy.*` と同じで、終了コードは `REAL_GROK_PATHS_OK` なら 0、食い違いなら 1、試されなかった依頼があれば 2 である。2026-12-06 に Grok 1.0.104 の Windows(ルール 89 本)と WSL Ubuntu(ルール 132 本)で実行し、どちらも `REAL_GROK_PATHS_OK` だった。

## bash 版

bash 版の wrapper、実装委任、検収は PowerShell 版と同じ契約で動く。media 添付（`--attachment`、`--attachment-list`）、セッション lock（`<session>.lock`）、セッションファイルの厳格検証、検収の `--allow` を含む。

実 Grok（1.0.104、WSL Ubuntu）を通した E2E を 2026-12-06 に走らせた。

ask の読み取り、`.env` の deny、`--allow-command`（鍵なしの拒否と鍵ありの実行）、`--allow-web`、dangerous、`grok-implement.sh`（検収 `[GROK_VERIFY_OK]`）で、PowerShell 版と同じ結果を確認した。質問モードの画像添付は 2026-12-09 に WSL で確認した([media.md](media.md))。

実装委任での添付とセッション継続は、bash 版の実 Grok では未確認である。

## 同期ツール

開発時はリポジトリ直下の `scripts/` を正本として編集し、配布用コピーは同期ツールで更新する。`SKILL.md` は同期の対象外で、`.agents` と `.claude` の両方を手で揃える。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File tools\sync-skill-scripts.ps1
powershell -ExecutionPolicy Bypass -NoProfile -File tools\sync-skill-scripts.ps1 -Check
```
```bash
bash tools/sync-skill-scripts.sh
bash tools/sync-skill-scripts.sh --check
```

## 実 Grok での確認の記録

実 Grok（v1.0.50）での E2E は、2026-10-13 に次を確認しました。

- ask モードの応答（`read_file, list_dir, grep` のみがツール一覧に出て、`search_tool` / `use_tool` は出ない）。
- コードのみの implement（`search_replace` で新規ファイルを作成でき、検収は `[GROK_VERIFY_OK]`）。
- `Read` の deny の発火（`.env` の `read_file` が `Denied by permission policy` で拒否される）。
- ディレクトリ単位の deny（`Read(**/.git)`）が `list_dir` に効くこと（`**/.git/**` だけでは `list_dir .git` が通る）。
- `grep` が `Read(**/*.pem)` を尊重すること。
- ask と implement の回では、`prompt_context.json` の `agents_md_files` が空で、`Claude.md` は送られなくなった。
- 画像生成つきの implement は 07:35 の1件です。
- ask の画像添付は 2026-12-09 に Windows と WSL で確認しました([media.md](media.md))。
- media 付きの継続は未確認です。
- 2026-12-06 には Grok 1.0.104 で、ask の読み取り、拒否の形、`-AllowCommand`、`-AllowWeb`、dangerous、実装委任と、`.git` と `.claude` への書き込み拒否を再確認しました（詳細は `docs/work-log/2026-12-06-real-grok-recheck.md`）。

自動テストは Grok を起動せず、偽の `grok` で wrapper の引数と出力契約を確認します。
