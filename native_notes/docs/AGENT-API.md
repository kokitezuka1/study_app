# 秘書の「外から編集する口」（アプリの命令）

秘書（家のサーバーの頭脳）が、このアプリの中のノート・フォルダ・単語カード・予定を読んだり変えたりするための口の説明。
Swift の実装は `NotesApp/Secretary/` にある。名前・引数・控えの形は今のアプリ（`study_app/lib/data/secretary_action_defs.dart` と `secretary_snapshots.dart`）と同じにしてあり、同じ命令・同じ控えをどちらのアプリでも扱える。

## 1. しくみ

| kv のキー | 中身 |
|---|---|
| `secretary:appActions` | 命令の一覧（カタログ）。`{version, updated, actions: [{name, description, args, readOnly, needsDevice, destructive}]}` |
| `secretary:appcmd:<id>` | 秘書が書く命令。`{action, args, at, expires?, device?}` |
| `secretary:appres:<id>` | アプリが書く結果。`{state: running/done/failed, ok, summary, data?, inverse?, error?, progress?, device, at}`（`progress` は長い命令の途中の知らせ。下の「途中の知らせ」） |
| `secretary:appsnap:<token>` | 戻すための控え。`{token, cmd, action, at, device, parts: [...], order?}` |
| `secretary:presence:<端末>` | 端末の様子（前面か・最後に動いた時刻） |

- 命令は「定義」（名前・説明・引数の型・読むだけか・端末の指定が要るか・消す命令か）と「実行のしかた」に分かれる（`SecretaryActionRegistry`）。
- 一覧は `SecretaryActionRegistry.standard()` に、ファイルごとの表をつないで作る。
  - `SecretaryStandardActions`（前からあるノート・ページ・テキスト・しおり・戻す）
  - `SecretaryReadActions`（読む）
  - `SecretaryMoreActions`（ノート・フォルダ・ページ・中身・目次・単語帳）
  - `SecretaryCardActions`（単語カード）
  - `SecretaryAgendaActions`（予定・目標）
  - `SecretaryPDFTocActions`（PDF の取り込み・目次を直す）
  - `SecretaryPageImageActions`（今開いている画面・ページの絵）
  - `SecretaryExplainActions`（ノートの上の解説）
  - `SecretaryBatchAction`（まとめて実行）
- ノートのほかに触るもの（フォルダ・カード・予定・目標・録音・画像と PDF の置き場所・サーバーのファイル置き場 blobs を読む口）は `SecretaryResources` で渡す。アプリでは `AppServices` から作り、テストではメモリだけのものを `SecretaryActionCenter.resources`（または `SecretaryResources.override`）に入れる。無いものを使う命令は「この端末ではまだ使えません」で断る。
- 新しく作るものの id は `<命令id>-<連番>`（`SecretaryActionContext.newID()`）。同じ命令を2回実行しても同じ id になるので、2回目は「すでに…してあります」で何もしない。

### 途中の知らせ（長い命令）

- データを変える命令を実行している間、秘書の画面の上に「「PDF からノートを作る」を実行中: PDF を読んでいます（25/300）」のような帯を出す。
- 同じ知らせを、結果のキーに `{state: "running", ok: false, progress: {message, done?, total?}}` として、3秒に1回まで書く。終わると、いつもの結果（done / failed）で上書きする（終わったあとに running で上書きすることはない）。
- 命令の中からは `SecretaryActionContext.progress(_:done:total:)` で知らせる。PDF の命令はページを読む間（25ページごと）、まとめて実行は手順ごと（「手順 2/5: …」）に知らせる。

## 2. 確認

