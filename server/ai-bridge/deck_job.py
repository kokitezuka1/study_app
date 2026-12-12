#!/usr/bin/env python3
"""教材ごとに「いちばん合う出題のしかた」を決め、カードで覚えるものはフラッシュカードの束(デッキ)にする。

1. profile: Vault の教材(*.ocr.md)を見て、教材ごとに出し方を決める(Claude に冒頭を見せる)。
   - cards    … 一問一答・単語・語法・漢字・古文の文法など、覚えるもの → フラッシュカード
   - problems … 計算・読解・記述など、手で解くもの → 問題ノート(agenda_job.py が作る)
   - both / reference(解答・採点基準など、答え合わせの材料) / none(勉強用でないもの)
   結果は kv `materialProfiles`。
2. build: cards / both の教材を、カードの形(style)に合わせてカードにする。
   - Vintage・ターゲットのような本は「<教材名> p.NNN-MMM.ocr.md」の10ページずつ、本の問題番号つき。
   - それ以外は、教材1つを2万字ほどずつに分けて作る。
   結果は kv `deck:{デッキ}:{部分}`(カード)と、目次の kv `decks`。

覚えたかどうかは、アプリが端末ごとに kv `cardProgress:{デッキ}:{端末}` に書く(契約は ~/SERVER.md 3.2)。

使い方: deck_job.py profile [--force]
        deck_job.py build [デッキ…] [--force] [--only 部分]
        deck_job.py all            (profile のあと、まだのデッキを全部作る)
長い処理なので、Claude を呼ぶたびに朝ルーチンの排他ロック(.run.lock)を取る。

使用量を抑えるため(2026-10-07):
- Claude の「考える」(拡張思考)を切る(`DECK_THINKING`、既定 0)。カードづくりでは出力の約65%が
  考える部分だった。
- 規則で作った束(ターゲット1900 は target_deck.py)と同じ教材は、AIでは作らない(RULE_BUILT)。
- ほとんど中身のない部分は、Claude を呼ばずに 0枚として記録する(毎晩呼び直さない)。
- 新しい教材(ファイルの更新が新しいもの)から作る(テスト範囲の教材が先に入る)。
- 1晩に作る部分の数は、タイマーの `--limit` で決める。
"""

from __future__ import annotations

import argparse
import datetime as dt
import fcntl
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agenda_job import CLAUDE_BIN, JST, VAULT, PocketBase, parse_json, read_text  # noqa: E402

RUN_LOCK = os.path.expanduser("~/morning-routine/.run.lock")
INDEX_KEY = "decks"
PROFILE_KEY = "materialProfiles"
DECK_MODEL = os.environ.get("DECK_MODEL", "sonnet")
# Claude の拡張思考の上限(0で切る)。カードは教材を書き写して整える作業なので、考える必要が少ない。
DECK_THINKING = os.environ.get("DECK_THINKING", "0")
PART_CHARS = 20000
# これより短い部分(見出しだけ等)は、Claude を呼ばずに 0枚とする。
MIN_PART_CHARS = 200

# MacのローカルAI(Ollama)。Macが家にあるとき、Macから張るSSHのトンネルで
# サーバーの 127.0.0.1:8093 に届く(Mac側 ~/Library/LaunchAgents/com.printnote.ollama-tunnel.plist)。
# 届くときはClaudeの代わりにこれを使う(Claudeのトークンを使わない)。
LOCAL_URL = os.environ.get("DECK_LOCAL_URL", "http://127.0.0.1:8093")
# qwen3:30b-a3b は日本語に強く、qwen2.5-coder:32b の約6倍速い(2026-10-14 同じ教材で比較。
# 読み取りの誤字の直しも正確)。ただしClaudeより誤りが残ることがある。
LOCAL_MODEL = os.environ.get("DECK_LOCAL_MODEL", "qwen3:30b-a3b")
# ローカルAIは文脈が短く遅いので、教材をこの字数ずつに分けて渡す。
LOCAL_CHARS = 5000
USE_LOCAL = False


def local_available() -> bool:
    try:
        with urllib.request.urlopen(f"{LOCAL_URL}/api/tags", timeout=5) as r:
            names = [m.get("name") for m in json.load(r).get("models", [])]
        return LOCAL_MODEL in names
    except Exception:  # noqa: BLE001 - 届かなければ使わない
        return False


