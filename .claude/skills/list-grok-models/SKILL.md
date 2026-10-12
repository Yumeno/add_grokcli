---
name: list-grok-models
description: Grok CLIで利用できるモデルの確認方法と、grok-wrapperの現在のモデル設定を表示する。ユーザーがGrokのモデル一覧、利用可能モデル、現在のwrapper設定を尋ねた場合に使う。Grok自身のセッションでは起動しない。
disable-model-invocation: true
allowed-tools: Bash
---

# Grokモデル設定を確認する

`grok models` で利用可能モデルを確認する。この `SKILL.md` のディレクトリ直下の `scripts/` を絶対パスへ解決し、OSに合う同梱wrapperで保存設定も表示する。各コマンドは単独で実行する。

```powershell
grok models
powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>\grok-wrapper.ps1" -ShowModel
```

```bash
grok models
bash "<解決したscripts>/grok-wrapper.sh" --show-model
```

CLIが示すモデル選択方法、現在保存されたwrapper設定、未設定時はCLI既定へ委ねることを区別して報告する。一覧を推測で作らない。
