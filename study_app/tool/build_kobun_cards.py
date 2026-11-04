#!/usr/bin/env python3
"""dump_kobun_grammar.dart の JSON から古典文法カードを作り、
server/ai-bridge/kobun_grammar_deck.py の CARDS_JSON(マーカーの間)に埋め込む。
  dart run tool/dump_kobun_grammar.dart > /tmp/kobun.json
  python3 tool/build_kobun_cards.py /tmp/kobun.json
"""
import json, os, re, sys

SRC = json.load(open(sys.argv[1], encoding="utf-8"))
TARGET = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                      "../../server/ai-bridge/kobun_grammar_deck.py")
cards = {"jodoshi": [], "keigo": []}
seen = set()


def add(part, cid, section, kind, front, answer, point="", choices=None, ja=""):
    cid = f"kobun-grammar:{cid}"
    assert cid not in seen, cid
    seen.add(cid)
    cards[part].append({"id": cid, "no": "", "page": 0, "section": section, "kind": kind,
                        "front": front, "choices": choices or [], "answer": answer,
                        "point": point, "ja": ja})


def base_of(connect):
    for b in ("未然形", "連用形", "終止形"):
        if connect.startswith(b):
            return b
    return None


def short(t):  # 「む(ん)」→ む
    return t


# ───────── 助動詞 ─────────
aux = [e for e in SRC if e["category"] == "助動詞"]
info = []
for e in aux:
    f, m = e["tables"][0]["rows"], e["tables"][1]["rows"]
    info.append({"t": e["title"], "connect": f[0][1], "kind": f[0][8], "forms": f,
                 "means": m, "notes": e["notes"]})

for a in info:
    b = base_of(a["connect"])
    a["section"] = f"助動詞({b}に付く)" if b else "助動詞(体言などに付く)"

FORM_NAMES = ["未然", "連用", "終止", "連体", "已然", "命令"]
for a in info:
    t, sec = a["t"], a["section"]
    q = f"「{t}」"
    add("jodoshi", f"{t}:conn", sec, "qa", f"{q}の接続は?", a["connect"],
        "接続=直前の語がどの活用形か")
    names = [m[0] for m in a["means"]]
    add("jodoshi", f"{t}:means", sec, "qa", f"{q}の意味({len(names)}つ)は?", "・".join(names),
        "\n".join(f"{m[0]}: {m[1]}" for m in a["means"]))
    add("jodoshi", f"{t}:type", sec, "qa", f"{q}の活用の型は?", a["kind"])
    lines = []
    for r in a["forms"]:
        cells = "　".join(f"{n}{c}" for n, c in zip(FORM_NAMES, r[2:8]))
        lines.append((r[0] + " " if r[0].startswith("(") else "") + cells)
    add("jodoshi", f"{t}:forms", sec, "qa", f"{q}の活用(未然・連用・終止・連体・已然・命令)は?",
        "\n".join(lines), f"活用の型: {a['kind']}(○は無い形)")
    for m in a["means"]:
        add("jodoshi", f"{t}:tr:{m[0]}", sec, "qa", f"{q}の「{m[0]}」の訳し方は?", m[1],
            f"見分け方: {m[2]}" if m[2] else "")
    # 意味の4択(他の助動詞の意味の組から。共通の意味を持つものは選択肢にしない)
    mine = set(names)
    pool, seenset = [], set()
    for o in info:
        on = [m[0] for m in o["means"]]
        key = "・".join(on)
        if o is a or set(on) & mine or key in seenset or key == "・".join(names):
            continue
        seenset.add(key)
        pool.append(key)
    if len(pool) >= 3:
        i = info.index(a)
        pick = [pool[(i * 7 + k * 5) % len(pool)] for k in range(8)]
        d = []
        for p in pick:
            if p not in d:
                d.append(p)
            if len(d) == 3:
                break
        for p in pool:
            if len(d) < 3 and p not in d:
                d.append(p)
        ch = d + ["・".join(names)]
        rot = i % 4
        ch = ch[rot:] + ch[:rot]
        add("jodoshi", f"{t}:mean-choice", sec, "choice", f"{q}の意味はどれ?", "・".join(names),
            "接続: " + a["connect"], choices=ch)
    # 主語の人称で見分ける意味
    subj = [(m[0], re.match(r"主語が(.+)", m[2]).group(1)) for m in a["means"]
            if re.match(r"主語が", m[2])]
    if len(subj) >= 2:
        add("jodoshi", f"{t}:subject", sec, "qa", f"{q}の意味を主語で見分けると?",
            "\n".join(f"{n}: 主語が{s}" for n, s in subj), "")

# 接続ごとの逆引き
groups = {}
for a in info:
    b = base_of(a["connect"])
    if b:
        groups.setdefault(b, []).append(a["t"])
for b, ts in groups.items():
    add("jodoshi", f"group:{b}", f"助動詞({b}に付く)", "qa", f"{b}に接続する助動詞は?", "・".join(ts),
        "くわしい条件(ラ変は連体形など)は各助動詞の接続のカードで確かめる")
others = [a for a in info if not base_of(a["connect"])]
add("jodoshi", "group:other", "助動詞(体言などに付く)", "qa", "未然・連用・終止形以外に付く助動詞の接続は?",
    "\n".join(f"{a['t']}: {a['connect']}" for a in others))

