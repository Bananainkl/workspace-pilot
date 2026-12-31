#!/usr/bin/env python3
"""Zero-dependency Excel (.xlsx) builder & inspector for Workspace Pilot.

Uses only Python 3.12 stdlib (zipfile, xml, json, re).
Supports multiple sheets, PingFang HK typography, real live Excel formulas (=SUM, etc.),
currency/percent/integer/decimal number formats, financial color roles (input/formula/link/
assumption/total), auto column widths, freeze panes, and formula error inspection.

Usage:
  python3 xlsx_builder.py build spec.json output.xlsx
  python3 xlsx_builder.py inspect workbook.xlsx
"""

import argparse
import json
import math
import re
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path
from xml.sax.saxutils import escape

FORMULA_ERRORS = {"#REF!", "#DIV/0!", "#VALUE!", "#NAME?", "#N/A", "#NUM!", "#NULL!"}
_ILLEGAL_XML_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]")


def xattr(val: str) -> str:
    return escape(_ILLEGAL_XML_RE.sub("", str(val)), {'"': "&quot;", "'": "&apos;"})


def xtext(val: str) -> str:
    return escape(_ILLEGAL_XML_RE.sub("", str(val)))


def col_letter(idx: int) -> str:
    """1-based column index -> Excel column letters (1->A, 27->AA)."""
    out = []
    n = idx
    while n > 0:
        n, rem = divmod(n - 1, 26)
        out.append(chr(65 + rem))
    return "".join(reversed(out))


def sanitize_sheet_name(name: str, existing_lower: set[str]) -> str:
    raw = _ILLEGAL_XML_RE.sub("", str(name or "Sheet"))
    clean = re.sub(r"[:\\/?*\[\]]", "_", raw).strip().strip("'")[:31].strip("'") or "Sheet"
    base = clean
    i = 2
    while clean.lower() in existing_lower:
        suffix = f"_{i}"
        clean = base[: 31 - len(suffix)].strip("'") + suffix
        i += 1
    existing_lower.add(clean.lower())
    return clean


# Style index table (xf indices in xl/styles.xml):
# 0: Default text (PingFang HK 11, black)
# 1: Header (bold white on navy #1E2761)
# 2: Integer (#,##0)
# 3: Decimal (#,##0.00)
# 4: Currency (#,##0;(#,##0);"-")
# 5: Percent (0.0%)
# 6: Total text (bold, top thin + bottom double border, light gray fill #EEF2F7)
# 7: Total currency
# 8: Total percent
# 9: Total integer
# 10: Input blue text (financial model hardcoded input)
# 11: Input blue currency
# 12: Input blue percent
# 13: Assumption yellow fill (#FFF3B0)
# 14: Link green text (#008000)
# 15: Footnote muted italic (#6B7280)
STYLE_MAP = {
    ("normal", "text"): 0,
    ("normal", "integer"): 2,
    ("normal", "decimal"): 3,
    ("normal", "currency"): 4,
    ("normal", "percent"): 5,
    ("total", "text"): 6,
    ("total", "currency"): 7,
    ("total", "decimal"): 7,
    ("total", "percent"): 8,
    ("total", "integer"): 9,
    ("input", "text"): 10,
    ("input", "integer"): 10,
    ("input", "decimal"): 10,
    ("input", "currency"): 11,
    ("input", "percent"): 12,
    ("assumption", "text"): 13,
    ("assumption", "currency"): 13,
    ("assumption", "percent"): 13,
    ("link", "text"): 14,
    ("link", "currency"): 14,
    ("note", "text"): 15,
}