- **読むだけの命令**（下の表の「読む」）は、受け取ったらすぐ実行して結果を書く。データは変えない。
- **データを変える命令**は、設定「確認なしで実行」（秘書の設定。この端末だけ・はじめは入）が入なら、控えを取ってすぐ動かし、画面の上に小さな知らせと「元に戻す」を8秒出す（`Secretary/SecretaryAutoRun.swift`・`SecretaryRunNotice.swift`）。
- 次のものは、入でも確認のカードを出す（カードに理由を書く）: 控えの対象（capture）を1つも言わない命令、ロックしたノートを変える命令、この版を初めて開いた時刻・設定を入れ直した時刻より前に出た命令、前のカードが済まないと下ごしらえのできない命令。
- 設定が切なら、毎回カードを出す。カードは、下ごしらえ（引数の確かめ・何が変わるかの説明）だけをして出し、本人が「実行」を押すと、その時の中身で下ごしらえをし直してから実行する。「やめる」を押すと結果は `failed`（「本人がやめました」）。
- 命令は出された順に1つずつ動く（カードの「実行」と「元に戻す」も同じ列に並ぶ）。
- 端末の知らせ（`secretary:presence:<端末>`）の `autoRun` が true なら、確認なしで動く。秘書は「実行を押して」と言わなくてよい。
- ショートカット・リンクなど、アプリの外からの操作の確認（`Intents/`）とログインの承認のカードは、この設定と関係なく毎回聞く。
- 引数の型・必須・選択肢は、カードを出す前に確かめる（だめなら日本語1行の理由で `failed`）。
- 期限（`expires`、無ければ `at` から24時間）を過ぎた命令は実行しない。
- `device` を書いた命令はその端末だけが動かす。`open` のように端末の指定が要る命令（needsDevice）は、`device` が無いと断る。

## 3. 控えと「戻す」

- データを変える命令は、定義の中で「触るもの」（capture）を宣言する。実行の直前にその中身を控え（`secretary:appsnap:<命令id>`）に取ってから動かす。
- 結果の `inverse` は `{action: "restore_snapshot", args: {token}}`。秘書がこれを命令として出すか、本人がこの端末の記録から「戻す」を押すと、控えの中身に戻る。戻す前の中身も新しい控えに取るので、戻したこともさらに戻せる。
- 控えは 4MB まで。大きすぎるときは実行しない（「触るものが大きすぎて…」）。控えを書けないときも実行しない。
- 記録と控えは、この端末の中にも写しを残す（50件・合計60MBまで）。アプリを開き直しても、つながらなくても「秘書がやったこと」から戻せる。
- ノートの中身を変える前には、ノートの履歴にも「Duetが変える前」の版を残す（同じノートは10分に1回・6つまで。1手順ごとには取らない）。
- 控えを取ったあとに本人が書いた線・文字・ページは、「戻す」でも消さない（足した部品だけを外す）。
- あとの変更が同じものを触っているときは、そちらを先に戻すように断る。

控えの種類（`t`）:

| t | 触るもの | 引数 |
|---|---|---|
| `doc` | ノートの欄（題・教科・フォルダ・ゴミ箱・お気に入り・とじ方など）。無かったノートは、戻すとゴミ箱へ（消さない） | `id`, `fields?` |
| `page` | ページ1枚（無かったページは外す。あったページは元の位置に入れ直す） | `note`, `id` |
| `pageOrder` | ページの並び | `note` |
| `item` | ページの部品1つ（`list` = textNotes / stickers / imageNotes / strokes） | `note`, `page`, `list`, `id` |
| `outline` | しおり全体 | `note` |
| `pageFields` | ページの背景（img・テンプレートの印・元の画像・間隔） | `note`, `page` |
| `pageList` | ページの部品の一覧まるごと（手書きをまとめて消すときなど） | `note`, `page`, `list` |
| `vocabItem` | ノートの単語帳の1項目 | `note`, `id` |
| `toc` | 自動の目次（toc と tocMeta） | `note` |
| `folderTree` | フォルダ（`path` とその下）の色・お気に入り。空の path ならすべて | `path` |
| `deckIndex` | 束の目次の1行 | `id` |
| `deckPart` | 束の1部分のカード | `deck`, `part` |
| `deck` | 束まるごと（目次とカード） | `id` |
| `card` | カード1枚 | `deck`, `id` |
| `progress` | 覚え具合（`id` が無ければ束のすべて） | `deck`, `id?` |
| `testRange` | 次のテストの範囲 | `deck` |
| `goal` | 目標1つ | `id` |
| `agendaItem` | 予定の項目の印（できた・隠した） | `date`, `item` |
| `pagesAdded` | 命令が足したページ（id が `<prefix>-p<番号>`）。戻すと足したページだけ外し、戻したことを戻すと元の位置に入れ直す（ページが1枚も残らないときは外さない） | `note`, `prefix` |

- `pageList` の `ids` は、命令が触る部品の id（書いてあれば、その部品だけを控えて戻す）。
- 控えの `after` は、命令が終わった時にあった部品の id。戻す時、これに無いものは本人があとから書いたものとして残す。
- 控えの1つずつには、取った時の記述が `_d` に入る（戻したことを戻すときに使う）。
- 控えに `order: "reverse"` があると、後ろから当てる（まとめて実行の控え）。戻したことの控えは `forward` になる。

