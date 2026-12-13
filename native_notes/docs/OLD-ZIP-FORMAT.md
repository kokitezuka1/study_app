# 元データの zip の形（今のアプリ → このアプリ）

今のアプリ（Flutter、`study_app/lib`）の「生データの書き出し」で作る zip と、このアプリの「元データ（zip）」の形。
読み込みは `NotesApp/Import/RawNoteArchiveImport.swift`（中身を作る）と `NotesApp/Import/NoteArchiveImportFlow.swift`（画面の流れ）。
zip そのものは `NotesApp/Import/ZipArchive.swift`。テストは `Tests/OldZipImportTests.swift`・`Tests/ZipArchiveTests.swift`。

## 1. 今のアプリの zip（RawExportService）

元: `lib/data/raw_export_service.dart`（書く）・`lib/data/raw_import_service.dart`（読む）・`lib/widgets/export_popover.dart`・
`lib/widgets/import_sheet.dart`・`lib/document_screen.dart`。ref-old-work の版も同じ。

- 作り方: Dart の `archive`（^4.0.9）の `ZipEncoder`。中身は **deflate**（method 8）。ZIP64 は使わない。
  ほかの道具で作り直した zip では stored（method 0）・データ記述子（flag bit 3）もありうるので、どれも読む。
- **1つの zip に1冊だけ**。フォルダ・単語帳・カードの束は入らない（ノートの `group`・`subject`・`vocabulary` の欄だけ）。

```
document.json                ノート1冊（StudyDocument.toJson を字下げして UTF-8）
images/<キー>.<png|jpg>      ページ・元の背景・貼った画像が使う画像。拡張子は中身で決める
                             （PNG の頭 89 50 4E 47 なら png、ほかは jpg）。キー自体は拡張子なし
```

- 入る画像は `referencedImageKeys`: ページの `img`・`originalImageKey`・`imageNotes[].imageKey`。
- 入らないもの: 文字の配置（`tlk` の blob）・同期の版（`v`・`z`・`gone`・`pagesGone`・`mv`。toJson が書かない）・録音・履歴・ロック。
- 今のアプリの読み込みは、ノートの id と画像のキーを新しくしていた。

### document.json（StudyDocument）

日付は Dart の `DateTime.toIso8601String()`（ローカル時刻、`Z` なし、例 `2026-12-01T08:00:00.000`）。色は ARGB の整数。

| 欄 | 型 | 中身 |
|---|---|---|
| `id` `title` `subject` `group` | string | `group` はフォルダの道（`a/b`） |
| `sync` | bool | 同期するか |
| `pageTurn` `trashed` `favorite` `rtl` | 任意 | めくり方・ゴミ箱の日付・お気に入り・右綴じ |
| `created` `updated` | string（日付） | |
| `pages` | [StudyPage] | |
| `reviews` | [{sid,pid,label,at,ok,g?}] | 付箋の答え合わせの記録 |
| `aiQuizzes` `aiWritten` `studyGuides` `chat` `vocabulary` | 配列 | AI の問題・作文・学習の手引き・会話・単語 |
| `outline` | [{id,page,title}]? | しおり |
| `toc` `tocMeta` | 任意 | 目次 `{id,title,lv,page,sum?,src}` |

### StudyPage

| 欄 | 中身 |
|---|---|
| `id` `img` `w` `h` | 背景の画像キー（"" なら白紙）と大きさ |
| `boardExpansion` `board?` | 余白の広げ方・`[l,t,r,b]` |
| `inf?` `txt?` `tlk?` `handwrittenText?` `hd?` `rd?` | 文字を読んだ結果・その記録（`rd` = `{img,hw,pf,pk,hf,hk}`） |
| `layers` | `{visible:{background,handwriting,images,text,studyMarks}, locked:{同じ}}` |
| `originalImageKey?` `backgroundTemplate?` `backgroundSpacingMm` | 切り抜き前の背景・罫線 |
| `strokes` `stickers` `textNotes` `imageNotes` `questions` | 部品（下） |

部品:

- **Stroke**（線）`{id, color, width, marker, pts:[x,y,x,y…], prs?:[筆圧], shape?, k?, ink?}`。
  `shape` = line / rectangle / ellipse / arrow / triangle / axes / polygon / curve。`k` = ペンの種類（pencil・fountain など）。
  `ink` = `{sen,gain,shp,pat?,op,sp}`（筆圧の効き方・形・模様・濃さ・間隔）。
