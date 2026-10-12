# セキュリティポリシー / Security Policy

## 脆弱性の報告 / Reporting a Vulnerability

脆弱性を発見した場合は、公開 issue に書かず、GitHub の [Private Vulnerability Reporting](https://github.com/Yumeno/add_grokcli/security/advisories/new) から報告してください。再現手順、影響範囲、秘密情報（トークン、ローカルパス等）を公開の場に書かないでください。

If you find a vulnerability, please report it via [Private Vulnerability Reporting](https://github.com/Yumeno/add_grokcli/security/advisories/new) instead of opening a public issue. Do not include reproduction steps, secrets, or local paths in public issues.

## 対応方針 / Response

個人管理のプロジェクトのため、対応時期は保証できませんが、報告は確認します。修正は main へ merge した時点で有効となり、利用者は installer の再実行で更新できます。

This is a personally maintained project; response time is not guaranteed, but reports will be reviewed. Fixes take effect when merged to main. Users can update by re-running the installers.

## サポート範囲 / Supported Versions

最新の main ブランチのみをサポートします。動作確認済みの自動テストは PowerShell 版です。

Only the latest main branch is supported. The automated tests cover the PowerShell implementation.
