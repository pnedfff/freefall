#!/usr/bin/env python3
"""公开数据离线评测。

判断全部走 speaker_gate 里桌面端所用的同一套 Frontend / SpeakerGate；
阈值只用 check 组整句选出并冻结，之后才读取 blind 组文件。
只输出聚合数与参数，不保存音频、向量、分数或原文。
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
import wave
from pathlib import Path
from typing import Any, Optional, Sequence

import numpy as np

import speaker_gate as sg

PARTS = ("check", "blind")
N_ITEMS = 240
N_SPEAKERS = {"check": 8, "blind": 12}
PER_SPEAKER = 12
MODES = (("full", None), ("1.5s", 1.5), ("0.8s", 0.8))
# 阈值网格与安全余量以百分位整数表示，均为事先固定的设计值。
GRID = range(20, 91)
MARGIN = 5


def resolve_inside(root: Path, filename: Any, pos: int) -> Path:
    if not isinstance(filename, str) or not filename:
        raise ValueError(f"index 第 {pos} 项 filename 无效")
    rel = Path(filename)
    if rel.is_absolute() or ".." in rel.parts:
        raise ValueError(f"index 第 {pos} 项路径不在数据根内")
    path = (root / rel).resolve()
    if path == root or not path.is_relative_to(root):
        raise ValueError(f"index 第 {pos} 项路径不在数据根内")
    return path


def load_index(root: Path) -> dict[str, list[list[Path]]]:
    """返回 {part: [每位说话人按 index 顺序的文件列表]}；不读取 words。"""
    with open(root / "index.json", "r", encoding="utf-8") as f:
        items = json.load(f)
    if not isinstance(items, list) or len(items) != N_ITEMS:
        raise ValueError(f"index.json 应为 {N_ITEMS} 项的数组")
    groups: dict[str, dict[str, list[Path]]] = {part: {} for part in PARTS}
    owner: dict[str, str] = {}
    seen: set[Path] = set()
    missing: list[int] = []
    for pos, item in enumerate(items):
        if not isinstance(item, dict):
            raise ValueError(f"index 第 {pos} 项不是对象")
        part, speaker = item.get("part"), item.get("speaker")
        if part not in PARTS or not isinstance(speaker, str) or not speaker:
            raise ValueError(f"index 第 {pos} 项 part/speaker 无效")
        if owner.setdefault(speaker, part) != part:
            raise ValueError(f"index 第 {pos} 项的说话人同时出现在两组")
        path = resolve_inside(root, item.get("filename"), pos)
        if path in seen:
            raise ValueError(f"index 第 {pos} 项文件重复")
        seen.add(path)
        if not path.is_file():
            missing.append(pos)
        groups[part].setdefault(speaker, []).append(path)
    if missing:
        raise ValueError(f"缺少 {len(missing)} 个音频文件，index 序号：{missing}")
    for part in PARTS:
        sizes = [len(paths) for paths in groups[part].values()]
        if len(sizes) != N_SPEAKERS[part] or any(size != PER_SPEAKER for size in sizes):
            raise ValueError(f"{part} 组应为 {N_SPEAKERS[part]} 人、每人 {PER_SPEAKER} 句，实际每人句数 {sizes}")
    return {part: list(groups[part].values()) for part in PARTS}


def read_wav(path: Path) -> Optional[np.ndarray]:
    """16kHz 单声道 int16 wav → float32；格式不符返回 None。"""
    try:
        with wave.open(str(path), "rb") as w:
            fmt = (w.getnchannels(), w.getsampwidth(), w.getframerate(), w.getcomptype())
            if fmt != (1, 2, sg.SAMPLE_RATE, "NONE"):
                return None
            raw = w.readframes(min(w.getnframes(), sg.MAX_SAMPLES + 1))
    except (OSError, EOFError, wave.Error):
        return None
    if not raw or len(raw) % 2:
        return None
    return np.frombuffer(raw, dtype="<i2").astype(np.float32) / np.float32(32768.0)


def cut(samples: Optional[np.ndarray], seconds: Optional[float]) -> Optional[np.ndarray]:
    """从实际有声起点截取约 seconds 秒；不越过最后的有声位置。"""
    if samples is None or seconds is None:
        return samples
    clean = sg.validate_audio(samples, sg.SAMPLE_RATE)
    span = sg.voiced_span(clean) if clean is not None else None
    if span is None:
        return samples
    start = span[0]
    stop = min(span[1], start + int(round(seconds * sg.SAMPLE_RATE)))
    return np.ascontiguousarray(samples[start:stop])


def embed_group(frontend: sg.Frontend, speakers: Sequence[Sequence[Path]]) -> dict:
    """每个文件只读一次；登记句与各时长检验句的嵌入各算一次，仅留在内存。"""
    data: dict = {
        "enroll": [],
        "tests": {name: [] for name, _ in MODES},
        "latency": {name: [] for name, _ in MODES},
        "unreadable_enroll": 0,
        "unreadable_tests": 0,
    }
    for target, paths in enumerate(speakers):
        vecs = []
        for path in paths[: sg.ENROLL_SEGMENTS]:
            samples = read_wav(path)
            data["unreadable_enroll"] += int(samples is None)
            vecs.append(frontend.embed(samples, sg.SAMPLE_RATE, enrolling=True))
        data["enroll"].append(vecs)
        for path in paths[sg.ENROLL_SEGMENTS:]:
            samples = read_wav(path)
            data["unreadable_tests"] += int(samples is None)
            for name, seconds in MODES:
                piece = cut(samples, seconds)
                started = time.perf_counter()
                vec = frontend.embed(piece, sg.SAMPLE_RATE)
                data["latency"][name].append((time.perf_counter() - started) * 1000.0)
                data["tests"][name].append((target, vec))
    return data


def run_trials(frontend: sg.Frontend, threshold: float, enroll: Sequence[Sequence[Any]], tests: Sequence[tuple]) -> dict:
    """每句检验音频与本组每位说话人的模板各比一次；未登记者留在分母里。"""
    gates = []
    rejected_segments = 0
    for vecs in enroll:
        gate = sg.SpeakerGate(frontend, threshold)
        rejected_segments += sum(not gate.enroll_vector(vec) for vec in vecs)
        gates.append(gate)
    enrolled = sum(int(gate.enrolled) for gate in gates)
    out = {
        "speakers": len(gates),
        "enrolled_speakers": enrolled,
        "unenrolled_speakers": len(gates) - enrolled,
        "enroll_segments_rejected": rejected_segments,
        "test_utterances": len(tests),
        "quality_rejected_utterances": sum(int(vec is None) for _, vec in tests),
        "positive_trials": 0,
        "false_rejects": 0,
        "false_rejects_unenrolled": 0,
        "false_rejects_quality": 0,
        "false_rejects_score": 0,
        "negative_trials": 0,
        "false_accepts": 0,
    }
    started = time.perf_counter()
    for target, vec in tests:
        for idx, gate in enumerate(gates):
            accepted = gate.check_vector(vec)
            if idx != target:
                out["negative_trials"] += 1
                out["false_accepts"] += int(accepted)
            else:
                out["positive_trials"] += 1
                if not accepted:
                    out["false_rejects"] += 1
                    cause = "unenrolled" if not gate.enrolled else "quality" if vec is None else "score"
                    out["false_rejects_" + cause] += 1
    trials = out["positive_trials"] + out["negative_trials"]
    out["decision_ms_per_trial"] = (time.perf_counter() - started) * 1000.0 / max(1, trials)
    for gate in gates:
        gate.forget()
    return out


def select_threshold(frontend: sg.Frontend, enroll: Sequence[Sequence[Any]], tests: Sequence[tuple]) -> dict:
    """只用开发集整句：取网格上“自此往上全部 0 错接”的最低点，再加固定余量后冻结。"""
    floor = None
    for step in reversed(GRID):
        if run_trials(frontend, step / 100, enroll, tests)["false_accepts"]:
            break
        floor = step
    if floor is None:
        raise RuntimeError("开发集在阈值网格上限仍有错接，无法选出阈值")
    frozen = min(floor + MARGIN, GRID[-1])
    at_floor = run_trials(frontend, floor / 100, enroll, tests)
    at_frozen = run_trials(frontend, frozen / 100, enroll, tests)
    if at_frozen["false_rejects"] >= at_frozen["positive_trials"]:
        raise RuntimeError("冻结阈值下开发集没有任何正例通过，阈值无意义")
    return {
        "method": "仅用 check 组整句；在网格上取自该点起往上全部 0 错接的最低阈值（此时正例通过最多），再加固定余量后冻结；blind 组与其他时长不参与",
        "grid": [GRID[0] / 100, GRID[-1] / 100, 0.01],
        "zero_false_accept_floor": floor / 100,
        "margin": MARGIN / 100,
        "frozen": frozen / 100,
        "false_rejects_at_floor": at_floor["false_rejects"],
        "false_rejects_at_frozen": at_frozen["false_rejects"],
        "positive_trials": at_frozen["positive_trials"],
        "negative_trials": at_frozen["negative_trials"],
    }


def _latency(values: Sequence[float], extra: float) -> dict:
    if not values:
        return {"count": 0, "median": None, "p90": None}
    arr = np.asarray(values, dtype=np.float64) + extra
    return {
        "count": int(arr.size),
        "median": round(float(np.percentile(arr, 50)), 3),
        "p90": round(float(np.percentile(arr, 90)), 3),
    }


def report(frontend: sg.Frontend, threshold: float, data: dict) -> dict:
    modes = {}
    for name, _ in MODES:
        counts = run_trials(frontend, threshold, data["enroll"], data["tests"][name])
        counts["unreadable_test_files"] = data["unreadable_tests"]
        counts["unreadable_enroll_files"] = data["unreadable_enroll"]
        counts["latency_ms"] = _latency(data["latency"][name], counts.pop("decision_ms_per_trial"))
        modes[name] = counts
    return modes


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="说话人筛选门公开数据离线评测（只输出聚合数）")
    parser.add_argument("--model", required=True, help="模型 onnx 绝对路径")
    parser.add_argument("--root", required=True, help="公开数据根目录绝对路径，内含 index.json")
    parser.add_argument("--out", required=True, help="输出目录绝对路径，写入 summary.json")
    args = parser.parse_args(argv)
    for name in ("model", "root", "out"):
        if not os.path.isabs(getattr(args, name)):
            parser.error(f"--{name} 必须是绝对路径")

    started = time.perf_counter()
    try:
        if not os.path.isfile(args.model):
            raise ValueError("模型文件不存在")
        root = Path(args.root).resolve(strict=True)
        index = load_index(root)
        frontend = sg.load_frontend(args.model)
    except Exception as exc:
        print(f"错误：{exc}", file=sys.stderr)
        return 2

    check = embed_group(frontend, index["check"])
    try:
        chosen = select_threshold(frontend, check["enroll"], check["tests"]["full"])
    except RuntimeError as exc:
        print(f"错误：{exc}", file=sys.stderr)
        return 3
    threshold = chosen["frozen"]
    results = {"check": report(frontend, threshold, check)}
    del check
    results["blind"] = report(frontend, threshold, embed_group(frontend, index["blind"]))

    summary = {
        "params": {
            "model_file": os.path.basename(args.model),
            "provider": "cpu",
            "num_threads": 1,
            "sample_rate": sg.SAMPLE_RATE,
            "enroll_segments": sg.ENROLL_SEGMENTS,
            "min_voiced_seconds": sg.MIN_VOICED_SECONDS,
            "enroll_min_voiced_seconds": sg.ENROLL_MIN_VOICED_SECONDS,
            "max_seconds": sg.MAX_SECONDS,
            "slice_seconds": {name: seconds for name, seconds in MODES},
        },
        "threshold": chosen,
        "results": results,
        "elapsed_seconds": round(time.perf_counter() - started, 2),
        "notes": [
            "每组内每人前 3 句登记，其余 9 句与本组全部模板逐一比较；未登记者的试验仍计入分母并记为错拒",
            "false_rejects = unenrolled + quality + score 三类之和；quality 含过短、无声、格式不符、文件不可读",
            "latency_ms 为单句质量检查 + 特征提取 + 一次判断的耗时",
            "本结果只说明说话人相似度筛选效果，不是身份认证，不得作为支付、发消息、解锁等操作的授权依据",
        ],
    }
    text = json.dumps(summary, ensure_ascii=False, indent=2)
    out_dir = Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "summary.json").write_text(text + "\n", encoding="utf-8")
    print(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
