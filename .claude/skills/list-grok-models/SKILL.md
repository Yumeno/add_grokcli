---
name: list-grok-models
description: Grok CLIで利用できるモデルの確認方法と、grok-wrapperの現在のモデル設定を表示する。ユーザーがGrokのモデル一覧、利用可能モデル、現在のwrapper設定を尋ねた場合に使う。Grok自身のセッションでは起動しない。
disable-model-invocation: true
allowed-tools: Bash
---

# Grokモデル設定を確認する

`grok models` で利用可能モデルを確認する。この `SKILL.md` のディレクトリ直下の `scripts/` を絶対パスへ解決し、OSに合う同梱wrapperで、wrapper が使うモデルも表示する(優先順位を適用したあとの実効値、その出どころ、設定ファイルの場所)。各コマンドは単独で実行する。

```powershell
grok models
powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>\grok-wrapper.ps1" -ShowModel
```

```bash
grok models
bash "<解決したscripts>/grok-wrapper.sh" --show-model
```

CLIが示すモデル選択方法、wrapper の現在の実効モデルとその出どころ(環境変数 `GROK_WRAPPER_MODEL` が設定されていると、設定ファイルに保存された値は出力から分からない)、未設定時はCLI既定へ委ねることを区別して報告する。一覧を推測で作らない。