def build_styles_xml(font: str) -> str:
    f = xattr(font)
    return f"""<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <numFmts count="4">
    <numFmt numFmtId="164" formatCode="#,##0;(#,##0);&quot;-&quot;"/>
    <numFmt numFmtId="165" formatCode="0.0%"/>
    <numFmt numFmtId="166" formatCode="#,##0"/>
    <numFmt numFmtId="167" formatCode="#,##0.00"/>
  </numFmts>
  <fonts count="6">
    <font><sz val="11"/><color rgb="FF111827"/><name val="{f}"/></font>
    <font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="{f}"/></font>
    <font><b/><sz val="11"/><color rgb="FF111827"/><name val="{f}"/></font>
    <font><sz val="11"/><color rgb="FF0000FF"/><name val="{f}"/></font>
    <font><sz val="11"/><color rgb="FF008000"/><name val="{f}"/></font>
    <font><i/><sz val="10"/><color rgb="FF6B7280"/><name val="{f}"/></font>
  </fonts>
  <fills count="5">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FF1E2761"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFEEF2F7"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFFFF3B0"/><bgColor indexed="64"/></patternFill></fill>
  </fills>
  <borders count="3">
    <border><left/><right/><top/><bottom/><diagonal/></border>
    <border><left/><right/><top/><bottom style="thin"><color rgb="FFE5E7EB"/></bottom><diagonal/></border>
    <border><left/><right/><top style="thin"><color rgb="FF1E2761"/></top><bottom style="double"><color rgb="FF1E2761"/></bottom><diagonal/></border>
  </borders>
  <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
  <cellXfs count="16">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyFont="1" applyBorder="1" applyAlignment="1"><alignment vertical="center"/></xf>
    <xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1" applyAlignment="1"><alignment horizontal="center" vertical="center" wrapText="1"/></xf>
    <xf numFmtId="166" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="167" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="164" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="165" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="0" fontId="2" fillId="3" borderId="2" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment vertical="center"/></xf>
    <xf numFmtId="164" fontId="2" fillId="3" borderId="2" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="165" fontId="2" fillId="3" borderId="2" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="166" fontId="2" fillId="3" borderId="2" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="0" fontId="3" fillId="0" borderId="1" xfId="0" applyFont="1" applyBorder="1" applyAlignment="1"><alignment vertical="center"/></xf>
    <xf numFmtId="164" fontId="3" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="165" fontId="3" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="0" fontId="0" fillId="4" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment vertical="center"/></xf>
    <xf numFmtId="0" fontId="4" fillId="0" borderId="1" xfId="0" applyFont="1" applyBorder="1" applyAlignment="1"><alignment vertical="center"/></xf>
    <xf numFmtId="0" fontId="5" fillId="0" borderId="0" xfId="0" applyFont="1" applyAlignment="1"><alignment vertical="center"/></xf>
  </cellXfs>
</styleSheet>"""