## 4. 消す命令（destructive）

表の「消す」は、カタログで `destructive: true` の命令。消す・外す・ゴミ箱へ入れるなど、取り消しに気をつけたいもの。どれも控えがあるので戻せる。「確認なしで実行」が入なら、ほかの命令と同じくすぐ動く。カードを出す時は「実行」を赤くし、もう一度たずねる。画像のファイルや PDF は消さない（ノートから外すだけ）。まとめて実行（batch）は中に消す手順が入りうるので、いつも destructive。

## 5. まとめて実行（batch）

```json
{"action": "batch", "args": {"steps": [
  {"action": "note_create", "args": {"title": "理科", "folder": "学校"}},
  {"action": "text_add", "args": {"note": "<命令id>-s1-1", "text": "光合成"}},
  {"action": "note_rename", "args": {"note": "n1", "title": "数学I"}}
]}}
```

- 「確認なしで実行」が入ならすぐ動く。カードを出す時は1枚。カードには手順ごとの説明が並ぶ（前の手順が作るものを指す手順は「実行の時に確かめます」と出る）。
- 手順は書いた順に動く。手順の中で作るものの id は `<命令id>-s<手順の番号>-<連番>`。上の例の1番目が作るノートは `<命令id>-s1-1`（ページは `-s1-2`）なので、あとの手順でそれを指せる。
- 手順ごとに触るものを控えに足しながら書く（同じ記述は最初の1回だけ）。「戻す」1回で、全部の手順が後ろから元に戻る。
- 途中の手順で失敗したら、そこで止める（あとの手順は動かさない）。結果は `failed` で、`summary` は「手順 2（note_rename）で止まりました: …」、`data` は `{failedStep, steps: [{step, action, ok, summary|error, data?}]}`。それまでに変えたものは `inverse` の控えで戻せる。
- 入れられないもの: batch の中の batch、端末の指定が要る命令（open）。手順は50個まで。読むだけの命令も入れられる（結果が `steps` に入る）。

## 6. 命令の一覧

位置・大きさの引数（x・y・width・height）は、どれもページに対する割合（0〜1）。ページは `page` に id か 1 から数えた番号（省略は先頭のページ）。色は `0xAARRGGBB` の数。日付は `YYYY-MM-DD`。

### 読む
| 命令 | 種類 | 引数（* は必須） | 説明 |
|---|---|---|---|
| `notes_list` | 読む | `folder`, `subject`, `query`, `trashed`, `limit` | ノートの一覧（題・フォルダ・教科・更新日・ページ数）。フォルダや語で絞れる |
| `note_read` | 読む | `note`*, `maxChars` | ノート1冊の中身（各ページの文字=テキストボックス・手書きの読み取り・抽出文字・付箋・アウトライン） |
| `devices_list` | 読む | — | 端末の一覧（前面にあるか・最後に動いた時刻。画面を開く命令の宛先選びに使う） |
| `open` | 読む・端末指定 | `target`*, `note`, `page`, `deck`, `date` | 指定した端末の画面を開く（ノートとページ・単語カード・秘書の画面など。前面にある端末を選ぶ） |
| `notes_search` | 読む | `query`*, `folder`, `subject`, `trashed`, `limit` | ノートの中の文字を全部のノートから探す（題・テキストボックス・手書きの読み取り・抽出文字。ノートとページと前後の文を返す） |
| `page_read` | 読む | `note`*, `page`, `maxChars` | ページ1枚の中身（テキストボックスの文字と書式・付箋・貼った画像・手書きの線の数・用紙・読み取った文字） |
| `note_outline_read` | 読む | `note`* | ノートのしおり（アウトライン）と自動の目次を、ページ順にまとめて読む |
| `toc_read` | 読む | `note`* | ノートの自動の目次（章の題・水準・ページ・要約・範囲・作り方） |
| `note_export_text` | 読む | `note`*, `format`, `maxChars` | ノート1冊の文字をまとめて書き出す（ふつうの文字かマークダウン。テキストボックス・手書きの読み取り・抽出文字） |
| `folders_list` | 読む | — | フォルダの一覧（道筋・色・お気に入り・中のノートの数） |
| `subjects_list` | 読む | — | 教科の一覧（ノートと単語カードの束の教科、それぞれの数） |
| `decks_list` | 読む | — | 単語カードの束の一覧（題・教科・枚数・今日の復習・覚えた数） |
| `deck_read` | 読む | `deck`*, `offset`, `limit` | 束のカードと進み具合の要約 |
| `cards_list` | 読む | `deck`, `filter`, `query`, `limit` | カードを探す（束を省くとすべての束。今日の復習・苦手・まだ・覚えたで絞る。語でも絞れる） |
| `agenda_read` | 読む | `date` | 1日の学習の予定（項目・チェック済みか・隠してあるか） |
| `goals_list` | 読む | — | 目標の日（試験日など）の一覧 |
| `vocab_list` | 読む | `note` | ノートの単語帳（ノートを指定しなければ、単語のあるノートすべて） |
| `recordings_list` | 読む | `note`, `limit` | ノートに付けた録音の一覧（ノート・名前・長さ・始めた時刻・ページ。音声そのものは含まない） |
| `screen_read` | 読む・端末指定 | — | 今開いているノートとページ（題・id・何ページ目か）。開いていなければ `open: false` |
| `page_image` | 読む・端末指定 | `note`, `page`, `x`, `y`, `width`, `height` | ページ1枚を見たままの絵で受け取る（下の「ページの絵」）。省略なら今開いているページ |

