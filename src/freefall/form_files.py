"""Local, in-memory Office form extraction and safe copy creation. No model access."""
from __future__ import annotations

import base64
import io
import posixpath
import re
import zipfile
from dataclasses import dataclass

from lxml import etree as ET
from openpyxl import Workbook, load_workbook
from openpyxl.cell.cell import MergedCell
from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
from openpyxl.utils import column_index_from_string, get_column_letter

X = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
R = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
W = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
SPACE = "{http://www.w3.org/XML/1998/namespace}space"
MAX_BYTES = 12 * 1024 * 1024
MAX_TEXT = 24000
MAX_FIELDS = 80


class FormError(ValueError):
    """Errors that are safe to show in the form window."""


def decode(data: str) -> bytes:
    raw = base64.b64decode(data, validate=True)
    if not raw or len(raw) > MAX_BYTES:
        raise FormError("请选择非空且不超过 12 MB 的文件。")
    return raw


def xml(raw: bytes):
    parser = ET.XMLParser(resolve_entities=False, no_network=True, load_dtd=False, huge_tree=False)
    tree = ET.fromstring(raw, parser)
    if tree.getroottree().docinfo.doctype:
        raise FormError("无法读取包含外部文档声明的文件。")
    return tree


def archive(raw: bytes) -> zipfile.ZipFile:
    z = zipfile.ZipFile(io.BytesIO(raw))
    names = z.namelist()
    if len(names) > 3000 or len(set(names)) != len(names) or sum(i.file_size for i in z.infolist()) > 48 * 1024 * 1024:
        raise FormError("文档结构过大或有重复内容，请另存一个精简副本。")
    if any(i.flag_bits & 1 for i in z.infolist()):
        raise FormError("无法处理加密文档，请使用未加密副本。")
    if any(n.lower().endswith("vbaproject.bin") or n.startswith(("_xmlsignatures/", "xl/activeX/", "word/activeX/")) for n in names):
        raise FormError("试用版不修改含宏、ActiveX 或数字签名的文件。")
    return z


@dataclass
class Field:
    label: str
    location: str
    part: str
    target: object


def label(text) -> str:
    return " ".join(str(text or "").split()).rstrip("：: ")


def positions(rows, blank):
    """One labelled blank to the right, or an empty data row below a header."""
    used = set()
    for ri, row in enumerate(rows):
        titles = [(ci, label(v)) for ci, v in enumerate(row) if isinstance(v, str) and 0 < len(label(v)) <= 80]
        headers = (len(titles) >= 2 and len(titles) == len(row) and ri + 1 < len(rows)
                   and all(blank(ri + 1, ci) for ci, _ in titles))
        for ci, text in titles:
            dest = (ri + 1, ci) if headers else (ri, ci + 1)
            if dest not in used and blank(*dest):
                used.add(dest)
                yield text, dest


def workbook_parts(z):
    rels = xml(z.read("xl/_rels/workbook.xml.rels"))
    paths = {rel.get("Id"): rel.get("Target") for rel in rels if rel.get("TargetMode") != "External"}
    wb = xml(z.read("xl/workbook.xml"))
    return {s.get("name"): posixpath.normpath(posixpath.join("xl", paths[s.get(R + "id")])).lstrip("/")
            for s in wb.find(X + "sheets") if s.get(R + "id") in paths}


