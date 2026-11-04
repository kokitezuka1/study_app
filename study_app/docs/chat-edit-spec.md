# ノートのAIチャットに「アプリ内の編集」をさせる — 仕様と仕組み

作成: 2026-11-04(Opus)。本人の依頼:「ノートアプリに搭載されているチャットに、カードや問題を追加する権限や、
ノートのページを変更するなどのアプリ内の編集機能を与えて」。実装はSonnet。

## 0. 今あるもの(読むこと)
- `lib/screens/document_chat_screen.dart`: チャット。「質問 / 編集」の切り替え(`_editMode`、`onEdit`)。
  編集の答えは `ChatEditResult(reply, changes(説明の一覧), apply)` で、本人が「適用」を押すと入る。
- `lib/data/note_ai_editor.dart`: `NoteAiContext`(ノートの文字を読み取った文脈・`editPrompt`・`apply`)、
  `NoteEditOp`(op: add_text / edit_text / delete / marker / outline / add_page)、`NoteEditProposal.parse`、
  `NoteAiEditor.ask`(家のサーバー `/ai/generate` に Sonnet・lean・画像なしで投げる)。
- `lib/screens/document_screen.dart` `_chatView` の `onEdit` で上をつないでいる。
- カード: `lib/data/flashcards.dart` `FlashcardStore`。束はサーバーが作る kv `deck:{束}:{部分}` と目次 kv `decks`
  (形式は `server/ai-bridge/lookup_deck.py` が見本: カード `{id,no,page,section,kind,front,choices,answer,point,ja,dueFrom}`、
  目次 `decks[束] = {title,subject,style,source,fingerprint,count,parts:{部分:{from,to,by,count,label}},updated}`)。
  アプリから kv を書くのは `HomeSyncEngine.putKv`。
- 問題: `lib/data/assignment_service.dart`(PocketBase の assignments。kind ごとの表示、`typedItems`/`splitProblems`
  =「## 問N」見出しで分ける、`submitTyped`、採点はサーバー `grade_job.py`)。

## 1. 原則
- **AIは直接書き換えない。** 今と同じく「変更案の一覧 → 本人が見て適用」。一覧は1件ずつチェックを外せる(Apple の
  「提案」と同じ手触り。全部まとめて適用 / 個別に外す)。適用は**元に戻す1回**で全部戻る(ノート内の変更)。
  カード・問題の追加は元に戻すの対象外なので、適用後の一覧に「取り消す」ボタンを出して消せるようにする。
- 「編集」モードのときだけ道具が使える。「質問」モードは今のまま(読むだけ)。
- 受験最優先の方針(本人の決定)に合わせ、カード・問題の作り方の指示文に「入試(共通テスト・阪大外国語)と
  学校の小テストに効く形で。答えは教材に書いてあることだけ」と入れる。

## 2. 足す道具(op)
### 2.1 ノートのページ
| op | 中身 | 適用 |
|---|---|---|
| `add_page` | (今ある)最後にページを足す | 今のまま |
| `insert_page` | `{after: n, title, text, template?}` n ページ目の後ろに、文字入りのページ(または白紙・罫線のテンプレート)を入れる | 既存の `_addTextPages` とページ追加の仕組みを使う |
| `delete_page` | `{page}` | ページの削除(既存の `_deletePage` 相当、確認は一覧の適用で済ませる) |
| `move_page` | `{page, to}` | `ctrl.movePage` |
| `duplicate_page` | `{page}` | 既存のページ複製 |
| `rename_note` | `{title}` | ノート名 |
| `sticker` | `{page, text}` そのページで `text` が書いてある場所に暗記付箋 | `marker` と同じ位置さがし(`PageTextLayout`)で `ctrl.addSticker` |
| (今ある) add_text / edit_text / delete / marker / outline | | 今のまま |

### 2.2 カード(フラッシュカード)
- `add_cards`: `{deck_title?, cards:[{front, back, point?, kind?(word/qa/choice), choices?}]}`。
- 置き場所: ノートごとの束 `chat:{ノートid}`(題「(ノート名)のカード」、教科=ノートの教科、style "qa")。
  kv `deck:chat:{ノートid}:main` にカード、目次 `decks` の `chat:{ノートid}` を足す/更新(読み → 自分の束だけ書き換え → 書く。
  サーバーの他の束は触らない)。カードの id は `chat:{ノートid}:{連番}`、`dueFrom` は今日。
- `FlashcardStore` がすぐ表示できるよう、書いたあと `refresh`(または `_storeIndex`/`_storePart` 相当)で手元にも入れる。
- 1回の適用で最大30枚。同じ front の重複は入れない。

### 2.3 問題
- `add_problems`: `{title, problems:[{q, answer, explanation?}], subject?}`。
- 置き場所: assignments に kind `chat`(新しい種類)で1件作る。中身は Markdown(「## 問1」…の見出し+問題文、答えと解説は
  見せない別の欄)。`AssignmentService` の一覧・キーボードで答える画面(`TypedAnswerScreen`)にそのまま出るようにし、
  提出したら `grade_job.py` が答えと照らして採点できるよう、答えは assignments の answer 側の欄に入れる
  (既存の kind=review / translation の記録の作り方を読んで、同じ欄の使い方に合わせる)。サーバー側で新しい kind の
  対応が要る場合は、**サーバーは変えず**に、既存で採点できる kind に寄せる(どれが使えるか調べて報告)。
- 1回の適用で最大10問。

## 3. AIへの渡し方(`NoteAiContext.editPrompt`)
- 道具の一覧と JSON の形を足す。返す JSON は今の `{"reply": "...", "ops": [...]}` のまま。
- ページ番号は1から。存在しないページ・範囲外は `parse`/`apply` で捨て、一覧に出さない。
- `maxOps` は12のまま。ただし add_cards・add_problems は1件で多数を含むので、それぞれ上限(30枚・10問)で切る。
- モデルは今の `sonnet`。

## 4. 画面
- 変更案の一覧(チャットの吹き出しの下)を、1件ずつチェックボックス付きにする。カード・問題は「カード12枚を
  『〇〇のカード』に追加」のようにまとめて1行、タップで中身を展開して見られる。
- 適用後: 「適用しました(元に戻す)」。カード・問題は「取り消す」で、作ったものを消す(kv の束から外す/assignments から消す)。
- 「編集」モードの説明文を「ノートの書き換え・ページの追加/削除/並べ替え・カードや問題の追加を頼めます。
  変更は確認してから入ります」に。

## 5. テスト(受け入れ条件)
- parse: 新しい op を読み、範囲外のページ・不明な op を捨てる。
- apply: insert/delete/move/duplicate_page・rename・sticker が効き、`undo()` 1回で全部戻る。
- add_cards: 目次 `decks` の他の束を消さずに `chat:{id}` を足し、`FlashcardStore` に出る(kv はテスト用の差し替えで)。
- add_problems: assignments へ送る中身(kind・Markdown・答え)を確かめる(送信はテスト用の差し替えで)。
- 画面: チェックを外した変更は適用されない。