#### ページの絵（`page_image`）

- 絵は、紙（プリントの写真・PDF）→ 貼った画像 → 手書き・蛍光ペン → 文字 → 付箋の順に重ねた JPEG（長い辺 1568px まで、およそ 1MB まで）。隠したレイヤーは描かない。付箋は、めくってあれば薄く、隠れていれば塗って描く（隠れている数は `hiddenStickers`）。
- `x`・`y`・`width`・`height` を書くと、全体の絵のその部分だけを大きく描き直す（小さい字を読むとき）。ここの割合は、ページの外に広げたページでは「広げた所も入れた全体の絵」に対するもの。
- 絵は結果の文字には入れない。家のサーバーの blobs に置き、結果の `data.image` に `{blob, mediaType, width, height, bytes, until}` を書く。受け取る側は、`blob` のキーで取ってきて、読んだら blobs の行を消す。
- 受け取られなくても、アプリが5分後（裏へ回ったときは15秒後）に消す。消せなかったものは、次に使うときに消す。キーの頭は `duet-page/`。
- 背景がまだこの端末に無いときは `backgroundMissing: true`（書いたものだけの絵）。
- ロックしたノートは断る。エージェント（アプリの中の AI）には出さない（自分の `look_at_pages` を使う）。

#### 図の書き方（`figure_add`）

`figures` は図の配列（8枚まで）。1枚は次の形で、使わない項目は省く。座標・範囲・値は、数でも `"v0/g"` のような式でもよい。

| 項目 | 中身 |
|---|---|
| `at` | `[左, 上, 幅]` か `[左, 上, 幅, 高さ]`（ページの割合。省略は `[0.1, 0.1, 0.5]`） |
| `id` | 前に貼った図・画像の id。その場所の絵を描き直す（戻すと前の絵に戻る） |
| `vars` | 式の文字の値 `{"v0": 2, "g": 1}` |
| `axes` | 軸の名前 `["t", "v"]`（省略は x・y。`false` で軸なし）。横軸の名前は式の変数としても使える |
| `x`・`y` | 見せる範囲 `[最小, 最大]`（省略は中身に合わせる） |
| `xt`・`yt` | 目盛り。`true` で数字、`[[値, "字"], ...]` で決めた所だけ（省略はなし） |
| `grid`・`equal`・`size`・`bg`・`dark` | 方眼・縦横の1を同じ長さに・文字の倍率・下地の色・黒い紙用 |
| `draw` | 描くもの（下の表。80個まで） |

| `draw` の種類 | 例 |
|---|---|
| 曲線 | `{"f": "v0-g t", "on": [0, 4]}`。`fill` を付けると横軸との間（`to` の式があればその線との間）を塗る |
| 折れ線・多角形 | `{"line": [[4, 0], [4, -2]]}`・`{"poly": [[0, 0], [4, 0], [4, 2]], "fill": "red"}` |
| 矢印 | `{"arrow": [[0, 0], [2, 1]], "both": true}` |
| 円・弧 | `{"circle": [0, 0, 1]}`・`{"circle": [0, 0, 1, 0, 60]}`（中心・半径・角の度） |
| 点 | `{"dot": [2, 0], "open": true}` |
| 文字 | `{"text": "½gt²", "at": [3, 1], "side": "ur"}`（`side` は点のどちら側か。`l` `r` `u` `d` の組み合わせ。`F_N`・`x^2` も書ける） |