def excel(raw: bytes, *, material=False):
    fields, lines = [], []
    with archive(raw) as z:
        paths = workbook_parts(z)
    book = load_workbook(io.BytesIO(raw), data_only=False, keep_links=False)
    try:
        for sheet in book.worksheets:
            if sheet.sheet_state != "visible" or sheet.protection.sheet:
                continue
            if sheet.max_row * sheet.max_column > 100000 or sheet.max_column > 200:
                raise FormError("表格过大，请只保留要填写的区域。")
            cols = max(2, sheet.max_column)
            hidden = {r - 1 for r, dim in sheet.row_dimensions.items() if dim.hidden}
            omitted = set()
            for key, dim in sheet.column_dimensions.items():
                if dim.hidden:
                    lo = dim.min or column_index_from_string(key)
                    omitted.update(range(lo - 1, dim.max or lo))
            cells = list(sheet.iter_rows(max_row=sheet.max_row, max_col=cols))
            rows = [[c.value if ri not in hidden and ci not in omitted and c.data_type not in {"f", "e"} else None
                     for ci, c in enumerate(row)] for ri, row in enumerate(cells)]
            if material:
                for row in rows:
                    line = " ｜ ".join(str(v) for v in row if v is not None)
                    if line:
                        lines.append(line)
                continue

            def blank(ri, ci):
                if ri in hidden or ci in omitted or ri >= len(cells) or ci >= cols:
                    return False
                c = cells[ri][ci]
                return (not isinstance(c, MergedCell) and c.value is None and c.data_type == "n"
                        and not c.hyperlink and not c.comment)

            for text, (ri, ci) in positions(rows, blank):
                addr = cells[ri][ci].coordinate
                fields.append(Field(text, f"{sheet.title} · {addr}", paths[sheet.title], addr))
    finally:
        book.close()
    return lines if material else fields


def word_text(element):
    return "".join(t.text or "" for t in element.iter(W + "t")
                   if not t.xpath("ancestor::w:del | ancestor::w:r/w:rPr/w:vanish",
                                  namespaces={"w": W[1:-1]})).strip()


def word(raw: bytes, *, material=False):
    part = "word/document.xml"
    with archive(raw) as z:
        doc = xml(z.read(part))
        if "word/settings.xml" in z.namelist():
            lock = xml(z.read("word/settings.xml")).find(W + "documentProtection")
            if lock is not None and lock.get(W + "enforcement") in {"1", "true", "on"}:
                raise FormError("文档受保护，请使用允许编辑的表格副本。")
    if material:
        return [line for p in doc.iter(W + "p") if (line := word_text(p))]
    fields = []
    for ti, table in enumerate(doc.find(W + "body").findall(W + "tbl")):
        cells = [row.findall(W + "tc") for row in table.findall(W + "tr")]
        rows = [[word_text(c) for c in row] for row in cells]

        def blank(ri, ci):
            if ri >= len(cells) or ci >= len(cells[ri]):
                return False
            c = cells[ri][ci]
            return (not rows[ri][ci] and c.find(W + "p") is not None
                    and all(c.find(".//" + W + key) is None
                            for key in ("vMerge", "sdt", "fldSimple", "fldChar", "drawing", "object", "tbl", "del", "vanish")))

        for text, (ri, ci) in positions(rows, blank):
            fields.append(Field(text, f"表 {ti + 1} · {ri + 1} 行 {ci + 1} 列", part, (ti, ri, ci)))
    return fields


def inspect(kind: str, raw: bytes) -> dict[str, Field]:
    if kind not in {"docx", "xlsx"}:
        raise FormError("请选择 Excel (.xlsx) 或 Word (.docx) 表格。")
    found = (excel if kind == "xlsx" else word)(raw)
    if not found:
        raise FormError("未找到可以填写的空格。请用左侧有字段名、右侧留空的表格，或试用示例。")
    if len(found) > MAX_FIELDS:
        raise FormError("候选字段超过 80 个，请先选取需要填写的表格。")
    return {f"F{i}": item for i, item in enumerate(found, 1)}


def material_text(kind: str, raw: bytes) -> str:
    if kind in {"docx", "xlsx"}:
        text = "\n".join((excel if kind == "xlsx" else word)(raw, material=True))
    elif kind in {"txt", "csv", "md"}:
        try:
            text = raw.decode("utf-8-sig")
        except UnicodeDecodeError:
            text = raw.decode("gb18030")
    else:
        raise FormError("请用 Excel、Word、PDF 或文本资料。")
    if not text.strip():
        raise FormError("没有读到文字，请粘贴必要的资料。")
    return text.strip()