- **Sticker**（付箋・マーカー付箋）`{id, rect:[l,t,w,h], color, label, ok, ng, lw, at, ss, due, mask?, mw?, hints?:[Stroke], fs?, fd?, cs, reps, lapses}`。
  `mask`+`mw` はマーカーでなぞった帯、`hints` は付箋の上の書き込み、`fs`・`fd`・`cs`・`reps`・`lapses` は覚え直しの予定（FSRS）。
- **TextNote** `{id, rect, text, color, fs, rot?, b?, i?, u?, st?, ff?, al?, bs?, bc?, ed?}`。
- **ImageNote** `{id, rect, imageKey, rotation?}`。
- **QuestionMarker** `{id, rect, q, resolved, created}`。

## 2. このアプリの zip（元データ（zip））

`RawNoteArchive.export`。同じ形に、このアプリだけのものを足す。中身は stored（method 0）。

```
document.json                  保存している JSON そのまま（同期の版 v・mv なども入る）
images/<キー>.<png|jpg>        このアプリのキーは拡張子つきなので images/abc.jpg.jpg と重なる
blobs/<文字の配置のキー>       ページの tlk が指すもの
pdf/background.pdf             PDF の背景
pdf/pages.json                 ページと PDF のページの対応
```

何冊もなら `notes/<番号>-<題名>/` の下にそれぞれ同じ形。

## 3. 読み込み

入口: 本棚の「読み込む」で .zip を選ぶ・ファイルアプリの「このアプリで開く」/共有シート（`Info.plist` の
`CFBundleDocumentTypes` に `public.zip-archive`、`LSHandlerRank` は Alternate）・本棚へのドラッグ＆ドロップ。
どれも `NoteArchiveImportFlow` に来て、画面の上の帯（ActivityStrip）に進み具合を出し、終わりに
何冊・何ページ・取り込めなかったものを知らせる。

### そのまま入るもの

線（筆圧・ペンの種類・図形・`ink`）・付箋（マーカーの帯・書き込み・覚え直しの予定）・テキスト・貼った画像・質問の印・
レイヤー・文字を読んだ結果・ノートの AI の中身・単語・目次・`group`（フォルダ）・`subject`・`favorite`。
このアプリのモデルに無い欄は、それぞれの `extra` にそのまま残り、保存・書き出しでも消えない。

### 直す・外すもの

| もの | どうするか |
|---|---|
| ノートの id | 本棚に無く、同期の版を持つ（このアプリの書き出し）なら zip の id のまま。今のアプリの zip は版を持たないので**新しい id**（同期で古い中身が新しい版として勝たないように）。元の id は `importedFrom` に残す |
| 画像のキー | いつも新しいキー。ページが使う画像だけを写す |
| zip に無い画像 | 背景は白紙に、元の背景の印は外す。貼った画像はページの `importSkipped` に元の形で残す |
| `tlk` | `blobs/` にあれば写し、無ければ外す（後で作り直される）。今のアプリの zip には無い |
| 読めない線・付箋など | その1つだけ外して、ページの `importSkipped`（`{key, item}`）に元の形で残す |
| 読めないページ | 外してノートの `importSkipped`（`{page, item}`）に残す。1枚も無ければ白紙を1枚 |
| id・大きさの無いページ | 新しい id・A4 の大きさにする |
| 題名・日付の無いノート | zip の中の場所から題名を、今の時刻から日付を作る |
| `trashed` | 外す（ゴミ箱から出して入れる） |
| 壊れた PDF の背景 | 背景なしで取り込む |

入らないもの: カードの束・フォルダの並び・録音・履歴・ロック（zip に入っていない）。

### 同じノートがある時

zip のノートの id と同じ id のノート、または前にその id から取り込んだノート（`importedFrom`）が本棚・ゴミ箱にあれば、
「新しく取り込む／同じノートを置き換える／やめる」を聞く。置き換える時は、今の中身を履歴（「zip で置き換える前」）に
残し、開いている編集画面を閉じてから入れ替える（id はそのまま）。ロックしたノートは置き換えず、新しく取り込む。

### 守り

- 名前: 空・`/` で始まる・`\`・NUL・`..` や `.` の部分があるもの（zip-slip）は読み飛ばし、終わりの知らせで数を出す。
  `__MACOSX/` と同じ名前の2つ目も飛ばす。zip の中の名前はファイルの場所に使わない（画像は新しいキー、PDF は決まった名前）。
- 大きさ: 1つ 1 GB・合わせて 4 GB・20,000 個まで。1 MB を超えるものは縮みの比が 1,000 倍まで（zip bomb）。
  目次の大きさで先に断り、ほどいた後も大きさと CRC を確かめる。ZIP64・暗号つきは読まない。
- 1冊が読めなくても、ほかの冊は取り込む。1冊の途中で失敗したら、その冊が写した画像・PDF は消す。
