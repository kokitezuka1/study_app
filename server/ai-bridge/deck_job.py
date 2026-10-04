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
"""

from __future__ import annotations

import argparse
import datetime as dt
import fcntl
import glob
import hashlib
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agenda_job import JST, VAULT, PocketBase, parse_json, read_text, run_claude  # noqa: E402

RUN_LOCK = os.path.expanduser("~/morning-routine/.run.lock")
INDEX_KEY = "decks"
PROFILE_KEY = "materialProfiles"
DECK_MODEL = os.environ.get("DECK_MODEL", "sonnet")
PART_CHARS = 20000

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
    # 一度に見せる量を抑えて、20件ずつ決める。
    for i in range(0, len(todo), 20):
        batch = todo[i:i + 20]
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
        print(f"profiled {min(i + 20, len(todo))}/{len(todo)}", flush=True)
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
    try:
        with run_lock():
            answer = run_claude(card_prompt(title, style, where, text), None,
                                timeout=1200, model=DECK_MODEL)
    except RuntimeError as error:
        if re.search(r"429|limit", str(error)):
            raise RateLimited(str(error)[-200:]) from error
        raise
    data = parse_json(answer)
    cards, seen = [], set()
    for n, raw in enumerate(data.get("cards") or [], start=1):
        if not isinstance(raw, dict):
            continue
        given = str(raw.get("no") or "").strip()
        no = given if book and given else str(n)
        card_id = f"{deck}:{no}" if book and given else f"{deck}:{part}:{n}"
        card = clean_card(card_id, raw, no)
        if card is None or card["id"] in seen:
            continue
        if page_range and not page_range[0] <= card["page"] <= page_range[1]:
            card["page"] = page_range[0]
        seen.add(card["id"])
        cards.append(card)
    return cards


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
    done = set(((pb.kv(INDEX_KEY) or {}).get(deck) or {}).get("parts") or {})
    failed = 0
    for start, end, path in book_chunks(deck):
        part = str(start)
        if (only and part != only) or (part in done and not force and not only):
            continue
        if pages and not pages[0] <= start <= pages[1]:
            continue
        if not BUDGET.take():
            return failed
        try:
            cards = make_cards(deck, part, conf["title"], conf["style"], f" p.{start}-{end}",
                               read_text(path, 60000), True, (start, end))
        except RateLimited:
            raise
        except Exception as error:  # noqa: BLE001 - 次へ進む
            print(f"{deck} p.{start}-{end} failed: {error}", file=sys.stderr, flush=True)
            failed += 1
            continue
        save_part(pb, deck, meta, part, cards, {"from": start, "to": end, "by": "page"})
        print(f"{deck} p.{start}-{end}: {len(cards)} cards", flush=True)
    return failed


def build_material(pb: PocketBase, path: str, prof: dict, force: bool, only: str | None) -> int:
    deck = prof["deck"]
    meta = {"title": prof["title"], "style": prof["style"], "subject": prof["subject"],
            "book": False, "source": rel(path)}
    done = set(((pb.kv(INDEX_KEY) or {}).get(deck) or {}).get("parts") or {})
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
        save_part(pb, deck, meta, part, cards, {"from": i, "to": i, "by": "part"})
        print(f"{deck} {prof['title']} [{i + 1}/{len(parts)}]: {len(cards)} cards", flush=True)
    return failed


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=["profile", "build", "all"])
    parser.add_argument("decks", nargs="*", help="vintage / target / mXXXXXXXX(省略で全部)")
    parser.add_argument("--force", action="store_true", help="作ってあるものも作り直す")
    parser.add_argument("--only", default=None, help="この部分(本は始まりのページ)だけ")
    parser.add_argument("--pages", default="", help="本はこのページ範囲だけ(例 230-299)")
    parser.add_argument("--limit", type=int, default=0, help="Claude を呼ぶ回数の上限(0で無制限)")
    args = parser.parse_args()
    if args.limit:
        BUDGET.left = args.limit
    pages = tuple(int(x) for x in args.pages.split("-")) if args.pages else None

    pb = PocketBase()
    if args.command == "profile":
        profile(pb, args.force)
        return 0
    profiles = profile(pb) if args.command == "all" else \
        ((pb.kv(PROFILE_KEY) or {}).get("materials") or {})
    by_deck = {p["deck"]: (k, p) for k, p in profiles.items()
               if isinstance(p, dict) and p.get("use") in ("cards", "both")}
    wanted = args.decks or [d for d in BOOKS if book_chunks(d)] + sorted(by_deck)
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
