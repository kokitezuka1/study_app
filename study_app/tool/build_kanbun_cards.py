#!/usr/bin/env python3
"""dump_kanbun_grammar.dart の JSON から漢文の句形カードを作り、
home-server/printnote-ai/kanbun_grammar_deck.py の CARDS_JSON(マーカーの間)に埋め込む。
  dart run tool/dump_kanbun_grammar.dart > /tmp/kanbun.json
  python3 tool/build_kanbun_cards.py /tmp/kanbun.json [出力先の kanbun_grammar_deck.py]
"""
import json, os, re, sys

SRC = json.load(open(sys.argv[1], encoding="utf-8"))
TARGET = sys.argv[2] if len(sys.argv) > 2 else os.path.expanduser(
    "~/dev/home-server/printnote-ai/kanbun_grammar_deck.py")

PART_OF = {
    "再読文字": "saidoku", "否定": "hitei", "疑問・反語・詠嘆": "gimon-hango",
    "使役・受身": "shieki-ukemi", "比較・選択": "hikaku-sentaku",
    "その他の句形": "sonota", "置き字・返読文字": "okiji-henyomi", "重要語の読み": "juyogo",
}
cards = {p: [] for p in PART_OF.values()}
seen_id, seen_front = set(), {}


def add(part, cid, section, kind, front, answer, point="", choices=None):
    cid = f"kanbun-grammar:{cid}"
    assert cid not in seen_id, cid
    seen_id.add(cid)
    assert front not in seen_front, f"同じ問い: {front} ({cid} / {seen_front.get(front)})"
    seen_front[front] = cid
    cards[part].append({"id": cid, "no": "", "page": 0, "section": section, "kind": kind,
                        "front": front, "choices": choices or [], "answer": answer,
                        "point": point, "ja": ""})


PLACEHOLDER = re.compile(r"[A-C〜]")
SUMMARY = {"再読文字のまとめ": "再読文字(未・将・且・当・応・宜・須・猶・盍)の読みと訳は?",
           "置き字のまとめ": "置き字(而・於・于・乎・矣・焉・也)は、それぞれどう扱う?",
           "返読文字のまとめ": "返読文字(有・無・難・易・可・足・所・為・与・自・従・雖・欲・不・非)の読みは?"}

pools = {p: [] for p in cards}  # 4択の選択肢用: (entry title, 訳, 句形)
for e in SRC:
    if e["title"] in SUMMARY:
        continue
    f = e["tables"][0]["rows"][0]
    pools[PART_OF[e["category"]]].append((e["title"], f[2], f[0]))
all_pool = [x for v in pools.values() for x in v]

idx = 0
for e in SRC:
    part, title = PART_OF[e["category"]], e["title"]
    sec = e["category"]
    forms = e["tables"][0]["rows"]
    exs = e["tables"][1]["rows"] if len(e["tables"]) > 1 else []
    if title in SUMMARY:
        add(part, f"{title}:list", sec, "qa", SUMMARY[title],
            "\n".join(f"{r[0]}　{r[1]}　({r[2]})" for r in forms))
        for n in e["notes"][:1]:
            pass
        continue
    for i, r in enumerate(forms):
        form, yomi, yaku = r
        q = "読みと訳" if not PLACEHOLDER.search(form) else "書き下しと訳"
        add(part, f"{title}:f{i}", sec, "qa", f"「{form}」の{q}は?", f"{yomi}\n{yaku}",
            f"分類: {title}")
    for i, r in enumerate(exs):
        if f"「{r[0]}」を書き下して訳すと?" in seen_front:
            continue  # 別の項目にも出る同じ例文は、最初の1枚だけ
        add(part, f"{title}:e{i}", sec, "qa", f"「{r[0]}」を書き下して訳すと?", f"{r[1]}\n{r[2]}",
            f"分類: {title}")
    # 4択: 先頭の句形の訳(他の項目の訳から3つ)
    form, yomi, yaku = forms[0]
    cand, used = [], {yaku}
    pool = [x for x in pools[part] if x[0] != title] + [x for x in all_pool if x[0] != title and x not in pools[part]]
    k = idx * 5
    for j in range(len(pool)):
        y = pool[(k + j * 3) % len(pool)][1]
        if y not in used and yaku not in y and y not in yaku:
            used.add(y)
            cand.append(y)
        if len(cand) == 3:
            break
    assert len(cand) == 3, title
    ch = cand + [yaku]
    rot = idx % 4
    ch = ch[rot:] + ch[:rot]
    add(part, f"{title}:choice", sec, "choice", f"「{form}」({yomi})の訳し方はどれ?", yaku,
        f"分類: {title}", choices=ch)
    idx += 1
    if e["notes"] and e["category"] != "置き字・返読文字":  # 件数を抑えるため
        add(part, f"{title}:note", sec, "qa", f"「{title}」で気をつけることは?",
            "\n".join(e["notes"]))

json.dump(cards, open(TARGET + ".cards.json", "w"), ensure_ascii=False) if os.environ.get("DEBUG") else None
txt = open(TARGET, encoding="utf-8").read()
blob = json.dumps(cards, ensure_ascii=False, indent=0)
txt = re.sub(r"(# --BEGIN CARDS--\n)(.*?)(# --END CARDS--)",
             lambda m: m.group(1) + "CARDS_JSON = r'''" + blob + "'''\n" + m.group(3), txt, flags=re.S)
open(TARGET, "w", encoding="utf-8").write(txt)
print({k: len(v) for k, v in cards.items()}, sum(len(v) for v in cards.values()))
