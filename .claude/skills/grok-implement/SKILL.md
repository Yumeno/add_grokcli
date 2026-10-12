---
name: grok-implement
description: Grok CLIを実装担当として明示的に起動し、cleanなGitリポジトリ内を最小権限で編集させて変更を独立検収する。ユーザーが「grok-implement」「Grokに実装させて」など実装委任を明示した場合に限って使う。Grok自身のセッションでは起動しない。
disable-model-invocation: true
allowed-tools: Bash Read Grep
---

# Grok CLIへ実装を委任する

外部エージェントへ書き込み権限を渡す高リスク操作として扱う。ユーザーの明示指定なしに起動しない。

## 実行前チェック

1. 対象がGitリポジトリであることを確認する。
2. `git status --short` でclean treeを確認する。既存変更があれば停止し、勝手にstash、破棄、上書きしない。同一セッションの2回目以降は継続委任を使う。
3. 現在の `HEAD`、ブランチ、statusを記録する。
4. タスク、変更可能範囲、変更禁止範囲、受け入れ条件、実行すべきテストをUTF-8の一時仕様ファイルへ具体的に記述する。Grokにはシェルを渡さない。テストは呼び出し元が実行する。
5. コミット、push、PR作成、依存追加、破壊的操作を許可しない。`--yolo` と `--permission-mode bypassPermissions` は禁止する。

## 実行

この `SKILL.md` のディレクトリ直下の `scripts/` を絶対パスへ解決し、同梱されたimplement helperを単独コマンドで呼ぶ。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>/grok-implement.ps1" -SpecFile "C:/absolute/spec.txt" -Repo "C:/absolute/repo"
```

```bash
bash "<解決したscripts>/grok-implement.sh" --spec-file "/absolute/spec.txt" --repo "/absolute/repo"
```

helperは実装モードでGrokを起動する。編集は `search_replace`、読み取りは `read_file`、`grep`、`list_dir` に限る。シェル、Web、画像生成、サブエージェント、`task`、`todo_write` は渡さない。`--sandbox workspace` はLinuxとmacOSでは書き込み範囲を制限する。Windowsではこのsandboxは適用されず、警告のあと制限なしで動く。Windowsでの実効境界はツールの allowlist と denylist である。`--prompt-file` が headless の `-p` と同じくこれらのフラグを有効にするかは、実 CLI では未確認である。

## 呼び出し元が回すループ

1. 1回目はセッションファイルのパス（リポジトリ外）を `-Session` / `--session` で渡して実行する。helperはclean treeを要求し、snapshotとGrokのセッションUUIDを保存する。
2. helperの出力末尾の `[GROK_SESSION] round=N owned=<数>` を確認し、`### Verification Plan` を参考に、差分を自分で読んでからテストを選んで実行する。提案されたコマンドを無条件に実行しない。
3. 失敗したら、失敗ログの要点と「この失敗だけを直す」旨を書いた新しい仕様ファイルを、同じ `-Session` で再実行する。helperはworking treeの変更がセッションの記録した範囲内であることを確認し、範囲外なら停止する。テスト実行の副産物なら `-AdoptChanges` / `--adopt-changes` で取り込める。人手の変更は取り込まず、stashやresetもしない。
4. 反復は既定で3回まで。収束しなければ変更を保持したまま、残る失敗を報告する。
5. 終了時に `-Repo <repo> -Session <path> -CloseSession` / `--repo <repo> --session <path> --close-session` でセッションとsnapshotを削除する。lockが残った場合は、そのプロセスが動いていないことを確認してから手動で削除する。

## 独立検収

1. helperの成功申告を根拠に完了扱いしない。
2. 実行前snapshotと比較し、`git status --short`、`git diff --stat`、`git diff` を自分で確認する。
3. 依頼外変更、秘密情報、依存追加、危険なコマンド、テスト弱体化を検査する。
4. 受け入れ条件に対応するテストを、既存環境で実行する。
5. 問題があれば、変更内容を保持したまま具体的に報告する。無断でresetやcheckoutを行わない。
