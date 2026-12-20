"""Synthetic bridge tests: no GUI, connection to a real chat, or audio device."""
from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import stat
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Resources"))
import bridge


class BridgeTests(unittest.TestCase):
    def setUp(self):
        self.session = bridge.Session()
        self.heard = {"event": "heard", "line": "1", "apple": "讨论一下分页", "kind": "对话"}
        self.answer = {"line": "1", "reply": "从一页几行开始？", "speak": "yes"}

    def connect(self):
        self.session.event({"event": "listening"})
        self.session.event(self.heard)

    def test_before_connect_and_after_pause_no_text(self):
        for phase in ("ready", "muted", "standby", "finished"):
            if phase != "ready":
                self.connect()
            self.session.event({"event": phase})
            with self.assertRaises(ValueError):
                self.session.event(self.heard)
            with self.assertRaises(ValueError):
                self.session.answer(self.answer)

    def test_bridge_never_carries_audio_or_a_profile(self):
        self.connect()
        for key in ("samples", "template", "pcm", "title", "path", "token"):
            with self.assertRaises(ValueError):
                self.session.event(dict(self.heard, **{key: "not content"}))
            with self.assertRaises(ValueError):
                self.session.answer(dict(self.answer, **{key: "not content"}))
        with self.assertRaises(ValueError):
            self.session.event({"event": "route", "apple": "隐藏文本"})

    def test_interrupt_or_local_navigation_expires_reply(self):
        for event in ("interrupted", "route", "link_check", "repeat_choices"):
            self.connect()
            self.session.event({"event": event})
            with self.assertRaises(ValueError):
                self.session.answer(self.answer)

    def test_current_only_after_correction(self):
        self.connect()
        self.session.event(dict(self.heard, line="2", kind="改口"))
        self.assertIsNone(self.session.event({"event": "recognized", "line": "1", "qwen": "上一句"}))
        with self.assertRaises(ValueError):
            self.session.answer(self.answer)
        frame = dict(self.answer, line=2, options=["先做十行", "先做二十行"])
        result = json.loads(self.session.answer(frame))
        self.assertEqual(result["line"], "2")
        self.assertEqual(json.loads(result["options"]), frame["options"])

    def test_reject_malformed_messages(self):
        self.connect()
        for change in ({"reply": ""}, {"reply": "x" * 211}, {"reply": "a\nb"}, {"options": ["一"]},
                       {"options": ["一", 2]}, {"speak": "maybe"}, {"command": "not allowed"}):
            with self.assertRaises(ValueError):
                self.session.answer(dict(self.answer, **change))
        self.assertEqual(json.loads(self.session.answer(self.answer)), self.answer)

    def test_selection_is_explicit_scoped_and_only_when_not_listening(self):
        message = {"origin": "sample", "catalog": [
            {"title": "测试排版", "id": "sample"}, {"title": "小船", "id": "sample", "tool": "AGY"}]}
        valid = json.loads(self.session.answer(message))
        self.assertEqual(valid["origin_tool"], "codex")
        self.assertEqual([d["tool"] for d in json.loads(valid["catalog"])], ["codex", "agy"])
        with self.assertRaises(ValueError):
            self.session.answer(dict(message, origin="unlisted"))
        with self.assertRaises(ValueError):
            self.session.answer(dict(message, catalog=message["catalog"] * 2))
        self.connect()
        with self.assertRaises(ValueError):
            self.session.answer(message)

    def test_private_path_checks(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            private = bridge.private_dir(root / "ipc")
            self.assertEqual(stat.S_IMODE(private.stat().st_mode), 0o700)
            alias = root / "alias"
            alias.symlink_to(private, target_is_directory=True)
            with self.assertRaises(ValueError):
                bridge.private_dir(alias)
            private.chmod(0o755)
            with self.assertRaises(ValueError):
                bridge.private_dir(private)
            ordinary = root / "ordinary"
            ordinary.touch(mode=0o600)
            with self.assertRaises(ValueError):
                bridge.fifo(ordinary, os.O_RDONLY)

    def test_packet_boundaries(self):
        buf = bytearray()
        self.assertEqual(list(bridge.frames(buf, b'\n{"li', 20)), [])
        self.assertEqual(list(bridge.frames(buf, b'ne":1}\n{}\n', 20)), [b'{"line":1}', b'{}'])
        with self.assertRaises(ValueError):
            list(bridge.frames(buf, b'123', 2))

    def test_actual_private_pipes_and_disconnect(self):
        # Simulate the user pressing Start, and the paired terminal writing a
        # reply. Never launch an app or replace the test runner's own stdin.
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            fds, replies = [], []
            read = os.read

            def invite(root, path):
                writer = bridge.fifo(path / "events", os.O_WRONLY)
                answer = bridge.fifo(path / "answers", os.O_RDONLY)
                fds.extend([writer, answer])
                os.write(writer, b'{"event":"listening"}\n' + bridge.encode(self.heard).encode() + b'\n')
                return True

            def lines(fd, size):
                if fd != 0:
                    return read(fd, size)
                if not replies:
                    replies.append("sent")
                    return bridge.encode(self.answer).encode() + b"\n"
                replies.append(read(fds[1], size))
                return b'{"disconnect":true}\n'

            saved = io.StringIO()
            try:
                with patch.object(bridge, "invite", invite), patch.object(bridge.termios, "tcgetattr", return_value=[0]*7), \
                     patch.object(bridge.termios, "tcsetattr"), patch.object(bridge.os, "read", lines), \
                     patch.object(bridge.select, "select", side_effect=lambda f, *_: (f if not replies else [0], [], [])), \
                     redirect_stdout(saved):
                    self.assertEqual(bridge.relay(folder, None), 0)
                self.assertEqual(json.loads(replies[1]), self.answer)
                self.assertEqual(json.loads(saved.getvalue().splitlines()[-1]), self.heard)
                self.assertEqual(list(folder.iterdir()), [])
            finally:
                for fd in fds:
                    os.close(fd)


if __name__ == "__main__":
    unittest.main()