# 補足(notes)
for a in info:
    for n in a["notes"]:
        t = a["t"]
        sec = a["section"]
        if "スイカトメテ" in n:
            add("jodoshi", f"{t}:note", sec, "qa", "「べし」の意味の覚え方は?",
                "スイカトメテ(推量・意志・可能・当然・命令・適当)")
        elif "縮んだ形" in n and t.startswith("むず"):
            add("jodoshi", f"{t}:note", sec, "qa", "「むず(んず)」は何が縮んだ形?",
                "「むとす」", "意味は「む」と同じ")
        elif "縮んだ形" in n:
            add("jodoshi", f"{t}:note", sec, "qa", "「たり(完了)」は何が縮んだ形?",
                "「てあり」", "断定「たり」(体言に付く)と区別する")
        elif t == "まじ":
            add("jodoshi", f"{t}:note", sec, "qa", "「まじ」は何の打消にあたる?", "「べし」の打消",
                "べし: 推量・意志・可能・当然・命令・適当 ⇔ まじ: 打消推量・打消意志・不可能・打消当然・禁止・不適当")
        elif t == "き":
            add("jodoshi", f"{t}:note", sec, "qa", "「き」がカ変・サ変に付くときの形は?", n.split("。")[0],
                "")
        elif t == "ず":
            add("jodoshi", f"{t}:note", sec, "qa", "「ぬ」「ね」の直前が連用形なら?", "完了「ぬ」", n)
        elif t == "ぬ":
            add("jodoshi", f"{t}:note", sec, "qa", "「ぬ」の直前が未然形なら?", "打消「ず」", n)
        else:
            raise SystemExit(f"未処理の補足: {t} {n}")

# ───────── 敬語 ─────────
kei = {e["title"]: e for e in SRC if e["category"] == "敬語"}
S1, S2, S3, S4, S5, S6 = ("敬語の種類と敬意の方向", "尊敬語の動詞", "謙譲語の動詞", "働きが2つある敬語",
                         "敬語の補助動詞", "二重敬語(最高敬語)")
sec1 = "敬語(種類と敬意の方向)"
e = kei[S1]
for r in e["tables"][0]["rows"]:
    add("keigo", f"kind:{r[0]}:to", sec1, "qa", f"{r[0]}は誰に敬意を向ける?", r[1], f"{r[2]}。例: {r[3]}")
    add("keigo", f"kind:{r[0]}:ex", sec1, "qa", f"{r[0]}の例は?", r[3], f"敬意を向ける相手: {r[1]}")
for r in e["tables"][1]["rows"]:
    add("keigo", f"from:{r[0]}", sec1, "qa", f"{r[0]}の敬語は、誰からの敬意?", r[1], r[2])
add("keigo", "order", sec1, "qa", "敬語の見分けの順は?", e["notes"][0].split(": ", 1)[1])


def split_words(cell):
    return [w for w in re.split(r"[・]", cell) if w]


def verb_cards(title, label, sec, key):
    rows = kei[title]["tables"][0]["rows"]
    rev = {}
    for r in rows:
        plain, hon, tr = r
        add("keigo", f"{key}:{plain}", sec, "qa", f"「{plain}」の{label}と訳は?", f"{hon}\n{tr}")
        for w in split_words(hon):
            rev.setdefault(w, []).append((plain, tr))
    for w, lst in rev.items():
        if len(lst) == 1:
            ans = f"{lst[0][0]}・{lst[0][1]}"
        else:
            ans = "\n".join(f"{p}→{t}" for p, t in lst)
        add("keigo", f"{key}-rev:{w}", sec, "qa", f"{label}「{w}」の普通の語と訳は?", ans)


verb_cards(S2, "尊敬語", "敬語(尊敬語の動詞)", "son")
verb_cards(S3, "謙譲語", "敬語(謙譲語の動詞)", "ken")

sec4 = "敬語(働きが2つある語)"
for r in kei[S4]["tables"][0]["rows"]:
    w, ken, son, how = r
    add("keigo", f"two:{w}:ken", sec4, "qa", f"「{w}」が謙譲語のときの訳は?", ken, f"見分け方: {how}")
    add("keigo", f"two:{w}:son", sec4, "qa", f"「{w}」が尊敬語・丁寧語のときの訳は?", son, f"見分け方: {how}")

sec5 = "敬語(補助動詞)"
for r in kei[S5]["tables"][0]["rows"]:
    kind, words, tr, how = r
    add("keigo", f"aux:{kind}:w", sec5, "qa", f"補助動詞で「{kind}」の働きの語は?", words, f"訳: {tr}\n{how}")
    add("keigo", f"aux:{kind}:tr", sec5, "qa", f"補助動詞「{words}」({kind})の訳は?", tr, how)
add("keigo", "aux:tamau", sec5, "qa", "補助動詞「給ふ」は、四段・下二段でどう違う?",
    "四段なら尊敬、下二段なら謙譲", "活用の種類で決まる")

sec6 = "敬語(二重敬語)"
for r in kei[S6]["tables"][0]["rows"]:
    add("keigo", f"double:{r[0]}", sec6, "qa", f"最高敬語「{r[0]}」の訳は?", r[1], r[2])
add("keigo", "double:who", sec6, "qa", "最高敬語(二重敬語)を使う相手は?", "天皇・皇后・上皇など、最高の身分の人にだけ")
add("keigo", "double:shi", sec6, "qa", "「す・さす・しむ」の下に尊敬語がなければ?", "使役(させる)")

json.dump(cards, open("/tmp/kobun_cards.json", "w"), ensure_ascii=False)
txt = open(TARGET, encoding="utf-8").read()
blob = json.dumps(cards, ensure_ascii=False, indent=0)
txt = re.sub(r"(# --BEGIN CARDS--\n)(.*?)(# --END CARDS--)",
             lambda m: m.group(1) + "CARDS_JSON = r'''" + blob + "'''\n" + m.group(3), txt, flags=re.S)
open(TARGET, "w", encoding="utf-8").write(txt)
print({k: len(v) for k, v in cards.items()}, sum(len(v) for v in cards.values()))
