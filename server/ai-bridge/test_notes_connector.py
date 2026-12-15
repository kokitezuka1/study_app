"""notes_connector の試験(PocketBase はメモリの偽物)。 python3 -m unittest test_notes_connector"""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
os.environ.setdefault("NOTES_CONNECTOR_LOG", os.path.join(tempfile.mkdtemp(), "log"))

import notes_connector as nc  # noqa: E402


class FakePB:
    def __init__(self):
        self.rows = {}  # (collection, id) -> row

    def list(self, collection, filt="", sort="-updated", per_page=200):
        out = []
        for (c, _), row in self.rows.items():
            if c != collection:
                continue
            if "deleted != true" in filt and row.get("deleted"):
                continue
            if 'note_id = "' in filt and row.get("note_id") != filt.split('note_id = "')[1].split('"')[0]:
                continue
            if 'assignment_id ~ "' in filt and filt.split('assignment_id ~ "')[1].split('"')[0] \
                    not in str(row.get("assignment_id")):
                continue
            if 'key ~ "' in filt and filt.split('key ~ "')[1].split('"')[0] not in str(row.get("key")):
                continue
            out.append(row)
        return out[:per_page]

    def get(self, collection, rid):
        return self.rows.get((collection, rid))

    def upsert(self, collection, rid, fields):
        self.rows.setdefault((collection, rid), {}).update(fields)

    def kv(self, key):
        row = self.get("kv", nc.record_id("k:" + key))
        return None if not row or row.get("deleted") else row.get("data")

    def put_kv(self, key, data):
        self.upsert("kv", nc.record_id("k:" + key), {"key": key, "data": data, "deleted": False})


