"""speaker_gate / public_eval 的测试。

默认只用合成音调和可控的假特征，不接触任何真实音频或个人数据。
同时设置 SPEAKER_GATE_MODEL、SPEAKER_GATE_PUBLIC_ROOT、SPEAKER_GATE_THRESHOLD 后，
另用公开数据 check 全组走真实模型；三者只给了一部分时按失败处理，不跳过。
"""
import base64
import contextlib
import inspect
import io
import json
import os
import stat
import sys
import types
import unittest
from pathlib import Path
from unittest import mock

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Resources"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import public_eval as pe
import speaker_gate as sg

RATE = sg.SAMPLE_RATE
VOICE_A, VOICE_B, VOICE_C = 300.0, 2300.0, 5300.0


def tone(freq, seconds=2.0, amp=0.3):
    t = np.arange(int(seconds * RATE), dtype=np.float64) / RATE
    return (amp * np.sin(2 * np.pi * freq * t)).astype(np.float32)


def blend(freq_a, freq_b, weight):
    """两个“说话人”的混合，weight 为第二个的幅度占比。"""
    return ((1.0 - weight) * tone(freq_a) + weight * tone(freq_b)).astype(np.float32)


class FakeEmbedder:
    """可控假特征：16 个等宽频带的能量。落在同一频带的音调视为同一“说话人”。"""

    def __init__(self, bands=16):
        self.calls = 0
        self.mode = "ok"
        self.bands = bands
        self.lengths = []

    def __call__(self, samples):
        self.calls += 1
        self.lengths.append(len(samples))
        if self.mode == "raise":
            raise RuntimeError("model failure")
        if self.mode == "nan":
            return [float("nan")] * self.bands
        if self.mode == "zero":
            return [0.0] * self.bands
        if self.mode == "empty":
            return []
        if self.mode == "dim":
            return [1.0] * (self.bands // 2)
        power = np.abs(np.fft.rfft(samples.astype(np.float64))) ** 2
        return [float(band.sum()) for band in np.array_split(power, self.bands)]


class Pipeline:
    """门后面接转写与发送，分别计数。"""

    def __init__(self, gate):
        self.gate = gate
        self.transcribed = 0
        self.sent = 0

    def _transcribe(self, samples):
        self.transcribed += 1
        return f"{samples.shape[0]} samples"

    def _send(self, text):
        self.sent += 1

    def feed(self, samples, rate=RATE):
        accepted, text = self.gate.run_if_accepted(samples, rate, self._transcribe)
        if accepted:
            self._send(text)
        return accepted


def make_gate(threshold=0.8):
    fake = FakeEmbedder()
    return sg.SpeakerGate(sg.Frontend(fake), threshold), fake


def enroll_voice(gate, freq):
    return [gate.enroll(tone(freq + delta), RATE) for delta in (0.0, 20.0, 40.0)]


class EnrollTest(unittest.TestCase):
    def test_three_segments_then_enrolled(self):
        gate, _ = make_gate()
        self.assertEqual((gate.count, gate.enrolled), (0, False))
        for expected in (1, 2, 3):
            self.assertTrue(gate.enroll(tone(VOICE_A + expected), RATE))
            self.assertEqual(gate.count, expected)
            self.assertEqual(gate.enrolled, expected == 3)

    def test_check_rejected_until_three_segments(self):
        gate, fake = make_gate()
        pipeline = Pipeline(gate)
        for _ in range(3):
            calls = fake.calls
            self.assertFalse(pipeline.feed(tone(VOICE_A)))
            self.assertEqual(fake.calls, calls)
            gate.enroll(tone(VOICE_A), RATE)
        self.assertEqual((pipeline.transcribed, pipeline.sent), (0, 0))
        self.assertTrue(pipeline.feed(tone(VOICE_A)))

    def test_bad_segments_do_not_count(self):
        gate, fake = make_gate()
        self.assertTrue(gate.enroll(tone(VOICE_A), RATE))
        bad = {
            "silence": np.zeros(2 * RATE, dtype=np.float32),
            "short": tone(VOICE_A, seconds=1.2),
            "mismatch": tone(VOICE_B),
            "wrong rate": None,
        }
        for name, samples in bad.items():
            with self.subTest(name):
                if name == "wrong rate":
                    self.assertFalse(gate.enroll(tone(VOICE_A), 8000))
                else:
                    self.assertFalse(gate.enroll(samples, RATE))
                self.assertEqual(gate.count, 1)
        fake.mode = "raise"
        self.assertFalse(gate.enroll(tone(VOICE_A), RATE))
        self.assertEqual(gate.count, 1)
        fake.mode = "ok"
        self.assertTrue(gate.enroll(tone(VOICE_A), RATE))
        self.assertTrue(gate.enroll(tone(VOICE_A), RATE))
        self.assertTrue(gate.enrolled)

    def test_enroll_after_enrolled_is_rejected(self):
        gate, _ = make_gate()
        self.assertEqual(enroll_voice(gate, VOICE_A), [True, True, True])
        self.assertFalse(gate.enroll(tone(VOICE_B), RATE))
        self.assertEqual(gate.count, 3)
        self.assertFalse(gate.check(tone(VOICE_B), RATE))
        self.assertTrue(gate.check(tone(VOICE_A), RATE))


class CheckTest(unittest.TestCase):
    def setUp(self):
        self.gate, self.fake = make_gate()
        enroll_voice(self.gate, VOICE_A)
        self.pipeline = Pipeline(self.gate)

    def test_accept_really_calls_protected_callback(self):
        samples = tone(VOICE_A + 10.0)
        received = []

        def transcribe(audio):
            received.append(audio)
            return "text"

        self.assertEqual(self.gate.run_if_accepted(samples, RATE, transcribe), (True, "text"))
        self.assertEqual(len(received), 1)
        self.assertIs(received[0], samples)
        self.assertTrue(self.pipeline.feed(samples))
        self.assertEqual((self.pipeline.transcribed, self.pipeline.sent), (1, 1))

    def test_other_speaker_rejected_without_callbacks(self):
        self.assertFalse(self.pipeline.feed(tone(VOICE_B)))
        self.assertEqual((self.pipeline.transcribed, self.pipeline.sent), (0, 0))

    def test_threshold_decides(self):
        mixed = blend(VOICE_A, VOICE_B, 0.5)
        loose, _ = make_gate(0.5)
        strict, _ = make_gate(0.9)
        enroll_voice(loose, VOICE_A)
        enroll_voice(strict, VOICE_A)
        self.assertTrue(loose.check(mixed, RATE))
        self.assertFalse(strict.check(mixed, RATE))

    def test_bad_input_rejected_before_model_and_callbacks(self):
        good = tone(VOICE_A)
        bad = {
            "none": (None, RATE),
            "list": (good.tolist(), RATE),
            "silence": (np.zeros(2 * RATE, dtype=np.float32), RATE),
            "too quiet": (tone(VOICE_A, amp=1e-4), RATE),
            "short": (tone(VOICE_A, seconds=0.5), RATE),
            "too long": (tone(VOICE_A, seconds=sg.MAX_SECONDS + 0.01), RATE),
            "empty": (np.zeros(0, dtype=np.float32), RATE),
            "float64": (good.astype(np.float64), RATE),
            "int16": ((good * 32767).astype(np.int16), RATE),
            "two channels": (np.stack([good, good]), RATE),
            "nan": (np.where(np.arange(good.size) == 5, np.float32("nan"), good), RATE),
            "inf": (np.where(np.arange(good.size) == 5, np.float32("inf"), good), RATE),
            "over range": (tone(VOICE_A, amp=1.5), RATE),
            "rate 8000": (good, 8000),
            "rate float": (good, 16000.0),
            "rate str": (good, "16000"),
            "rate bool": (good, True),
        }
        calls = self.fake.calls
        for name, (samples, rate) in bad.items():
            with self.subTest(name):
                self.assertFalse(self.pipeline.feed(samples, rate))
                self.assertEqual(self.fake.calls, calls)
        self.assertEqual((self.pipeline.transcribed, self.pipeline.sent), (0, 0))

    def test_model_failure_rejected_without_callbacks(self):
        for mode in ("raise", "nan", "zero", "empty", "dim"):
            with self.subTest(mode):
                self.fake.mode = mode
                self.assertFalse(self.pipeline.feed(tone(VOICE_A)))
        self.assertEqual((self.pipeline.transcribed, self.pipeline.sent), (0, 0))
        self.fake.mode = "ok"
        self.assertTrue(self.pipeline.feed(tone(VOICE_A)))
        self.assertEqual((self.pipeline.transcribed, self.pipeline.sent), (1, 1))

    def test_vector_api_validates(self):
        good = sg.Frontend(FakeEmbedder()).embed(tone(VOICE_A), RATE)
        self.assertTrue(self.gate.check_vector(good))
        for bad in (None, good * 2.0, good[:8], good.astype(np.float32), good.tolist(), np.full(16, np.nan)):
            self.assertFalse(self.gate.check_vector(bad))

    def test_forget_clears_templates(self):
        self.assertTrue(self.pipeline.feed(tone(VOICE_A)))
        held = list(self.gate._segments) + [self.gate._template]
        self.gate.forget()
        self.assertEqual((self.gate.count, self.gate.enrolled), (0, False))
        self.assertTrue(all(not np.any(array) for array in held))
        self.assertFalse(self.pipeline.feed(tone(VOICE_A)))
        self.assertEqual((self.pipeline.transcribed, self.pipeline.sent), (1, 1))
        self.assertEqual(enroll_voice(self.gate, VOICE_B), [True, True, True])
        self.assertFalse(self.pipeline.feed(tone(VOICE_A)))
        self.assertTrue(self.pipeline.feed(tone(VOICE_B)))


class ArgumentTest(unittest.TestCase):
    def test_threshold_must_be_float_inside_unit_interval(self):
        frontend = sg.Frontend(FakeEmbedder())
        for bad in (0.0, 1.0, -0.1, 1.5, float("nan"), float("inf"), "0.5", None, True, 1):
            with self.subTest(repr(bad)):
                with self.assertRaises(ValueError):
                    sg.SpeakerGate(frontend, bad)

    def test_types(self):
        with self.assertRaises(TypeError):
            sg.Frontend(None)
        with self.assertRaises(TypeError):
            sg.SpeakerGate(FakeEmbedder(), 0.5)
        gate, _ = make_gate()
        with self.assertRaises(TypeError):
            gate.run_if_accepted(tone(VOICE_A), RATE, None)

    def test_decode_samples(self):
        samples = tone(VOICE_A, seconds=0.1)
        text = base64.b64encode(samples.astype("<f4").tobytes()).decode("ascii")
        np.testing.assert_array_equal(sg.decode_samples(text), samples)
        self.assertEqual(sg.decode_samples(text).dtype, np.float32)
        for bad in (None, 5, "", "!!!!", text[:-4] + "$$$$", base64.b64encode(b"abcde").decode(), "A" * (sg.MAX_B64_CHARS + 4)):
            self.assertIsNone(sg.decode_samples(bad))


def b64(samples):
    return base64.b64encode(samples.astype("<f4").tobytes()).decode("ascii")


def request(op, samples=None, **extra):
    obj = {"op": op}
    if samples is not None:
        obj.update(rate=RATE, samples=b64(samples))
    obj.update(extra)
    return json.dumps(obj).encode("utf-8") + b"\n"


def run_protocol(lines, threshold=0.8):
    gate, _ = make_gate(threshold)
    out = io.StringIO()
    sg.serve(gate, io.BytesIO(b"".join(lines)), out)
    return gate, out.getvalue()


class ProtocolTest(unittest.TestCase):
    def test_full_session(self):
        a, b = tone(VOICE_A), tone(VOICE_B)
        gate, text = run_protocol([
            request("check", a),
            request("enroll", np.zeros(2 * RATE, dtype=np.float32)),
            request("enroll", a),
            request("enroll", b),
            request("enroll", tone(VOICE_A, seconds=0.5)),
            request("enroll", tone(VOICE_A + 20.0)),
            request("check", a),
            request("enroll", tone(VOICE_A + 40.0)),
            request("enroll", a),
            request("check", a),
            request("check", b),
            request("check", tone(VOICE_A, seconds=0.5)),
            request("forget"),
            request("check", a),
            request("end"),
            request("check", a),
        ])
        self.assertEqual(text.splitlines(), [
            '{"status":"ready"}',
            '{"status":"reject"}',
            '{"status":"reject","count":0}',
            '{"status":"collecting","count":1}',
            '{"status":"reject","count":1}',
            '{"status":"reject","count":1}',
            '{"status":"collecting","count":2}',
            '{"status":"reject"}',
            '{"status":"enrolled","count":3}',
            '{"status":"reject","count":3}',
            '{"status":"accept"}',
            '{"status":"reject"}',
            '{"status":"reject"}',
            '{"status":"empty"}',
            '{"status":"reject"}',
        ])
        self.assertEqual(gate.count, 0)

    def test_malformed_requests_are_rejected(self):
        a = tone(VOICE_A)
        oversized = b'{"op":"check","rate":16000,"samples":"' + b"A" * (sg.MAX_LINE_BYTES + 10) + b'"}\n'
        gate, text = run_protocol([
            request("enroll", a),
            request("enroll", a),
            request("enroll", a),
            b"not json\n",
            b"[1, 2]\n",
            b"\xff\xfe\n",
            b"\n",
            request("verify", a),
            request("check", a, filename="x.wav"),
            request("check", a, speaker="someone"),
            json.dumps({"op": "check", "rate": 8000, "samples": b64(a)}).encode() + b"\n",
            json.dumps({"op": "check", "rate": RATE, "samples": "****"}).encode() + b"\n",
            json.dumps({"op": "check", "rate": RATE}).encode() + b"\n",
            oversized,
            request("check", a),
            request("forget"),
            request("enroll", a, filename="x.wav"),
            json.dumps({"op": "enroll", "rate": 8000, "samples": b64(a)}).encode() + b"\n",
        ])
        replies = [json.loads(line) for line in text.splitlines()]
        self.assertEqual(replies, [
            {"status": "ready"},
            {"status": "collecting", "count": 1},
            {"status": "collecting", "count": 2},
            {"status": "enrolled", "count": 3},
            *[{"status": "reject"}] * 10,
            {"status": "accept"},
            {"status": "empty"},
            {"status": "reject", "count": 0},
            {"status": "reject", "count": 0},
        ])
        self.assertTrue(all(set(reply) <= {"status", "count"} for reply in replies))
        self.assertEqual(gate.count, 0)


class EvalLogicTest(unittest.TestCase):
    def setUp(self):
        self.frontend = sg.Frontend(FakeEmbedder())

    def _enroll_vecs(self, make):
        return [self.frontend.embed(make(delta), RATE, enrolling=True) for delta in (0.0, 20.0, 40.0)]

    def test_path_must_stay_inside_root(self):
        root = Path(__file__).resolve().parent
        for bad in ("../x.wav", "a/../../x.wav", "/etc/x.wav", "", ".", None, 3):
            with self.subTest(repr(bad)):
                with self.assertRaises(ValueError):
                    pe.resolve_inside(root, bad, 0)
        self.assertEqual(pe.resolve_inside(root, "S0001/x.wav", 0), root / "S0001" / "x.wav")

    def test_unenrolled_speaker_stays_in_denominator(self):
        voices = (VOICE_A, VOICE_B, VOICE_C)
        enroll = [self._enroll_vecs(lambda delta, freq=freq: tone(freq + delta)) for freq in voices]
        enroll[2][1] = self.frontend.embed(np.zeros(2 * RATE, dtype=np.float32), RATE, enrolling=True)
        tests = []
        for target, freq in enumerate(voices):
            tests.append((target, self.frontend.embed(tone(freq + 5.0), RATE)))
            tests.append((target, self.frontend.embed(tone(freq + 15.0), RATE)))
            tests.append((target, self.frontend.embed(tone(freq, seconds=0.5), RATE)))
        counts = pe.run_trials(self.frontend, 0.8, enroll, tests)
        self.assertEqual(counts["speakers"], 3)
        self.assertEqual(counts["unenrolled_speakers"], 1)
        self.assertEqual(counts["test_utterances"], 9)
        self.assertEqual(counts["quality_rejected_utterances"], 3)
        self.assertEqual(counts["positive_trials"], 9)
        self.assertEqual(counts["negative_trials"], 18)
        self.assertEqual(counts["false_accepts"], 0)
        self.assertEqual(counts["false_rejects"], 5)
        self.assertEqual(counts["false_rejects_unenrolled"], 3)
        self.assertEqual(counts["false_rejects_quality"], 2)
        self.assertEqual(counts["false_rejects_score"], 0)

    def test_threshold_selection_clears_closest_impostor(self):
        # 两位“说话人”的假特征余弦为 1/sqrt(2)，网格上最低的 0 错接点应紧贴其上。
        makers = (
            lambda delta: tone(VOICE_A + delta),
            lambda delta: blend(VOICE_A + delta, VOICE_B + delta, 0.5),
        )
        enroll = [self._enroll_vecs(make) for make in makers]
        tests = [(target, self.frontend.embed(make(delta), RATE)) for target, make in enumerate(makers) for delta in (5.0, 15.0)]
        chosen = pe.select_threshold(self.frontend, enroll, tests)
        cosine = 1.0 / np.sqrt(2.0)
        self.assertGreater(chosen["zero_false_accept_floor"], cosine)
        self.assertLessEqual(chosen["zero_false_accept_floor"], cosine + 0.011)
        self.assertAlmostEqual(chosen["frozen"], chosen["zero_false_accept_floor"] + chosen["margin"])
        self.assertEqual(chosen["false_rejects_at_frozen"], 0)
        self.assertGreater(pe.run_trials(self.frontend, 0.5, enroll, tests)["false_accepts"], 0)
        self.assertEqual(pe.run_trials(self.frontend, chosen["frozen"], enroll, tests)["false_accepts"], 0)

    def test_cut_takes_voiced_part(self):
        padded = np.concatenate([np.zeros(RATE, dtype=np.float32), tone(VOICE_A, seconds=3.0), np.zeros(RATE, dtype=np.float32)])
        piece = pe.cut(padded, 1.5)
        self.assertEqual(piece.shape[0], int(1.5 * RATE))
        self.assertGreater(sg.voiced_span(piece)[2], 1.4)
        self.assertIs(pe.cut(padded, None), padded)
        self.assertIsNone(pe.cut(None, 1.5))
        self.assertIsNotNone(self.frontend.embed(pe.cut(padded, 1.5), RATE))
        self.assertIsNone(self.frontend.embed(pe.cut(padded, 0.8), RATE))


# 私有模板模式：192 维假特征，每个频带约 42 Hz，同一“说话人”的音调都落在同一频带中部。
VOICE_P, VOICE_Q = 310.0, 2525.0
NARROW = (0.0, 5.0, 10.0)
READY = {"status": "ready"}
REJECT = {"status": "reject"}
RESTORED = {"status": "restored"}
ACCEPT = {"status": "accept"}
EMPTY = {"status": "empty"}


def private_gate(threshold=0.8, private=True, bands=sg.TEMPLATE_DIM):
    fake = FakeEmbedder(bands=bands)
    return sg.SpeakerGate(sg.Frontend(fake), threshold, private_templates=private), fake


def session(lines, **kwargs):
    """一次 serve 相当于一个进程的生命周期：新的门、新的前端，结束即清空。"""
    gate, _ = private_gate(**kwargs)
    out = io.StringIO()
    sg.serve(gate, io.BytesIO(b"".join(lines)), out)
    return gate, [json.loads(line) for line in out.getvalue().splitlines()]


def raw(obj):
    return json.dumps(obj).encode("utf-8") + b"\n"


def restore(template):
    return raw({"op": "restore", "template": template})


def enroll_lines(freq):
    return [request("enroll", tone(freq + delta)) for delta in NARROW]


def pack(vec, dtype="<f4"):
    return base64.b64encode(np.asarray(vec, dtype=dtype).tobytes()).decode("ascii")


def exported(freq, threshold=0.8):
    _, replies = session(enroll_lines(freq) + [request("export")], threshold=threshold)
    return replies[-1]["template"]


def state(gate):
    return (gate.count, gate.enrolled, gate._exportable)


class PrivateTemplateTest(unittest.TestCase):
    def test_export_only_after_three_fresh_segments(self):
        clips = [tone(VOICE_P + delta) for delta in NARROW]
        gate, replies = session([
            request("export"),
            request("enroll", clips[0]),
            request("export"),
            request("enroll", clips[1]),
            request("export"),
            request("enroll", tone(VOICE_Q)),
            request("export"),
            request("enroll", clips[2]),
            raw({"op": "export", "format": "all"}),
            b'{"op":"export","op":"export"}\n',
            request("export"),
            request("export"),
            request("check", clips[0]),
        ])
        template = replies[11].get("template")
        self.assertEqual(replies, [
            READY,
            REJECT,
            {"status": "collecting", "count": 1},
            REJECT,
            {"status": "collecting", "count": 2},
            REJECT,
            {"status": "reject", "count": 2},
            REJECT,
            {"status": "enrolled", "count": 3},
            REJECT,
            REJECT,
            {"status": "template", "template": template},
            REJECT,
            ACCEPT,
        ])
        self.assertEqual(state(gate), (0, False, False))
        self.assertEqual((gate._segments, gate._template), ([], None))

        self.assertEqual(len(template), 1024)
        payload = base64.b64decode(template, validate=True)
        self.assertEqual(len(payload), 768)
        self.assertEqual(base64.b64encode(payload).decode("ascii"), template)
        vec = np.frombuffer(payload, dtype="<f4")
        self.assertEqual(vec.size, sg.TEMPLATE_DIM)
        self.assertTrue(np.isfinite(vec).all())
        self.assertAlmostEqual(float(np.linalg.norm(vec.astype(np.float64))), 1.0, places=6)
        frontend = sg.Frontend(FakeEmbedder(bands=sg.TEMPLATE_DIM))
        parts = [frontend.embed(clip, RATE, enrolling=True) for clip in clips]
        centroid = np.sum(parts, axis=0)
        centroid = centroid / np.linalg.norm(centroid)
        np.testing.assert_allclose(vec, centroid, atol=1e-6)
        for part in parts:
            self.assertFalse(np.array_equal(vec, part.astype("<f4")))

    def test_restore_in_new_session_matches_original(self):
        probes = [
            tone(VOICE_P + 2.0),
            tone(VOICE_P + 8.0),
            tone(VOICE_Q),
            blend(VOICE_P, VOICE_Q, 0.5),
            tone(VOICE_P, seconds=0.5),
        ]
        checks = [request("check", probe) for probe in probes]
        for threshold in (0.5, 0.8):
            with self.subTest(threshold=threshold):
                _, first = session(enroll_lines(VOICE_P) + [request("export")] + checks, threshold=threshold)
                self.assertEqual(first[4]["status"], "template")
                gate, second = session([restore(first[4]["template"])] + checks, threshold=threshold)
                self.assertEqual(second[:2], [READY, RESTORED])
                self.assertEqual(second[2:], first[5:])
                self.assertEqual(second[2:5], [ACCEPT, ACCEPT, REJECT])
                self.assertEqual(second[6], REJECT)
                self.assertEqual(state(gate), (0, False, False))

    def test_restored_gate_checks_only(self):
        template_p, template_q = exported(VOICE_P), exported(VOICE_Q)
        self.assertNotEqual(template_p, template_q)
        p, q = tone(VOICE_P + 3.0), tone(VOICE_Q + 3.0)
        _, replies = session([
            restore(template_p),
            request("check", p),
            request("check", q),
            request("enroll", p),
            request("export"),
            restore(template_q),
            restore(template_p),
            request("check", p),
            request("check", q),
            request("forget"),
            request("check", p),
            request("export"),
            request("enroll", p),
            request("forget"),
            restore(template_q),
            request("check", q),
            request("check", p),
        ])
        self.assertEqual(replies, [
            READY,
            RESTORED,
            ACCEPT,
            REJECT,
            {"status": "reject", "count": 3},
            REJECT,
            REJECT,
            REJECT,
            ACCEPT,
            REJECT,
            EMPTY,
            REJECT,
            REJECT,
            {"status": "collecting", "count": 1},
            EMPTY,
            RESTORED,
            ACCEPT,
            REJECT,
        ])

    def test_restored_gate_guards_callbacks(self):
        gate, _ = private_gate()
        self.assertTrue(gate.restore_template(exported(VOICE_P)))
        pipeline = Pipeline(gate)
        self.assertFalse(pipeline.feed(tone(VOICE_Q)))
        self.assertFalse(pipeline.feed(tone(VOICE_P, seconds=0.5)))
        self.assertFalse(pipeline.feed(np.zeros(2 * RATE, dtype=np.float32)))
        self.assertEqual((pipeline.transcribed, pipeline.sent), (0, 0))
        self.assertTrue(pipeline.feed(tone(VOICE_P + 4.0)))
        self.assertEqual((pipeline.transcribed, pipeline.sent), (1, 1))

    def test_restore_rejects_invalid_templates(self):
        good = np.zeros(sg.TEMPLATE_DIM, dtype=np.float32)
        good[7] = 1.0
        valid = pack(good)

        def changed(value):
            vec = good.copy()
            vec[0] = value
            return pack(vec)

        bad = {
            "null": None,
            "number": 5,
            "bool": True,
            "list": [valid],
            "object": {"b64": valid},
            "empty": "",
            "191 dims": pack(good[:-1]),
            "193 dims": pack(np.append(good, 0.0)),
            "16 dims": pack(np.eye(16)[0]),
            "float64 payload": pack(good, "<f8"),
            "big endian": pack(good, ">f4"),
            "illegal char": valid[:-1] + "*",
            "urlsafe char": valid[:-1] + "_",
            "non ascii": valid[:-1] + "\u00e9",
            "leading space": " " + valid[:-1],
            "newline": valid[:-1] + "\n",
            "padding": valid[:-2] + "==",
            "trailing data": valid + "AAAA",
            "nan": changed(np.nan),
            "inf": changed(np.inf),
            "-inf": changed(-np.inf),
            "zero": pack(np.zeros(sg.TEMPLATE_DIM)),
            "norm 2": pack(good * 2.0),
            "norm 1.001": pack(good * 1.001),
            "norm 0.999": pack(good * 0.999),
        }
        gate, _ = private_gate()
        for name, value in bad.items():
            with self.subTest(name):
                self.assertFalse(gate.restore_template(value))
                self.assertEqual(state(gate), (0, False, False))
                self.assertFalse(gate.check(tone(VOICE_P), RATE))
        probe = request("check", tone(VOICE_P + 4.0))
        _, replies = session([restore(value) for value in bad.values()] + [probe, restore(valid), probe])
        self.assertEqual(replies, [READY] + [REJECT] * (len(bad) + 1) + [RESTORED, ACCEPT])

    def test_malformed_template_messages_are_rejected(self):
        valid = exported(VOICE_P)
        quoted = json.dumps(valid).encode("ascii")
        probe = request("check", tone(VOICE_P + 4.0))
        lines = [
            raw({"op": "restore"}),
            raw({"op": "restore", "template": valid, "speaker": "me"}),
            raw({"op": "restore", "template": valid, "rate": RATE}),
            raw({"op": "restore", "Template": valid}),
            raw({"op": "Restore", "template": valid}),
            raw(["restore", valid]),
            b'{"op":"restore","template":' + quoted + b',"template":' + quoted + b"}\n",
            b'{"op":"restore","op":"restore","template":' + quoted + b"}\n",
            b'{"op":"forget","op":"restore","template":' + quoted + b"}\n",
            raw({"op": "restore", "template": "A" * sg.MAX_B64_CHARS}),
            b'{"op":"restore","template":"' + b"A" * (sg.MAX_LINE_BYTES + 10) + b'"}\n',
        ]
        _, replies = session(lines + [probe, restore(valid), probe])
        self.assertEqual(replies, [READY] + [REJECT] * (len(lines) + 1) + [RESTORED, ACCEPT])

    def test_restore_never_replaces_existing_state(self):
        template_p, template_q = exported(VOICE_P), exported(VOICE_Q)
        p, q = tone(VOICE_P + 3.0), tone(VOICE_Q + 3.0)
        _, replies = session([
            request("enroll", tone(VOICE_P)),
            restore(template_q),
            request("check", q),
            request("enroll", tone(VOICE_P + 5.0)),
            request("enroll", tone(VOICE_P + 10.0)),
            restore(template_q),
            restore("bogus"),
            request("check", p),
            request("check", q),
            request("export"),
        ])
        self.assertEqual(replies, [
            READY,
            {"status": "collecting", "count": 1},
            REJECT,
            REJECT,
            {"status": "collecting", "count": 2},
            {"status": "enrolled", "count": 3},
            REJECT,
            REJECT,
            ACCEPT,
            REJECT,
            {"status": "template", "template": template_p},
        ])

    def test_forget_and_end_clear_everything(self):
        template = exported(VOICE_P)
        gate, _ = private_gate()
        for delta in NARROW:
            self.assertTrue(gate.enroll(tone(VOICE_P + delta), RATE))
        self.assertEqual(state(gate), (3, True, True))
        held = list(gate._segments) + [gate._template]
        gate.forget()
        self.assertEqual(state(gate), (0, False, False))
        self.assertTrue(all(not np.any(array) for array in held))
        self.assertIsNone(gate.export_template())

        self.assertTrue(gate.restore_template(template))
        self.assertEqual(state(gate), (3, True, False))
        self.assertIsNone(gate.export_template())
        held = gate._template
        gate.forget()
        self.assertFalse(np.any(held))
        self.assertEqual(state(gate), (0, False, False))
        self.assertFalse(gate.check(tone(VOICE_P), RATE))

        ended, replies = session(enroll_lines(VOICE_P) + [request("end"), request("export")])
        self.assertEqual(replies[-1], {"status": "enrolled", "count": 3})
        self.assertEqual(state(ended), (0, False, False))
        self.assertEqual((ended._segments, ended._template), ([], None))
        closed, replies = session([restore(template)])
        self.assertEqual(replies, [READY, RESTORED])
        self.assertEqual(state(closed), (0, False, False))
        self.assertEqual((closed._segments, closed._template), ([], None))

    def test_dimension_is_validated_on_every_path(self):
        template = exported(VOICE_P)
        small = sg.Frontend(FakeEmbedder()).embed(tone(VOICE_A), RATE)

        gate, _ = private_gate(bands=16)
        self.assertEqual(enroll_voice(gate, VOICE_A), [True, True, True])
        self.assertIsNone(gate.export_template())
        gate.forget()
        self.assertFalse(gate.restore_template(template))
        self.assertEqual(state(gate), (0, False, False))

        gate, fake = private_gate(bands=16)
        self.assertTrue(gate.restore_template(template))
        pipeline = Pipeline(gate)
        self.assertFalse(pipeline.feed(tone(VOICE_A)))
        self.assertEqual(fake.calls, 1)
        self.assertFalse(gate.check_vector(small))
        self.assertFalse(gate.enroll_vector(small))
        self.assertEqual((pipeline.transcribed, pipeline.sent), (0, 0))

        gate, fake = private_gate()
        self.assertTrue(gate.restore_template(template))
        pipeline = Pipeline(gate)
        fake.mode = "dim"
        self.assertFalse(pipeline.feed(tone(VOICE_P)))
        self.assertEqual((pipeline.transcribed, pipeline.sent), (0, 0))
        fake.mode = "ok"
        self.assertTrue(pipeline.feed(tone(VOICE_P)))

    def test_default_mode_denies_export_and_restore(self):
        template = exported(VOICE_P)
        p = tone(VOICE_P + 3.0)
        lines = [restore(template), request("check", p)] + enroll_lines(VOICE_P)
        lines += [request("export"), restore(template), request("check", p)]
        _, replies = session(lines, private=False)
        self.assertEqual(replies, [
            READY,
            REJECT,
            REJECT,
            {"status": "collecting", "count": 1},
            {"status": "collecting", "count": 2},
            {"status": "enrolled", "count": 3},
            REJECT,
            REJECT,
            ACCEPT,
        ])
        frontend = sg.Frontend(FakeEmbedder(bands=sg.TEMPLATE_DIM))
        plain = sg.SpeakerGate(frontend, 0.8)
        self.assertFalse(plain.restore_template(template))
        for delta in NARROW:
            self.assertTrue(plain.enroll(tone(VOICE_P + delta), RATE))
        self.assertEqual(state(plain), (3, True, False))
        self.assertIsNone(plain.export_template())
        for bad in (1, "yes", None):
            with self.assertRaises(TypeError):
                sg.SpeakerGate(frontend, 0.8, private_templates=bad)

    def test_public_eval_is_unchanged_and_never_private(self):
        source = inspect.getsource(pe)
        for name in ("private_templates", "export_template", "restore_template"):
            self.assertNotIn(name, source)
        frontend = sg.Frontend(FakeEmbedder(bands=sg.TEMPLATE_DIM))
        voices = (VOICE_P, VOICE_Q)
        enroll = [[frontend.embed(tone(freq + delta), RATE, enrolling=True) for delta in NARROW] for freq in voices]
        tests = [(target, frontend.embed(tone(freq + delta), RATE)) for target, freq in enumerate(voices) for delta in (2.0, 7.0)]
        counts = pe.run_trials(frontend, 0.8, enroll, tests)
        self.assertEqual((counts["positive_trials"], counts["false_rejects"]), (4, 0))
        self.assertEqual((counts["negative_trials"], counts["false_accepts"]), (4, 0))
        self.assertEqual(counts["unenrolled_speakers"], 0)
        for target, freq in enumerate(voices):
            restored = sg.SpeakerGate(frontend, 0.8, private_templates=True)
            self.assertTrue(restored.restore_template(exported(freq)))
            self.assertEqual([restored.check_vector(vec) for _, vec in tests], [owner == target for owner, _ in tests])


class PrivateMainTest(unittest.TestCase):
    """用假模型走 main()：每次调用相当于一次进程启动。"""

    def run_main(self, flags, lines, pipe=True):
        loads = []

        def fake_load(path):
            loads.append(path)
            return sg.Frontend(FakeEmbedder(bands=sg.TEMPLATE_DIM))

        out = io.StringIO()
        stdin = types.SimpleNamespace(buffer=io.BytesIO(b"".join(lines)))
        with (
            mock.patch.object(sg, "load_frontend", fake_load),
            mock.patch.object(sg, "_stdio_is_pipe", lambda: pipe),
            mock.patch.object(sg, "_disable_core_dumps", lambda: None),
            mock.patch.object(sys, "stdin", stdin),
            contextlib.redirect_stdout(out),
        ):
            code = sg.main(["--model", str(Path(__file__).resolve()), "--threshold", "0.8"] + flags)
        return code, [json.loads(line) for line in out.getvalue().splitlines()], loads

    def test_flag_enables_export_then_restore_on_next_start(self):
        code, first, _ = self.run_main(["--private-templates"], enroll_lines(VOICE_P) + [request("export"), request("end")])
        self.assertEqual(code, 0)
        self.assertEqual([reply["status"] for reply in first], ["ready", "collecting", "collecting", "enrolled", "template"])
        probes = [request("check", tone(VOICE_P + 3.0)), request("check", tone(VOICE_Q))]
        code, second, _ = self.run_main(["--private-templates"], [restore(first[-1]["template"])] + probes)
        self.assertEqual(code, 0)
        self.assertEqual(second, [READY, RESTORED, ACCEPT, REJECT])

    def test_without_flag_export_and_restore_are_denied(self):
        template = exported(VOICE_P)
        lines = [restore(template)] + enroll_lines(VOICE_P) + [request("export"), restore(template)]
        code, replies, _ = self.run_main([], lines)
        self.assertEqual(code, 0)
        self.assertEqual(replies, [
            READY,
            REJECT,
            {"status": "collecting", "count": 1},
            {"status": "collecting", "count": 2},
            {"status": "enrolled", "count": 3},
            REJECT,
            REJECT,
        ])

    def test_private_mode_refuses_non_pipe_stdio_before_loading_model(self):
        code, replies, loads = self.run_main(["--private-templates"], [request("export")], pipe=False)
        self.assertEqual((code, replies, loads), (2, [{"status": "error"}], []))

    def test_flag_must_be_exact(self):
        for flags in (["--private"], ["--private-templates=1"], ["--private-templates", "yes"], ["--private_templates"]):
            with self.subTest(flags=flags):
                code, replies, loads = self.run_main(flags, [request("export")])
                self.assertEqual((code, replies, loads), (2, [{"status": "error"}], []))

    def test_stdio_must_both_be_pipes(self):
        read_fd, write_fd = os.pipe()
        with os.fdopen(read_fd, "rb") as reader, os.fdopen(write_fd, "w") as writer:
            with mock.patch.object(sys, "stdin", reader), mock.patch.object(sys, "stdout", writer):
                self.assertTrue(sg._stdio_is_pipe())
                for kind in (stat.S_IFREG, stat.S_IFCHR, stat.S_IFSOCK):
                    fake_stat = os.stat_result((kind | 0o600,) + (0,) * 9)
                    with mock.patch.object(os, "fstat", return_value=fake_stat):
                        self.assertFalse(sg._stdio_is_pipe())
            with mock.patch.object(sys, "stdin", reader), mock.patch.object(sys, "stdout", io.StringIO()):
                self.assertFalse(sg._stdio_is_pipe())
            with mock.patch.object(sys, "stdin", io.BytesIO()), mock.patch.object(sys, "stdout", writer):
                self.assertFalse(sg._stdio_is_pipe())


GAP = np.zeros(int(0.15 * RATE), dtype=np.float32)


def noise(seconds, level, seed):
    rng = np.random.default_rng(seed)
    return (rng.standard_normal(int(seconds * RATE)) * level).astype(np.float32)


def join(*parts):
    return np.concatenate(parts).astype(np.float32)


def speaker_changes(owner, other):
    """整句仍能通过、但中途换了“说话人”的片段：他人在后、在前、夹在中间。"""
    return {
        "other after": join(tone(owner, seconds=6.0), GAP, tone(other, seconds=2.5)),
        "other before": join(tone(other, seconds=2.5), GAP, tone(owner, seconds=6.0)),
        "other in the middle": join(tone(owner, seconds=4.0), GAP, tone(other, seconds=2.5), GAP, tone(owner, seconds=4.0)),
    }


def short_changes(owner, other):
    """两句相邻的短话：有声合计不足两个 1.4 秒窗，整句仍能通过。"""
    return {
        "other after": join(tone(owner, seconds=1.6), GAP, tone(other, seconds=1.0)),
        "other before": join(tone(other, seconds=1.0), GAP, tone(owner, seconds=1.6)),
    }


class FlakyEmbedder(FakeEmbedder):
    """前 healthy 次调用正常，之后按 late_mode 出错。"""

    def __init__(self, healthy, late_mode, bands=16):
        super().__init__(bands)
        self.healthy = healthy
        self.late_mode = late_mode

    def __call__(self, samples):
        if self.calls >= self.healthy:
            self.mode = self.late_mode
        return super().__call__(samples)


class CoherenceTest(unittest.TestCase):
    """私有模式下较长语音的同一说话人检查；默认模式保持原有行为。"""

    def setUp(self):
        self.gate, self.fake = private_gate(bands=16)
        self.plain, _ = make_gate()
        for gate in (self.gate, self.plain):
            self.assertEqual(enroll_voice(gate, VOICE_A), [True, True, True])
        self.pipeline = Pipeline(self.gate)

    def feed(self, samples):
        before = self.fake.calls
        accepted = self.pipeline.feed(samples)
        return accepted, self.fake.calls - before

    def test_window_layout_is_bounded_and_covers_voiced_speech(self):
        for seconds in (1.2, 1.9):
            self.assertEqual(sg.coherence_windows(tone(VOICE_A, seconds=seconds)), [])
        self.assertEqual(sg.coherence_windows(np.zeros(5 * RATE, dtype=np.float32)), [])
        shortest = int(sg.COHERENCE_MIN_WINDOW_SECONDS * RATE)
        for seconds in (2.1, 2.4, 2.7):
            with self.subTest(seconds=seconds):
                clip = tone(VOICE_A, seconds=seconds)
                spans = sg.coherence_windows(clip)
                self.assertEqual(len(spans), 2)
                lengths = [end - start for start, end in spans]
                self.assertTrue(all(shortest <= length < int(sg.COHERENCE_WINDOW_SECONDS * RATE) for length in lengths))
                self.assertLessEqual(abs(lengths[0] - lengths[1]), sg.HOP)
                self.assertEqual(spans[0][0], 0)
                self.assertLess(clip.shape[0] - spans[1][1], sg.HOP)
                self.assertTrue(0 <= spans[0][1] - spans[1][0] <= sg.FRAME + sg.HOP)
        minimum = int(sg.COHERENCE_WINDOW_SECONDS * RATE)
        for seconds in (2.9, 3.9, 5.0, 9.0, 25.0):
            with self.subTest(seconds=seconds):
                clip = tone(VOICE_A, seconds=seconds)
                spans = sg.coherence_windows(clip)
                self.assertTrue(2 < len(spans) <= sg.COHERENCE_MAX_WINDOWS)
                self.assertEqual(spans[0][0], 0)
                self.assertLess(clip.shape[0] - spans[-1][1], sg.HOP)
                self.assertTrue(all(end - start >= minimum for start, end in spans))
                for earlier, later in zip(spans, spans[1:]):
                    self.assertLess(earlier[0], later[0])
                    self.assertLessEqual(later[0], earlier[1])
                self.assertLessEqual(sum(end - start for start, end in spans), 2 * clip.shape[0])
        padded = join(np.zeros(RATE, dtype=np.float32), tone(VOICE_A, seconds=5.0), np.zeros(RATE, dtype=np.float32))
        spans = sg.coherence_windows(padded)
        self.assertGreaterEqual(spans[0][0], RATE - sg.FRAME)
        self.assertLessEqual(spans[-1][1], 6 * RATE + sg.FRAME)

    def test_short_speech_is_judged_by_whole_utterance_or_two_halves(self):
        expected_calls = {1.2: 1, 1.9: 1, 2.1: 3, 2.4: 3, 2.7: 3, 2.9: 4}
        for seconds, calls in expected_calls.items():
            with self.subTest(seconds=seconds):
                self.assertEqual(self.feed(tone(VOICE_A + 10.0, seconds=seconds)), (True, calls))
        self.assertEqual(self.feed(tone(VOICE_A, seconds=0.5)), (False, 0))
        self.assertEqual(self.feed(tone(VOICE_B, seconds=2.4)), (False, 1))
        accepted = len(expected_calls)
        self.assertEqual((self.pipeline.transcribed, self.pipeline.sent), (accepted, accepted))

    def test_short_adjacent_speakers_are_rejected(self):
        for name, clip in short_changes(VOICE_A, VOICE_B).items():
            with self.subTest(name):
                self.assertTrue(self.plain.check(clip, RATE))
                self.assertEqual(self.feed(clip), (False, 2 if name == "other after" else 3))
        self.assertEqual((self.pipeline.transcribed, self.pipeline.sent), (0, 0))

        guarded, _ = private_gate(threshold=0.5, bands=16)
        loose, _ = make_gate(0.5)
        for gate in (guarded, loose):
            self.assertEqual(enroll_voice(gate, VOICE_A), [True, True, True])
        for seconds in (1.05, 1.2, 1.56):
            with self.subTest(seconds=seconds):
                owner, other = tone(VOICE_A, seconds=seconds), tone(VOICE_B, seconds=seconds)
                for clip in (join(owner, GAP, other), join(other, GAP, owner)):
                    self.assertTrue(loose.check(clip, RATE))
                    self.assertFalse(guarded.check(clip, RATE))
                same = join(owner, GAP, tone(VOICE_A + 30.0, seconds=seconds))
                self.assertTrue(loose.check(same, RATE))
                self.assertTrue(guarded.check(same, RATE))

    def test_clean_extended_speech_passes_with_bounded_extraction(self):
        self.assertEqual(self.feed(tone(VOICE_A + 10.0, seconds=5.0)), (True, 5))
        accepted, calls = self.feed(join(tone(VOICE_A, seconds=4.0), GAP, tone(VOICE_A + 20.0, seconds=4.0)))
        self.assertTrue(accepted)
        self.assertTrue(2 < calls <= 1 + sg.COHERENCE_MAX_WINDOWS)
        longest = tone(VOICE_A, seconds=float(sg.MAX_SECONDS))
        seen = len(self.fake.lengths)
        self.assertEqual(self.feed(longest), (True, 1 + sg.COHERENCE_MAX_WINDOWS))
        windows = self.fake.lengths[seen + 1:]
        self.assertEqual(len(windows), sg.COHERENCE_MAX_WINDOWS)
        self.assertLess(max(windows), longest.shape[0] // 4)
        self.assertLessEqual(sum(windows), longest.shape[0] + max(windows))
        self.assertEqual((self.pipeline.transcribed, self.pipeline.sent), (3, 3))

    def test_speaker_change_inside_clip_is_rejected_early(self):
        expected_calls = {"other after": 2, "other before": 3}
        for name, clip in speaker_changes(VOICE_A, VOICE_B).items():
            with self.subTest(name):
                self.assertTrue(self.plain.check(clip, RATE))
                accepted, calls = self.feed(clip)
                self.assertFalse(accepted)
                self.assertEqual(calls, expected_calls.get(name, calls))
                self.assertTrue(2 <= calls <= 1 + sg.COHERENCE_MAX_WINDOWS)
        self.assertEqual((self.pipeline.transcribed, self.pipeline.sent), (0, 0))

    def test_equal_length_composites_pass_whole_but_fail_windows(self):
        guarded, _ = private_gate(threshold=0.5, bands=16)
        loose, _ = make_gate(0.5)
        for gate in (guarded, loose):
            self.assertEqual(enroll_voice(gate, VOICE_A), [True, True, True])
        composites = (
            join(tone(VOICE_A, seconds=3.0), GAP, tone(VOICE_B, seconds=3.0)),
            join(tone(VOICE_B, seconds=3.0), GAP, tone(VOICE_A, seconds=3.0)),
        )
        for clip in composites:
            self.assertTrue(loose.check(clip, RATE))
            self.assertFalse(guarded.check(clip, RATE))
        same = join(tone(VOICE_A, seconds=3.0), GAP, tone(VOICE_A + 30.0, seconds=3.0))
        self.assertTrue(loose.check(same, RATE))
        self.assertTrue(guarded.check(same, RATE))

    def test_unvoiced_noise_is_ignored_and_loud_noise_fails_closed(self):
        clip = join(
            noise(1.0, 0.002, 1),
            tone(VOICE_A, seconds=3.0),
            noise(2.0, 0.002, 2),
            tone(VOICE_A + 20.0, seconds=3.0),
            noise(1.0, 0.002, 3),
        )
        accepted, calls = self.feed(clip)
        self.assertTrue(accepted)
        self.assertTrue(2 < calls <= 1 + sg.COHERENCE_MAX_WINDOWS)
        self.assertEqual(self.feed(noise(5.0, 0.002, 4)), (False, 0))
        self.assertEqual(self.feed(noise(5.0, 0.1, 5)), (False, 1))
        tail = join(tone(VOICE_A, seconds=5.0), noise(2.5, 0.1, 6))
        self.assertTrue(self.plain.check(tail, RATE))
        self.assertEqual(self.feed(tail), (False, 2))
        self.assertEqual((self.pipeline.transcribed, self.pipeline.sent), (1, 1))

    def test_malformed_window_features_fail_closed(self):
        clip = tone(VOICE_A + 10.0, seconds=5.0)
        self.assertEqual(self.feed(clip), (True, 5))
        short = tone(VOICE_A + 10.0, seconds=2.4)
        fake = FlakyEmbedder(healthy=5, late_mode="nan")
        gate = sg.SpeakerGate(sg.Frontend(fake), 0.8, private_templates=True)
        self.assertEqual(enroll_voice(gate, VOICE_A), [True, True, True])
        self.assertFalse(gate.check(short, RATE))
        self.assertEqual(fake.calls, 6)
        for mode in ("raise", "nan", "zero", "empty", "dim"):
            with self.subTest(mode):
                fake = FlakyEmbedder(healthy=4, late_mode=mode)
                gate = sg.SpeakerGate(sg.Frontend(fake), 0.8, private_templates=True)
                self.assertEqual(enroll_voice(gate, VOICE_A), [True, True, True])
                pipeline = Pipeline(gate)
                self.assertFalse(pipeline.feed(clip))
                self.assertEqual(fake.calls, 5)
                self.assertEqual((pipeline.transcribed, pipeline.sent), (0, 0))
                enrolling = FlakyEmbedder(healthy=1, late_mode=mode)
                fresh = sg.SpeakerGate(sg.Frontend(enrolling), 0.8, private_templates=True)
                self.assertFalse(fresh.enroll(clip, RATE))
                self.assertEqual((fresh.count, enrolling.calls), (0, 2))

    def test_enrollment_rejects_composites_even_on_first_segment(self):
        composites = (
            join(tone(VOICE_A, seconds=3.0), GAP, tone(VOICE_B, seconds=3.0)),
            join(tone(VOICE_B, seconds=3.0), GAP, tone(VOICE_A, seconds=3.0)),
        )
        for clip in composites:
            gate, fake = private_gate(bands=16)
            self.assertFalse(gate.enroll(clip, RATE))
            self.assertEqual((gate.count, fake.calls), (0, 3))
            plain, _ = make_gate()
            self.assertTrue(plain.enroll(clip, RATE))

        gate, _ = private_gate(bands=16)
        self.assertTrue(gate.enroll(tone(VOICE_A, seconds=5.0), RATE))
        for name, clip in speaker_changes(VOICE_A, VOICE_B).items():
            with self.subTest(name):
                self.assertFalse(gate.enroll(clip, RATE))
                self.assertEqual(gate.count, 1)
        same = join(tone(VOICE_A + 10.0, seconds=3.0), GAP, tone(VOICE_A + 20.0, seconds=3.0))
        self.assertTrue(gate.enroll(same, RATE))
        self.assertTrue(gate.enroll(tone(VOICE_A + 30.0), RATE))
        self.assertTrue(gate.enrolled)
        self.assertTrue(gate.check(tone(VOICE_A, seconds=5.0), RATE))

    def test_enrollment_still_works_for_genuine_short_clips(self):
        gate, fake = private_gate(bands=16)
        short = join(tone(VOICE_A, seconds=1.2), GAP, tone(VOICE_B, seconds=1.2))
        self.assertFalse(gate.enroll(short, RATE))
        self.assertEqual((gate.count, fake.calls), (0, 3))
        self.assertFalse(gate.enroll(tone(VOICE_A, seconds=1.2), RATE))
        for count, seconds in enumerate((1.6, 2.4, 2.9), start=1):
            with self.subTest(seconds=seconds):
                self.assertTrue(gate.enroll(tone(VOICE_A + 10.0 * count, seconds=seconds), RATE))
                self.assertEqual(gate.count, count)
        self.assertTrue(gate.enrolled)
        for name, clip in short_changes(VOICE_A, VOICE_B).items():
            with self.subTest(name):
                self.assertFalse(gate.check(clip, RATE))
        self.assertTrue(gate.check(tone(VOICE_A, seconds=2.4), RATE))

        gate, _ = private_gate(bands=16)
        self.assertTrue(gate.enroll(tone(VOICE_A, seconds=2.4), RATE))
        for name, clip in short_changes(VOICE_A, VOICE_B).items():
            with self.subTest(name):
                self.assertFalse(gate.enroll(clip, RATE))
                self.assertEqual(gate.count, 1)

    def test_wire_is_unchanged_and_restored_profile_is_still_guarded(self):
        template = exported(VOICE_P)
        clean = tone(VOICE_P + 4.0, seconds=5.0)
        brief = tone(VOICE_P + 4.0, seconds=2.4)
        mixed = list(speaker_changes(VOICE_P, VOICE_Q).values()) + list(short_changes(VOICE_P, VOICE_Q).values())
        lines = [restore(template), request("check", clean)] + [request("check", clip) for clip in mixed]
        _, replies = session(lines + [request("check", clean), request("check", brief)])
        self.assertEqual(replies, [READY, RESTORED, ACCEPT] + [REJECT] * len(mixed) + [ACCEPT, ACCEPT])

        composite = join(tone(VOICE_P, seconds=3.0), GAP, tone(VOICE_Q, seconds=3.0))
        _, replies = session([request("enroll", composite), request("enroll", clean)])
        self.assertEqual(replies, [READY, {"status": "reject", "count": 0}, {"status": "collecting", "count": 1}])

        gate, _ = private_gate()
        self.assertTrue(gate.restore_template(template))
        pipeline = Pipeline(gate)
        for clip in mixed:
            self.assertFalse(pipeline.feed(clip))
        self.assertEqual((pipeline.transcribed, pipeline.sent), (0, 0))
        self.assertTrue(pipeline.feed(clean))
        self.assertEqual((pipeline.transcribed, pipeline.sent), (1, 1))


REAL_ENV = {
    name: os.environ.get(name, "")
    for name in ("SPEAKER_GATE_MODEL", "SPEAKER_GATE_PUBLIC_ROOT", "SPEAKER_GATE_THRESHOLD")
}
SHORT_SECONDS = 0.8


def _tally(pipeline):
    return (pipeline.transcribed, pipeline.sent)


@unittest.skipUnless(any(REAL_ENV.values()), "未提供 SPEAKER_GATE_MODEL / SPEAKER_GATE_PUBLIC_ROOT / SPEAKER_GATE_THRESHOLD（仅限公开数据）")
class RealModelTest(unittest.TestCase):
    """公开音频 + 真实模型，固定用 check 全组：每人前 3 句登记，其余 9 句是未参与登记的保留句。

    setUpClass 只如实记录每一步的结果与回调计数：不挑人、不挑句、不重试、不改阈值、不跳过。
    阈值必须由 SPEAKER_GATE_THRESHOLD 传入评测冻结的值。
    """

    @classmethod
    def setUpClass(cls):
        missing = [name for name, value in REAL_ENV.items() if not value]
        if missing:
            raise AssertionError(f"环境变量不完整，缺少 {missing}")
        threshold = float(REAL_ENV["SPEAKER_GATE_THRESHOLD"])
        speakers = pe.load_index(Path(REAL_ENV["SPEAKER_GATE_PUBLIC_ROOT"]).resolve(strict=True))["check"]
        clips = [[pe.read_wav(path) for path in paths] for paths in speakers]
        unreadable = sum(clip is None for group in clips for clip in group)
        if unreadable:
            raise AssertionError(f"check 组有 {unreadable} 个 wav 不可读或格式不符")
        frontend = sg.load_frontend(REAL_ENV["SPEAKER_GATE_MODEL"])
        n = sg.ENROLL_SEGMENTS
        cls.rows = []
        for target, group in enumerate(clips):
            gate = sg.SpeakerGate(frontend, threshold)
            pipeline = Pipeline(gate)
            row = {"before": [pipeline.feed(clip) for clip in group]}
            row["counts_before"] = _tally(pipeline)
            row["enroll"] = [gate.enroll(clip, RATE) for clip in group[:n]]
            row["count"] = gate.count
            row["enrolled"] = gate.enrolled
            row["own"] = [pipeline.feed(clip) for clip in group[n:]]
            row["counts_own"] = _tally(pipeline)
            row["cross"] = [
                pipeline.feed(clip) for other, rest in enumerate(clips) if other != target for clip in rest[n:]
            ]
            row["counts_cross"] = _tally(pipeline)
            pieces = [pe.cut(clip, SHORT_SECONDS) for clip in group[n:]]
            row["short_samples"] = [piece.shape[0] for piece in pieces]
            row["short"] = [pipeline.feed(piece) for piece in pieces]
            row["silence"] = pipeline.feed(np.zeros_like(group[n]))
            row["counts_short"] = _tally(pipeline)
            gate.forget()
            row["state_after_forget"] = (gate.count, gate.enrolled)
            row["forgotten"] = [pipeline.feed(clip) for clip in group[n:]]
            row["counts_final"] = _tally(pipeline)
            cls.rows.append(row)

    def _enrolled_rows(self):
        rows = [(index, row) for index, row in enumerate(self.rows) if row["enrolled"]]
        self.assertTrue(rows, "check 组没有任何人完成登记")
        return rows

    def test_whole_check_group_is_used(self):
        heldout = pe.PER_SPEAKER - sg.ENROLL_SEGMENTS
        self.assertEqual(len(self.rows), pe.N_SPEAKERS["check"])
        for index, row in enumerate(self.rows):
            with self.subTest(speaker_index=index):
                self.assertEqual(len(row["enroll"]), sg.ENROLL_SEGMENTS)
                self.assertEqual(len(row["own"]), heldout)
                self.assertEqual(len(row["cross"]), heldout * (len(self.rows) - 1))
                self.assertEqual(row["count"], sum(row["enroll"]))
                self.assertEqual(row["enrolled"], all(row["enroll"]))

    def test_nothing_passes_before_enrollment(self):
        for index, row in enumerate(self.rows):
            with self.subTest(speaker_index=index):
                self.assertFalse(any(row["before"]))
                self.assertEqual(row["counts_before"], (0, 0))

    def test_unenrolled_speakers_never_trigger_callbacks(self):
        for index, row in enumerate(self.rows):
            if row["enrolled"]:
                continue
            with self.subTest(speaker_index=index):
                self.assertLess(row["count"], sg.ENROLL_SEGMENTS)
                self.assertFalse(any(row["own"] + row["cross"] + row["short"] + row["forgotten"]))
                self.assertFalse(row["silence"])
                self.assertEqual(row["counts_final"], (0, 0))

    def test_enrolled_speakers_pass_unseen_sentences(self):
        for index, row in self._enrolled_rows():
            with self.subTest(speaker_index=index):
                passed = sum(row["own"])
                self.assertGreater(passed, 0, "已登记者的保留句全部被拒")
                self.assertEqual(row["counts_own"], (passed, passed))

    def test_other_speakers_are_rejected(self):
        for index, row in self._enrolled_rows():
            with self.subTest(speaker_index=index):
                self.assertEqual(sum(row["cross"]), 0, "他人的保留句被放行")
                self.assertEqual(row["counts_cross"], row["counts_own"])

    def test_short_audio_and_silence_are_rejected(self):
        self._enrolled_rows()
        limit = int(round(SHORT_SECONDS * RATE))
        for index, row in enumerate(self.rows):
            with self.subTest(speaker_index=index):
                self.assertTrue(all(0 < size <= limit for size in row["short_samples"]), "短音切片无效")
                self.assertFalse(any(row["short"]))
                self.assertFalse(row["silence"])
                self.assertEqual(row["counts_short"], row["counts_cross"])

    def test_forget_stops_previously_accepted_speaker(self):
        for index, row in self._enrolled_rows():
            with self.subTest(speaker_index=index):
                self.assertGreater(sum(row["own"]), 0, "忘记前没有任何通过，忘记检验无意义")
                self.assertEqual(row["state_after_forget"], (0, False))
                self.assertFalse(any(row["forgotten"]))
                self.assertEqual(row["counts_final"], row["counts_short"])


if __name__ == "__main__":
    unittest.main()
