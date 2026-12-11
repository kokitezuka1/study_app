# ノート試作（段1）

プリントノートのノート機能だけを Swift + UIKit で作り直した試作。今のアプリ（`study_app/`）には触らない。
仕様は `SPEC.md`（この README は作り方と、ファイルの役割だけ）。

## 作り方

```sh
cd native_notes
/opt/homebrew/bin/xcodegen generate          # PrintNoteNotes.xcodeproj を作る（生成物なので git に入れない）
xcodebuild test -scheme PrintNoteNotes \
  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' \
  -derivedDataPath ./DerivedData CODE_SIGNING_ALLOWED=NO
```

UI テストのスクリーンショットを残すときは、`TEST_RUNNER_SCREENSHOT_OUT_DIR=$PWD/screenshots` を付ける。

## ファイルの役割

- `project.yml` … XcodeGen の設定（アプリ・単体テスト・UI テストの3つ）。
- `NotesApp/PrintNoteNotesApp.swift` … アプリの入口（SwiftUI の外枠）と、UIKit の一覧を載せる部分。
- `NotesApp/Model/InkModel.swift` … `Stroke` / `StudyPage` / `StudyDocument`。Dart 版（`models.dart`）と同じキー名・同じ形の JSON。
- `NotesApp/Model/NoteJSON.swift` … JSON の読み書き（日付は Dart の `toIso8601String` と合う形）。
- `NotesApp/Model/DocumentStore.swift` … `Documents/notes/<id>.json` の保存。変更から0.5秒後にまとめて書き、JSON を作って書くのは裏のキュー。
- `NotesApp/Model/UndoHistory.swift` … 元に戻す／やり直し（ページごとの線の前後を記録）。
- `NotesApp/Model/StrokeGeometry.swift` … 消しゴムの当たり判定、線を囲む範囲。
- `NotesApp/Canvas/StrokeTileLayer.swift` … 書き終わった線を描くタイル（`CATiledLayer`）。見えているタイルだけを描く。
- `NotesApp/Canvas/PageCanvasView.swift` … 1ページの描く面。Apple Pencil の入力（coalesced / predicted touches）、消しゴム。
- `NotesApp/Editor/NoteEditorViewController.swift` … 編集画面（ツールバー、ページの縦並び、拡大縮小、Pencil のダブルタップ・スクイーズ）。
- `NotesApp/List/NotesListViewController.swift` … ノートの一覧（新規・開く・名前の変更・削除）。
- `Tests/` … 単体テスト（JSON の形、当たり判定、元に戻す、保存の0.5秒）。
- `UITests/NoteDrawingUITests.swift` … 新規作成→線を3本→元に戻す、をシミュレーターで流す。
- `screenshots/` … UI テストの結果のスクリーンショット。

## テスト専用の切り替え（DEBUG ビルドだけ）

- 起動引数 `-UITestTempStore` … 保存先を空の一時フォルダにする。
- 起動引数 `-UITestFingerInk` … 指のドラッグをペンの線として扱い、スクロールを止める。シミュレーターは Apple Pencil を出せないため。

## 段1でまだ無いもの・既知の問題

- 筆圧による太さの変化、マーカー、図形、画像、テキストは作っていない（保存の形だけ合わせてある）。
- 書いている途中の線から書き終わった線へ切り替わる時に、一瞬ちらつく可能性がある（実機で要確認）。
- 指で右向きに長く横へ動かすと、編集画面から一覧へ戻ることがある。原因は未特定（戻るジェスチャーを止める対策は効かなかった）。線は右から左へ引いてテストしている。
- 今のアプリのノートを読み込むのは段2以降。今の形にないキー（`ink` など）は読んでも捨てる。