def run_local(prompt: str, timeout: int = 3600) -> str:
    """ローカルAIにJSONで答えさせる。"""
    payload = {
        "model": LOCAL_MODEL, "stream": False, "format": "json",
        "messages": [{"role": "system", "content": LEAN_SYSTEM}, {"role": "user", "content": prompt}],
        "options": {"num_ctx": 16384, "temperature": 0.2},
    }
    if LOCAL_MODEL.startswith("qwen3"):
        payload["think"] = False  # 考える部分を出させない(速さ。カードの質は変わらなかった)
    body = json.dumps(payload).encode()
    req = urllib.request.Request(f"{LOCAL_URL}/api/chat", body, {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)["message"]["content"]


# 規則で作った束がある教材(AIでカードにしない)。ターゲット1900 は target_deck.py が作る `target`。
RULE_BUILT = ("英単語ターゲット1900",)

# 本(10ページずつのファイル、本の問題番号つき)。
BOOKS = {
    "vintage": {"title": "Vintage", "dir": "School/英語/Vintage", "name": "Vintage",
                "style": "grammar", "subject": "英語"},
}

CHUNK_RE = re.compile(r" p\.(\d+)-(\d+)\.ocr\.md$")

# カードの形ごとの作り方。
STYLE_RULES = {
    "grammar": """- 本の問題(番号つき。例「563 ...」)1問につき1枚。no は本の問題番号のとおり。
- front は問題文。空所は（　）、誤り指摘は下線の部分を【 】で囲む、並べかえは日本語と語句を書く。
- choices は選択肢(① などの記号は付けない)。選択肢のない問題は []。
- answer は正解(選択問題は「③ go」のように番号つき、並べかえは完成した英文)。
- point は解説の要点(語法・構文の形と意味、1〜2行)。ja は問題文の和訳(本にあれば)。
- 「重要」「整理して覚える」の熟語・語法も kind="phrase" のカードにしてよい
  (front=英語の形、answer=意味、no は "p<ページ>-<連番>")。1回15枚まで。""",
    "words": """- 見出し語1つにつき1枚。no は本の見出し語番号。
- front は英単語、answer は主な意味(2〜3個まで)。point は派生語・語法・よく出る形。
- ja は例文とその和訳(「英文 / 和訳」)。choices は []。""",
    "term": """- 一問一答。用語1つにつき1枚。front は「その用語を答えさせる問い」(説明・時代・人物・
  出来事の手がかりを入れ、答えの語そのものは書かない)。answer は用語(読みや別名があれば括弧で)。
- point は関連する人物・年代・因果などの補足(1行)。ja は空でよい。choices は []。
- 教材の太字・空欄・番号つきの重要語を中心に、テストに出そうなものを選ぶ。""",
    "cloze": """- 教材の大事な文を1文ずつ使い、キーワードを（　）にした穴埋め。front は（　）入りの文、answer は入る語。
- 1枚に空所は1〜2個まで。point は補足(1行)。choices は []。""",
    "kanji": """- 漢字の書き取り・読み1つにつき1枚。front は文(問われる部分を【 】で囲む。書き取りはカタカナのまま)、
  answer は漢字(読みの問題はひらがな)。point は意味や形の似た字の注意。choices は []。""",
    "kobun": """- 古文・漢文の暗記事項(古文単語の意味、助動詞の意味・接続・活用、敬語、句法の読みと意味など)1つにつき1枚。
- front は問い(例「助動詞『けり』の意味を2つ」「『あはれなり』の意味」「『未だ〜ず』の読みと意味」)。
- answer は答え。point は見分け方・例文。ja は例文の訳(あれば)。choices は []。""",
    "pronunciation": """- 発音・アクセント1問につき1枚。front は問い(単語と、問われている部分)、answer は答え(発音記号や
  強く読む位置)。choices は選択肢があれば。point は規則(1行)。""",
    "qa": """- 教材の問いと答えの組1つにつき1枚(用語・定義・短い答えのもの)。front は問い、answer は答え。
- 長い計算・記述が必要なものは入れない。choices は選択肢があれば。point は補足(1行)。""",
}


# カードづくりは道具を使わない。Claude Code の既定の長い指示・道具・コネクタの定義を載せると、
# 1回あたり約2万トークン余分に使う(2026-10-11 計測: 21,000 → 500)ので、すべて外して呼ぶ。
LEAN_SYSTEM = "あなたは高校生の教材を整理するアシスタントです。指示された形式のJSONだけを出力します。"


def run_claude(prompt: str, tools=None, timeout: int = 900, model: str | None = None) -> str:
    args = [CLAUDE_BIN, "-p", prompt, "--model", model or DECK_MODEL,
            "--output-format", "json", "--max-turns", "1",
            "--tools", "", "--strict-mcp-config", "--disable-slash-commands",
            "--system-prompt", LEAN_SYSTEM]
    proc = subprocess.run(args, capture_output=True, text=True, timeout=timeout, cwd="/tmp")
    if proc.returncode != 0:
        raise RuntimeError(f"Claude が失敗しました: {(proc.stderr or proc.stdout)[-400:]}")
    try:
        return str(json.loads(proc.stdout).get("result") or "")
    except json.JSONDecodeError:
        return proc.stdout


class RateLimited(RuntimeError):
    """Claude の利用上限に当たった(このあとも失敗し続けるので、その回は止める)。"""


class Budget:
    """1回に Claude を呼ぶ回数の上限(本人の利用枠を使い切らないため)。"""

    def __init__(self, limit: int) -> None:
        self.left = limit

    def take(self) -> bool:
        if self.left <= 0:
            return False
        self.left -= 1
        return True


BUDGET = Budget(10 ** 9)


# ---------------------------------------------------------------- 教材

def rel(path: str) -> str:
    return os.path.relpath(path, VAULT)


def book_chunks(deck: str) -> list[tuple[int, int, str]]:
    conf = BOOKS[deck]
    out = []
    for path in glob.glob(os.path.join(VAULT, conf["dir"], f"{conf['name']} p.*.ocr.md")):
        m = CHUNK_RE.search(path)
        if m:
            out.append((int(m.group(1)), int(m.group(2)), path))
    return sorted(out)


def book_dirs() -> list[str]:
    return [os.path.join(VAULT, c["dir"]) for d, c in BOOKS.items() if book_chunks(d)]


def in_book(path: str) -> bool:
    return any(path.startswith(d + os.sep) for d in book_dirs())


def material_files() -> list[str]:
    """本以外の教材。同じ名前・同じ大きさのもの(コピー)は1つにまとめる。"""
    seen, out = set(), []
    for path in sorted(glob.glob(os.path.join(VAULT, "School", "**", "*.ocr.md"), recursive=True),
                       key=lambda p: (p.count(os.sep), p)):
        r = rel(path)
        if "成績・テスト結果" in r or in_book(path):
            continue
        sig = (os.path.basename(path), os.path.getsize(path))
        if sig in seen:
            continue
        seen.add(sig)
        out.append(path)
    return sorted(out)


def material_deck_id(path: str) -> str:
    return "m" + hashlib.sha1(rel(path).encode()).hexdigest()[:8]


def split_parts(text: str, size: int = PART_CHARS) -> list[str]:
    """見出しや空行の切れ目で、だいたい size 字ずつに分ける。"""
    parts, buf = [], ""
    for block in re.split(r"(?=\n#{1,3} )|\n\s*\n", text):
        if len(buf) + len(block) > size and buf.strip():
            parts.append(buf)
            buf = ""
        buf += block + "\n\n"
    if buf.strip():
        parts.append(buf)
    return parts or [text]


def strip_header(text: str) -> str:
    return re.sub(r"^<!--.*?-->\s*", "", text, flags=re.S)


# ---------------------------------------------------------------- 出し方を決める

def profile(pb: PocketBase, force: bool = False) -> dict:
    stored = pb.kv(PROFILE_KEY) or {}
    known = stored.get("materials") if isinstance(stored.get("materials"), dict) else {}
    files = material_files()
    todo = []
    for path in files:
        r = rel(path)
        old = known.get(r)
        if force or not isinstance(old, dict) or old.get("size") != os.path.getsize(path):
            todo.append(path)
    # 一度に見せる量を抑えて、20件ずつ決める(ローカルAIは5件ずつ)。
    step = 5 if USE_LOCAL else 20
    for i in range(0, len(todo), step):
        batch = todo[i:i + step]
        listing = []
        for n, path in enumerate(batch, start=1):
            head = strip_header(read_text(path, 1800))
            listing.append(f"===== #{n} {rel(path)}({os.path.getsize(path) // 1000}k字) =====\n{head}")
        prompt = f"""高校2年生の勉強の教材(スキャンを文字に起こしたもの)が並んでいます。教材ごとに、
いちばん身につく練習のしかたを決めてください。
- use: "cards"(覚えるもの → フラッシュカード) / "problems"(計算・読解・記述など手で解くもの → 書き込める問題ノート) /
  "both"(両方に向く) / "reference"(解答・採点基準・答案など、答え合わせの材料) / "none"(勉強と関係ないもの。行事・お知らせ・手紙など)
  教科の内容(教科書の本文・まとめ・問題集)なら、短い冒頭しか見えなくても none にせず、cards / problems / both のどれかにする
  (まとめプリント→cards、教科書の評論・小説・古文の本文→problems(読解)、問題集→problems か both)。
- style(cards・both のとき): {" / ".join(STYLE_RULES)} のどれか
  (grammar=英語の文法・語法の問題, words=英単語, term=用語の一問一答(世界史・地理・情報など),
   cloze=大事な文の穴埋め, kanji=漢字, kobun=古文・漢文の暗記事項, pronunciation=発音・アクセント, qa=問いと答えの組)
- problem_style(problems・both のとき): 問題ノートの作り方を1文で
  (例「途中式を書く余白を大きく取った計算問題」「本文を載せ、記述の解答欄を付けた読解問題」)
- subject: 教科(英語・数学・国語・世界史・化学・地理・情報など)、title: 短い名前
次のJSONだけを出力する:
{{"materials": [{{"n": 1, "use": "cards", "style": "term", "problem_style": "", "subject": "世界史", "title": "福本プリント 第11章", "reason": "短く"}}]}}

{chr(10).join(listing)}
"""
        if USE_LOCAL:
            data = parse_json(run_local(prompt))
        else:
            with run_lock():
                data = parse_json(run_claude(prompt, None, timeout=600, model=DECK_MODEL))
        for row in data.get("materials") or []:
            try:
                path = batch[int(row.get("n")) - 1]
            except (TypeError, ValueError, IndexError):
                continue
            use = str(row.get("use") or "none")
            style = str(row.get("style") or "")
            known[rel(path)] = {
                "use": use if use in ("cards", "problems", "both", "reference", "none") else "none",
                "style": style if style in STYLE_RULES else ("qa" if use in ("cards", "both") else ""),
                "problem_style": str(row.get("problem_style") or "")[:200],
                "subject": str(row.get("subject") or "")[:20],
                "title": str(row.get("title") or os.path.basename(path))[:60],
                "reason": str(row.get("reason") or "")[:120],
                "size": os.path.getsize(path),
                "deck": material_deck_id(path),
            }
        print(f"profiled {min(i + step, len(todo))}/{len(todo)}", flush=True)
    live = {rel(p) for p in files}
    known = {k: v for k, v in known.items() if k in live}
    stored = {"materials": known, "updated": dt.datetime.now(JST).isoformat(timespec="seconds")}
    pb.put_kv(PROFILE_KEY, stored)
    return known


# ---------------------------------------------------------------- カードを作る

class run_lock:
    """朝ルーチンと同時に Claude を動かさないため、.run.lock を取る(空くまで待つ)。"""

    def __enter__(self):
        os.makedirs(os.path.dirname(RUN_LOCK), exist_ok=True)
        self.f = open(RUN_LOCK, "a")
        fcntl.flock(self.f, fcntl.LOCK_EX)
        return self

    def __exit__(self, *exc):
        fcntl.flock(self.f, fcntl.LOCK_UN)
        self.f.close()


def card_prompt(title: str, style: str, where: str, text: str) -> str:
    return f"""次は教材「{title}」の{where}を、スキャンから自動で文字に起こしたものです
(誤字・記号の化け・段組みの混ざりがあります)。これを暗記用のフラッシュカードにしてください。
{STYLE_RULES[style]}
- 読み取りの誤字は文脈から直す。読み取れず復元できないものは入れない。教材に無いことを作らない。
- 答えが教材に書かれていない問いは、確実に分かるものだけ答えを書き、自信がなければ入れない。
- page は印刷のページ番号(分かれば、無ければ 0)。section は見出し(分かれば)。
次のJSONだけを出力する(前置き不要):
{{"cards": [{{"no": "", "page": 0, "section": "", "kind": "",
             "front": "", "choices": [], "answer": "", "point": "", "ja": ""}}]}}
kind は choice / fill / error / order / phrase / word / term / cloze / kanji / kobun / qa のどれか。
空の項目(""・[]・0)は書かずに省く。section は見出しが変わったカードにだけ書けばよい。

{text}
"""


def clean_card(card_id: str, raw: dict, no: str) -> dict | None:
    if not isinstance(raw, dict):
        return None
    front = str(raw.get("front") or "").strip()
    answer = str(raw.get("answer") or "").strip()
    if not front or not answer:
        return None
    try:
        page = int(raw.get("page") or 0)
    except (TypeError, ValueError):
        page = 0
    choices = raw.get("choices") if isinstance(raw.get("choices"), list) else []
    return {
        "id": card_id,
        "no": no,
        "page": page,
        "section": str(raw.get("section") or "").strip()[:80],
        "kind": str(raw.get("kind") or "").strip()[:10],
        "front": front[:1200],
        "choices": [str(c).strip()[:200] for c in choices if str(c).strip()][:8],
        "answer": answer[:600],
        "point": str(raw.get("point") or "").strip()[:800],
        "ja": str(raw.get("ja") or "").strip()[:600],
    }


def make_cards(deck: str, part: str, title: str, style: str, where: str, text: str,
               book: bool, page_range: tuple[int, int] | None = None) -> list[dict]:
    if len(text.strip()) < MIN_PART_CHARS:
        return []
    raws: list = []
    if USE_LOCAL:
        # ローカルAI: 短く分けて順に作り、まとめて1つの部分にする。
        for chunk in split_parts(text, LOCAL_CHARS):
            if len(chunk.strip()) < MIN_PART_CHARS:
                continue
            answer = run_local(card_prompt(title, style, where, chunk))
            try:
                raws += parse_json(answer).get("cards") or []
            except RuntimeError:
                print(f"{deck} [{part}] ローカルAIの答えにJSONがない: {answer.strip()[:120]!r}", flush=True)
    else:
        try:
            with run_lock():
                answer = run_claude(card_prompt(title, style, where, text), None,
                                    timeout=1200, model=DECK_MODEL)
        except RuntimeError as error:
            if re.search(r"429|limit", str(error)):
                raise RateLimited(str(error)[-200:]) from error
            raise
        try:
            raws = parse_json(answer).get("cards") or []
        except RuntimeError:
            # 読み取りが崩れていてカードにできない、とClaudeが答えた。毎晩呼び直さないよう0枚にする
            # (教材を読み直して中身が変われば、build_material が作り直す)。
            print(f"{deck} [{part}] カードにできない: {answer.strip()[:160]!r}", flush=True)
            return []
    return shape_cards(deck, part, raws, book, text, page_range)


# 本の問題番号で数える種類(本の問題1問=1枚)。これ以外(見返しの単語・発音など)は、
# 同じ数字でも問題番号とは別の通し番号なので、番号・id を分ける。
PROBLEM_KINDS = ("", "choice", "fill", "error", "order", "qa")
PAGE_HEAD_RE = re.compile(r"^#{1,3}\s*p\.\s*(\d{1,4})\s*$", re.M)


def page_blocks(text: str) -> list[tuple[int, str]]:
    """「## p.20」の見出しで区切った (ページ, そのページの文字)。見出しが無ければ []。"""
    heads = list(PAGE_HEAD_RE.finditer(text))
    return [(int(m.group(1)), text[m.end(): heads[i + 1].start() if i + 1 < len(heads) else len(text)])
            for i, m in enumerate(heads)]


def _squash(s: str) -> str:
    return re.sub(r"[\s（）()【】「」『』、。,.　]+", "", s)


def locate_page(blocks: list[tuple[int, str]], no: str, front: str, answer: str = "") -> int | None:
    """教材の「## p.N」から、カードが載っているページを探す。1つに決まらなければ None。

    手がかりの順: 行の頭の問題番号 → 問題文の書き出し → 答えの語(一問一答は答えが教材の太字)。
    """
    if not blocks:
        return None
    if no.isdigit():
        # 行の頭に問題番号(「563 」「563.」「(563)」など)があるページ。
        pat = re.compile(rf"(?m)^\s*[（(]?0*{no}(?!\d)[)）.．:：]?(?=\s|$|[^\d])")
        hits = [page for page, body in blocks if pat.search(body)]
        if len(hits) == 1:
            return hits[0]
    squashed = [(page, _squash(body)) for page, body in blocks]
    keys = [_squash(front)[:12], _squash(re.sub(r"[（(][^）)]*[）)]", "", answer))[:12]]
    for key, least in zip(keys, (6, 2)):
        if len(key) >= least:
            hits = [page for page, body in squashed if key in body]
            if len(hits) == 1:
                return hits[0]
    return None


def shape_cards(deck: str, part: str, raws: list, book: bool, text: str = "",
                page_range: tuple[int, int] | None = None) -> list[dict]:
    """AIが出したカードを、番号・id・ページを整えてアプリに出す形にする。

    ページはAIの答えより、教材の「## p.N」の見出しを信じる(2026-12-12)。前は範囲の外の
    ページを部分の最初のページにしていたため、見返しの単語112枚がまとめて「p.610」になった。
    """
    blocks = page_blocks(text)
    known_pages = {page for page, _ in blocks}
    cards, seen, section, last_page = [], set(), "", 0
    for n, raw in enumerate(raws, start=1):
        if not isinstance(raw, dict):
            continue
        # 出力を短くするため、見出しは変わったカードにだけ書かせている。前のカードから引き継ぐ。
        section = str(raw.get("section") or "").strip() or section
        raw["section"] = section
        given = str(raw.get("no") or "").strip()
        kind = str(raw.get("kind") or "").strip()[:10]
        if book and given and given.isdigit() and kind not in PROBLEM_KINDS:
            # 見返しの単語の「7」と問題7を同じカード(同じ覚え具合)にしない。
            no, card_id = f"{kind}-{given}", f"{deck}:{kind}:{given}"
        elif book and given:
            no, card_id = given, f"{deck}:{given}"
        else:
            no, card_id = str(n), f"{deck}:{part}:{n}"
        card = clean_card(card_id, raw, no)
        if card is None or card["id"] in seen:
            continue
        found = locate_page(blocks, given, card["front"], card["answer"])
        if found is not None:
            card["page"] = found
        elif blocks and card["page"] not in known_pages:
            # 教材に無いページ。前のカードのページ(並びは教材の順)にする。分からなければ 0。
            card["page"] = last_page
        elif page_range and not page_range[0] <= card["page"] <= page_range[1]:
            card["page"] = last_page or page_range[0]
        if card["page"]:
            last_page = card["page"]
        seen.add(card["id"])
        cards.append(card)
    return cards


# ---------------------------------------------------------------- ローカルAIのカードをClaudeで確かめる

# ローカルAIで作ったカードは、まず下書きにし、Claudeが教材と照らして直してからアプリに出す
# (本人の希望 2026-10-14: ローカルAIは事実の誤りが残るため)。Claudeは直す所だけを書くので、
# 作り直すより出力がずっと少ない。上限などで確かめられなかった下書きは、次の回に確かめる。
DRAFT_DIR = os.path.expanduser("~/printnote-ai/deck-drafts")
REVIEW_BLOCKED = False


def draft_path(deck: str, part: str) -> str:
    return os.path.join(DRAFT_DIR, f"{deck}__{part}.json")


def draft_parts(deck: str) -> set[str]:
    out = set()
    for path in glob.glob(os.path.join(DRAFT_DIR, f"{deck}__*.json")):
        out.add(os.path.basename(path)[len(deck) + 2:-5])
    return out


def review_prompt(title: str, text: str, cards: list[dict]) -> str:
    listing = "\n".join(
        f"{n}. 問: {c['front']} / 答: {c['answer']}"
        + (f" / 補足: {c['point'][:120]}" if c.get("point") else "")
        for n, c in enumerate(cards, start=1))
    return f"""次は教材「{title}」(スキャンから文字に起こしたもの)と、別のAIがそこから作った暗記カードです。
教材と、確かな知識の両方で1枚ずつ確かめ、誤りだけを直してください。高校生がこのまま覚えるので、正確さが最優先です。
- 正しいカードは何も書かない。
- 直すカードは fix に、番号と、直す項目(front / answer / point)だけを書く。
- 誤りで直しようがない・教材と関係ない・問いと答えがかみ合わない・答えが一つに決まらないカードは drop に番号を書く。
- 新しいカードは足さない。
次のJSONだけを出力する: {{"fix": [{{"n": 3, "answer": "..."}}], "drop": [5]}}

教材:
{text}

カード:
{listing}
"""


def review_cards(title: str, text: str, cards: list[dict]) -> tuple[list[dict], int, int]:
    """Claudeで確かめて直したカードと、直した数・外した数。"""
    if not cards:
        return cards, 0, 0
    try:
        with run_lock():
            answer = run_claude(review_prompt(title, text, cards), None, timeout=1200, model=DECK_MODEL)
    except RuntimeError as error:
        if re.search(r"429|limit", str(error)):
            raise RateLimited(str(error)[-200:]) from error
        raise
    data = parse_json(answer)
    drop = {int(n) for n in data.get("drop") or [] if str(n).isdigit()}
    fixed = 0
    for item in data.get("fix") or []:
        try:
            n = int(item.get("n"))
        except (TypeError, ValueError, AttributeError):
            continue
        if not 1 <= n <= len(cards):
            continue
        card = cards[n - 1]
        for key, limit in (("front", 1200), ("answer", 600), ("point", 800)):
            if isinstance(item.get(key), str) and item[key].strip():
                card[key] = item[key].strip()[:limit]
        fixed += 1
    kept = [c for n, c in enumerate(cards, start=1) if n not in drop]
    return kept, fixed, len(cards) - len(kept)


def review_draft(pb: PocketBase, path: str) -> None:
    with open(path, encoding="utf-8") as f:
        draft = json.load(f)
    cards, fixed, dropped = review_cards(draft["title"], draft["text"], draft["cards"])
    save_part(pb, draft["deck"], draft["meta"], draft["part"], cards,
              {**draft["extra"], "made": "local+review"})
    os.remove(path)
    print(f"{draft['deck']} [{draft['part']}] Claudeで確認: {len(cards)}枚(直した{fixed}・外した{dropped})",
          flush=True)


def review_pending(pb: PocketBase) -> None:
    """確かめていない下書きを、古いものから確かめる。上限に当たったらやめる。"""
    global REVIEW_BLOCKED
    for path in sorted(glob.glob(os.path.join(DRAFT_DIR, "*.json")), key=os.path.getmtime):
        if REVIEW_BLOCKED:
            return
        try:
            review_draft(pb, path)
        except RateLimited as error:
            REVIEW_BLOCKED = True
            print(f"Claudeの上限で確認を後回しにします: {error}", file=sys.stderr, flush=True)
        except Exception as error:  # noqa: BLE001 - 次の下書きへ
            print(f"draft review failed ({os.path.basename(path)}): {error}", file=sys.stderr, flush=True)


def finish_part(pb: PocketBase, deck: str, meta: dict, part: str, cards: list[dict],
                extra: dict, title: str, text: str) -> str:
    """作ったカードを保存する。ローカルAIのカードは下書きにして、Claudeで確かめてから保存する。"""
    if not USE_LOCAL:
        save_part(pb, deck, meta, part, cards, extra)
        return f"{len(cards)} cards"
    os.makedirs(DRAFT_DIR, exist_ok=True)
    path = draft_path(deck, part)
    with open(path, "w", encoding="utf-8") as f:
        json.dump({"deck": deck, "part": part, "meta": meta, "extra": extra, "cards": cards,
                   "title": title, "text": text}, f, ensure_ascii=False)
    if not REVIEW_BLOCKED:
        review_pending(pb)
    return f"{len(cards)} cards (ローカルAI" + ("、確認待ち)" if os.path.exists(path) else "、Claudeで確認済み)")


def number(no: str) -> int | None:
    return int(no) if no.isdigit() else None


def save_part(pb: PocketBase, deck: str, meta: dict, part: str, cards: list[dict],
              extra: dict) -> None:
    pb.put_kv(f"deck:{deck}:{part}", {
        "deck": deck, "part": part, "cards": cards, "builtAt": int(time.time() * 1000), **extra,
    })
    index = pb.kv(INDEX_KEY) or {}
    entry = index.get(deck) if isinstance(index.get(deck), dict) else {}
    entry.update(meta)
    parts = entry.get("parts") if isinstance(entry.get("parts"), dict) else {}
    nos = [n for n in (number(c["no"]) for c in cards) if n is not None]
    parts[part] = {**extra, "count": len(cards),
                   "noFrom": min(nos) if nos and meta.get("book") else None,
                   "noTo": max(nos) if nos and meta.get("book") else None,
                   "sections": sorted({c["section"] for c in cards if c["section"]})[:12]}
    entry["parts"] = parts
    entry["count"] = sum(p.get("count", 0) for p in parts.values())
    entry["updated"] = dt.datetime.now(JST).isoformat(timespec="seconds")
    index[deck] = entry
    pb.put_kv(INDEX_KEY, index)


def build_book(pb: PocketBase, deck: str, force: bool, only: str | None,
               pages: tuple[int, int] | None = None) -> int:
    conf = BOOKS[deck]
    meta = {"title": conf["title"], "style": conf["style"], "subject": conf["subject"],
            "book": True, "source": conf["dir"]}
    done = set(((pb.kv(INDEX_KEY) or {}).get(deck) or {}).get("parts") or {}) | draft_parts(deck)
    failed = 0
    for start, end, path in book_chunks(deck):
        part = str(start)
        if (only and part != only) or (part in done and not force and not only):
            continue
        if pages and not pages[0] <= start <= pages[1]:
            continue
        if not BUDGET.take():
            return failed
        text = read_text(path, 60000)
        try:
            cards = make_cards(deck, part, conf["title"], conf["style"], f" p.{start}-{end}",
                               text, True, (start, end))
        except RateLimited:
            raise
        except Exception as error:  # noqa: BLE001 - 次へ進む
            print(f"{deck} p.{start}-{end} failed: {error}", file=sys.stderr, flush=True)
            failed += 1
            continue
        result = finish_part(pb, deck, meta, part, cards, {"from": start, "to": end, "by": "page"},
                             conf["title"], text)
        print(f"{deck} p.{start}-{end}: {result}", flush=True)
    return failed


def build_material(pb: PocketBase, path: str, prof: dict, force: bool, only: str | None) -> int:
    deck = prof["deck"]
    size = os.path.getsize(path)
    meta = {"title": prof["title"], "style": prof["style"], "subject": prof["subject"],
            "book": False, "source": rel(path)}
    # 作ってある部分。教材が読み直されて大きさが変わった部分だけ作り直す(srcSize)。
    built = ((pb.kv(INDEX_KEY) or {}).get(deck) or {}).get("parts") or {}
    done = {k for k, v in built.items()
            if not isinstance(v, dict) or v.get("srcSize") in (None, size)} | draft_parts(deck)
    parts = split_parts(strip_header(read_text(path, 400000)))
    failed = 0
    for i, text in enumerate(parts):
        part = str(i)
        if (only and part != only) or (part in done and not force and not only):
            continue
        where = f"(全{len(parts)}部分のうち{i + 1}番目)" if len(parts) > 1 else ""
        if not BUDGET.take():
            return failed
        try:
            cards = make_cards(deck, part, prof["title"], prof["style"], where, text, False)
        except RateLimited:
            raise
        except Exception as error:  # noqa: BLE001
            print(f"{deck} {rel(path)} [{part}] failed: {error}", file=sys.stderr, flush=True)
            failed += 1
            continue
        result = finish_part(pb, deck, meta, part, cards,
                             {"from": i, "to": i, "by": "part", "srcSize": size}, prof["title"], text)
        print(f"{deck} {prof['title']} [{i + 1}/{len(parts)}]: {result}", flush=True)
    return failed


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=["profile", "build", "all"])
    parser.add_argument("decks", nargs="*", help="vintage / target / mXXXXXXXX(省略で全部)")
    parser.add_argument("--force", action="store_true", help="作ってあるものも作り直す")
    parser.add_argument("--only", default=None, help="この部分(本は始まりのページ)だけ")
    parser.add_argument("--pages", default="", help="本はこのページ範囲だけ(例 230-299)")
    parser.add_argument("--limit", type=int, default=0, help="Claude を呼ぶ回数の上限(0で無制限)")
    parser.add_argument("--local-only", action="store_true",
                        help="MacのローカルAIが使えるときだけ作る(使えなければ何もしない)")
    parser.add_argument("--no-local", action="store_true", help="ローカルAIを使わず Claude で作る")
    args = parser.parse_args()
    global USE_LOCAL
    USE_LOCAL = not args.no_local and local_available()
    if args.local_only and not USE_LOCAL:
        # 作るのは休むが、前の回に確かめられなかった下書きがあれば、Claudeで確かめる。
        if glob.glob(os.path.join(DRAFT_DIR, "*.json")):
            review_pending(PocketBase())
        print(f"{dt.datetime.now(JST):%m/%d %H:%M} MacのローカルAIに届かないので、今回は作りません", flush=True)
        return 0
    print(f"{dt.datetime.now(JST):%m/%d %H:%M} "
          f"{'ローカルAI ' + LOCAL_MODEL if USE_LOCAL else 'Claude ' + DECK_MODEL} で作ります", flush=True)
    if args.limit:
        BUDGET.left = args.limit
    # run_claude(agenda_job)は環境を引き継いで claude を起動する。
    os.environ["MAX_THINKING_TOKENS"] = DECK_THINKING
    pages = tuple(int(x) for x in args.pages.split("-")) if args.pages else None

    pb = PocketBase()
    review_pending(pb)
    if args.command == "profile":
        profile(pb, args.force)
        return 0
    profiles = profile(pb) if args.command == "all" else \
        ((pb.kv(PROFILE_KEY) or {}).get("materials") or {})
    by_deck = {p["deck"]: (k, p) for k, p in profiles.items()
               if isinstance(p, dict) and p.get("use") in ("cards", "both")
               and not any(name in k for name in RULE_BUILT)}

    def newest_first(deck: str) -> float:
        try:
            return -os.path.getmtime(os.path.join(VAULT, by_deck[deck][0]))
        except OSError:
            return 0.0

    wanted = args.decks or [d for d in BOOKS if book_chunks(d)] + sorted(by_deck, key=newest_first)
    failed = 0
    try:
        for deck in wanted:
            if deck in BOOKS:
                failed += build_book(pb, deck, args.force, args.only, pages)
            elif deck in by_deck:
                r, prof = by_deck[deck]
                failed += build_material(pb, os.path.join(VAULT, r), prof, args.force, args.only)
            else:
                print(f"{deck}: カードにする教材ではありません", file=sys.stderr)
    except RateLimited as error:
        print(f"Claude の利用上限に当たったので止めます: {error}", file=sys.stderr, flush=True)
        return 0
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
