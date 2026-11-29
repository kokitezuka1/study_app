# 英語の演習(毎日の英作文・和文英訳・英文和訳)仕様

2026-11-29 本人の依頼:「これから毎日英作文、英語訳、日本語訳の問題を解いていく。その土台を作って。
問題は秘書か東進から出せるように。採点は sonnet など。上に問題、下にテキストボックス。
入力中にスペルミスが指摘されないように。ミスした内容は記録し、スペルミスの単語はカードに入れる。」

方針: 新しい仕組みは作らず、既存の「問題」(PocketBase `assignments` → アプリの「問題」→
キーボードで答える `TypedAnswerScreen` → 10分ごとの `grade_job.py`(Sonnet)で採点)に、
新しい種類 **`kind = "english"`(英語の演習)** を足す。

---

## 1. データの形

### 1.1 問題(assignments の1行)

| 列 | 値 |
|---|---|
| `assignment_id` | `english-YYYYMMDD`(毎日の分)/ `english-YYYYMMDD-HHMMSS`(すぐ出した分) |
| `kind` | `english` |
| `subject` | `英語` |
| `title` | `英語の演習 11/30`(すぐ出した分は `英語の演習 11/30(秘書から)` など出どころを付ける) |
| `for_date` / `due` | その日(JST)/ その日 |
| `source` | `english_drill` |
| `status` | `new` → `in_progress` → `submitted` → `graded`(既存と同じ) |
| `content.items` | 下の題の配列(毎日の分は3題: 英作文・和文英訳・英文和訳の順) |

`content.items` の1題:

```json
{
  "no": "(1) 英作文",
  "type": "free",            // free=自由英作文 / ja2en=和文英訳 / en2ja=英文和訳
  "prompt": "問題文(free は英語の指示文、ja2en は日本語の文、en2ja は英文)",
  "words": 80,               // free だけ。目標の語数(省略可)
  "points": ["採点のポイント", "..."],   // 省略可。採点の手がかり(アプリには出さない)
  "model": "模範解答(省略可。アプリには採点後まで出さない)",
  "source": "server",        // server / secretary / toshin / manual
  "note": "出典(例: 2023 阪大外国語 第4問)。省略可"
}
```

### 1.2 問題の受け口(秘書・東進風システムから出す)

**kv `englishDrill:add:{id}`** に書けば、だれでも問題を足せる(秘書の secretaryd、東進風システム、
手動の CLI)。`{id}` は書き手が決める一意の文字列(例 `toshin-20261130-01`)。

```json
{
  "type": "ja2en", "prompt": "...", "words": 80, "points": ["..."], "model": "...",
  "source": "toshin", "note": "2023 阪大 第4問",
  "now": false,        // true: 次の見回り(10分以内)で、この1題だけの問題をすぐ出す
  "date": "2026-12-01", // 省略可。この日の毎日の分に入れる(無ければ次に作る日に入れる)
  "at": 1764400000000
}
```

サーバーは見回りのたびにこれを読み、`~/printnote-ai/english_drill/queue.json` に移して、kv の行を
`deleted = true` にする(同じものを2回入れない)。型が正しくないもの(type が3種類以外・prompt が空)は
入れずに `~/printnote-ai/english_drill/rejected.jsonl` に理由と一緒に残す。

手で入れる CLI(中身は上の kv を書くだけ):

```
python3 ~/printnote-ai/english_drill.py add --type free|ja2en|en2ja --source secretary|toshin|manual \
    --prompt "..." [--words 80] [--point "..."]... [--model "..."] [--note "..."] [--date YYYY-MM-DD] [--now]
python3 ~/printnote-ai/english_drill.py add --json 問題.json   # 上の形の配列をまとめて
```

### 1.3 毎日の分の作り方(`english_drill.py make`)

> **2026-11-29 本人の決定**: 問題は東進風システムと秘書のチャットが**すべて** `englishDrill:add:` に書く。
> 問題集(bank)で補うのは `ENGLISH_DRILL_BANK=1` のときだけ(既定は補わない。届かなかった型はその日は出さない)。
> 水土の英作文(`printnote-writing.timer`)と毎朝の英文和訳(`printnote-translation.timer`)は止めた。

