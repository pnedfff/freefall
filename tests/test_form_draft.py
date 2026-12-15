"""Local synthetic forms only: never start a model, open a user's file or post input."""
import base64
from io import BytesIO
import json
from zipfile import ZipFile

from openpyxl import Workbook, load_workbook
import pytest

from freefall import form_draft as draft
from freefall.form_files import FormError, W, example, export, inspect, material_text, xml


def workbook_bytes(book):
    s = BytesIO()
    book.save(s)
    return s.getvalue()


def payload():
    return {"task": "请填表", "fields": [{"id": "F1", "label": "单位名称", "location": "勿分享 · B8"}],
            "notes": draft.SAMPLE_NOTES, "consent": True, "file": "never send this", "private_path": "/private"}


def test_only_permitted_labels_and_confirmed_text_go_to_subscription():
    p = draft.approved_payload(payload())
    assert set(p) == {"task", "fields", "notes"}
    assert p["fields"] == [{"id": "F1", "label": "单位名称"}]
    for bad in [False, 1, None, "yes"]:
        with pytest.raises(FormError, match="确认"):
            draft.approved_payload(dict(payload(), consent=bad))
    with pytest.raises(FormError):
        draft.approved_payload(dict(payload(), fields=[]))
    with pytest.raises(FormError):
        draft.approved_payload(dict(payload(), fields=payload()["fields"] * 2))


def test_missing_and_unverifiable_values_stay_empty():
    p = draft.approved_payload(payload())
    row = dict(id="F1", value="青禾示例中心", evidence="单位名称：青禾示例中心", status="supported")
    check = lambda item: draft.validate_result(p, {"rows": [item]})[0]
    assert check(row) == row
    for part in ({"value": "臆测的值"}, {"evidence": "假原文青禾示例中心"}, {"status": "missing"}, {"status": "conflict"}):
        assert check({**row, **part})["value"] == ""
    for invalid in [{"id": "F777"}, {"status": "claim"}, {"extra": "command"}]:
        with pytest.raises(FormError):
            check({**row, **invalid})


def test_structured_events_only():
    reply = {"rows": []}
    start = {"type": "turn.started"}
    answer = {"type": "item.completed", "item": {"type": "agent_message", "text": json.dumps(reply)}}
    end = {"type": "turn.completed"}
    notice = {"type": "item.completed", "item": {"type": "error", "message": "startup diagnostic"}}
    parse = lambda *events: draft.parse_events("\n".join(map(json.dumps, events)))
    assert parse(notice, start, answer, end) == reply
    assert parse(start, answer, end) == reply
    for events in [(start, answer), (start, notice, answer, end), (start, answer, {"type": "turn.failed"}),
                   (notice, end), (start, {"type": "item.started", "item": {"type": "command_execution"}}, answer, end),
                   (start, {"type": "item.completed", "item": {"type": "mcp_tool_call"}}, answer, end)]:
        with pytest.raises(FormError):
            parse(*events)


def test_refuse_api_key_auth_and_no_credentials_in_env(monkeypatch):
    monkeypatch.setenv("OPENAI_API_KEY", "test-sentinel")
    monkeypatch.setenv("CODEX_API_KEY", "test-sentinel")
    assert not any("KEY" in k for k in draft.cli_environment("/tmp"))
    monkeypatch.setattr(draft, "cli_path", lambda: "/mock")
    monkeypatch.setattr(draft.subprocess, "run", lambda *a, **k: draft.subprocess.CompletedProcess([], 0, b"using API key"))
    monkeypatch.setattr(draft.subprocess, "Popen", lambda *a, **k: pytest.fail("must not generate"))
    with pytest.raises(FormError, match="ChatGPT"):
        draft.run_codex(draft.approved_payload(payload()))


def test_example_roundtrip_never_calls_model(monkeypatch):
    monkeypatch.setattr(draft, "run_codex", lambda *_: pytest.fail("unexpected model"))
    eg = draft.handle({"action": "example"})
    raw = base64.b64decode(eg["file"])
    fields = inspect("xlsx", raw)
    assert [f.label for f in fields.values()] == ["单位名称", "联系人", "所在城市", "联系电话"]
    assert eg["fields"][0]["location"].endswith("B2")
    result = export("xlsx", raw, {"F1": "=2+2", "F2": "甲", "F4": "00123"})
    book = load_workbook(BytesIO(result))
    ws = book.active
    old = load_workbook(BytesIO(raw)).active
    assert ws["B2"].data_type == "s" and ws["B2"].value == "=2+2"
    assert ws["B3"].value == "甲" and ws["B4"].value is None and ws["B5"].value == "00123"
    assert ws["B2"].style_id == old["B2"].style_id and old["B2"].value is None
    assert str(ws.merged_cells) == "A1:B1"
    with pytest.raises(FormError):
        export("xlsx", raw, {"F15": "bad target"})
    assert "单位名称" in material_text("xlsx", raw)


def test_existing_hidden_and_formula_cells_are_not_targets():
    book = Workbook()
    ws = book.active
    ws.append(["单位", "不能覆盖"])
    ws.append(["日期", "=TODAY()"])
    ws.append(["隐藏行", None])
    ws.row_dimensions[3].hidden = True
    ws.append(["联系人", None])
    secret = book.create_sheet("不可见")
    secret["A1"] = "不能发送"
    secret.sheet_state = "hidden"
    raw = workbook_bytes(book)
    assert [f.label for f in inspect("xlsx", raw).values()] == ["联系人"]
    notes = material_text("xlsx", raw)
    assert all(x not in notes for x in ("隐藏行", "不能发送", "TODAY"))
    saved = load_workbook(BytesIO(export("xlsx", raw, {"F1": "李晴"})))
    assert saved.active["B1"].value == "不能覆盖" and saved.active["B2"].value == "=TODAY()"
    assert saved.active["B4"].value == "李晴" and saved["不可见"]["A1"].value == "不能发送"


def test_word_table_preserves_other_parts_and_populated_cells():
    ns = W[1:-1]
    code = f'<w:document xmlns:w="{ns}"><w:body><w:tbl>'
    for key, value in [("联系人", ""), ("部门", "已有部门")]:
        code += f'<w:tr><w:tc><w:p><w:r><w:t>{key}</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>{value}</w:t></w:r></w:p></w:tc></w:tr>'
    code += '</w:tbl></w:body></w:document>'
    buf = BytesIO()
    with ZipFile(buf, "w") as z:
        z.writestr("word/document.xml", code)
        z.writestr("word/styles.xml", b"same styles")
    raw = buf.getvalue()
    assert [f.label for f in inspect("docx", raw).values()] == ["联系人"]
    output = export("docx", raw, {"F1": "青禾 & 伙伴"})
    with ZipFile(BytesIO(output)) as z:
        assert z.read("word/styles.xml") == b"same styles"
    assert "青禾 & 伙伴" in material_text("docx", output)
    assert "已有部门" in material_text("docx", output)


def test_doctype_is_not_accepted():
    with pytest.raises(FormError):
        xml(b'<!DOCTYPE root [<!ENTITY x "ignored">]><root>&x;</root>')