class ConnectorTests(unittest.TestCase):
    def setUp(self):
        self.pb = FakePB()
        nc._pb = self.pb
        self.pb.upsert("notes", "n1", {"note_id": "n1", "updated": "2026-12-14", "meta": {
            "title": "英文法 Vintage", "subject": "英語", "group": "英語/文法",
            "pageIds": ["p1", "p2"], "vocabulary": [{"word": "abide", "meaning": "我慢する"}]}})
        self.pb.upsert("notes", "n2", {"note_id": "n2", "updated": "2026-12-13", "meta": {
            "title": "古いノート", "subject": "国語", "trashed": "2026-12-01", "pageIds": []}})
        self.pb.upsert("pages", "a", {"note_id": "n1", "page_id": "p1", "data": {
            "textNotes": [{"text": "仮定法過去"}], "handwrittenText": "if I were",
            "stickers": [{"label": "were"}]}})
        self.pb.upsert("pages", "b", {"note_id": "n1", "page_id": "p2", "data": {"txt": "第2章"}})

    def test_search_hides_trashed(self):
        r = nc.call("notes_search", {})
        self.assertEqual([n["note_id"] for n in r["notes"]], ["n1"])
        self.assertEqual(nc.call("notes_search", {"trashed": True})["notes"][0]["note_id"], "n2")

    def test_note_text_by_title(self):
        r = nc.call("note_text", {"note": "Vintage"})
        self.assertEqual(r["note_id"], "n1")
        self.assertIn("仮定法過去", r["text"][0]["text"])
        self.assertIn("if I were", r["text"][0]["text"])
        self.assertEqual(r["text"][1]["page"], 2)
        self.assertEqual(r["vocabulary"][0]["word"], "abide")

    def test_note_missing(self):
        self.assertFalse(nc.call("note_text", {"note": "ない"})["ok"])

    def test_agenda_add_survives_regeneration(self):
        self.pb.put_kv("agenda:2026-12-20", {"blocks": [{"id": "b1", "items": []}]})
        r = nc.call("agenda_item_add", {"date": "2026-12-20", "task": "Vintage 521-560", "subject": "英語"})
        self.assertTrue(r["ok"])
        agenda = self.pb.kv("agenda:2026-12-20")
        self.assertEqual([b["id"] for b in agenda["blocks"]], ["b1", "duet"])
        # 予定づくりが丸ごと作り直しても、入れ直せる
        fresh = nc.merge_duet_items(self.pb, "2026-12-20", {"blocks": [{"id": "b9", "items": []}]})
        self.assertEqual(fresh["blocks"][-1]["items"][0]["task"], "Vintage 521-560")
        # 2回入れ直しても1つ
        again = nc.merge_duet_items(self.pb, "2026-12-20", fresh)
        self.assertEqual(sum(1 for b in again["blocks"] if b["id"] == "duet"), 1)
        # 同じ項目は足さない
        nc.call("agenda_item_add", {"date": "2026-12-20", "task": "Vintage 521-560", "subject": "英語"})
        self.assertEqual(len(self.pb.kv("duet:agendaAdds:2026-12-20")["items"]), 1)

    def test_agenda_remove_only_duet(self):
        nc.call("agenda_item_add", {"date": "2026-12-20", "task": "x"})
        self.assertFalse(nc.call("agenda_item_remove", {"date": "2026-12-20", "item": "b1-1"})["ok"])
        self.assertTrue(nc.call("agenda_item_remove", {"date": "2026-12-20", "item": "duet-1"})["ok"])
        agenda = self.pb.kv("agenda:2026-12-20")
        self.assertFalse(any(b["id"] == "duet" for b in agenda["blocks"]))

    def test_agenda_new_day(self):
        r = nc.call("agenda_item_add", {"date": "2026-12-25", "task": "世界史 第18講"})
        self.assertTrue(r["ok"])
        self.assertEqual(self.pb.kv("agenda:2026-12-25")["source"], "duet")

    def test_bad_date(self):
        self.assertFalse(nc.call("agenda_item_add", {"date": "12/25", "task": "x"})["ok"])

    def test_problem_add_remove(self):
        r = nc.call("problem_add", {"title": "化学 モル計算", "subject": "化学",
                                    "problems_markdown": "1. ...", "answers_markdown": "1. ...",
                                    "for_date": "2026-12-20", "add_to_agenda": True})
        aid = r["assignment_id"]
        self.assertEqual(aid, "2026-12-20_duet_1")
        self.assertEqual(r["agenda"]["item"]["assignment_id"], aid)
        self.assertEqual(nc.call("problem_add", {"title": "化学 モル計算", "problems_markdown": "y",
                                                 "for_date": "2026-12-20"})["assignment_id"], aid)
        self.assertEqual(nc.call("problem_read", {"id": aid})["status"], "new")
        self.assertTrue(nc.call("problem_remove", {"id": aid})["ok"])
        self.assertFalse(nc.call("problem_read", {"id": aid}).get("ok", True))

    def test_problem_remove_refuses_others(self):
        self.pb.upsert("assignments", nc.record_id("a:x"), {"assignment_id": "x", "status": "new"})
        self.assertFalse(nc.call("problem_remove", {"id": "x"})["ok"])

    def test_write_limit(self):
        nc.WRITE_LIMIT = 2
        try:
            self.assertTrue(nc.call("agenda_item_add", {"date": "2026-12-20", "task": "a"})["ok"])
            self.assertTrue(nc.call("agenda_item_add", {"date": "2026-12-20", "task": "b"})["ok"])
            self.assertIn("上限", nc.call("agenda_item_add", {"date": "2026-12-20", "task": "c"})["error"])
        finally:
            nc.WRITE_LIMIT = 40

    def test_deck_cards(self):
        self.pb.put_kv("decks", {"vintage": {"title": "Vintage", "subject": "英語", "parts": {"0": {}}}})
        self.pb.put_kv("deck:vintage:0", {"cards": [
            {"id": "v1", "front": "q1", "answer": "a1"}, {"id": "v2", "front": "q2", "answer": "a2"}]})
        self.pb.put_kv("cardProgress:vintage:ipad", {"cards": {"v1": {"st": 10, "d": "2000-01-01", "t": 1}}})
        r = nc.call("deck_cards", {"deck": "Vintage"})
        self.assertEqual(r["count"], 2)
        self.assertTrue(r["cards"][0]["learned"])
        self.assertEqual([c["id"] for c in nc.call("deck_cards", {"deck": "vintage", "only": "new"})["cards"]], ["v2"])
        self.assertEqual([c["id"] for c in nc.call("deck_cards", {"deck": "vintage", "only": "due"})["cards"]], ["v1"])

    def test_tool_schemas(self):
        for t in nc.TOOLS:
            self.assertEqual(t["input_schema"]["type"], "object")
            self.assertTrue(t["description"])


if __name__ == "__main__":
    unittest.main()
