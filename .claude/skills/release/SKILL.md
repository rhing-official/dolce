---
name: release
description: dolce の新しいバージョンを GitHub Releases に出す。バージョンを上げてコミット・タグ付け・push し、CI のビルドとリリースの完了まで見届ける。「リリースして」「新バージョンを出して」「/release」等の指示で起動する。
---

# GitHub Releases へのリリース

`pubspec.yaml` のバージョンを上げ、`v*` のタグを push する。すると `.github/workflows/build.yml` が Windows・Linux・macOS・Android をビルドし、`release` ジョブが次の5つを GitHub Release に載せる。

- `dolce-windows.zip`
- `dolce.msix`
- `dolce-linux-x86_64.AppImage`
- `dolce-android.apk`
- `dolce-macos.zip`

**CI は、タグを付けてコミットした内容だけをビルドする。未コミットの変更は、リリースに入らない。**

## 手順

### 1. 現状の確認（読むだけ）

- `git branch --show-current` が `main` であること。違えば、ユーザーに確認する。
- `grep '^version' pubspec.yaml` で今のバージョンを見る。
- `gh release list --repo rhing-official/dolce --limit 3` で、直前のリリースを見る。
- `git log --oneline <直前のタグ>..HEAD` で、前回からの変更を取る。`日記:` で始まるコミットは、一覧から外す。
- `git status --short` で、未コミットの変更を見る。

### 2. 未コミットの変更の扱い

`lib/`、`android/`、`ios/`、`windows/`、`linux/`、`pubspec.yaml` など、ビルドに効く変更が未コミットなら、そのままではリリースに入らないと伝える。

`AskUserQuestion` で、次のどれにするかを質問する。

- 全てコミットしてから進める。
- 一部だけコミットする。
- リリースを中止する。

ユーザーの許可なしに、他の変更を巻き込んでコミットしない。

### 3. リリース前の検査

- `flutter analyze`: エラーが0件であること。`info` と `warning` は無視してよい。時間が掛かるので、バックグラウンドで走らせて待つ。120秒の上限で止まることがある。
- `flutter test`: 既知の失敗は `test/widget_test.dart`（アプリが起動してタブバーが表示される）だけ。それ以外が落ちたら、リリースを止めて報告する。

### 4. バージョンの決定

前回のタグからのコミットを見せ、パッチ、マイナー、メジャーのどれにするかを、`AskUserQuestion` で毎回質問する。

- 推奨を先頭に置く。新機能が有ればマイナー、修正だけならパッチを推奨する。
- 質問には、決定後のバージョン番号と、含まれるコミットの要点を載せる。この回答を、タグの push の確認として扱う。
- `git tag -l vX.Y.Z` で、同じタグが既に有れば、止めて報告する。

### 5. バージョンの更新とコミット

- `pubspec.yaml` の `version: X.Y.Z+1` と、`msix_config` の `msix_version: X.Y.Z.0` を、両方書き換える。ビルド番号は、これまで通り `+1`。
- コミットの対象は `pubspec.yaml` だけ。
  ```bash
  git add pubspec.yaml
  git commit -m "バージョンをX.Y.Zに更新(MSIXはX.Y.Z.0)"
  ```
  コミットメッセージの末尾には、システムのリマインダーが指定する `Co-Authored-By` の行を付ける。

### 6. push とタグ

```bash
git push
git tag vX.Y.Z
git push origin vX.Y.Z
```

- タグの push が、CI のビルドを起動する。
- `git push` が `[rejected]` で失敗したら、`git pull --rebase` してから再度 push する。それでも失敗したら、ユーザーに報告する。

### 7. ビルドの見届け

- `gh run list --workflow build.yml --limit 1` で実行 ID を取る。
- `gh run watch <ID> --exit-status` で完了を待つ。長いので、バックグラウンドで実行する。
- 失敗したジョブが有れば、`gh run view <ID> --log-failed` の要点を報告する。過去に直した既知の失敗は、次の通り。
  - Android: 署名のシークレット（`ANDROID_KEYSTORE_BASE64` など）が読めない。
  - Windows: MSIX の証明書のインストール確認プロンプト、pdfium の CMake の版（`CMAKE_POLICY_VERSION_MINIMUM`）。
  - Flutter の版: stable が更新されて Gradle の要件が変わった。`3.44.6` に固定してある。
- タグの付け直しは、ユーザーの許可を得てから行う。

### 8. リリースノート

過去のリリースは、本文が空のままだった。今回から、前回のタグからのコミットを元に、ユーザー向けの変更を、短い日本語の箇条書きにして付ける。

- 内部の整理、日記、CI だけのコミットは含めない。
- 不要な括弧は使わない。

```bash
gh release edit vX.Y.Z --repo rhing-official/dolce --notes "本文"
```

### 9. 報告

次を、短くまとめて伝える。

- リリースの URL。
- 載った成果物。`gh release view vX.Y.Z --repo rhing-official/dolce --json assets --jq '.assets[].name'` で、上の5つが揃っていることを確かめる。
- リリースノートの要点。

## 注意

- 配布は GitHub Releases のみ。Microsoft Store と Flathub は保留中なので、提出の作業はしない。
- `msix_config` の `store: true` は触らない。ローカルで MSIX を入れる確認は、`msix-debug` スキルの役目。
- git の push と pull は、`https://github.com/rhing-official/dolce` で行う。
- 署名の鍵、キーストア、パスワードを、出力やコミットに含めない。
- タグの削除や付け直しは、取り返しが付かない公開の操作なので、必ずユーザーの許可を得る。
