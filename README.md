# プリントノート(学習プリントアプリ)

学校で配られたプリントを撮影して取り込み、書き込み・付箋暗記ができる学習アプリ。

## 対応プラットフォーム

Flutter 単一コードベースで iOS / iPadOS / Android / macOS / Web に対応。

## 機能(実装済み: Phase 1–2)

- **プリント取り込み** — カメラ撮影(モバイル)、写真・ファイル選択(全プラットフォーム、複数選択可)
- **書き込み** — ペン・マーカー(4色)・消しゴム・太さ3段階・元に戻す。元画像とは別レイヤーのベクターデータとして保存
- **付箋暗記** — 付箋ツールでドラッグした範囲が隠れる。暗記モードで1枚ずつめくって○×を自己判定
- **間違いの再挑戦** — ×だった付箋だけで再ラウンド。次回は「前回×だった付箋だけ」で開始も可能
- **正誤ログ** — 付箋ごとの○×履歴を記録(将来のAI苦手分析の元データ)
- **ローカル保存** — Hive(モバイル/デスクトップ: ファイル、Web: IndexedDB)

## ロードマップ

- Phase 3: Firebase(Auth + Firestore + Storage)によるアカウント・マルチデバイス同期
- Phase 4: Claude API による苦手分析・テスト自動生成、NotebookLM向けエクスポート

## 開発

```bash
cd study_app
flutter pub get

# Web で起動
flutter run -d web-server --web-port 8642

# macOS で起動
flutter run -d macos

# テスト・解析
flutter test
flutter analyze
```

デバッグビルドでは取り込みシートに「サンプルプリントで試す」が表示され、
カメラなしでも動作確認できる。

## 構成

```
study_app/lib/
├── main.dart                    # エントリポイント
├── models/models.dart           # StudyDocument / StudyPage / Stroke / Sticker / ReviewRecord
├── data/
│   ├── repository.dart          # Hive保存層(Phase 3でFirestoreに差し替え予定)
│   └── import_service.dart      # カメラ/ファイル取り込み
├── state/
│   ├── library_provider.dart    # プリント一覧の状態
│   └── document_controller.dart # 編集状態(ツール・undo・保存)
├── screens/
│   ├── library_screen.dart      # 一覧(グリッド)
│   ├── document_screen.dart     # 編集(ツールバー・ページ送り)
│   └── quiz_screen.dart         # 暗記モード(めくり・○×・再挑戦)
└── widgets/
    ├── editor_canvas.dart       # 描画キャンバス(ズーム・付箋作成)
    ├── page_painter.dart        # 画像+ストローク描画
    └── import_sheet.dart        # 取り込み元選択シート
```

座標系: ストロークと付箋は元画像のピクセル座標で保存されるため、
どのデバイス・画面サイズでも同じ位置に表示される(将来の同期にも安全)。
