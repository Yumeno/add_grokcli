---
name: set-grok-model
description: grok-wrapperの既定モデルを保存または確認する。ユーザーがGrokの既定モデルを明示的に設定、変更、確認する場合に使う。Grok自身のセッションでは起動しない。
disable-model-invocation: true
allowed-tools: Bash
---

# Grokの既定モデルを設定する

モデル名はユーザー指定をそのまま使い、存在を推測しない。引数なしなら設定を表示する。この `SKILL.md` のディレクトリ直下の `scripts/` を絶対パスへ解決する。`~/.grok/config.toml` は変更しない。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>\grok-wrapper.ps1" -ShowModel
powershell -ExecutionPolicy Bypass -NoProfile -File "<解決したscripts>\grok-wrapper.ps1" -SetModel "model-name"
```

```bash
bash "<解決したscripts>/grok-wrapper.sh" --show-model
bash "<解決したscripts>/grok-wrapper.sh" --set-model "model-name"
```

設定先と優先順位をwrapperの出力どおりに報告する。優先順位は引数、`GROK_WRAPPER_MODEL`、bundle共有の `grok-wrapper.conf`、Grok CLIの既定である。
