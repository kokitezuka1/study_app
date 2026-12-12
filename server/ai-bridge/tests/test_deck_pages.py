"""deck_job のページ・番号の整え方のテスト。  python3 -m unittest discover -s tests"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import deck_job  # noqa: E402

BOOK_TEXT = """# Vintage p.600-611

## p.600

1601 He insisted (　) going alone.
① on ② at ③ in ④ for

1602 I'm looking forward to (　) you.

## p.601

1603 She is used to (　) up early.

## p.610

発音問題頻出語
7 canoe  8 cupboard

## p.611

アクセント問題頻出語
151 event
"""


class BookPages(unittest.TestCase):
    def test_page_comes_from_page_heading(self):
        raws = [
            {"no": "1601", "page": 600, "kind": "choice", "front": "He insisted (　) going alone.", "answer": "① on"},
            # AI がページを書き損ねた(0)・範囲の外を書いた
            {"no": "1602", "page": 0, "kind": "fill", "front": "I'm looking forward to (　) you.", "answer": "seeing"},
            {"no": "1603", "page": 999, "kind": "fill", "front": "She is used to (　) up early.", "answer": "getting"},
        ]
        cards = deck_job.shape_cards("vintage", "600", raws, True, BOOK_TEXT, (600, 611))
        self.assertEqual([c["page"] for c in cards], [600, 600, 601])
        self.assertEqual([c["id"] for c in cards], ["vintage:1601", "vintage:1602", "vintage:1603"])

    def test_endpaper_words_do_not_collide_with_problem_numbers(self):
        raws = [
            {"no": "7", "page": 610, "kind": "word", "front": "canoe の発音", "answer": "[kənúː]"},
            {"no": "7", "page": 20, "kind": "choice", "front": "問題7", "answer": "③"},
        ]
        cards = deck_job.shape_cards("vintage", "610", raws, True, BOOK_TEXT, (600, 611))
        self.assertEqual(len(cards), 2)
        self.assertEqual(cards[0]["id"], "vintage:word:7")
        self.assertEqual(cards[0]["no"], "word-7")  # 数字だけでないので「番号で選ぶ」に混ざらない
        self.assertEqual(cards[1]["id"], "vintage:7")
        self.assertIsNone(deck_job.number(cards[0]["no"]))

    def test_unknown_page_follows_previous_card_not_chunk_start(self):
        raws = [
            {"no": "1603", "page": 601, "kind": "fill", "front": "She is used to (　) up early.", "answer": "getting"},
            {"no": "1699", "page": 777, "kind": "fill", "front": "教材に見つからない問題", "answer": "x"},
        ]
        cards = deck_job.shape_cards("vintage", "600", raws, True, BOOK_TEXT, (600, 611))
        self.assertEqual(cards[1]["page"], 601)

    def test_without_headings_out_of_range_page_is_clamped_as_before(self):
        raws = [{"no": "5", "page": 0, "kind": "choice", "front": "q", "answer": "a"}]
        cards = deck_job.shape_cards("vintage", "20", raws, True, "no headings here", (20, 29))
        self.assertEqual(cards[0]["page"], 20)


class MaterialPages(unittest.TestCase):
    def test_print_with_headings_gets_printed_page(self):
        text = "## p.8\n\n安史の乱が起こった。\n\n## p.9\n\n両税法が施行された。\n"
        raws = [
            {"page": 150, "kind": "term", "front": "安史の乱が起こった。この反乱は？", "answer": "安史の乱"},
            {"page": 166, "kind": "term", "front": "両税法が施行された。この税制は？", "answer": "両税法"},
        ]
        cards = deck_job.shape_cards("m1", "0", raws, False, text)
        self.assertEqual([c["page"] for c in cards], [8, 9])
        self.assertEqual([c["no"] for c in cards], ["1", "2"])

    def test_print_without_headings_keeps_ai_page(self):
        raws = [{"page": 12, "kind": "term", "front": "f", "answer": "a"}]
        cards = deck_job.shape_cards("m1", "0", raws, False, "本文だけ")
        self.assertEqual(cards[0]["page"], 12)


if __name__ == "__main__":
    unittest.main()
