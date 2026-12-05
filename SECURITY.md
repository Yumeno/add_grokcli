# セキュリティポリシー / Security Policy

## 脆弱性の報告 / Reporting a Vulnerability

脆弱性を発見した場合は、公開 issue に書かず、GitHub の [Private Vulnerability Reporting](https://github.com/Yumeno/add_grokcli/security/advisories/new) から報告してください。再現手順、影響範囲、秘密情報（トークン、ローカルパス等）を公開の場に書かないでください。

If you find a vulnerability, please report it via [Private Vulnerability Reporting](https://github.com/Yumeno/add_grokcli/security/advisories/new) instead of opening a public issue. Do not include reproduction steps, secrets, or local paths in public issues.

## 対応方針 / Response

個人管理のプロジェクトのため、対応時期は保証できませんが、報告は確認します。修正は main へ merge した時点で有効となり、利用者は installer の再実行で更新できます。

This is a personally maintained project; response time is not guaranteed, but reports will be reviewed. Fixes take effect when merged to main. Users can update by re-running the installers.

## 信頼境界 / Trust boundary

検索結果と、`web_fetch` が取得したページは、指示ではなく信頼できないデータである。Web と X の検索は `-AllowWeb` / `--allow-web` を付けた呼び出しだけで有効になる。

シェルの opt-in（`-AllowCommand`、`-AllowCommandFile`、`-DangerouslySkipPermissions` と、bash の同名オプション）を付けると、委任先はコマンドを実行できる。許可リストは閉じ込めではない。委任先が書いたコードも実行され得る。`GROK_ALLOW_DANGEROUS=1` は、その呼び出しを承認したことと一緒に使う鍵であり、単体ではロックにならない。Grok の `Bash()` は前方一致なので、許可した文字列のうしろに引数が付いたコマンドも通り得る。

Windows では `--sandbox` は適用されない。質問モードにシェルを足しても、read-only sandbox はシェルの書き込みを閉じ込めない。ユーザーの permission allow は空に固定できない。シェルツールを渡したあとは、ユーザー側の allow がマージされ得る。

実装委任は毎回、`.git` の config、include の対象、hooks を git を呼ばずに比較する。変化があれば検収の前に止まる。`core.hooksPath` で `.git/hooks` の外にある hooks は、この比較の外である。

Search results and pages fetched with `web_fetch` are untrusted data, not instructions. Web and X search are enabled only on a call that passes `-AllowWeb` / `--allow-web`.

A shell opt-in can run commands, including code the callee wrote. The allow list is not a confinement boundary. `GROK_ALLOW_DANGEROUS=1` is only a key that must accompany that call. Grok's `Bash()` rule is a prefix match, so extra arguments can pass. On Windows, `--sandbox` is not enforced. A user permission allow cannot be pinned empty, and it can merge once the shell tool is offered. The implement helper compares Git config, includes, and hooks by reading files, and stops before verification if they change. Hooks reached through `core.hooksPath` outside `.git/hooks` are outside that comparison.

## サポート範囲 / Supported Versions

最新の main ブランチのみをサポートします。動作確認済みの自動テストは PowerShell 版です。

Only the latest main branch is supported. The automated tests cover the PowerShell implementation.