def put_excel(root, addr, value):
    """Write literal text. Preserve the workbook relationships, styling, cached formulas and other parts."""
    number = int(re.search(r"\d+$", addr).group())
    row = root.find(f"{X}sheetData/{X}row[@r='{number}']")
    if row is None:
        raise FormError("目标行不存在，请换用已有空行。")
    cell = row.find(f"{X}c[@r='{addr}']")
    if cell is None:
        cell = ET.Element(X + "c", r=addr)
        col = column_index_from_string(addr.rstrip("0123456789"))
        for idx, other in enumerate(row):
            if other.tag == X + "c" and column_index_from_string(other.get("r").rstrip("0123456789")) > col:
                row.insert(idx, cell)
                break
        else:
            row.append(cell)
    if any(cell.find(X + t) is not None for t in ("f", "is")) or cell.findtext(X + "v"):
        raise FormError("目标格已有内容，已停止写入。")
    for child in cell.findall(X + "v"):
        cell.remove(child)
    cell.set("t", "inlineStr")
    text = ET.SubElement(ET.SubElement(cell, X + "is"), X + "t")
    text.set(SPACE, "preserve")
    text.text = value
    dim = root.find(X + "dimension")
    if dim is not None:
        from openpyxl.utils.cell import range_boundaries
        left, top, right, bottom = range_boundaries(dim.get("ref"))
        last = max(right, column_index_from_string(addr.rstrip("0123456789")))
        if last > right:
            dim.set("ref", f"{get_column_letter(left)}{top}:{get_column_letter(last)}{bottom}")


def put_word(root, target, value):
    ti, ri, ci = target
    table = root.find(W + "body").findall(W + "tbl")[ti]
    cell = table.findall(W + "tr")[ri].findall(W + "tc")[ci]
    if word_text(cell):
        raise FormError("目标格已有内容，已停止写入。")
    run = ET.SubElement(cell.find(W + "p"), W + "r")
    text = ET.SubElement(run, W + "t")
    text.set(SPACE, "preserve")
    text.text = value


def export(kind: str, raw: bytes, values: dict[str, str]) -> bytes:
    allowed = inspect(kind, raw)
    if not values or not set(values) <= allowed.keys():
        raise FormError("请选择可填写的空白字段。")
    out = io.BytesIO()
    with archive(raw) as src, zipfile.ZipFile(out, "w") as dst:
        edits = {}
        for fid, value in values.items():
            if not isinstance(value, str) or not value.strip() or len(value) > 1000 or re.search(r"[\x00-\x1f]", value):
                raise FormError("填写内容须为单行文字，最长 1000 字。")
            field = allowed[fid]
            if field.part not in edits:
                edits[field.part] = xml(src.read(field.part))
            (put_excel if kind == "xlsx" else put_word)(edits[field.part], field.target, value)
        for item in src.infolist():
            node = edits.get(item.filename)
            data = src.read(item) if node is None else ET.tostring(node, encoding="UTF-8", xml_declaration=True)
            dst.writestr(item, data)
    return out.getvalue()


def example() -> bytes:
    wb = Workbook()
    ws = wb.active
    ws.title = "报名信息"
    ws.merge_cells("A1:B1")
    ws["A1"] = "交流会报名表  /  虚构示例"
    ws["A1"].font = Font(size=15, bold=True, color="FFFFFF")
    ws["A1"].fill = PatternFill("solid", fgColor="233F54")
    ws.row_dimensions[1].height = 36
    ws.column_dimensions["A"].width = 20
    ws.column_dimensions["B"].width = 40
    line = Side(style="thin", color="DCE4EB")
    for i, caption in enumerate(("单位名称", "联系人", "所在城市", "联系电话"), 2):
        ws.cell(i, 1).value = caption
        ws.row_dimensions[i].height = 30
        for j in (1, 2):
            c = ws.cell(i, j)
            c.alignment = Alignment(vertical="center", indent=1)
            c.border = Border(bottom=line)
            c.font = Font(size=12, color="1E354A", bold=j == 1)
            c.fill = PatternFill("solid", fgColor="ECF1F5" if j == 1 else "FFFAF4")
    output = io.BytesIO()
    wb.save(output)
    return output.getvalue()
