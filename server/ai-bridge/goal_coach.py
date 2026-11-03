#!/usr/bin/env python3
"""目標の日(英検・共通テストなど)に向けた家庭教師: 実力診断 → 分析 → 練習 → 予定づくり。

アプリの「目標の日」(kv `studyGoals`)のうち、半年以内のものについて、毎朝の予定づくり(agenda_job.py)の
前に次をする。状態は kv `goalCoach`({"goals": {目標id: {...}}})に置き、アプリの目標の画面にも出す。

1. 実力診断: 最近3週間に診断していなければ、本番の形式に近い診断テストを問題ノート(assignments、
   kind=diagnostic、キーボードで答える)にする。
2. 分析: 診断・練習の採点(grade_job.py)が新しく返っていれば、分野ごとの正答率・実力の見立て・弱点・
   試験日から逆算した1日の勉強時間のめやす・週ごとの重点をまとめる。
3. 練習: 分析があり、前の練習を解き終えていれば、弱点の分野の練習セット(kind=goal_practice)を作る(1日1つまで)。
4. 予定づくりは coach_notes() の文を材料に、目標の勉強を毎日のタスクに入れる。

試験の内容は state の exam(例「英検準1級」。無ければ目標の名前)。モデルは Sonnet(問題の質と分析の正確さが要るため)。

方針(本人の決定 2026-10-28): 大学受験(大阪大学 外国語学部)の合格が最優先。厳しい家庭教師として動く。
primary の目標(共通テストなど、受験そのもの)は半年より先でも動かし、subjects の教科を順番に2週間ごとに診断し、
いちばん弱い教科の練習を出す。英検などはその手段として扱う。
  python3 goal_coach.py [--dry-run] [--set-exam 目標id 試験の内容] [--set-primary 目標id 教科,教科,...]
"""

from __future__ import annotations

import datetime as dt
import json
import os
import random
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from agenda_job import JST, PocketBase, parse_json, record_id  # noqa: E402
from deck_job import run_claude  # noqa: E402  道具なし・短いシステム指示の軽い呼び出し

MODEL = os.environ.get("GOAL_COACH_MODEL", "sonnet")
HORIZON_DAYS = 180       # これより先の目標は、診断・練習を作らない(予定づくりには伝える)
DIAGNOSE_EVERY = 21      # 診断の間隔(日)
PRIMARY_EVERY = 14       # 受験そのもの(primary)の診断の間隔(日)。教科を1つずつ回す
PENDING = ("new", "in_progress", "submitted")


def load_state(pb: PocketBase) -> dict:
    data = pb.kv("goalCoach") or {}
    data.setdefault("goals", {})
    return data


def save_state(pb: PocketBase, state: dict) -> None:
    state["updated"] = dt.datetime.now(JST).isoformat(timespec="seconds")
    pb.put_kv("goalCoach", state)


def upcoming_goals(pb: PocketBase, today: dt.date) -> list[dict]:
    out = []
    for g in (pb.kv("studyGoals") or {}).get("goals") or []:
        try:
            day = dt.date.fromisoformat(str(g.get("date")))
        except ValueError:
            continue
        if day >= today and g.get("id"):
            out.append({**g, "days_left": (day - today).days})
    return sorted(out, key=lambda g: g["days_left"])


def goal_assignments(pb: PocketBase, goal_id: str) -> list[dict]:
    rows = pb.list("assignments", 'deleted != true && (kind = "diagnostic" || kind = "goal_practice")',
                   sort="-created", per_page=100)
    return [r for r in rows if (r.get("content") or {}).get("goal_id") == goal_id]


_HEAD = re.compile(r"(?m)^## (.+)$")
_CHOICE = re.compile(r"(?m)^([1-4])\. (.+)$")


def _qkey(head: str) -> str:
    """見出しの問題番号(「問12 【長文の空所】(上の長文)」→「問12」)。無ければ見出しのまま。"""
    m = re.match(r"(問\s*\d+)", head)
    return m.group(1).replace(" ", "") if m else head


def _sections(md: str) -> list[tuple[str, int, int]]:
    """「## 」の見出しごとの(見出し, 本文の始まり, 終わり)。"""
    heads = list(_HEAD.finditer(md))
    return [(h.group(1).strip(), h.end(), heads[i + 1].start() if i + 1 < len(heads) else len(md))
            for i, h in enumerate(heads)]