def build_xlsx(spec: dict, out_path: Path) -> dict:
    font = str(spec.get("font") or "PingFang HK")
    sheets_spec = spec.get("sheets") or []
    if not sheets_spec:
        raise ValueError("spec.sheets must contain at least one sheet")

    shared_strings: list[str] = []
    ss_index: dict[str, int] = {}

    def intern(s: str) -> int:
        if s not in ss_index:
            ss_index[s] = len(shared_strings)
            shared_strings.append(s)
        return ss_index[s]

    used_names: set[str] = set()
    sheet_xmls: list[tuple[str, str]] = []
    total_formulas = 0

    for sh in sheets_spec:
        sname = sanitize_sheet_name(sh.get("name", "Sheet1"), used_names)
        headers = sh.get("headers") or []
        raw_rows = sh.get("rows") or []
        col_formats = [str(f).lower() for f in (sh.get("colFormats") or [])]
        explicit_widths = sh.get("colWidths") or []
        freeze_header = bool(sh.get("freezeHeader", bool(headers)))
        notes = sh.get("notes") or []

        max_cols = max(
            len(headers),
            max((len(r["cells"]) if isinstance(r, dict) else len(r) for r in raw_rows), default=0),
            1,
        )
        widths = [14.0] * max_cols
        for i, w in enumerate(explicit_widths[:max_cols]):
            widths[i] = float(w)

        xml_rows: list[str] = []
        row_num = 1

        if headers:
            cells_xml = []
            for c_idx, h in enumerate(headers, start=1):
                txt = str(h)
                if c_idx - 1 >= len(explicit_widths):
                    widths[c_idx - 1] = max(widths[c_idx - 1], min(42.0, len(txt) * 2.1 + 4.0))
                ref = f"{col_letter(c_idx)}{row_num}"
                cells_xml.append(f'<c r="{ref}" t="s" s="1"><v>{intern(txt)}</v></c>')
            xml_rows.append(f'<row r="{row_num}" ht="26" customHeight="1">{"".join(cells_xml)}</row>')
            row_num += 1

        for raw_row in raw_rows:
            if isinstance(raw_row, dict):
                role = str(raw_row.get("role") or "normal").lower()
                cells = raw_row.get("cells") or []
            else:
                role = "normal"
                cells = list(raw_row)
            cells_xml = []
            for c_idx, val in enumerate(cells, start=1):
                cell_role = role
                cell_fmt = col_formats[c_idx - 1] if c_idx - 1 < len(col_formats) else "text"
                actual_val = val
                if isinstance(val, dict):
                    actual_val = val.get("value")
                    cell_role = str(val.get("role") or cell_role).lower()
                    cell_fmt = str(val.get("format") or cell_fmt).lower()
                ref = f"{col_letter(c_idx)}{row_num}"
                style_id = STYLE_MAP.get((cell_role, cell_fmt), STYLE_MAP.get((cell_role, "text"), 0))
                if actual_val is None or actual_val == "":
                    cells_xml.append(f'<c r="{ref}" s="{style_id}"/>')
                elif isinstance(actual_val, bool):
                    cells_xml.append(f'<c r="{ref}" t="b" s="{style_id}"><v>{1 if actual_val else 0}</v></c>')
                elif isinstance(actual_val, (int, float)):
                    if isinstance(actual_val, float) and not math.isfinite(actual_val):
                        cells_xml.append(f'<c r="{ref}" s="{style_id}"/>')
                    else:
                        if cell_fmt == "text":
                            style_id = STYLE_MAP.get((cell_role, "decimal" if isinstance(actual_val, float) else "integer"), style_id)
                        cells_xml.append(f'<c r="{ref}" s="{style_id}"><v>{actual_val}</v></c>')
                elif isinstance(actual_val, str) and actual_val.startswith("="):
                    total_formulas += 1
                    formula = actual_val[1:]
                    cells_xml.append(f'<c r="{ref}" s="{style_id}"><f>{xtext(formula)}</f></c>')
                else:
                    s_val = str(actual_val)
                    if c_idx - 1 >= len(explicit_widths):
                        widths[c_idx - 1] = max(widths[c_idx - 1], min(44.0, len(s_val) * 1.9 + 3.0))
                    cells_xml.append(f'<c r="{ref}" t="s" s="{style_id}"><v>{intern(s_val)}</v></c>')
            ht = ' ht="24" customHeight="1"' if role == "total" else ' ht="21" customHeight="1"'
            xml_rows.append(f'<row r="{row_num}"{ht}>{"".join(cells_xml)}</row>')
            row_num += 1

        if notes:
            row_num += 1
            for note in notes:
                ref = f"A{row_num}"
                xml_rows.append(f'<row r="{row_num}"><c r="{ref}" t="s" s="15"><v>{intern(str(note))}</v></c></row>')
                row_num += 1

        cols_xml = "".join(
            f'<col min="{i}" max="{i}" width="{w:.1f}" customWidth="1"/>' for i, w in enumerate(widths, start=1)
        )
        pane_xml = (
            '<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>'
            if freeze_header and headers
            else '<sheetViews><sheetView workbookViewId="0"/></sheetViews>'
        )
        ws_xml = (
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            f"{pane_xml}<cols>{cols_xml}</cols><sheetData>{''.join(xml_rows)}</sheetData></worksheet>"
        )
        sheet_xmls.append((sname, ws_xml))

    wb_sheets_xml = "".join(
        f'<sheet name="{xattr(name)}" sheetId="{idx}" r:id="rId{idx}"/>'
        for idx, (name, _) in enumerate(sheet_xmls, start=1)
    )
    workbook_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        f"<sheets>{wb_sheets_xml}</sheets></workbook>"
    )

    rels = [
        f'<Relationship Id="rId{idx}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet{idx}.xml"/>'
        for idx in range(1, len(sheet_xmls) + 1)
    ]
    next_r = len(sheet_xmls) + 1
    rels.append(f'<Relationship Id="rId{next_r}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>')
    rels.append(f'<Relationship Id="rId{next_r + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/>')
    wb_rels_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        + "".join(rels)
        + "</Relationships>"
    )

    ss_items = "".join(f'<si><t xml:space="preserve">{xtext(s)}</t></si>' for s in shared_strings)
    shared_strings_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        f'<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="{len(shared_strings)}" uniqueCount="{len(shared_strings)}">'
        f"{ss_items}</sst>"
    )

    overrides = [
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>',
        '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>',
        '<Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>',
    ] + [
        f'<Override PartName="/xl/worksheets/sheet{idx}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        for idx in range(1, len(sheet_xmls) + 1)
    ]
    content_types_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        + "".join(overrides)
        + "</Types>"
    )
    root_rels_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        "</Relationships>"
    )

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("[Content_Types].xml", content_types_xml)
        zf.writestr("_rels/.rels", root_rels_xml)
        zf.writestr("xl/workbook.xml", workbook_xml)
        zf.writestr("xl/_rels/workbook.xml.rels", wb_rels_xml)
        zf.writestr("xl/styles.xml", build_styles_xml(font))
        zf.writestr("xl/sharedStrings.xml", shared_strings_xml)
        for idx, (_, ws_xml) in enumerate(sheet_xmls, start=1):
            zf.writestr(f"xl/worksheets/sheet{idx}.xml", ws_xml)

    return {
        "ok": True,
        "path": str(out_path.resolve()),
        "bytes": out_path.stat().st_size,
        "font": font,
        "sheets": [name for name, _ in sheet_xmls],
        "total_formulas": total_formulas,
    }