- 毎朝 **3:57 JST**(予定づくり 4:00 の前)。その日の `english-YYYYMMDD` が既にあれば何もしない。
- まだ解いていない(new / in_progress)英語の演習が **3つ以上** たまっていたら作らない(たまりすぎ防止)。
- 3つの型それぞれ1題。選ぶ順:
  1. `queue.json` のその型で、`date` がその日のもの → `date` の無いもの(古い順)。秘書・東進の問題が優先。
  2. 無ければ演習用の問題集 `~/printnote-ai/english_drill/bank.json` の、まだ使っていないもの。
- `bank.json` の残りが1つの型で **3題以下** になったら、Sonnet(道具なし)に5題ずつ作ってもらって足す。
  - 難しさのめやす: 阪大外国語2次(自由英作文 80語前後、和文英訳は入試標準〜やや難、英文和訳は
    `translation_job.py` の EXAMPLE 程度)。
  - **直近30日の誤りの種類**(1.5 の記録)を渡し、弱いところを練習できる題を混ぜてもらう。
  - 最初の `bank.json` は、`writing/bank.json` と `translation/bank.json` の**まだ使っていない題を写して**作る
    (元の問題集は変えない。既存の `writing_job`・`translation_job` はそのまま動く)。
- 使った題は `bank.json` / `queue.json` に `used: "YYYY-MM-DD"` を付ける(消さない)。

### 1.4 採点(`grade_job.py` に `kind == "english"` の分岐を足す)

- モデルは既存の `GRADE_MODEL`(既定 sonnet)。画像なし、キーボードの答え(`content.typed_answers`)だけ。
- プロンプトは `english_drill.grade_prompt(row)`。熱血教師の口調(PROFILE.md の方針)。1題10点、計30点。
- 返してもらう JSON:

```json
{
  "items": [{
    "no": "(1) 英作文", "type": "free", "grade": "C", "points": 6, "correct": false,
    "your_answer": "本人の答え", "corrected": "本人の答えを最小限直したもの",
    "model": "模範解答", "review": "講評(何が良く、何が足りないか)",
    "errors": ["冠詞", "時制"],
    "mistakes": [{"kind": "spelling|grammar|vocab|usage|meaning|omission|wordcount|style",
                  "wrong": "recieve", "right": "receive", "note": "ei/ie の順"}],
    "spelling": [{"wrong": "recieve", "right": "receive", "meaning": "受け取る",
                  "sentence": "答えの中のその文(正しいつづりに直したもの)"}],
    "word_count": 74
  }],
  "score": 18, "total": 30, "weak_tags": ["冠詞"], "summary": "全体の一言"
}
```

- `spelling` は英語で答える型(free・ja2en)だけ。固有名詞・わざとの省略形は入れない。
  英文和訳の日本語の誤字は `mistakes`(kind `spelling`)には入れてよいが、`spelling`(カード用)には入れない。
- 既存と同じく各 item に `no_card: true` を付ける(一般のカードにはしない。つづりは 1.6 の束で扱う)。
- 採点のあと `english_drill.after_grade(pb, row, result, today)` を呼ぶ(1.5・1.6)。失敗しても採点結果は残す。
- 既存の `review_cycle.record_results` もこれまでどおり呼ぶ。

### 1.5 ミスの記録

`after_grade` が次の2か所に書く:

1. `~/printnote-ai/english_drill/mistakes.jsonl` — 1行1ミス:
   `{"date", "assignment_id", "no", "type", "kind", "wrong", "right", "note", "errors"}`
   (秘書・予定づくり・問題集の補充が読む)。
2. Vault の `School/03_英語/英語の演習の記録.md`(科目フォルダは `school_paths.subject_dir` で探す。
   番号つきでも無しでも動くこと)に、採点した日ごとの節を足す:

   ```
   ## 2026-11-30 英語の演習 11/30  18/30点
   - (1) 英作文 C 6/10 — 冠詞・時制
     - × recieve → ○ receive(ei/ie の順)
   - (2) 和文英訳 B 8/10 — 前置詞
   - (3) 英文和訳 B 7/10 — 意味の取り違え
   ```
   日記・成績の私的な内容は書かない(作業のミスの記録だけ)。

### 1.6 つづりを間違えた単語のカード

- 束 `spelling`(題「つづりを間違えた単語」、科目 英語、style `words`)。作り方は `lookup_deck.py` と同じ
  (kv `deck:spelling:{YYYYMM}` の月ごとの部分 + 目次 kv `decks` の `spelling`、fingerprint で変わったときだけ書く)。