共通: `c` 線の色（`"none"` で線なし）・`fill` 塗る色・`w` 太さの倍率・`dash`。文字は `s` 倍率・`b` 太字。
色は black red blue green orange purple gray white か `#RRGGBB`。sin などの後は括弧を付ける。

#### ノートの上の解説（`explain_play`・`explain_control`・`explain_state`）

| 命令 | 種類 | 引数（* は必須） | 説明 |
|---|---|---|---|
| `explain_play` | 読む・端末指定 | `steps`*, `note`, `page`, `mode`, `aloud`, `speed` | 開いているページの上で解説する（端末が文を読み上げながら、カーソル・丸・下線・矢印・文字を出す） |
| `explain_control` | 読む・端末指定 | `do`* | pause・resume・back（今の手順をもう一度）・clear（書き込みを消す）・close（終わり） |
| `explain_state` | 読む・端末指定 | — | どこまで進んだか（`state`・`step`・`steps`・`remainingSeconds`） |

```json
{"steps": [
  {"say": "まず、この who を見て。", "do": [{"type": "circle", "find": "who", "box": [0.31, 0.22, 0.05, 0.02], "on": "who"}]},
  {"say": "後ろにすぐ動詞が来ているから、主格だね。", "do": [
    {"type": "underline", "find": "lives", "on": "動詞"},
    {"type": "write", "text": "主格", "find": "who", "on": "主格"}]}
], "speed": 1.1}
```

- 解説1区切り分を1つの命令で受け取り、この端末が声と動きを合わせて再生する（`NotesApp/Explain/`）。命令はすぐ終わり、再生は後で進む。手順は30個、1手順の動きは12個、`say` は300字まで。
- 動きの `type`: `move`（指す）・`circle`・`box`・`underline`・`highlight`（場所が要る）、`line`・`arrow`（`points`）、`write`（`text`。`at` は文字の左上、`find`・`box` ならそのすぐ下）、`wait`（`seconds`）、`clear`（このページの解説の書き込みを消す）。
- 場所は `find`（ページの中の文字。端末で読み取った位置に合わせる。1行の中の短い語）か、`box`・`at`（`page_image` の全体の絵に対する割合）。両方書くと、`box` に近い所のその文字に合わせ、見つからなければ `box` を使う。`find` だけで見つからなければ、全体を断る。
- `on` は話す文の中の語。声がそこまで来たら動きを始める。書かない動きは、手順の始めから順に。
- 書き込みは画面に重ねるだけで、ノートのデータ・本人の手書きは変えない（`page_image` の絵にも入らない）。残すのは本人が画面の「ノートに残す」を押した時だけで、線は「Duetの解説」という手書きのレイヤー、文字はテキストボックスになる（元に戻せる）。
- 出してから2分を過ぎた命令は動かさない（`staleAfter`。後でアプリを開いた時に急に話し出さないように）。

#### 続けて命令が来る時の速さ

アプリが前に出ている間は、3秒おきに新しい命令のキーだけを見に行く（`quickPollInterval`）。この端末あての命令が来てから90秒の間は1秒おき（`busyPollInterval`・`busyWindow`）。
15秒おきの全部の見回り（`pollInterval`）は今までどおり。低電力モードの時と、家のサーバーにつながらない間は、15秒おきだけにする。裏へ回ったら止める。

