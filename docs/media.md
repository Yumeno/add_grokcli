# 複数 media と画像・動画の生成

README の `ask-grok-with-context` と `grok-implement` の節の詳細。

## 複数 media の添付

画像、音声、動画、PDF を順序つきで渡せる。形式はファイルの先頭のバイト列で判定し、拡張子やファイル名は使わない。受け付けるのは次の6形式の通常ファイルだけで、任意のバイナリには対応しない。

認識できない形式、ディレクトリ、シンボリックリンクや reparse point は拒否する(終了コード 1)。暗黙の変換はしない。

| 状態 | MIME |
| --- | --- |
| `probe-verified` | `image/png`, `image/jpeg` |
| `experimental` | `application/pdf`, `audio/wav`, `audio/mpeg`(ID3 タグで始まる MP3 だけ), `video/mp4` |

`experimental` は、偽の `grok` を使う自動テストで複製と一覧を確かめただけの形式で、Grok が中身を読めるかは確かめていない。実 Grok 1.0.104 で確かめたのは、質問モードでの画像1枚の添付である(2026-12-09、Windows と WSL Ubuntu。どちらも画像の色を正しく答えた)。

複数の添付、実装委任での添付、添付つきの継続は、1.0.104 では確かめていない。

### 添付の扱い

- 元のファイルを作業フォルダに置かせず、wrapper が自分の一時フォルダへ `media-001.png` のような名前で複製して渡す。
- 順序、元のファイル名、MIME、バイト数を `manifest.json` に書き、プロンプトにも同じ一覧を入れる。
- 一時フォルダは終了時に削除する。
- 添付の一時フォルダは、パスの閉じ込めで許可するフォルダに入る([security-model.md](security-model.md) の「作業フォルダの外」)。
- 一律のサイズ上限は設けていない。
- wrapper は件数と総バイト数を stderr の `MEDIA: count=<件数> bytes=<合計> manifest=<パス>` に出すが、確認を待たずにそのまま Grok を起動する。
- 添付は Grok のサービスへ送信されるので、送る量と中身は wrapper を呼ぶ前に確かめる。

### 渡し方

PowerShell 版は `-Attachment <パス>`(1件)か、絶対パスを1行1件で書いた UTF-8 のリストを `-AttachmentList` で渡す。

```powershell
powershell -ExecutionPolicy Bypass -NoProfile -File scripts\grok-wrapper.ps1 `
    -Prompt "順番に比較して" -AttachmentList "C:\path\attachments.txt"
```

bash 版は `--attachment` を繰り返すか、同じ形式のリストを `--attachment-list` で渡す。

```bash
bash scripts/grok-wrapper.sh --prompt "順番に比較して" \
  --attachment "/path/first.png" \
  --attachment "/path/second.jpg"
```

`grok-implement` も同じ指定を受け付け、wrapper へ渡す。Grok に画像や動画を生成させるのは別の機能で、このファイルの「画像と動画の生成と編集(Imagine)」と `docs/references/imagine.md` にある。

## 画像と動画の生成と編集(Imagine)

コードだけの実装では画像生成と動画生成も渡さない。仕様に操作行があるときだけ、実装モードは Imagine の4ツールを追加する。呼び出し元は、仕様を書く前にスキル同梱の `references/imagine.md` を読む。

正本は `docs/references/imagine.md`。生成ファイルはセッションディレクトリに残るので、helper のあとで `grok-artifact` がリポジトリへ取り込む。Imagine の解禁は、仕様の行頭の `操作: 画像生成`（`画像編集`、`動画生成`、`動画編集` も可）の形式の行だけで判定する。

本文の語句では解禁しない。`-AllowMedia` / `--allow-media` は Imagine ツールを付けるだけの強制スイッチである。委任先は操作行が無い依頼では生成しない（safety 第12項）ので、通常は使わず、操作行を書く。

テストや helper 側の判定を迂回したいときの手段として残す。