- `mistakes.jsonl` の kind `spelling` で、`spelling` 欄から来たもの(英語の語)を正しいつづりごとにまとめる。
- カード1枚:
  - `id`: `spelling:{正しいつづり(小文字)}`、`kind`: `word`
  - `front`: `{意味}\n\n{文の中のその語を ____ にしたもの}`
  - `answer`: 正しいつづり
  - `point`: `× {間違えたつづり}`(複数あれば「・」でつなぐ)
  - `section`: `{最初に間違えた日} 英語の演習`(2回以上なら `(×n)`)
  - `dueFrom`: 間違えた次の日
- `after_grade` の最後に作り直す(新しい語が無ければ書かない)。

### 1.7 予定づくり(`agenda_job.py`)

- 英文和訳(kind=translation)と同じように、`kind=english` で status が new か in_progress のものを
  1日1項目、**p1** に40分で入れる(阪大2次の英語の核なので)。複数たまっていたら古いものから。

### 1.8 タイマー・台帳・記録

- systemd ユーザータイマー `printnote-english.timer`(毎日 3:57 JST、`english_drill.py make`)。
  `writing` と同じく台帳(`systems.toml`)に登録し、入口 shim 経由にする。
- kv `englishDrill:add:` の取り込みと `now: true` の問題は、`grade_job.py` の10分ごとの見回りの最初に
  `english_drill.intake(pb)` を呼んで処理する(タイマーを増やさない)。
- SERVER.md 1節に1行、6節に変更ログ、`update-live.sh`。

---

## 2. アプリ

### 2.1 Assignment(`lib/data/assignment_service.dart`)

- `kindLabel`: `'english' => '英語の演習'`。
- `englishItems`: `content.items` から `(no, type, prompt, words, note)` を読む(kind == english のとき)。
- `typedItems`: english なら `englishItems` を `(no, prompt)` にして返す(英文和訳と同じ扱い。`keyboardSuited` は true)。
- 採点前は `points`・`model` を画面に出さない。

### 2.2 キーボードで答える画面(`lib/screens/typed_answer_screen.dart`)

- **上に問題、下に入力欄**(今の題ごとのカードの形のまま)。
- **入力中のつづりの指摘・自動修正をすべて切る**(この画面の入力欄すべて。試験の練習なので):
  `autocorrect: false`、`enableSuggestions: false`、
  `spellCheckConfiguration: const SpellCheckConfiguration.disabled()`、
  `smartDashesType: SmartDashesType.disabled`、`smartQuotesType: SmartQuotesType.disabled`。
  日本語の変換(英文和訳)はそのまま使えること。
- english の題には、型の名前(英作文 / 和文英訳 / 英文和訳)と、型ごとのやり方の1行を出す:
  - free: 「英語で約{words}語で書いてください」(words が無ければ「英語で書いてください」)
  - ja2en: 「英語に訳してください」 / en2ja: 「日本語に訳してください」
- 英語で答える題(free・ja2en)は入力欄の下に語数を出す(free は `53 / 80語`)。
- 入力欄の hintText: 英語の題は「英文を入力」、英文和訳は「訳を入力」。
- 出どころ(`note`)があれば問題の下に小さく出す(例「2023 阪大外国語 第4問」)。
- 書きかけの自動保存・提出は既存のまま。

### 2.3 採点結果の表示

- 既存の「問題」の採点結果の画面で、english の各題に: 評価・点、直した答え(`corrected`)、模範解答(`model`)、
  講評(`review`)、誤りの種類(`errors`)、**ミスの一覧**(`mistakes` の「× wrong → ○ right(note)」)、
  **つづり**(`spelling` があれば「カードに入れました」と一緒に)を出す。今の表示で足りない項目だけ足す。

### 2.4 秘書の命令(アプリ側)

- 秘書がアプリ経由でも問題を出せるように、`secretary_action_defs.dart` に書く命令 `english_add`
  (引数: type, prompt, words?, points?, model?, note?, now?)を足す。中身は kv `englishDrill:add:{id}` を書くだけ
  (`source: "secretary"`)。戻す命令は同じキーを消す(取り込み前なら)。

### 2.5 テスト

- `englishItems` / `typedItems` / `kindLabel` の読み取り。
- 画面: 型の名前・やり方・語数が出る。入力欄の `autocorrect`・`enableSuggestions`・`spellCheckConfiguration` が切れている。
- 秘書の命令 `english_add` が kv の形どおりに書く。