### ノート・ページ・中身（前からある命令）
| 命令 | 種類 | 引数（* は必須） | 説明 |
|---|---|---|---|
| `note_create` | 変える | `title`*, `folder`, `subject` | ノートを新しく作る（白紙1ページ。題・フォルダ・教科を指定） |
| `note_rename` | 変える | `note`*, `title`* | ノートの題を変える |
| `note_move` | 変える | `note`*, `folder` | ノートをフォルダへ移す（空なら未分類へ） |
| `note_set_subject` | 変える | `note`*, `subject` | ノートの教科を変える |
| `note_trash` | 消す | `note`* | ノートをゴミ箱へ入れる（30日は戻せる。完全な削除はしない） |
| `note_restore` | 変える | `note`* | ゴミ箱のノートを元に戻す |
| `page_add` | 変える | `note`*, `at` | ノートに白紙のページを足す（位置を指定。省略は最後） |
| `page_duplicate` | 変える | `note`*, `page`* | ページを複製して直後に入れる（書き込み・付箋ごと。控えがあるので戻せる） |
| `page_delete` | 消す | `note`*, `page`* | ページを消す（控えがあるので戻せる。最後の1ページは消せない） |
| `page_move` | 変える | `note`*, `page`*, `to`* | ページを並べ替える（別の位置へ） |
| `text_add` | 変える | `note`*, `page`, `text`*, `x`, `y`, `width`, `size`, `color` | ページにテキストボックスを足す（位置は割合 0〜1。省略は既存の文字の下） |
| `text_edit` | 変える | `note`*, `id`*, `page`, `text`, `x`, `y`, `width`, `size`, `color`, `bold` | テキストボックスの文字・位置・大きさ・色を直す（指定した項目だけ変える） |
| `text_delete` | 消す | `note`*, `id`*, `page` | テキストボックスを消す（控えがあるので戻せる） |
| `outline_add` | 変える | `note`*, `page`*, `title`* | アウトライン（目次）に、ページへのしおりを足す |
| `outline_rename` | 変える | `note`*, `id`*, `title`* | アウトラインの見出しを変える |
| `outline_delete` | 消す | `note`*, `id`* | アウトラインの項目を消す（控えがあるので戻せる） |
| `restore_snapshot` | 変える | `token`* | 控え（snapshot）の内容に戻す。書く命令の結果の inverse に付いている。戻したことも、さらに戻せる |

### ノート・フォルダ・ページ・中身・目次・単語帳
| 命令 | 種類 | 引数（* は必須） | 説明 |
|---|---|---|---|
| `note_duplicate` | 変える | `note`* | ノートを複製する（「◯◯のコピー」。画像も別に持つ） |
| `note_merge` | 変える | `note`*, `source`*, `at`, `trashSource` | 別のノートのページを、このノートの後ろ（または指定の位置）へ写してまとめる（写したもとはそのまま。trashSource で元をゴミ箱へ） |
| `note_favorite` | 変える | `note`*, `favorite`* | ノートをお気に入りに入れる/外す（ライブラリの「お気に入り」に出る） |
| `note_set_binding` | 変える | `note`*, `rightToLeft`* | ノートのとじ方を変える（右とじ=国語の教科書のように右から左へめくる） |
| `folder_create` | 変える | `name`*, `parent` | フォルダを作る |
| `folder_rename` | 変える | `path`*, `to`, `name` | フォルダの名前を変える・別の道筋へ移す（中のノートと下のフォルダも一緒に） |
| `folder_move` | 変える | `path`*, `into` | フォルダを別のフォルダの中へ移す（空なら一番上へ。中のノートも一緒に） |
| `folder_color` | 変える | `path`*, `color`* | フォルダの色を変える（0なら色なし） |
| `folder_favorite` | 変える | `path`*, `favorite`* | フォルダをお気に入りに入れる/外す |
| `folder_delete` | 消す | `path`* | フォルダを消す（中のノートと下のフォルダは親のフォルダへ出る。ノートは消えない。控えがあるので戻せる） |
| `page_set_template` | 変える | `note`*, `page`, `paper`*, `spacingMm`, `paperColor` | ページの用紙（白紙・横罫・縦罫・方眼・ドット方眼）と紙の色を変える。もとの背景は残る |
| `page_reset_background` | 変える | `note`*, `page` | 用紙を変えたページを、もとの背景（プリントの画像・PDF）に戻す |
| `page_clear_ink` | 消す | `note`*, `page`, `kind` | ページの手書きの線をまとめて消す（ペンだけ・蛍光ペンだけも選べる。控えがあるので戻せる） |
| `ink_delete` | 消す | `note`*, `page`, `ids`* | 手書きの線を id を指定して消す（id は page_read で調べる。控えがあるので戻せる） |
| `image_add` | 変える | `note`*, `page`, `data`*, `x`, `y`, `width`, `height` | ページに画像（PNG か JPEG、base64、4MBまで）を貼る。位置・幅は割合 0〜1（省略はページの半分に収める） |
| `figure_add` | 変える | `note`*, `page`, `figures`* | 式と点を送るだけで、グラフや図をアプリが描いてページに貼る（下地は透明。何枚でも1回で貼り、戻すのも1回）。下の「図の書き方」 |
| `image_move` | 変える | `note`*, `page`, `id`*, `x`, `y`, `width`, `height`, `rotation` | 貼った画像の位置・大きさ・回転を変える（幅だけなら縦横比を保つ） |
| `image_delete` | 消す | `note`*, `page`, `id`* | 貼った画像を外す（控えがあるので戻せる） |
| `sticker_add` | 変える | `note`*, `page`, `x`, `y`, `width`, `height`, `label`, `color` | ページに暗記付箋（隠して覚える四角）を足す。位置は割合 0〜1 |
| `sticker_set` | 変える | `note`*, `page`, `id`*, `label`, `color`, `x`, `y`, `width`, `height` | 暗記付箋の名前・色・位置・大きさを変える（指定した項目だけ） |
| `sticker_delete` | 消す | `note`*, `page`, `id`* | 暗記付箋を外す（覚え具合の記録ごと。控えがあるので戻せる） |
| `text_style` | 変える | `note`*, `page`, `id`*, `bold`, `italic`, `underline`, `strike`, `align`, `box`, `boxColor`, `font`, `rotation` | テキストボックスの書式（太字・斜体・下線・取り消し線・寄せ・枠・枠の色・書体・回転）を変える（指定した項目だけ） |
| `toc_rename` | 変える | `note`*, `id`*, `title`* | 目次の章の題を変える（本人が直した章になり、作り直しでも残る） |
| `vocab_add` | 変える | `note`*, `word`*, `meaning`, `reading`, `example`, `page` | ノートの単語帳に単語を足す |
| `vocab_delete` | 消す | `note`*, `id`* | ノートの単語帳から単語を外す（控えがあるので戻せる） |

