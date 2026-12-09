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

保存の結果(または現在の設定値)と設定先のパスを、wrapper の出力どおりに報告する。優先順位は wrapper の出力には出ないので、あわせて伝える: 引数(`-Model` / `--model`)、`GROK_WRAPPER_MODEL`、bundle共有の `grok-wrapper.conf`(`GROK_WRAPPER_CONFIG` で場所を変えられる)、Grok CLIの既定の順である。
