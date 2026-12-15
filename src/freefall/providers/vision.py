"""Single-step Chinese commands. Vision supplies locations, never instructions."""
from __future__ import annotations

import asyncio
import json
import re
import unicodedata
from dataclasses import dataclass

from .base import Frame, NoAction, StreamTiming
from ..commands import Command, parse_line
from ..decide.local import RISKY

SENSITIVE = re.compile(
    r"发送|發送|提交|删除|刪除|移除|清空|抹掉|购买|購買|下单|下單|付款|支付|转账|轉帳|"
    r"发布|發佈|發表|授权|授權|允许|允許|确认|確認|同意|安装|安裝|共享|分享|上传|上傳|"
    r"approve|allow|authorize|install|upload|share|agree", re.I
)


@dataclass(frozen=True)
class Label:
    text: str
    x: int
    y: int
    confidence: float


def recognize(frame: Frame) -> list[Label]:
    import objc
    import Vision
    from Foundation import NSData, NSDictionary

    with objc.autorelease_pool():
        request = Vision.VNRecognizeTextRequest.alloc().init()
        request.setRecognitionLevel_(Vision.VNRequestTextRecognitionLevelAccurate)
        request.setRecognitionLanguages_(["zh-Hans", "en-US"])
        request.setUsesLanguageCorrection_(False)
        data = NSData.dataWithBytes_length_(frame.jpeg, len(frame.jpeg))
        handler = Vision.VNImageRequestHandler.alloc().initWithData_options_(data, NSDictionary.dictionary())
        ok, _ = handler.performRequests_error_([request], None)
        if not ok:
            raise NoAction("识屏失败，请检查录屏权限后重试。")
        labels = []
        for observation in request.results() or ():
            for candidate in observation.topCandidates_(1):
                box = observation.boundingBox()
                # Vision: lower-left origin, normalized. Freefall: top-left, screenshot pixels.
                x = int((box.origin.x + box.size.width / 2) * frame.width)
                y = int((1 - box.origin.y - box.size.height / 2) * frame.height)
                labels.append(Label(str(candidate.string()), x, y, float(candidate.confidence())))
        return labels


def normalized(text):
    return "".join(unicodedata.normalize("NFKC", text).casefold().split())


def plan(task: str, frame: Frame, read=recognize) -> tuple[str, str]:
    if not task.isprintable() or len(task) > 256:
        raise NoAction("一次只接受一条不超过 256 字的单行口令。")
    text = task.strip().removeprefix("请").strip()
    if text.startswith("输入"):
        value = text[2:].strip()
        line = "type " + json.dumps(value, ensure_ascii=False)
        cmd = parse_line(line)
        if not isinstance(cmd, Command) or cmd.args.get("text") != value:
            raise NoAction("请输入单行文字，使用直引号。")
        return line, "输入文字，不按回车"
    text = text.rstrip("。！？").strip()
    if text in {"向上滚动", "向下滚动", "上滑", "下滑"}:
        dy = -400 if "上" in text else 400
        return f"scroll {frame.width // 2} {frame.height // 2} 0 {dy}", text
    match = re.fullmatch(r"(查找|找到|定位|点击|点按)\s*(.+)", text)
    if not match:
        raise NoAction("本机识屏一次只支持一条查找、点击、滚动或输入口令。请打开目标窗口，再试「查找 可见文字」。")
    verb, target = match.groups()
    target = target.strip(" “”。「」\"")
    key = normalized(target)
    if not key or len(key) > 48:
        raise NoAction("请给出简短、完整的屏幕文字。")
    click = verb in {"点击", "点按"}
    if click and (SENSITIVE.search(key) or RISKY.search(key) or RISKY.search(target)):
        raise NoAction("敏感操作请手动完成。")
    labels = read(frame)
    matches = [item for item in labels if normalized(item.text) == key]
    if not click and not matches:
        matches = [item for item in labels if key in normalized(item.text)]
    if not matches:
        raise NoAction("没有找到目标文字。请让文字完整显示在主屏幕上。默认不识别 Freefall 自己的窗口。")
    if len(matches) != 1:
        raise NoAction("屏幕上有多个匹配项，请只保留一个目标。")
    item = matches[0]
    if not (item.confidence >= 0.5 and 0 <= item.x < frame.width and 0 <= item.y < frame.height):
        raise NoAction("文字位置不够确定，请放大后重试。")
    return f"{'click' if click else 'move'} {item.x} {item.y}", f"{verb}「{target}」"


class VisionProvider:
    name = "vision:zh"
    supports_images = True
    supports_audio_in = False
    single_step = True

    def __init__(self, model):
        if model != "zh":
            raise ValueError("Use vision:zh")

    async def stream(self, messages, *, images=(), tools=(), max_tokens=800):
        self.timing = StreamTiming()
        self.timing.mark_headers()
        if not images:
            raise NoAction("未收到画面，请检查录屏权限。")
        try:
            line, summary = await asyncio.to_thread(plan, messages[-1].content, images[-1])
        except NoAction:
            raise
        except Exception as exc:
            raise NoAction("无法使用本机文字识别，请检查 Vision 依赖。") from exc
        self.timing.mark_token()
        yield line + "\ndone " + json.dumps(summary, ensure_ascii=False) + "\n"
        self.timing.mark_done()