def shuffle_choices(data: dict, rng: random.Random | None = None) -> dict:
    """選択肢の順番を並べ替え、解答の正解の番号と解説の中の番号も合わせる。
    Claude は正解を1番に置きがちなので(2026-10-28 の診断で16問中13問が1)、作ったあとに必ず通す。"""
    rng = rng or random.Random()
    problems, answers = data["problems_markdown"], data["answers_markdown"]
    ans_secs = {_qkey(h): (a, b) for h, a, b in _sections(answers)}
    p_out, a_edits = [], []
    for head, start, end in _sections(problems):
        body = problems[start:end]
        choices = _CHOICE.findall(body)
        if len(choices) != 4 or [c[0] for c in choices] != ["1", "2", "3", "4"] \
                or _qkey(head) not in ans_secs:
            continue
        order = [1, 2, 3, 4]
        rng.shuffle(order)                      # 新しい n 番目 = 元の order[n-1] 番
        new_of = {old: new for new, old in enumerate(order, 1)}
        texts = {int(n): t for n, t in choices}
        lines = iter(f"{n}. {texts[old]}" for n, old in enumerate(order, 1))
        new_body = _CHOICE.sub(lambda _m: next(lines), body)
        p_out.append((start, end, new_body))
        a_start, a_end = ans_secs[_qkey(head)]
        a_body = answers[a_start:a_end]
        # 「正解: 1 (word)」「2 aggravate=…」のような、英語の前にある選択肢の番号を付け替える。
        a_body = re.sub(r"(?<![\d.])([1-4])(?=\s*[(（A-Za-z])",
                        lambda m: str(new_of[int(m.group(1))]), a_body)
        a_edits.append((a_start, a_end, a_body))
    for start, end, body in sorted(p_out, reverse=True):
        problems = problems[:start] + body + problems[end:]
    for start, end, body in sorted(a_edits, reverse=True):
        answers = answers[:start] + body + answers[end:]
    return {**data, "problems_markdown": problems, "answers_markdown": answers}


def put_assignment(pb: PocketBase, aid: str, kind: str, title: str, today: dt.date,
                   goal_id: str, data: dict) -> None:
    data = shuffle_choices(data)
    pb.upsert("assignments", record_id("a:" + aid), {
        "assignment_id": aid, "kind": kind,
        "subject": data.get("subject") or ("英語" if "英" in title else "総合"),
        "title": title, "for_date": today.isoformat(), "due": "",
        "source": {"ranges": [title]}, "status": "new", "problem_key": "", "answer_key": "",
        "content": {"problems_markdown": data["problems_markdown"],
                    "answers_markdown": data["answers_markdown"], "goal_id": goal_id},
        "deleted": False, "device": "server", "edited": int(time.time() * 1000),
    })


FORMAT_RULES = """- 問題は Markdown。1問ごとに「## 問N 【分野】」の見出し(分野は「語彙」「長文の空所」「内容一致」「英作文」のように
  本番の大問の名前)。見出しの下に問題文と、選択問題なら選択肢を「1. … 2. … 3. … 4. …」で書く。答えは番号か英文で
  キーボードで入力する前提(マークシート欄・下線の空欄は書かない)。長文の本文は「## 長文1 【分野】」のように
  問題番号を付けない見出しの下に置き、その長文の設問は続く「## 問N 【分野】」の見出しに書く。
- answers_markdown は同じ見出しごとに、正解・短い解説(なぜその答えか、覚えるべき語句)・分野を書く。
  英作文は採点の観点と模範解答を書く。
- 本番と同じ難しさにする(やさしくしない)。作り話の固有名詞はよいが、事実として誤ったことは書かない。
- 選択問題の正解の番号は、1〜4がほぼ同じ数になるようにばらばらにする。
- 解答の正解は「正解: 3 (word)」の形で書く。"""


STRICT = """あなたは、生徒を大学受験(大阪大学 外国語学部)に合格させるための厳しい家庭教師です。
甘い見立てはしない。合格ラインとの差をはっきり示し、やるべきことを具体的に言い切る。"""


def make_diagnostic(goal: dict, exam: str, today: dt.date, dry_run: bool) -> dict | None:
    prompt = f"""{STRICT}
生徒(高校2年生)は{goal['days_left']}日後({goal['date']})に{exam}を受けます。今の実力を測る「実力診断テスト」を作ってください。
- 本番の大問の形式と難しさに合わせ、分野ごとの実力が分かるように各分野から出す(合わせて30〜40分で解ける量)。
  英検準1級なら: 語彙・熟語の短文空所 10問、長文の語句空所 1題(3問)、長文の内容一致 1題(3問)、英作文(意見論述) 1問。
  ほかの試験なら、その試験の主な大問から同じくらいの量。
{FORMAT_RULES}
次のJSONだけを出力する:
{{"problems_markdown": "# {exam} 実力診断 …", "answers_markdown": "# 解答 …", "minutes": 35}}"""
    if dry_run:
        print(prompt[:1200])
        return None
    return parse_json(run_claude(prompt, None, timeout=900, model=MODEL))


