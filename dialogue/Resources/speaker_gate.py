#!/usr/bin/env python3
"""离线说话人筛选门。

只回答“这段话像不像已登记的人”，用于决定是否把音频交给转写；
不是身份认证，不授权任何系统操作。模板只在进程内存中，不写盘；默认不回显。
仅在显式 --private-templates 且标准输入输出均为管道时，才允许经管道导出/恢复归一化质心；
该模式下对较长的语音另做分窗的同一说话人检查，只会在整句判断之外增加拒绝。
"""
from __future__ import annotations

import argparse
import base64
import binascii
import json
import math
import os
import stat
import sys
from typing import Any, BinaryIO, Callable, Iterator, Optional, Sequence, TextIO

import numpy as np

SAMPLE_RATE = 16000
MAX_SECONDS = 25
MAX_SAMPLES = SAMPLE_RATE * MAX_SECONDS
ENROLL_SEGMENTS = 3
# 有声时长下限为固定设计值，不随数据调整；低于下限一律拒绝。
MIN_VOICED_SECONDS = 1.0
ENROLL_MIN_VOICED_SECONDS = 1.5
PEAK_LIMIT = 1.0
FRAME = 400
HOP = 160
ABS_RMS_FLOOR = 0.003
REL_RMS_FLOOR = 0.15
MAX_B64_CHARS = 4 * ((MAX_SAMPLES * 4 + 2) // 3)
MAX_LINE_BYTES = MAX_B64_CHARS + 256
# 私有模板格式：192 个小端 float32 的单位向量，标准 base64，无填充。
TEMPLATE_DIM = 192
TEMPLATE_BYTES = TEMPLATE_DIM * 4
TEMPLATE_B64_CHARS = 4 * ((TEMPLATE_BYTES + 2) // 3)
TEMPLATE_NORM_TOLERANCE = 1e-5
# 私有模式的分窗检查，均为固定设计值：每窗约 1.4 秒有声、最多 8 窗；
# 有声不足两个 1.4 秒窗但够两个 1.0 秒窗时，对半分成两窗。
# 窗口对模板的下限为整句阈值的 0.75 倍，窗口两两之间（两边都短）再乘一次 0.75。
COHERENCE_WINDOW_SECONDS = 1.4
COHERENCE_MIN_WINDOW_SECONDS = 1.0
COHERENCE_MAX_WINDOWS = 8
COHERENCE_RATIO = 0.75

_AUDIO_KEYS = {"op", "rate", "samples"}
_TEMPLATE_KEYS = {"op", "template"}


def validate_audio(samples: Any, rate: Any) -> Optional[np.ndarray]:
    """格式合格返回 float32 一维数组，否则 None。"""
    if type(rate) is not int or rate != SAMPLE_RATE:
        return None
    if not isinstance(samples, np.ndarray) or samples.dtype != np.float32 or samples.ndim != 1:
        return None
    if samples.shape[0] == 0 or samples.shape[0] > MAX_SAMPLES:
        return None
    if not np.isfinite(samples).all():
        return None
    peak = float(np.max(np.abs(samples)))
    if not 0.0 < peak <= PEAK_LIMIT:
        return None
    return np.ascontiguousarray(samples)


def _frame_rms(samples: np.ndarray) -> np.ndarray:
    count = (samples.shape[0] - FRAME) // HOP + 1
    if count <= 0:
        return np.empty(0, dtype=np.float64)
    total = np.concatenate(([0.0], np.cumsum(np.square(samples, dtype=np.float64))))
    starts = np.arange(count) * HOP
    return np.sqrt(np.maximum(total[starts + FRAME] - total[starts], 0.0) / FRAME)


def _voiced_frames(samples: np.ndarray) -> np.ndarray:
    rms = _frame_rms(samples)
    if rms.size == 0:
        return np.empty(0, dtype=np.intp)
    ref = float(np.percentile(rms, 95))
    if not ref >= ABS_RMS_FLOOR:
        return np.empty(0, dtype=np.intp)
    return np.flatnonzero(rms >= max(ABS_RMS_FLOOR, ref * REL_RMS_FLOOR))


def voiced_span(samples: np.ndarray) -> Optional[tuple[int, int, float]]:
    """能量法有声检测：返回 (起点采样, 终点采样, 有声秒数)，无有声内容返回 None。"""
    voiced = _voiced_frames(samples)
    if voiced.size == 0:
        return None
    start = int(voiced[0]) * HOP
    end = min(samples.shape[0], int(voiced[-1]) * HOP + FRAME)
    return start, end, voiced.size * HOP / SAMPLE_RATE


def coherence_windows(samples: np.ndarray) -> list[tuple[int, int]]:
    """按有声帧数（而非停顿位置）把语音排成首尾相接或略有重叠的连续窗口。

    通常每窗含 COHERENCE_WINDOW_SECONDS 秒有声，最多 COHERENCE_MAX_WINDOWS 窗（再长则加长窗），
    首窗起于有声起点、末窗止于有声终点。有声不足两个这样的窗、但够两个
    COHERENCE_MIN_WINDOW_SECONDS 秒的窗时，按有声帧数对半分成两窗；再短则返回空表。
    """
    voiced = _voiced_frames(samples)
    target = int(round(COHERENCE_WINDOW_SECONDS * SAMPLE_RATE / HOP))
    shortest = int(round(COHERENCE_MIN_WINDOW_SECONDS * SAMPLE_RATE / HOP))
    total = int(voiced.size)
    if total < 2 * shortest:
        return []
    if total < 2 * target:
        count, size = 2, -(-total // 2)
    else:
        count = min(COHERENCE_MAX_WINDOWS, -(-total // target))
        size = max(target, -(-total // count))
    spans = []
    for index in range(count):
        first = index * (total - size) // (count - 1)
        start = int(voiced[first]) * HOP
        end = min(samples.shape[0], int(voiced[first + size - 1]) * HOP + FRAME)
        spans.append((start, end))
    return spans


def _unit(raw: Any) -> Optional[np.ndarray]:
    try:
        vec = np.asarray(raw, dtype=np.float64)
    except (TypeError, ValueError):
        return None
    if vec.ndim != 1 or vec.size < 2 or not np.isfinite(vec).all():
        return None
    norm = float(np.linalg.norm(vec))
    if not math.isfinite(norm) or norm < 1e-6:
        return None
    return vec / norm


class Frontend:
    """质量门 + 特征提取：只产出单位向量或 None（拒绝）。"""

    def __init__(self, embed: Callable[[np.ndarray], Sequence[float]], dim: Optional[int] = None):
        if not callable(embed):
            raise TypeError("embed must be callable")
        self._embed = embed
        self._dim = dim

    def pin_dim(self, dim: int) -> bool:
        """维度未知时固定为 dim；已知时只在一致时返回 True。"""
        if self._dim is None:
            self._dim = dim
        return self._dim == dim

    def embed(self, samples: Any, rate: Any, *, enrolling: bool = False) -> Optional[np.ndarray]:
        clean = validate_audio(samples, rate)
        if clean is None:
            return None
        span = voiced_span(clean)
        need = ENROLL_MIN_VOICED_SECONDS if enrolling else MIN_VOICED_SECONDS
        if span is None or span[2] < need:
            return None
        return self._extract(clean[span[0]:span[1]])

    def _extract(self, audio: np.ndarray) -> Optional[np.ndarray]:
        try:
            raw = self._embed(audio)
        except Exception:
            return None
        vec = _unit(raw)
        if vec is None:
            return None
        if self._dim is None:
            self._dim = vec.size
        elif vec.size != self._dim:
            return None
        return vec

    def coherence_vectors(self, samples: Any, rate: Any) -> Iterator[Optional[np.ndarray]]:
        """逐个产出分窗向量，顺序为末窗、首窗、中间各窗；特征异常的窗口产出 None。

        惰性求值，调用方可在第一个不相容的窗口处停止；语音不够长时不产出任何窗口。
        """
        clean = validate_audio(samples, rate)
        if clean is None:
            yield None
            return
        spans = coherence_windows(clean)
        order = [len(spans) - 1, 0, *range(1, len(spans) - 1)] if spans else []
        for index in order:
            start, end = spans[index]
            yield self._extract(clean[start:end])


class SpeakerGate:
    """三段登记、余弦阈值判断。桌面端与评测共用这里的全部判断。"""

    def __init__(self, frontend: Frontend, threshold: float, *, private_templates: bool = False):
        if not isinstance(frontend, Frontend):
            raise TypeError("frontend must be a Frontend")
        if type(threshold) is not float or not 0.0 < threshold < 1.0:
            raise ValueError("threshold must be a float in (0, 1)")
        if type(private_templates) is not bool:
            raise TypeError("private_templates must be a bool")
        self._frontend = frontend
        self._threshold = threshold
        self._private = private_templates
        self._segments: list[np.ndarray] = []
        self._template: Optional[np.ndarray] = None
        self._exportable = False

    @property
    def count(self) -> int:
        return ENROLL_SEGMENTS if self._template is not None else len(self._segments)

    @property
    def enrolled(self) -> bool:
        return self._template is not None

    def _valid(self, vec: Any) -> bool:
        if not isinstance(vec, np.ndarray) or vec.dtype != np.float64 or vec.ndim != 1 or vec.size < 2:
            return False
        if not np.isfinite(vec).all() or abs(float(np.linalg.norm(vec)) - 1.0) > 1e-6:
            return False
        if self._template is not None:
            return vec.size == self._template.size
        return not self._segments or vec.size == self._segments[0].size

    def _consistent(self, vec: Any) -> bool:
        if self.enrolled or not self._valid(vec):
            return False
        if self._segments:
            ref = _unit(np.sum(self._segments, axis=0))
            if ref is None or not float(ref @ vec) >= self._threshold:
                return False
        return True

    def _windows_agree(self, samples: Any, rate: Any, reference: Optional[np.ndarray], size: int, pairwise: bool) -> bool:
        """私有模式的分窗检查：任一窗口特征异常、与参照不相容或（登记时）彼此不相容即为 False。"""
        floor = self._threshold * COHERENCE_RATIO
        seen: list[np.ndarray] = []
        try:
            for window in self._frontend.coherence_vectors(samples, rate):
                if not self._valid(window) or window.size != size:
                    return False
                seen.append(window)
                if reference is not None and not float(reference @ window) >= floor:
                    return False
                if pairwise and any(not float(other @ window) >= floor * COHERENCE_RATIO for other in seen[:-1]):
                    return False
            return True
        finally:
            for window in seen:
                window.fill(0.0)

    def enroll_vector(self, vec: Any) -> bool:
        if not self._consistent(vec):
            return False
        segments = self._segments + [vec.copy()]
        if len(segments) == ENROLL_SEGMENTS:
            template = _unit(np.sum(segments, axis=0))
            if template is None:
                return False
            self._template = template
            self._exportable = self._private
        self._segments = segments
        return True

    def check_vector(self, vec: Any) -> bool:
        if self._template is None or not self._valid(vec):
            return False
        return bool(float(self._template @ vec) >= self._threshold)

    def enroll(self, samples: Any, rate: Any) -> bool:
        if self.enrolled:
            return False
        vec = self._frontend.embed(samples, rate, enrolling=True)
        if self._private:
            if not self._consistent(vec):
                return False
            reference = _unit(np.sum(self._segments, axis=0)) if self._segments else None
            if not self._windows_agree(samples, rate, reference, vec.size, pairwise=True):
                return False
        return self.enroll_vector(vec)

    def check(self, samples: Any, rate: Any) -> bool:
        if not self.enrolled:
            return False
        if not self.check_vector(self._frontend.embed(samples, rate)):
            return False
        if not self._private:
            return True
        return self._windows_agree(samples, rate, self._template, self._template.size, pairwise=False)

    def run_if_accepted(self, samples: Any, rate: Any, action: Callable[[np.ndarray], Any]) -> tuple[bool, Any]:
        """仅在通过时调用 action(samples)；拒绝时返回 (False, None) 且不触碰 action。"""
        if not callable(action):
            raise TypeError("action must be callable")
        if not self.check(samples, rate):
            return False, None
        return True, action(samples)

    def export_template(self) -> Optional[str]:
        """私有模式下，对本进程内三段新登记得到的质心只导出一次；其余情况返回 None。

        不导出单段向量，也不导出恢复进来的质心。
        """
        if not self._exportable or self._template is None or self._template.size != TEMPLATE_DIM:
            return None
        text = base64.b64encode(self._template.astype("<f4").tobytes()).decode("ascii")
        if decode_template(text) is None:
            return None
        self._exportable = False
        return text

    def restore_template(self, text: Any) -> bool:
        """私有模式下，仅当门为空时装入一个合法质心；失败不改动任何状态。"""
        if not self._private or self._template is not None or self._segments:
            return False
        template = decode_template(text)
        if template is None or not self._frontend.pin_dim(TEMPLATE_DIM):
            return False
        self._template = template
        return True

    def forget(self) -> None:
        for segment in self._segments:
            segment.fill(0.0)
        if self._template is not None:
            self._template.fill(0.0)
        self._segments = []
        self._template = None
        self._exportable = False


def load_frontend(model_path: str) -> Frontend:
    import sherpa_onnx

    config = sherpa_onnx.SpeakerEmbeddingExtractorConfig(
        model=str(model_path), num_threads=1, provider="cpu", debug=False
    )
    if not config.validate():
        raise ValueError("invalid speaker model config")
    extractor = sherpa_onnx.SpeakerEmbeddingExtractor(config)

    def embed(samples: np.ndarray) -> Sequence[float]:
        stream = extractor.create_stream()
        stream.accept_waveform(SAMPLE_RATE, samples)
        stream.input_finished()
        if not extractor.is_ready(stream):
            raise RuntimeError("speaker model not ready")
        return extractor.compute(stream)

    dim = getattr(extractor, "dim", None)
    return Frontend(embed, dim=dim if type(dim) is int and dim >= 2 else None)


def decode_samples(text: Any) -> Optional[np.ndarray]:
    if not isinstance(text, str) or not text or len(text) > MAX_B64_CHARS or len(text) % 4:
        return None
    try:
        raw = base64.b64decode(text, validate=True)
    except (binascii.Error, ValueError):
        return None
    if not raw or len(raw) % 4 or len(raw) > MAX_SAMPLES * 4:
        return None
    return np.frombuffer(raw, dtype="<f4").astype(np.float32)


def decode_template(text: Any) -> Optional[np.ndarray]:
    """严格解析私有模板：规范 base64、恰好 192 个有限的小端 float32、单位范数。"""
    if type(text) is not str or len(text) != TEMPLATE_B64_CHARS:
        return None
    try:
        raw = base64.b64decode(text, validate=True)
    except (binascii.Error, ValueError):
        return None
    if len(raw) != TEMPLATE_BYTES or base64.b64encode(raw).decode("ascii") != text:
        return None
    vec = np.frombuffer(raw, dtype="<f4").astype(np.float64)
    if not np.isfinite(vec).all():
        return None
    norm = float(np.linalg.norm(vec))
    if not abs(norm - 1.0) <= TEMPLATE_NORM_TOLERANCE:
        return None
    return vec / norm


def _no_duplicate_keys(pairs: list) -> dict:
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("duplicate key")
    return obj


def handle(gate: SpeakerGate, line: bytes) -> Optional[dict]:
    """处理一行请求；返回 None 表示停止。"""
    reject = {"status": "reject"}
    try:
        msg = json.loads(line.decode("utf-8"), object_pairs_hook=_no_duplicate_keys)
    except (UnicodeDecodeError, ValueError, RecursionError):
        return reject
    if not isinstance(msg, dict):
        return reject
    op = msg.get("op")
    if op == "end":
        return None
    if op == "forget":
        gate.forget()
        return {"status": "empty"}
    if op == "enroll":
        ok = False
        if set(msg) == _AUDIO_KEYS:
            samples = decode_samples(msg["samples"])
            ok = samples is not None and gate.enroll(samples, msg["rate"])
        if not ok:
            return {"status": "reject", "count": gate.count}
        return {"status": "enrolled" if gate.enrolled else "collecting", "count": gate.count}
    if op == "export":
        template = gate.export_template() if set(msg) == {"op"} else None
        return reject if template is None else {"status": "template", "template": template}
    if op == "restore":
        if set(msg) == _TEMPLATE_KEYS and gate.restore_template(msg["template"]):
            return {"status": "restored"}
        return reject
    if op == "check" and set(msg) == _AUDIO_KEYS:
        samples = decode_samples(msg["samples"])
        if samples is not None and gate.check(samples, msg["rate"]):
            return {"status": "accept"}
    return reject


def serve(gate: SpeakerGate, stdin: BinaryIO, stdout: TextIO) -> None:
    def emit(obj: dict) -> None:
        stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
        stdout.flush()

    emit({"status": "ready"})
    try:
        while True:
            line = stdin.readline(MAX_LINE_BYTES + 1)
            if not line:
                break
            if len(line) > MAX_LINE_BYTES and not line.endswith(b"\n"):
                while True:
                    rest = stdin.readline(65536)
                    if not rest or rest.endswith(b"\n"):
                        break
                emit({"status": "reject"})
                continue
            if not line.strip():
                continue
            reply = handle(gate, line)
            if reply is None:
                break
            emit(reply)
    finally:
        gate.forget()


class _QuietParser(argparse.ArgumentParser):
    def error(self, message: str):
        raise ValueError(message)


def _stdio_is_pipe() -> bool:
    """标准输入与标准输出都必须是管道；终端、文件、设备一律不算。"""
    try:
        return all(stat.S_ISFIFO(os.fstat(stream.fileno()).st_mode) for stream in (sys.stdin, sys.stdout))
    except (OSError, ValueError, AttributeError):
        return False


def _disable_core_dumps() -> None:
    try:
        import resource

        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    except (ImportError, ValueError, OSError):
        pass


def main(argv: Optional[Sequence[str]] = None) -> int:
    try:
        parser = _QuietParser(add_help=False, allow_abbrev=False)
        parser.add_argument("--model", required=True)
        parser.add_argument("--threshold", required=True, type=float)
        parser.add_argument("--private-templates", action="store_true")
        args = parser.parse_args(sys.argv[1:] if argv is None else list(argv))
        if not os.path.isabs(args.model) or not os.path.isfile(args.model):
            raise ValueError("model must be an absolute path to a file")
        if args.private_templates:
            if not _stdio_is_pipe():
                raise ValueError("private templates require pipe stdin and stdout")
            _disable_core_dumps()
        gate = SpeakerGate(load_frontend(args.model), args.threshold, private_templates=args.private_templates)
    except Exception:
        sys.stdout.write('{"status":"error"}\n')
        sys.stdout.flush()
        return 2
    try:
        serve(gate, sys.stdin.buffer, sys.stdout)
    except Exception:
        return 1
    return 0


if __name__ == "__main__":
    # 终端不出现任何调试内容：原生库与解释器的 stderr 一并丢弃。
    try:
        _null = os.open(os.devnull, os.O_WRONLY)
        os.dup2(_null, 2)
        os.close(_null)
    except OSError:
        pass
    sys.exit(main())