def inspect_xlsx(xlsx_path: Path) -> dict:
    ns = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
    r_ns = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
    with zipfile.ZipFile(xlsx_path, "r") as zf:
        sst: list[str] = []
        if "xl/sharedStrings.xml" in zf.namelist():
            sst_root = ET.fromstring(zf.read("xl/sharedStrings.xml"))
            for si in sst_root.findall(f"{ns}si"):
                sst.append("".join(t.text or "" for t in si.iter(f"{ns}t")))
        wb_root = ET.fromstring(zf.read("xl/workbook.xml"))
        rels_root = ET.fromstring(zf.read("xl/_rels/workbook.xml.rels"))
        rid_to_target = {rel.get("Id"): rel.get("Target") for rel in rels_root}

        sheets_out = []
        errors = []
        total_formulas = 0
        for sh in wb_root.findall(f".//{ns}sheet"):
            name = sh.get("name", "")
            rid = sh.get(f"{r_ns}id", "")
            target = rid_to_target.get(rid, "")
            zip_target = target.lstrip("/") if target.startswith("xl/") else f"xl/{target.lstrip('/')}"
            ws_root = ET.fromstring(zf.read(zip_target))
            preview_rows = []
            sheet_formulas = 0
            for row in ws_root.findall(f".//{ns}row"):
                row_vals = []
                for c in row.findall(f"{ns}c"):
                    ref = c.get("r", "")
                    t = c.get("t", "")
                    f_el = c.find(f"{ns}f")
                    v_el = c.find(f"{ns}v")
                    val = None
                    if t == "s" and v_el is not None and v_el.text is not None:
                        idx = int(v_el.text)
                        val = sst[idx] if 0 <= idx < len(sst) else v_el.text
                    elif t == "inlineStr":
                        val = "".join(el.text or "" for el in c.iter(f"{ns}t"))
                    elif v_el is not None:
                        val = v_el.text
                    if f_el is not None:
                        sheet_formulas += 1
                        total_formulas += 1
                    if t == "e" or (isinstance(val, str) and val in FORMULA_ERRORS):
                        errors.append({"sheet": name, "cell": ref, "error": val})
                    row_vals.append(f"={f_el.text} [{val}]" if f_el is not None else val)
                if len(preview_rows) < 12:
                    preview_rows.append(row_vals)
            sheets_out.append({"name": name, "formulas": sheet_formulas, "preview": preview_rows})

    return {
        "ok": len(errors) == 0,
        "path": str(xlsx_path.resolve()),
        "sheets_count": len(sheets_out),
        "total_formulas": total_formulas,
        "formula_errors": errors,
        "sheets": sheets_out,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Zero-dependency XLSX builder & inspector.")
    sub = parser.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build")
    b.add_argument("spec")
    b.add_argument("output")
    i = sub.add_parser("inspect")
    i.add_argument("file")
    args = parser.parse_args()
    if args.cmd == "build":
        spec = json.loads(Path(args.spec).read_text(encoding="utf-8"))
        print(json.dumps(build_xlsx(spec, Path(args.output)), ensure_ascii=False, indent=2))
        return 0
    res = inspect_xlsx(Path(args.file))
    print(json.dumps(res, ensure_ascii=False, indent=2))
    return 0 if res["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