def make_practice(goal: dict, exam: str, st: dict, today: dt.date) -> dict:
    prompt = f"""{STRICT}
生徒は{goal['days_left']}日後({goal['date']})に{exam}を受けます。
これまでの分析: {json.dumps({k: st.get(k) for k in ('level', 'sections', 'weak', 'week_focus')}, ensure_ascii=False)}
弱点の分野を中心に、今日の練習セットを作ってください(20〜25分で解ける量。弱点を7割、ほかを3割)。
前の練習と同じ問題は出さない(前に出した語: {', '.join(st.get('recent_items', [])[-40:]) or 'なし'})。
{FORMAT_RULES}
次のJSONだけを出力する:
{{"problems_markdown": "# {exam} 練習 …", "answers_markdown": "# 解答 …", "minutes": 25, "subject": "教科(英語・国語・数学・世界史など)", "items": ["出した主な語句・テーマ"]}}"""
    return parse_json(run_claude(prompt, None, timeout=900, model=MODEL))


def analyze(goal: dict, exam: str, st: dict, results: list[dict], today: dt.date) -> dict:
    listing = []
    for r in results:
        res = r.get("result") or {}
        listing.append({
            "title": r.get("title"), "kind": r.get("kind"), "date": r.get("for_date"),
            "score": f"{res.get('score')}/{res.get('total')}",
            "items": [{"no": i.get("no"), "tag": i.get("tag"), "correct": i.get("correct"),
                       "comment": (i.get("comment") or "")[:120]} for i in res.get("items") or []],
        })
    prompt = f"""{STRICT}
生徒(高校2年生)は{goal['days_left']}日後({goal['date']})に{exam}を受けます。前の分析と、新しく採点が返った診断・練習の結果から、
分析を更新してください。甘くせず、合格ラインとの差を数字で示し、続けられる最大の量の計画にする。
解いていない・提出が遅れている診断や練習があれば、summary で指摘する。
- level: 今の実力の見立て(合格ラインとの差が分かるように。30字以内)
- sections: 分野ごとの正答率(これまでの結果を合わせて) {{"語彙": "6/10", ...}}
- weak: 弱点(優先順に3つまで。何がどう弱いか、20字以内ずつ)
- daily_minutes: 試験日から逆算した、1日の勉強時間のめやす(分。学校の勉強もあるので現実的に)
- daily_menu: 毎日やること(2〜4個。教材・分数。例「単語カード 準1級 15分」)
- week_focus: 今週の重点(30字以内)
- summary: 生徒への一言(60字以内。進み具合と次にやることがはっきり分かるように)
次のJSONだけを出力する:
{{"level": "", "sections": {{}}, "weak": [], "daily_minutes": 40, "daily_menu": [], "week_focus": "", "summary": ""}}

## 前の分析
{json.dumps({k: st.get(k) for k in ('level', 'sections', 'weak', 'daily_minutes', 'week_focus')}, ensure_ascii=False)}

## 新しい結果
{json.dumps(listing, ensure_ascii=False)[:12000]}"""
    return parse_json(run_claude(prompt, None, timeout=600, model=MODEL))


