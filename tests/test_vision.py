"""Local command planning, including a real Vision pass on a synthetic image."""
import asyncio
import sys
from io import BytesIO
from pathlib import Path

import pytest
from PIL import Image, ImageDraw, ImageFont

from freefall.commands import parse_line
from freefall.providers import get_provider
from freefall.providers.vision import Label, NoAction, plan
from freefall.types import Frame, Message

FRAME = Frame(b"", 800, 460, 0)
SEARCH = Label("搜索", 340, 156, 0.5)


def test_single_step():
    assert plan("请点击 搜索。", FRAME, lambda _: [SEARCH])[0] == "click 340 156"
    assert plan("查找索", FRAME, lambda _: [SEARCH])[0] == "move 340 156"
    assert plan("向下滚动", FRAME)[0] == "scroll 400 230 0 400"
    assert plan("向上滚动", FRAME)[0] == "scroll 400 230 0 -400"
    text = '你好 "Freefall" \\npress return'
    line, _ = plan("输入 " + text, FRAME)
    assert len(line.splitlines()) == 1 and parse_line(line).args["text"] == text


@pytest.mark.parametrize("task", [
    "点击发送", "点击 付 款", "点击Order", "点击 ＳＥＮＤ", "点击删除", "输入\npress return",
    "输入", "打开微信", "查找", "点击搜索\n点击发送", "输入" + "好" * 255,
])
def test_rejected_without_ocr(task):
    with pytest.raises(NoAction):
        plan(task, FRAME, lambda _: pytest.fail("must refuse before OCR"))


@pytest.mark.parametrize("labels", [
    [], [SEARCH, SEARCH], [Label("搜索框", 50, 30, 1)], [Label("搜索", -1, 22, 1)],
    [Label("搜索", 200, 22, 0.2)], [Label("搜索", 200, 460, 1)],
])
def test_never_guess_click(labels):
    with pytest.raises(NoAction):
        plan("点击搜索", FRAME, lambda _: labels)


@pytest.mark.skipif(sys.platform != "darwin", reason="Apple Vision on macOS")
def test_real_vision_chinese_and_flipped_y():
    font = Path("/System/Library/Fonts/STHeiti Medium.ttc")
    if not font.exists():
        pytest.skip("Chinese test font is not installed")
    screen = Image.new("RGB", (800, 460), "white")
    ImageDraw.Draw(screen).text((300, 135), "搜索", font=ImageFont.truetype(str(font), 40), fill="black")
    jpeg = BytesIO()
    screen.save(jpeg, "JPEG")
    frame = Frame(jpeg.getvalue(), 800, 460, 0)

    async def run():
        provider = get_provider("vision:zh")
        return "".join([s async for s in provider.stream([Message("user", "点击 搜索")], images=[frame])])

    action, done = asyncio.run(run()).splitlines()
    cmd = parse_line(action)
    assert cmd.verb == "click" and 315 < cmd.args["x"] < 365 and 136 < cmd.args["y"] < 178
    assert parse_line(done).verb == "done"


def test_differentiate_unsupported_task_and_text_not_found():
    with pytest.raises(NoAction, match="本机识屏一次只支持"):
        plan("请读完这份文件再填表", FRAME, lambda _: pytest.fail("unsupported request must not use OCR"))
    with pytest.raises(NoAction, match="目标文字"):
        plan("查找 搜索", FRAME, lambda _: [])
