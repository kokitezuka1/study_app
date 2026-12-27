"""note_worker.py(使う側)の試験。python3 -m unittest test_note_worker"""

import json
import os
import socket
import tempfile
import threading
import unittest

import note_worker


class Client(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.folder.name, "s")
        note_worker.OFF = os.path.join(self.folder.name, "OFF")
        self.seen = []

    def tearDown(self):
        self.folder.cleanup()

    def answer(self, reply):
        server = socket.socket(socket.AF_UNIX)
        server.bind(self.path)
        server.listen()

        def loop():
            c, _ = server.accept()
            data = b""
            while not data.endswith(b"\n"):
                data += c.recv(65536)
            self.seen.append(json.loads(data))
            if reply is not None:
                c.sendall(json.dumps(reply).encode() + b"\n")
            c.close()
            server.close()

        threading.Thread(target=loop, daemon=True).start()

    def test_done(self):
        self.answer({"handled": True, "result": {"state": "done", "ok": True, "summary": "済"}})
        self.assertEqual(note_worker.run("text_add", {"text": "あ"}, "c1", self.path)["state"], "done")
        self.assertEqual(self.seen, [{"id": "c1", "action": "text_add", "args": {"text": "あ"}}])

    def test_left_to_the_device(self):
        self.answer({"handled": False, "reason": "端末で"})
        self.assertIsNone(note_worker.run("open", {}, "c1", self.path))

    def test_not_running(self):
        self.assertIsNone(note_worker.run("notes_list", None, "c1", self.path))

    def test_died_halfway_is_not_sent_to_the_device_again(self):
        self.answer(None)
        result = note_worker.run("text_add", {}, "c1", self.path)
        self.assertEqual((result["state"], result["ok"]), ("failed", False))
        self.assertIn("c1", result["summary"])

    def test_off_switch(self):
        open(note_worker.OFF, "w").close()
        self.answer({"handled": True, "result": {"state": "done"}})
        self.assertIsNone(note_worker.run("notes_list", {}, "c1", self.path))
        self.assertEqual(self.seen, [])


if __name__ == "__main__":
    unittest.main()