### 単語カード
| 命令 | 種類 | 引数（* は必須） | 説明 |
|---|---|---|---|
| `deck_create` | 変える | `title`*, `subject` | 単語カードの束を新しく作る（カードは card_add で足す） |
| `deck_rename` | 変える | `deck`*, `title`*, `subject` | 束の名前（と教科）を変える（どの束でも） |
| `deck_delete` | 消す | `deck`* | 束をカードごと消す（覚え具合の記録は残る。控えがあるので戻せる） |
| `card_add` | 変える | `deck`*, `front`*, `answer`*, `point`, `kind`, `choices`, `note`, `page` | 束にカードを1枚足す（表=問い、裏=答え。もとのノートとページも覚えておける） |
| `cards_add_many` | 変える | `deck`*, `cards`* | 束にカードをまとめて足す（200枚まで。1枚ずつ front・answer・point・kind・choices） |
| `card_edit` | 変える | `deck`*, `id`*, `front`, `answer`, `point`, `ja`, `choices` | カードの表・裏・メモを直す（どの束のカードでも。指定した項目だけ） |
| `card_delete` | 消す | `deck`*, `id`* | カードを束から外す（どの束でも。控えがあるので戻せる） |
| `card_move` | 変える | `deck`*, `id`*, `to`* | カードを別の束へ移す（覚え具合はもとの束に残る） |
| `card_reset` | 変える | `deck`*, `id` | カードの進み具合を最初に戻す（idを省くと、その束のすべてのカード） |
| `test_range_set` | 変える | `deck`*, `by`, `from`, `to`, `date`, `label`, `clear` | 束の「次のテストの範囲」を決める（clear=trueで消す） |

### 予定・目標
| 命令 | 種類 | 引数（* は必須） | 説明 |
|---|---|---|---|
| `agenda_check` | 変える | `item`*, `date` | 予定の項目を「できた」にする（すでにそうなら何もしない） |
| `agenda_uncheck` | 変える | `item`*, `date` | 予定の項目の「できた」を外す |
| `agenda_hide` | 変える | `item`*, `date` | 予定の項目を隠す（サーバーの予定は消えない。agenda_unhide で戻せる） |
| `agenda_unhide` | 変える | `item`*, `date` | 隠した予定の項目を戻す |
| `goal_add` | 変える | `title`*, `date`*, `pinned` | 目標の日（試験日など）を足す |
| `goal_edit` | 変える | `id`*, `title`, `date`, `pinned` | 目標の名前・日付・ウィジェット表示を直す（指定した項目だけ） |
| `goal_delete` | 消す | `id`* | 目標を消す（控えがあるので戻せる） |