def run(pb: PocketBase, today: dt.date, dry_run: bool = False) -> None:
    state = load_state(pb)
    changed = False
    for goal in upcoming_goals(pb, today):
        gid = goal["id"]
        st = state["goals"].setdefault(gid, {})
        if goal["days_left"] > HORIZON_DAYS and not st.get("primary"):
            continue
        st["title"], st["date"] = goal.get("title", ""), goal.get("date", "")
        exam = st.get("exam") or goal.get("title", "")
        # 受験そのもの(primary)は、教科を1つずつ回して診断する。
        subjects = st.get("subjects") or []
        every = PRIMARY_EVERY if st.get("primary") else DIAGNOSE_EVERY
        subject = subjects[int(st.get("next_subject", 0)) % len(subjects)] if subjects else ""
        target = f"{exam}({subject})" if subject else exam
        rows = goal_assignments(pb, gid)
        pending = [r for r in rows if r.get("status") in PENDING]
        # 2. 分析: 前の分析より後に採点が返ったもの。
        graded = [r for r in rows if r.get("status") == "graded"
                  and str((r.get("result") or {}).get("graded_at", "")) > st.get("analyzed_at", "")]
        if graded and not dry_run:
            try:
                st.update(analyze(goal, exam, st, graded, today))
                st["analyzed_at"] = max(str((r.get("result") or {}).get("graded_at", "")) for r in graded)
                if any(r.get("kind") == "diagnostic" for r in graded):
                    st["diagnosed_on"] = today.isoformat()
                changed = True
            except Exception as error:  # noqa: BLE001 - 次の朝にもう一度
                print(f"{gid} analyze failed: {error}", file=sys.stderr)
        # 1. 実力診断: 最近していなくて、まだ解いていない診断も無ければ作る。
        last = st.get("diagnosed_on") or st.get("diagnostic_made_on") or ""
        stale = not last or (today - dt.date.fromisoformat(last[:10])).days >= every
        if stale and not any(r.get("kind") == "diagnostic" for r in pending):
            try:
                data = make_diagnostic(goal, target, today, dry_run)
                if data:
                    aid = f"diagnostic_{gid}_{today.isoformat()}"
                    put_assignment(pb, aid, "diagnostic", f"{target} 実力診断 {today.month}/{today.day}",
                                   today, gid, {**data, "subject": subject})
                    st["diagnostic_made_on"] = today.isoformat()
                    st["pending_diagnostic"] = aid
                    if subjects:
                        st["next_subject"] = int(st.get("next_subject", 0)) + 1
                    changed = True
                    print(f"{gid}: made {aid}", flush=True)
            except Exception as error:  # noqa: BLE001
                print(f"{gid} diagnostic failed: {error}", file=sys.stderr)
            continue
        # 3. 練習: 分析があり、診断・練習が残っていなければ、弱点の練習を1日1つ作る。
        if st.get("weak") and not pending and st.get("practice_made_on") != today.isoformat() and not dry_run:
            try:
                data = make_practice(goal, exam, st, today)
                aid = f"goal_practice_{gid}_{today.isoformat()}"
                put_assignment(pb, aid, "goal_practice", f"{exam} 練習 {today.month}/{today.day}",
                               today, gid, data)
                st["practice_made_on"] = today.isoformat()
                st["recent_items"] = (st.get("recent_items", []) + list(data.get("items") or []))[-80:]
                changed = True
                print(f"{gid}: made {aid}", flush=True)
            except Exception as error:  # noqa: BLE001
                print(f"{gid} practice failed: {error}", file=sys.stderr)
    if changed and not dry_run:
        save_state(pb, state)


def coach_notes(pb: PocketBase, today: dt.date) -> str:
    """予定づくりに渡す、目標と家庭教師のメモ。"""
    state = load_state(pb)
    lines = []
    for goal in upcoming_goals(pb, today):
        st = state["goals"].get(goal["id"], {})
        exam = st.get("exam") or goal.get("title", "")
        line = (f"- {exam}: {goal['date']}(あと{goal['days_left']}日)"
                + ("・受験そのもの(最優先の目標)" if st.get("primary") else "")
                + ("・アプリで星を付けた目標" if goal.get("pinned") else ""))
        if goal["days_left"] <= HORIZON_DAYS or st.get("primary"):
            if st.get("level"):
                line += (f"\n  実力の見立て: {st['level']} / 弱点: {'、'.join(st.get('weak') or [])}"
                         f"\n  1日のめやす: {st.get('daily_minutes', '?')}分(毎日: {'、'.join(st.get('daily_menu') or [])})"
                         f"\n  今週の重点: {st.get('week_focus', '')}")
            else:
                line += "\n  まだ実力診断の結果がない。"
            rows = [r for r in goal_assignments(pb, goal["id"]) if r.get("status") in ("new", "in_progress")]
            for r in rows:
                line += f"\n  まだ解いていない: assignment_id={r.get('assignment_id')}「{r.get('title')}」"
        else:
            line += "\n  (まだ先。ふだんの勉強を土台に、長期の計画の中で意識する)"
        lines.append(line)
    return "\n".join(lines)


def main() -> int:
    pb = PocketBase()
    if "--set-primary" in sys.argv:
        i = sys.argv.index("--set-primary")
        gid, subjects = sys.argv[i + 1], [x for x in sys.argv[i + 2].split(",") if x]
        state = load_state(pb)
        st = state["goals"].setdefault(gid, {})
        st["primary"], st["subjects"] = True, subjects
        save_state(pb, state)
        print(f"{gid}: primary, subjects={subjects}")
        return 0
    if "--set-exam" in sys.argv:
        i = sys.argv.index("--set-exam")
        gid, exam = sys.argv[i + 1], sys.argv[i + 2]
        state = load_state(pb)
        state["goals"].setdefault(gid, {})["exam"] = exam
        save_state(pb, state)
        print(f"{gid}: exam={exam}")
        return 0
    today = dt.datetime.now(JST).date()
    run(pb, today, dry_run="--dry-run" in sys.argv)
    print(coach_notes(pb, today))
    return 0


if __name__ == "__main__":
    sys.exit(main())