### PDF・目次を直す
| 命令 | 種類 | 引数（* は必須） | 説明 |
|---|---|---|---|
| `pdf_import` | 変える | `blob`, `data`, `title`*, `folder`, `subject` | PDF からノートを新しく作る（「ファイル」からの取り込みと同じ。文字の層・しおりの目次つき。数百ページは数分かかる） |
| `pdf_append` | 変える | `note`*, `blob`, `data`, `at` | 既存のノートの最後（または `at` ページ目）に、PDF のページを足す（今のページ・書き込みは触らない。戻すと足したページだけ外す） |
| `toc_generate` | 消す | `note`*, `regenerate` | 目次をページの見出しから作り直す（本人が直した章・PDF のしおりは残る。AI は使わない） |
| `toc_add` | 変える | `note`*, `page`*, `title`*, `level` | 指定のページから新しい章（level 1）か節（level 2）を始める（本人が足した章になる） |
| `toc_delete` | 消す | `note`*, `id`* | 目次の章を外す（自動で作った章は、作り直しでも戻さない） |
| `toc_merge` | 消す | `note`*, `id`* | 目次の章と、すぐ下の章をまとめる（下の章を外す） |

- PDF は `blob`（家のサーバーの blobs に置いた PDF のキー。実行の時に取ってくる）か `data`（base64。`data:application/pdf;base64,` の前置きも可。8MBまで）のどちらか1つで渡す。blob は300MB・2000ページまで。
- 取り込んだページの id は `<命令id>-p<番号>`（今のアプリと同じ）。`pdf_import` のノートの id は `<命令id>-1`。背景は「ファイル」からの取り込みと同じく、ノートの PDF（`pdf/<ノートid>.pdf`）とページの対応表で敷く。`pdf_append` は前からある PDF の後ろにつなぐので、前のページの背景はずれない（開いている編集画面は、開き直すと足したページの背景が出る）。
- PDF の文字の層はページの文字（`txt`、1ページ3000字・1冊100万字まで）と見出しの候補に、しおり（章・節まで）は目次（`src: pdf`）に入る。
- 結果の `data`: `pdf_import` は `{id, pages, toc, folder}`、`pdf_append` は `{note, added, firstPage, pageIds, toc}`、`toc_generate` は `{count, usedAi: false, analyzedPages}`、`toc_add` は `{id, page}`。
- 戻すと、`pdf_import` のノートはゴミ箱へ、`pdf_append` は足したページと目次だけを外す。PDF のファイルは消さない。

### まとめて実行
| 命令 | 種類 | 引数（* は必須） | 説明 |
|---|---|---|---|
| `batch` | 消す | `steps`* | いくつかの命令を書いた順にまとめて実行する（確認は1回、戻すのも1回。途中で失敗したらそこで止める。手順の中で作るものの id は <命令id>-s<手順>-<連番>） |

## 7. 今のアプリとの違い・入れていないもの

- `page_set_template` の `paper` は今のアプリと同じ用紙の種類（blank / horizontalLines / verticalLines / grid / dotGrid）。紙の色は Swift だけの `paperColor`（white / yellow / dark）。
- `card_add` の `note`・`page` は Swift だけ。カードの `note_id`・`page_id` に入る（ノートへ戻るため）。
- Swift だけの命令: `toc_add`・`toc_delete`・`toc_merge`・`notes_search`・`page_read`・`note_outline_read`・`note_export_text`・`explain_play`・`explain_control`・`explain_state`・`subjects_list`・`cards_list`・`recordings_list`・`note_merge`・`folder_move`・`page_reset_background`・`page_clear_ink`・`ink_delete`・`image_add`・`figure_add`・`image_move`・`image_delete`・`sticker_set`・`sticker_delete`・`text_style`・`deck_delete`・`cards_add_many`・`card_move`・`batch`。
- 予定の項目を足す・書き換える命令は無い（予定は家のサーバーが作る）。印（できた・隠す）だけを変える。
- `toc_generate` は見出しの規則だけで作る（今のアプリは AI で章にまとめる。結果の `usedAi` はいつも false）。
- `pdf_import`・`pdf_append` の `data`（base64 で直接渡す）は Swift だけ。今のアプリは `blob` だけ。
- 入れていない: ページの回転（ページに回転の値が無い）、ノートのタグ・色（モデルに無い）、設定・スタサプ・英語の演習・前もって保存の命令（この段の外）。
