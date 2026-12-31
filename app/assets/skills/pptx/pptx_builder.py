#!/usr/bin/env python3
"""Zero-dependency PowerPoint (.pptx) builder & inspector for Workspace Pilot.

Uses only Python 3.12 stdlib (zipfile, xml, struct, json).
Generates standards-compliant 16:9 widescreen (13.333" x 7.5") OOXML presentations
with curated executive color palettes, PingFang HK (a:ea) + Arial (a:latin) typography,
varied slide layouts (cover, section, kpi_grid, two_column, table, image_split,
content, closing), embedded local PNG/JPEG images, and speaker notes.

Usage:
  python3 pptx_builder.py build spec.json presentation.pptx
  python3 pptx_builder.py inspect presentation.pptx
"""

import argparse
import json
import math
import re
import struct
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path
from xml.sax.saxutils import escape

_ILLEGAL_XML_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]")
_HEX6_RE = re.compile(r"^[0-9A-F]{6}$")
_HEX3_RE = re.compile(r"^[0-9A-F]{3}$")

EMU_PER_INCH = 914400
SLIDE_W = int(round(13.333 * EMU_PER_INCH))
SLIDE_H = int(round(7.5 * EMU_PER_INCH))

THEMES = {
    "illustrated_atlas": {
        "primary": "163838",
        "secondary": "355453",
        "accent": "A63422",
        "darkBg": "173C3C",
        "lightBg": "FAF5E9",
        "cardBg": "F2ECE0",
        "textDark": "1A2424",
        "textMuted": "686158",
        "textLight": "FAF5E9",
        "textLightMuted": "C6D4CE",
        "border": "D8CFC0",
        "rule": "BAAEA0",
    },
    "executive_editorial": {
        "primary": "0F172A",
        "secondary": "334155",
        "accent": "0284C7",
        "darkBg": "0F172A",
        "lightBg": "F8FAFC",
        "cardBg": "FFFFFF",
        "textDark": "0F172A",
        "textMuted": "475569",
        "textLight": "F8FAFC",
        "textLightMuted": "CBD5E1",
        "border": "E2E8F0",
        "rule": "CBD5E1",
    },
    "midnight_executive": {
        "primary": "1E2761",
        "secondary": "3B5998",
        "accent": "2563EB",
        "darkBg": "111827",
        "lightBg": "FFFFFF",
        "cardBg": "F3F6FB",
        "textDark": "111827",
        "textMuted": "4B5563",
        "textLight": "F9FAFB",
        "textLightMuted": "CBD5E1",
        "border": "DCE3F0",
    },
    "ocean_gradient": {
        "primary": "065A82",
        "secondary": "1C7293",
        "accent": "0891B2",
        "darkBg": "0B2545",
        "lightBg": "FFFFFF",
        "cardBg": "F0F8FA",
        "textDark": "0F172A",
        "textMuted": "475569",
        "textLight": "F8FAFC",
        "textLightMuted": "BAE6FD",
        "border": "CFE6EE",
    },
    "charcoal_minimal": {
        "primary": "18181B",
        "secondary": "3F3F46",
        "accent": "2563EB",
        "darkBg": "121215",
        "lightBg": "FFFFFF",
        "cardBg": "F4F4F5",
        "textDark": "18181B",
        "textMuted": "52525B",
        "textLight": "FAFAFA",
        "textLightMuted": "A1A1AA",
        "border": "E4E4E7",
    },
    "teal_trust": {
        "primary": "028090",
        "secondary": "00A896",
        "accent": "02C39A",
        "darkBg": "062E36",
        "lightBg": "FFFFFF",
        "cardBg": "F0FAF8",
        "textDark": "0F2A2E",
        "textMuted": "4B6569",
        "textLight": "F7FEFC",
        "textLightMuted": "A7F3D0",
        "border": "CCEBE5",
    },
    "forest_moss": {
        "primary": "2C5F2D",
        "secondary": "4B7F52",
        "accent": "16A34A",
        "darkBg": "142916",
        "lightBg": "FFFFFF",
        "cardBg": "F3F8F3",
        "textDark": "142916",
        "textMuted": "4B5E4D",
        "textLight": "F7FAF7",
        "textLightMuted": "BBF7D0",
        "border": "D6E6D7",
    },
    "warm_terracotta": {
        "primary": "9A3412",
        "secondary": "B85042",
        "accent": "C2410C",
        "darkBg": "271410",
        "lightBg": "FFFFFF",
        "cardBg": "FAF5F2",
        "textDark": "1C1917",
        "textMuted": "57534E",
        "textLight": "FAFAF9",
        "textLightMuted": "FED7AA",
        "border": "E7DDD6",
    },
}


def clean_hex_color(val: str | None, default: str = "1E2761") -> str:
    raw = str(val or "").strip().lstrip("#").upper()
    if _HEX6_RE.match(raw):
        return raw
    if _HEX3_RE.match(raw):
        return "".join(ch * 2 for ch in raw)
    return default


def xattr(val: str) -> str:
    clean = _ILLEGAL_XML_RE.sub("", str(val))
    return escape(clean, {'"': "&quot;", "'": "&apos;"})


def xtext(val: str) -> str:
    return escape(_ILLEGAL_XML_RE.sub("", str(val)))


def inches(v: float) -> int:
    return int(round(float(v) * EMU_PER_INCH))


def read_image_size(path: Path) -> tuple[int, int, str]:
    data = path.read_bytes()
    if data[:8] == b"\x89PNG\r\n\x1a\n" and len(data) >= 24:
        w, h = struct.unpack(">II", data[16:24])
        if w > 0 and h > 0:
            return w, h, "png"
    if data[:2] == b"\xff\xd8":
        i = 2
        while i + 2 <= len(data):
            if data[i] != 0xFF:
                i += 1
                continue
            while i < len(data) and data[i] == 0xFF:
                i += 1
            if i >= len(data):
                break
            marker = data[i]
            i += 1
            if marker in (0x00, 0x01, 0xD8, 0xD9) or (0xD0 <= marker <= 0xD7):
                continue
            if i + 2 > len(data):
                break
            seg_len = struct.unpack(">H", data[i : i + 2])[0]
            if seg_len < 2 or i + seg_len > len(data):
                break
            if marker in (0xC0, 0xC1, 0xC2, 0xC3) and seg_len >= 7:
                h, w = struct.unpack(">HH", data[i + 3 : i + 7])
                if w > 0 and h > 0:
                    return w, h, "jpeg"
            i += seg_len
    return 1536, 1024, path.suffix.lstrip(".").lower() or "png"


def font_rpr(
    *,
    size_pt: float,
    color: str,
    bold: bool = False,
    italic: bool = False,
    cjk_font: str = "PingFang HK",
    latin_font: str = "Arial",
) -> str:
    sz = int(round(size_pt * 100))
    b = ' b="1"' if bold else ""
    it = ' i="1"' if italic else ""
    clr = clean_hex_color(color, "1A2424")
    return (
        f'<a:rPr lang="zh-HK" sz="{sz}"{b}{it} dirty="0">'
        f'<a:solidFill><a:srgbClr val="{clr}"/></a:solidFill>'
        f'<a:latin typeface="{xattr(latin_font)}"/>'
        f'<a:ea typeface="{xattr(cjk_font)}"/>'
        f'<a:cs typeface="{xattr(cjk_font)}"/>'
        f"</a:rPr>"
    )


def paragraph_xml(
    text: str,
    *,
    size_pt: float,
    color: str,
    bold: bool = False,
    italic: bool = False,
    align: str = "l",
    bullet: bool = False,
    space_after_pt: float = 8.0,
    cjk_font: str = "PingFang HK",
    latin_font: str = "Arial",
) -> str:
    spc = int(round(space_after_pt * 100))
    bu = (
        '<a:buFont typeface="Arial"/><a:buChar char="•"/>'
        if bullet
        else "<a:buNone/>"
    )
    ind = ' marL="285750" indent="-200025"' if bullet else ""
    return (
        f'<a:p><a:pPr algn="{align}"{ind}><a:spcAft><a:spcPts val="{spc}"/></a:spcAft>{bu}</a:pPr>'
        f"<a:r>{font_rpr(size_pt=size_pt, color=color, bold=bold, italic=italic, cjk_font=cjk_font, latin_font=latin_font)}"
        f"<a:t>{xtext(text)}</a:t></a:r></a:p>"
    )


def rect_shape(
    sp_id: int,
    name: str,
    x_in: float,
    y_in: float,
    w_in: float,
    h_in: float,
    *,
    fill: str | None = None,
    border: str | None = None,
    rounded: bool = False,
    paragraphs: list[str] | None = None,
    valign: str = "t",
    pad_in: float = 0.08,
) -> str:
    geom = "roundRect" if rounded else "rect"
    av = '<a:gd name="adj" fmla="val 6500"/>' if rounded else ""
    fill_xml = (
        f'<a:solidFill><a:srgbClr val="{clean_hex_color(fill, "FFFFFF")}"/></a:solidFill>'
        if fill
        else "<a:noFill/>"
    )
    ln_xml = (
        f'<a:ln w="12700"><a:solidFill><a:srgbClr val="{clean_hex_color(border, "D8CFC0")}"/></a:solidFill></a:ln>'
        if border
        else "<a:ln><a:noFill/></a:ln>"
    )
    pad = inches(pad_in)
    tx = "".join(paragraphs or ['<a:p><a:endParaRPr lang="zh-HK"/></a:p>'])
    return (
        f"<p:sp>"
        f'<p:nvSpPr><p:cNvPr id="{sp_id}" name="{xattr(name)}"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>'
        f"<p:spPr>"
        f'<a:xfrm><a:off x="{inches(x_in)}" y="{inches(y_in)}"/><a:ext cx="{inches(w_in)}" cy="{inches(h_in)}"/></a:xfrm>'
        f'<a:prstGeom prst="{geom}"><a:avLst>{av}</a:avLst></a:prstGeom>'
        f"{fill_xml}{ln_xml}"
        f"</p:spPr>"
        f'<p:txBody><a:bodyPr wrap="square" lIns="{pad}" tIns="{pad}" rIns="{pad}" bIns="{pad}" anchor="{valign}"/>'
        f"<a:lstStyle/>{tx}</p:txBody></p:sp>"
    )


def pic_shape(sp_id: int, name: str, rid: str, x_in: float, y_in: float, w_in: float, h_in: float, src_rect: tuple[int, int, int, int] | None = None) -> str:
    if src_rect is not None:
        l, t, r, b = src_rect
        crop_xml = f'<a:srcRect l="{l}" t="{t}" r="{r}" b="{b}"/>'
    else:
        crop_xml = ""
    return (
        f"<p:pic>"
        f'<p:nvPicPr><p:cNvPr id="{sp_id}" name="{xattr(name)}"/><p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>'
        f'<p:blipFill><a:blip r:embed="{rid}"/>{crop_xml}<a:stretch><a:fillRect/></a:stretch></p:blipFill>'
        f"<p:spPr>"
        f'<a:xfrm><a:off x="{inches(x_in)}" y="{inches(y_in)}"/><a:ext cx="{inches(w_in)}" cy="{inches(h_in)}"/></a:xfrm>'
        f'<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>'
        f"</p:spPr></p:pic>"
    )


def compute_cover_crop(img_w: int, img_h: int, box_w: float, box_h: float) -> tuple[int, int, int, int]:
    """Computes OOXML srcRect percentages (in 1/1000ths of %) to center-crop without distortion."""
    img_ratio = max(img_w, 1) / max(img_h, 1)
    box_ratio = max(box_w, 0.01) / max(box_h, 0.01)
    if img_ratio > box_ratio:
        crop = int(round(((1.0 - box_ratio / img_ratio) / 2.0) * 100000))
        return (crop, 0, crop, 0)
    if box_ratio > img_ratio:
        crop = int(round(((1.0 - img_ratio / box_ratio) / 2.0) * 100000))
        return (0, crop, 0, crop)
    return (0, 0, 0, 0)


def build_chart_xml(chart_spec: dict, theme: dict, cjk_font: str, latin_font: str) -> str:
    chart_type = str(chart_spec.get("chartType") or "column").lower()
    categories = [str(c) for c in (chart_spec.get("categories") or [])]
    series_list = chart_spec.get("series") or []
    palette = [theme["primary"], theme["accent"], theme["secondary"], "0EA5E9", "10B981", "64748B"]

    def str_pts(vals: list[str]) -> str:
        pts = "".join(f'<c:pt idx="{i}"><c:v>{xtext(v)}</c:v></c:pt>' for i, v in enumerate(vals))
        return f'<c:strCache><c:ptCount val="{len(vals)}"/>{pts}</c:strCache>'

    def num_pts(vals: list) -> str:
        def safe_num(v) -> float:
            try:
                f = float(v)
                return f if math.isfinite(f) else 0.0
            except (TypeError, ValueError):
                return 0.0
        pts = "".join(f'<c:pt idx="{i}"><c:v>{safe_num(v)}</c:v></c:pt>' for i, v in enumerate(vals))
        return f'<c:numCache><c:formatCode>General</c:formatCode><c:ptCount val="{len(vals)}"/>{pts}</c:numCache>'

    ser_xml_parts = []
    for s_idx, ser in enumerate(series_list[:6]):
        name = str(ser.get("name") or f"Series {s_idx + 1}")
        vals = list(ser.get("values") or [])
        clr = palette[s_idx % len(palette)]
        if chart_type == "line":
            sppr = f'<c:spPr><a:ln w="28575"><a:solidFill><a:srgbClr val="{clr}"/></a:solidFill></a:ln></c:spPr>'
            extra = '<c:marker><c:symbol val="circle"/><c:size val="6"/></c:marker><c:smooth val="0"/>'
        else:
            sppr = f'<c:spPr><a:solidFill><a:srgbClr val="{clr}"/></a:solidFill><a:ln><a:noFill/></a:ln></c:spPr>'
            extra = '<c:invertIfNegative val="0"/>'
        ser_xml_parts.append(
            f'<c:ser><c:idx val="{s_idx}"/><c:order val="{s_idx}"/>'
            f'<c:tx><c:v>{xtext(name)}</c:v></c:tx>'
            f"{sppr}{extra}"
            f'<c:cat><c:strLit>{str_pts(categories)}</c:strLit></c:cat>'
            f'<c:val><c:numLit>{num_pts(vals)}</c:numLit></c:val>'
            f"</c:ser>"
        )

    if chart_type == "line":
        plot_tag = (
            f'<c:lineChart><c:grouping val="standard"/>{"".join(ser_xml_parts)}'
            '<c:axId val="1001"/><c:axId val="1002"/></c:lineChart>'
        )
    else:
        bar_dir = "bar" if chart_type == "bar" else "col"
        plot_tag = (
            f'<c:barChart><c:barDir val="{bar_dir}"/><c:grouping val="clustered"/>'
            f'{"".join(ser_xml_parts)}<c:gapWidth val="95"/>'
            '<c:axId val="1001"/><c:axId val="1002"/></c:barChart>'
        )

    title_text = str(chart_spec.get("chartTitle") or "").strip()
    title_xml = (
        f'<c:title><c:tx><c:rich><a:bodyPr/><a:lstStyle/>'
        f'{paragraph_xml(title_text, size_pt=13, color=theme["primary"], bold=True, cjk_font=cjk_font, latin_font=latin_font)}'
        f'</c:rich></c:tx><c:overlay val="0"/></c:title>'
        if title_text
        else '<c:autoTitleDeleted val="1"/>'
    )
    return (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<c:lang val="zh-HK"/>'
        '<c:chart>'
        f"{title_xml}"
        f'<c:plotArea><c:layout/>{plot_tag}'
        '<c:catAx><c:axId val="1001"/><c:scaling><c:orientation val="minMax"/></c:scaling>'
        '<c:delete val="0"/><c:axPos val="b"/><c:majorTickMark val="none"/><c:tickLblPos val="nextTo"/>'
        f'<c:spPr><a:ln w="9525"><a:solidFill><a:srgbClr val="{theme.get("rule", theme["border"])}"/></a:solidFill></a:ln></c:spPr>'
        '<c:crossAx val="1002"/><c:crosses val="autoZero"/></c:catAx>'
        '<c:valAx><c:axId val="1002"/><c:scaling><c:orientation val="minMax"/></c:scaling>'
        '<c:delete val="0"/><c:axPos val="l"/>'
        f'<c:majorGridlines><c:spPr><a:ln w="6350"><a:solidFill><a:srgbClr val="{theme["border"]}"/></a:solidFill></a:ln></c:spPr></c:majorGridlines>'
        '<c:majorTickMark val="none"/><c:tickLblPos val="nextTo"/>'
        '<c:spPr><a:ln><a:noFill/></a:ln></c:spPr>'
        '<c:crossAx val="1001"/><c:crosses val="autoZero"/></c:valAx>'
        '</c:plotArea>'
        '<c:legend><c:legendPos val="b"/><c:overlay val="0"/></c:legend>'
        '<c:plotVisOnly val="1"/></c:chart></c:chartSpace>'
    )


def chart_graphic_frame(sp_id: int, rid: str, x_in: float, y_in: float, w_in: float, h_in: float) -> str:
    return (
        "<p:graphicFrame>"
        f'<p:nvGraphicFramePr><p:cNvPr id="{sp_id}" name="Chart {sp_id}"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>'
        f'<p:xfrm><a:off x="{inches(x_in)}" y="{inches(y_in)}"/><a:ext cx="{inches(w_in)}" cy="{inches(h_in)}"/></p:xfrm>'
        '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/chart">'
        f'<c:chart xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" r:id="{rid}"/>'
        "</a:graphicData></a:graphic></p:graphicFrame>"
    )


def table_shape(
    sp_id: int,
    x_in: float,
    y_in: float,
    w_in: float,
    h_in: float,
    headers: list[str],
    rows: list[list[str]],
    theme: dict,
    cjk_font: str,
    latin_font: str,
) -> str:
    ncols = max(len(headers), max((len(r) for r in rows), default=0), 1)
    col_w = inches(w_in) // ncols
    grid = "".join(f'<a:gridCol w="{col_w}"/>' for _ in range(ncols))
    total_rows = (1 if headers else 0) + len(rows)
    row_h = max(inches(0.45), min(inches(0.85), inches(h_in) // max(total_rows, 1)))

    def cell_xml(text: str, fill: str, color: str, bold: bool) -> str:
        return (
            f"<a:tc><a:txBody><a:bodyPr/><a:lstStyle/>"
            + paragraph_xml(text, size_pt=13.5, color=color, bold=bold, align="l", space_after_pt=0, cjk_font=cjk_font, latin_font=latin_font)
            + "</a:txBody>"
            f'<a:tcPr marL="114300" marR="114300" marT="76200" marB="76200" anchor="ctr">'
            f'<a:lnB w="9525"><a:solidFill><a:srgbClr val="{theme["border"]}"/></a:solidFill></a:lnB>'
            f'<a:solidFill><a:srgbClr val="{fill}"/></a:solidFill></a:tcPr></a:tc>'
        )

    tr_parts = []
    if headers:
        cells = "".join(
            cell_xml(str(headers[i]) if i < len(headers) else "", theme["primary"], theme["textLight"], True)
            for i in range(ncols)
        )
        tr_parts.append(f'<a:tr h="{row_h}">{cells}</a:tr>')
    for r_i, row in enumerate(rows):
        bg = theme["cardBg"] if r_i % 2 == 1 else "FFFFFF"
        cells = "".join(
            cell_xml(str(row[i]) if i < len(row) else "", bg, theme["textDark"], False)
            for i in range(ncols)
        )
        tr_parts.append(f'<a:tr h="{row_h}">{cells}</a:tr>')

    return (
        f"<p:graphicFrame>"
        f'<p:nvGraphicFramePr><p:cNvPr id="{sp_id}" name="Table {sp_id}"/><p:cNvGraphicFramePr><a:graphicFrameLocks noGrp="1"/></p:cNvGraphicFramePr><p:nvPr/></p:nvGraphicFramePr>'
        f'<p:xfrm><a:off x="{inches(x_in)}" y="{inches(y_in)}"/><a:ext cx="{inches(w_in)}" cy="{inches(h_in)}"/></p:xfrm>'
        f'<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table">'
        f'<a:tbl><a:tblPr firstRow="1" bandRow="1"/><a:tblGrid>{grid}</a:tblGrid>{"".join(tr_parts)}</a:tbl>'
        f"</a:graphicData></a:graphic></p:graphicFrame>"
    )


def build_pptx(spec: dict, out_path: Path, base_dir: Path) -> dict:
    theme_name = str(spec.get("theme") or "illustrated_atlas")
    theme = THEMES.get(theme_name, THEMES["illustrated_atlas"])
    cjk_font = str(spec.get("cjkFont") or "PingFang HK")
    latin_font = str(spec.get("latinFont") or "Arial")
    deck_title = str(spec.get("deckTitle") or spec.get("title") or "")
    allow_text_only = bool(spec.get("allowTextOnly", False))
    slides_spec = spec.get("slides") or []
    if not slides_spec:
        raise ValueError("spec.slides must contain at least one slide")

    media_files: list[tuple[str, bytes, str]] = []
    image_cache: dict[str, tuple[str, int, int]] = {}
    chart_files: list[tuple[str, str]] = []
    slide_entries: list[tuple[str, str, str | None]] = []
    rule_hex = theme.get("rule", theme["border"])

    for idx, sl in enumerate(slides_spec, start=1):
        layout = str(sl.get("layout") or "content").lower()
        shapes: list[str] = []
        slide_rels: list[tuple[str, str, str]] = [
            ("rId1", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout", "../slideLayouts/slideLayout1.xml")
        ]
        next_rid = 2
        sp_id = 2

        def next_id() -> int:
            nonlocal sp_id
            v = sp_id
            sp_id += 1
            return v

        def read_image_bytes_size(raw_bytes: bytes, suffix: str) -> tuple[int, int, str]:
            if raw_bytes[:8] == b"\x89PNG\r\n\x1a\n" and len(raw_bytes) >= 24:
                w, h = struct.unpack(">II", raw_bytes[16:24])
                if w > 0 and h > 0:
                    return w, h, "png"
            if raw_bytes[:2] == b"\xff\xd8":
                i = 2
                while i + 2 <= len(raw_bytes):
                    if raw_bytes[i] != 0xFF:
                        i += 1
                        continue
                    while i < len(raw_bytes) and raw_bytes[i] == 0xFF:
                        i += 1
                    if i >= len(raw_bytes):
                        break
                    marker = raw_bytes[i]
                    i += 1
                    if marker in (0x00, 0x01, 0xD8, 0xD9) or (0xD0 <= marker <= 0xD7):
                        continue
                    if i + 2 > len(raw_bytes):
                        break
                    seg_len = struct.unpack(">H", raw_bytes[i : i + 2])[0]
                    if seg_len < 2 or i + seg_len > len(raw_bytes):
                        break
                    if marker in (0xC0, 0xC1, 0xC2, 0xC3) and seg_len >= 7:
                        h, w = struct.unpack(">HH", raw_bytes[i + 3 : i + 7])
                        if w > 0 and h > 0:
                            return w, h, "jpeg"
                    i += seg_len
            return 1536, 1024, suffix.lstrip(".").lower() or "png"

        def add_image_file(raw_path: str) -> tuple[str, int, int]:
            nonlocal next_rid
            p = Path(raw_path)
            if not p.is_absolute():
                p = (base_dir / p).resolve()
            else:
                p = p.resolve()
            if not p.is_file():
                raise FileNotFoundError(
                    f"Slide {idx}: referenced imagePath does not exist: {raw_path} (resolved: {p})"
                )
            cached = image_cache.get(str(p))
            if cached is not None:
                target, pw, ph = cached
            else:
                raw_bytes = p.read_bytes()
                pw, ph, ext = read_image_bytes_size(raw_bytes, p.suffix)
                ext = "jpeg" if ext == "jpg" else ext
                m_idx = len(media_files) + 1
                target = f"../media/image{m_idx}.{ext}"
                media_files.append((f"ppt/media/image{m_idx}.{ext}", raw_bytes, ext))
                image_cache[str(p)] = (target, pw, ph)
            rid = f"rId{next_rid}"
            next_rid += 1
            slide_rels.append((rid, "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image", target))
            return rid, pw, ph

        def add_chart_file(chart_spec: dict) -> str:
            nonlocal next_rid
            c_idx = len(chart_files) + 1
            xml = build_chart_xml(chart_spec, theme, cjk_font, latin_font)
            chart_files.append((f"ppt/charts/chart{c_idx}.xml", xml))
            rid = f"rId{next_rid}"
            next_rid += 1
            slide_rels.append((rid, "http://schemas.openxmlformats.org/officeDocument/2006/relationships/chart", f"../charts/chart{c_idx}.xml"))
            return rid

        is_dark = layout in ("cover", "section", "closing")
        bg_hex = theme["darkBg"] if is_dark else theme["lightBg"]

        def add_header(title: str, subtitle: str = "", kicker: str = ""):
            title_y = 0.62 if kicker else 0.45
            if kicker:
                shapes.append(
                    rect_shape(
                        next_id(),
                        "Kicker",
                        0.7,
                        0.32,
                        11.9,
                        0.3,
                        paragraphs=[
                            paragraph_xml(kicker.upper(), size_pt=10.5, color=theme["accent"], bold=True, space_after_pt=0, cjk_font=cjk_font, latin_font=latin_font)
                        ],
                        pad_in=0.0,
                    )
                )
            shapes.append(
                rect_shape(
                    next_id(),
                    "Title",
                    0.7,
                    title_y,
                    11.9,
                    0.72,
                    paragraphs=[
                        paragraph_xml(title, size_pt=28, color=theme["primary"], bold=True, space_after_pt=2, cjk_font=cjk_font, latin_font=latin_font)
                    ],
                    pad_in=0.0,
                )
            )
            if subtitle:
                shapes.append(
                    rect_shape(
                        next_id(),
                        "Subtitle",
                        0.7,
                        title_y + 0.68,
                        11.9,
                        0.42,
                        paragraphs=[
                            paragraph_xml(subtitle, size_pt=13.5, color=theme["textMuted"], space_after_pt=0, cjk_font=cjk_font, latin_font=latin_font)
                        ],
                        pad_in=0.0,
                    )
                )

        def add_filled_image(raw_path: str, x: float, y: float, w: float, h: float, name: str):
            rid, pw, ph = add_image_file(raw_path)
            crop = compute_cover_crop(pw, ph, w, h)
            shapes.append(pic_shape(next_id(), name, rid, x, y, w, h, src_rect=crop))

        def add_fit_image(raw_path: str, x: float, y: float, box_w: float, box_h: float, name: str):
            rid, pw, ph = add_image_file(raw_path)
            ratio = pw / max(ph, 1)
            if box_w / box_h > ratio:
                draw_h = box_h
                draw_w = draw_h * ratio
            else:
                draw_w = box_w
                draw_h = draw_w / ratio
            ix = x + (box_w - draw_w) / 2
            iy = y + (box_h - draw_h) / 2
            shapes.append(pic_shape(next_id(), name, rid, ix, iy, draw_w, draw_h))

        kicker = str(sl.get("kicker") or "")
        if layout == "cover":
            has_cover_img = bool(sl.get("imagePath"))
            text_w = 5.4 if has_cover_img else 11.4
            if has_cover_img:
                add_filled_image(str(sl["imagePath"]), 6.55, 0.0, 6.783, 7.5, "CoverHero")
                shapes.append(rect_shape(next_id(), "CoverSeam", 6.51, 0.0, 0.045, 7.5, fill=theme["accent"]))
            if kicker:
                shapes.append(
                    rect_shape(
                        next_id(),
                        "Kicker",
                        0.85,
                        1.55,
                        text_w,
                        0.4,
                        paragraphs=[
                            paragraph_xml(kicker, size_pt=12.5, color=theme["textLightMuted"], bold=True, space_after_pt=0, cjk_font=cjk_font, latin_font=latin_font)
                        ],
                        pad_in=0.0,
                    )
                )
            shapes.append(
                rect_shape(
                    next_id(),
                    "CoverTitle",
                    0.85,
                    2.15,
                    text_w,
                    2.05,
                    paragraphs=[
                        paragraph_xml(str(sl.get("title") or ""), size_pt=38 if has_cover_img else 44, color=theme["textLight"], bold=True, space_after_pt=10, cjk_font=cjk_font, latin_font=latin_font)
                    ],
                    pad_in=0.0,
                )
            )
            shapes.append(rect_shape(next_id(), "CoverAccentBar", 0.85, 4.3, 1.35, 0.055, fill=theme["accent"]))
            if sl.get("subtitle"):
                shapes.append(
                    rect_shape(
                        next_id(),
                        "CoverSubtitle",
                        0.85,
                        4.58,
                        text_w,
                        1.05,
                        paragraphs=[
                            paragraph_xml(str(sl["subtitle"]), size_pt=16.5, color=theme["textLightMuted"], space_after_pt=0, cjk_font=cjk_font, latin_font=latin_font)
                        ],
                        pad_in=0.0,
                    )
                )
            if sl.get("meta"):
                shapes.append(
                    rect_shape(
                        next_id(),
                        "CoverMeta",
                        0.85,
                        6.45,
                        text_w,
                        0.45,
                        paragraphs=[
                            paragraph_xml(str(sl["meta"]), size_pt=12, color=theme["textLightMuted"], space_after_pt=0, cjk_font=cjk_font, latin_font=latin_font)
                        ],
                        pad_in=0.0,
                    )
                )
        elif layout in ("section", "closing"):
            has_img = bool(sl.get("imagePath"))
            if has_img:
                add_filled_image(str(sl["imagePath"]), 8.15, 0.0, 5.183, 7.5, "SectionImage")
                shapes.append(rect_shape(next_id(), "SectionSeam", 8.11, 0.0, 0.04, 7.5, fill=theme["accent"]))
            tw = 6.5 if has_img else 11.333
            tx = 0.85 if has_img else 1.0
            align = "l" if has_img else "ctr"
            if sl.get("sectionNumber"):
                shapes.append(
                    rect_shape(
                        next_id(),
                        "SectionNumber",
                        tx,
                        1.9,
                        tw,
                        0.9,
                        paragraphs=[
                            paragraph_xml(str(sl["sectionNumber"]), size_pt=46, color=theme["accent"], bold=True, align=align, space_after_pt=0, cjk_font=cjk_font, latin_font="Georgia")
                        ],
                        pad_in=0.0,
                    )
                )
            shapes.append(
                rect_shape(
                    next_id(),
                    "CenterTitle",
                    tx,
                    2.85,
                    tw,
                    1.35,
                    paragraphs=[
                        paragraph_xml(str(sl.get("title") or ""), size_pt=38, color=theme["textLight"], bold=True, align=align, space_after_pt=8, cjk_font=cjk_font, latin_font=latin_font)
                    ],
                    valign="ctr",
                    pad_in=0.0,
                )
            )
            if sl.get("subtitle"):
                shapes.append(
                    rect_shape(
                        next_id(),
                        "CenterSubtitle",
                        tx,
                        4.32,
                        tw,
                        0.85,
                        paragraphs=[
                            paragraph_xml(str(sl["subtitle"]), size_pt=17, color=theme["textLightMuted"], align=align, space_after_pt=0, cjk_font=cjk_font, latin_font=latin_font)
                        ],
                        pad_in=0.0,
                    )
                )
        elif layout == "kpi_grid":
            add_header(str(sl.get("title") or ""), str(sl.get("subtitle") or ""), kicker)
            metrics = list(sl.get("metrics") or [])[:4]
            n = max(len(metrics), 1)
            gap = 0.34
            total_w = 11.933
            card_w = (total_w - gap * (n - 1)) / n
            for i, m in enumerate(metrics):
                cx = 0.7 + i * (card_w + gap)
                shapes.append(rect_shape(next_id(), f"KpiBar{i + 1}", cx, 2.08, card_w, 0.06, fill=theme["accent"] if i == 0 else theme["primary"]))
                ps = [
                    paragraph_xml(str(m.get("value") or ""), size_pt=40, color=theme["primary"], bold=True, space_after_pt=10, cjk_font=cjk_font, latin_font="Georgia"),
                    paragraph_xml(str(m.get("label") or ""), size_pt=15.5, color=theme["textDark"], bold=True, space_after_pt=8, cjk_font=cjk_font, latin_font=latin_font),
                ]
                if m.get("detail"):
                    ps.append(paragraph_xml(str(m["detail"]), size_pt=12.5, color=theme["textMuted"], space_after_pt=0, cjk_font=cjk_font, latin_font=latin_font))
                shapes.append(
                    rect_shape(next_id(), f"KpiCard{i + 1}", cx, 2.14, card_w, 4.1, fill=theme["cardBg"], border=theme["border"], rounded=False, paragraphs=ps, valign="ctr", pad_in=0.28)
                )
        elif layout == "two_column":
            add_header(str(sl.get("title") or ""), str(sl.get("subtitle") or ""), kicker)
            for col_idx, (t_key, i_key, b_key, x0) in enumerate([("leftTitle", "leftItems", "leftBullets", 0.7), ("rightTitle", "rightItems", "rightBullets", 6.85)]):
                bar_clr = theme["primary"] if col_idx == 0 else theme["accent"]
                shapes.append(rect_shape(next_id(), f"ColBar{col_idx + 1}", x0, 1.98, 5.75, 0.045, fill=bar_clr))
                ps = []
                if sl.get(t_key):
                    ps.append(paragraph_xml(str(sl[t_key]), size_pt=19, color=theme["primary"], bold=True, space_after_pt=14, cjk_font=cjk_font, latin_font=latin_font))
                for item in sl.get(i_key) or sl.get(b_key) or []:
                    ps.append(paragraph_xml(str(item), size_pt=14.5, color=theme["textDark"], bullet=True, space_after_pt=10, cjk_font=cjk_font, latin_font=latin_font))
                shapes.append(
                    rect_shape(next_id(), f"Column{col_idx + 1}", x0, 2.1, 5.75, 4.55, paragraphs=ps, pad_in=0.14)
                )
        elif layout == "table":
            add_header(str(sl.get("title") or ""), str(sl.get("subtitle") or ""), kicker)
            shapes.append(
                table_shape(
                    next_id(),
                    0.7,
                    1.98,
                    11.933,
                    4.65,
                    sl.get("headers") or [],
                    sl.get("rows") or [],
                    theme,
                    cjk_font,
                    latin_font,
                )
            )
        elif layout == "image_split":
            add_header(str(sl.get("title") or ""), str(sl.get("subtitle") or ""), kicker)
            image_side = str(sl.get("imageSide") or "right").lower()
            text_x = 6.95 if image_side == "left" else 0.7
            img_x = 0.7 if image_side == "left" else 6.45
            ps = [
                paragraph_xml(str(b), size_pt=15, color=theme["textDark"], bullet=True, space_after_pt=12, cjk_font=cjk_font, latin_font=latin_font)
                for b in (sl.get("bullets") or [])
            ]
            if sl.get("callout"):
                shapes.append(rect_shape(next_id(), "SplitText", text_x, 2.02, 5.55, 3.25, paragraphs=ps, pad_in=0.1))
                shapes.append(rect_shape(next_id(), "CalloutRule", text_x, 5.42, 0.07, 1.12, fill=theme["accent"]))
                shapes.append(
                    rect_shape(
                        next_id(),
                        "Callout",
                        text_x + 0.07,
                        5.42,
                        5.48,
                        1.12,
                        fill=theme["cardBg"],
                        paragraphs=[paragraph_xml(str(sl["callout"]), size_pt=13, color=theme["primary"], bold=True, space_after_pt=0, cjk_font=cjk_font, latin_font=latin_font)],
                        valign="ctr",
                        pad_in=0.22,
                    )
                )
            else:
                shapes.append(rect_shape(next_id(), "SplitText", text_x, 2.02, 5.55, 4.55, paragraphs=ps, pad_in=0.1))
            if sl.get("imagePath"):
                add_fit_image(str(sl["imagePath"]), img_x, 1.98, 6.18, 4.68, "SlideImage")
        elif layout == "dual_image_compare":
            add_header(str(sl.get("title") or ""), str(sl.get("subtitle") or ""), kicker)
            specs = [
                ("leftImagePath", "leftTitle", "leftCaption", "leftBullets", 0.7, theme["primary"]),
                ("rightImagePath", "rightTitle", "rightCaption", "rightBullets", 6.85, theme["accent"]),
            ]
            for s_idx, (img_k, t_k, cap_k, bul_k, x0, bar_clr) in enumerate(specs):
                shapes.append(rect_shape(next_id(), f"DualBar{s_idx + 1}", x0, 1.98, 5.75, 0.05, fill=bar_clr))
                if sl.get(t_k):
                    shapes.append(
                        rect_shape(
                            next_id(),
                            f"DualTitle{s_idx + 1}",
                            x0,
                            2.1,
                            5.75,
                            0.42,
                            paragraphs=[paragraph_xml(str(sl[t_k]), size_pt=17, color=theme["primary"], bold=True, space_after_pt=0, cjk_font=cjk_font, latin_font=latin_font)],
                            pad_in=0.0,
                        )
                    )
                if sl.get(img_k):
                    add_filled_image(str(sl[img_k]), x0, 2.58, 5.75, 2.9, f"DualImg{s_idx + 1}")
                ps = []
                if sl.get(cap_k):
                    ps.append(paragraph_xml(str(sl[cap_k]), size_pt=12.5, color=theme["textMuted"], space_after_pt=6, cjk_font=cjk_font, latin_font=latin_font))
                for b in (sl.get(bul_k) or []):
                    ps.append(paragraph_xml(str(b), size_pt=13, color=theme["textDark"], bullet=True, space_after_pt=5, cjk_font=cjk_font, latin_font=latin_font))
                if ps:
                    shapes.append(rect_shape(next_id(), f"DualBody{s_idx + 1}", x0, 5.58, 5.75, 1.15, paragraphs=ps, pad_in=0.04))
        elif layout == "three_column_visual":
            add_header(str(sl.get("title") or ""), str(sl.get("subtitle") or ""), kicker)
            cols = list(sl.get("columns") or [])[:3]
            n = max(len(cols), 1)
            gap = 0.34
            cw = (11.933 - gap * (n - 1)) / n
            for i, col in enumerate(cols):
                cx = 0.7 + i * (cw + gap)
                has_img = bool(col.get("imagePath"))
                shapes.append(rect_shape(next_id(), f"TriBar{i + 1}", cx, 2.0, cw, 0.055, fill=theme["accent"] if i == 1 else theme["primary"]))
                body_y = 2.15
                if has_img:
                    add_filled_image(str(col["imagePath"]), cx, 2.08, cw, 2.05, f"TriImg{i + 1}")
                    body_y = 4.25
                ps = []
                if col.get("tag"):
                    ps.append(paragraph_xml(str(col["tag"]).upper(), size_pt=10, color=theme["accent"], bold=True, space_after_pt=4, cjk_font=cjk_font, latin_font=latin_font))
                if col.get("title"):
                    ps.append(paragraph_xml(str(col["title"]), size_pt=16.5, color=theme["primary"], bold=True, space_after_pt=8, cjk_font=cjk_font, latin_font=latin_font))
                if col.get("body"):
                    ps.append(paragraph_xml(str(col["body"]), size_pt=13, color=theme["textDark"], space_after_pt=6, cjk_font=cjk_font, latin_font=latin_font))
                for b in (col.get("bullets") or []):
                    ps.append(paragraph_xml(str(b), size_pt=12.5, color=theme["textDark"], bullet=True, space_after_pt=5, cjk_font=cjk_font, latin_font=latin_font))
                shapes.append(rect_shape(next_id(), f"TriCard{i + 1}", cx, body_y, cw, 6.72 - body_y, fill=theme["cardBg"] if not has_img else None, border=theme["border"] if not has_img else None, paragraphs=ps, pad_in=0.22 if not has_img else 0.04))
        elif layout == "timeline_process":
            add_header(str(sl.get("title") or ""), str(sl.get("subtitle") or ""), kicker)
            steps = list(sl.get("steps") or [])[:5]
            n = max(len(steps), 1)
            gap = 0.25
            cw = (11.933 - gap * (n - 1)) / n
            shapes.append(rect_shape(next_id(), "TimelineAxis", 0.9, 2.74, 11.5, 0.035, fill=rule_hex))
            for i, st in enumerate(steps):
                cx = 0.7 + i * (cw + gap)
                badge = str(st.get("step") or f"0{i + 1}")
                shapes.append(
                    rect_shape(
                        next_id(),
                        f"StepBadge{i + 1}",
                        cx + (cw - 0.78) / 2,
                        2.4,
                        0.78,
                        0.7,
                        fill=theme["accent"] if i == 0 else theme["primary"],
                        rounded=True,
                        paragraphs=[paragraph_xml(badge, size_pt=16, color=theme["textLight"], bold=True, align="ctr", space_after_pt=0, cjk_font=cjk_font, latin_font="Georgia")],
                        valign="ctr",
                        pad_in=0.0,
                    )
                )
                ps = []
                if st.get("title"):
                    ps.append(paragraph_xml(str(st["title"]), size_pt=15.5, color=theme["primary"], bold=True, align="ctr", space_after_pt=8, cjk_font=cjk_font, latin_font=latin_font))
                if st.get("detail"):
                    ps.append(paragraph_xml(str(st["detail"]), size_pt=12.5, color=theme["textDark"], align="ctr", space_after_pt=0, cjk_font=cjk_font, latin_font=latin_font))
                shapes.append(rect_shape(next_id(), f"StepCard{i + 1}", cx, 3.35, cw, 3.05, fill=theme["cardBg"], border=theme["border"], paragraphs=ps, pad_in=0.2))
        elif layout == "native_chart":
            add_header(str(sl.get("title") or ""), str(sl.get("subtitle") or ""), kicker)
            insights = list(sl.get("insights") or [])
            chart_w = 7.7 if insights else 11.933
            chart_rid = add_chart_file(sl.get("chart") or sl)
            shapes.append(chart_graphic_frame(next_id(), chart_rid, 0.7, 1.98, chart_w, 4.65))
            if insights:
                shapes.append(rect_shape(next_id(), "InsightBar", 8.75, 2.08, 3.88, 0.05, fill=theme["accent"]))
                ps = [paragraph_xml(str(sl.get("insightsTitle") or "核心洞察"), size_pt=16.5, color=theme["primary"], bold=True, space_after_pt=12, cjk_font=cjk_font, latin_font=latin_font)]
                for ins in insights:
                    ps.append(paragraph_xml(str(ins), size_pt=13.5, color=theme["textDark"], bullet=True, space_after_pt=10, cjk_font=cjk_font, latin_font=latin_font))
                shapes.append(rect_shape(next_id(), "InsightBox", 8.75, 2.2, 3.88, 4.35, fill=theme["cardBg"], border=theme["border"], paragraphs=ps, pad_in=0.24))
        else:
            add_header(str(sl.get("title") or ""), str(sl.get("subtitle") or ""), kicker)
            bullets = list(sl.get("bullets") or [])
            ps = [
                paragraph_xml(str(b), size_pt=16, color=theme["textDark"], bullet=True, space_after_pt=14, cjk_font=cjk_font, latin_font=latin_font)
                for b in bullets
            ]
            if sl.get("imagePath"):
                shapes.append(rect_shape(next_id(), "ContentText", 0.7, 2.02, 5.65, 4.55, paragraphs=ps, pad_in=0.1))
                add_fit_image(str(sl["imagePath"]), 6.6, 1.98, 6.03, 4.65, "ContentImg")
            else:
                shapes.append(rect_shape(next_id(), "ContentText", 0.7, 2.02, 11.933, 4.55, paragraphs=ps, pad_in=0.1))

        if layout != "cover":
            if not is_dark:
                shapes.append(rect_shape(next_id(), "FooterRule", 0.7, 6.96, 11.933, 0.014, fill=rule_hex))
            num_color = theme["textLightMuted"] if is_dark else theme["textMuted"]
            footer_text = str(sl.get("source") or deck_title).strip()
            if footer_text:
                shapes.append(
                    rect_shape(
                        next_id(),
                        "FooterSource",
                        0.7,
                        7.02,
                        9.8,
                        0.32,
                        paragraphs=[paragraph_xml(footer_text, size_pt=9.5, color=num_color, align="l", space_after_pt=0, cjk_font=cjk_font, latin_font=latin_font)],
                        pad_in=0.0,
                    )
                )
            shapes.append(
                rect_shape(
                    next_id(),
                    "SlideNumber",
                    11.6,
                    7.02,
                    1.033,
                    0.32,
                    paragraphs=[paragraph_xml(str(idx), size_pt=10, color=num_color, align="r", space_after_pt=0, cjk_font=cjk_font, latin_font="Georgia")],
                    pad_in=0.0,
                )
            )

        notes_text = str(sl.get("notes") or "").strip() or None
        if notes_text:
            n_rid = f"rId{next_rid}"
            next_rid += 1
            slide_rels.append((n_rid, "http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide", f"../notesSlides/notesSlide{idx}.xml"))

        slide_xml = (
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
            'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
            'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">'
            f'<p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="{bg_hex}"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>'
            f'<p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
            f'<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>'
            f'{"".join(shapes)}</p:spTree></p:cSld>'
            '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>'
        )
        slide_rels_xml = (
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            + "".join(f'<Relationship Id="{rid}" Type="{rtype}" Target="{target}"/>' for rid, rtype, target in slide_rels)
            + "</Relationships>"
        )
        slide_entries.append((slide_xml, slide_rels_xml, notes_text))

    if len(slides_spec) >= 3 and len(media_files) == 0 and not allow_text_only:
        raise ValueError(
            "PPT visual gate failed: multi-slide presentations (>=3 slides) must embed at least 1 generated illustration "
            "(recommend 2-4 via generate_image at 1536x1024). Generate images into assets/ first, or set allowTextOnly=true "
            "only if the user explicitly asked for plain text."
        )

    # Presentation & boilerplate OOXML parts
    sld_id_lst = "".join(f'<p:sldId id="{256 + i}" r:id="rId{i + 2}"/>' for i in range(len(slide_entries)))
    presentation_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">'
        '<p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>'
        f"<p:sldIdLst>{sld_id_lst}</p:sldIdLst>"
        f'<p:sldSz cx="{SLIDE_W}" cy="{SLIDE_H}" type="screen16x9"/>'
        f'<p:notesSz cx="{SLIDE_H}" cy="{SLIDE_W}"/>'
        "</p:presentation>"
    )
    pres_rels = [
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="slideMasters/slideMaster1.xml"/>'
    ] + [
        f'<Relationship Id="rId{i + 2}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide{i + 1}.xml"/>'
        for i in range(len(slide_entries))
    ]
    pres_rels_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        + "".join(pres_rels)
        + "</Relationships>"
    )

    slide_master_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<p:sldMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">'
        '<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
        '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>'
        "</p:spTree></p:cSld>"
        '<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>'
        '<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst></p:sldMaster>'
    )
    slide_master_rels = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="../theme/theme1.xml"/>'
        "</Relationships>"
    )
    slide_layout_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<p:sldLayout xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" type="blank" preserve="1">'
        '<p:cSld name="Blank"><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
        '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>'
        "</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>"
    )
    slide_layout_rels = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="../slideMasters/slideMaster1.xml"/>'
        "</Relationships>"
    )
    theme_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Workspace Pilot Theme">'
        '<a:themeElements><a:clrScheme name="Custom">'
        '<a:dk1><a:srgbClr val="111827"/></a:dk1><a:lt1><a:srgbClr val="FFFFFF"/></a:lt1>'
        f'<a:dk2><a:srgbClr val="{theme["primary"]}"/></a:dk2><a:lt2><a:srgbClr val="{theme["cardBg"]}"/></a:lt2>'
        f'<a:accent1><a:srgbClr val="{theme["primary"]}"/></a:accent1><a:accent2><a:srgbClr val="{theme["secondary"]}"/></a:accent2>'
        f'<a:accent3><a:srgbClr val="{theme["accent"]}"/></a:accent3><a:accent4><a:srgbClr val="64748B"/></a:accent4>'
        '<a:accent5><a:srgbClr val="0EA5E9"/></a:accent5><a:accent6><a:srgbClr val="10B981"/></a:accent6>'
        '<a:hlink><a:srgbClr val="2563EB"/></a:hlink><a:folHlink><a:srgbClr val="7C3AED"/></a:folHlink>'
        "</a:clrScheme>"
        f'<a:fontScheme name="HK"><a:majorFont><a:latin typeface="{xattr(latin_font)}"/><a:ea typeface="{xattr(cjk_font)}"/><a:cs typeface="{xattr(cjk_font)}"/></a:majorFont>'
        f'<a:minorFont><a:latin typeface="{xattr(latin_font)}"/><a:ea typeface="{xattr(cjk_font)}"/><a:cs typeface="{xattr(cjk_font)}"/></a:minorFont></a:fontScheme>'
        '<a:fmtScheme name="Clean"><a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:fillStyleLst>'
        '<a:lnStyleLst><a:ln w="9525"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="12700"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="19050"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln></a:lnStyleLst>'
        '<a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst>'
        '<a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:bgFillStyleLst></a:fmtScheme>'
        "</a:themeElements></a:theme>"
    )

    ct_defaults = [
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>',
        '<Default Extension="xml" ContentType="application/xml"/>',
    ]
    exts = {ext for _, _, ext in media_files}
    if "png" in exts:
        ct_defaults.append('<Default Extension="png" ContentType="image/png"/>')
    if "jpeg" in exts:
        ct_defaults.append('<Default Extension="jpeg" ContentType="image/jpeg"/>')
    if "webp" in exts:
        ct_defaults.append('<Default Extension="webp" ContentType="image/webp"/>')

    ct_overrides = [
        '<Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>',
        '<Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>',
        '<Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>',
        '<Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>',
    ]
    for i, (_, _, notes) in enumerate(slide_entries, start=1):
        ct_overrides.append(f'<Override PartName="/ppt/slides/slide{i}.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>')
        if notes:
            ct_overrides.append(f'<Override PartName="/ppt/notesSlides/notesSlide{i}.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml"/>')
    for c_idx in range(1, len(chart_files) + 1):
        ct_overrides.append(f'<Override PartName="/ppt/charts/chart{c_idx}.xml" ContentType="application/vnd.openxmlformats-officedocument.drawingml.chart+xml"/>')

    content_types_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        + "".join(ct_defaults)
        + "".join(ct_overrides)
        + "</Types>"
    )
    root_rels_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/>'
        "</Relationships>"
    )

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("[Content_Types].xml", content_types_xml)
        zf.writestr("_rels/.rels", root_rels_xml)
        zf.writestr("ppt/presentation.xml", presentation_xml)
        zf.writestr("ppt/_rels/presentation.xml.rels", pres_rels_xml)
        zf.writestr("ppt/slideMasters/slideMaster1.xml", slide_master_xml)
        zf.writestr("ppt/slideMasters/_rels/slideMaster1.xml.rels", slide_master_rels)
        zf.writestr("ppt/slideLayouts/slideLayout1.xml", slide_layout_xml)
        zf.writestr("ppt/slideLayouts/_rels/slideLayout1.xml.rels", slide_layout_rels)
        zf.writestr("ppt/theme/theme1.xml", theme_xml)
        for i, (s_xml, r_xml, notes) in enumerate(slide_entries, start=1):
            zf.writestr(f"ppt/slides/slide{i}.xml", s_xml)
            zf.writestr(f"ppt/slides/_rels/slide{i}.xml.rels", r_xml)
            if notes:
                notes_xml = (
                    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                    '<p:notes xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
                    'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
                    'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">'
                    '<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
                    '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>'
                    '<p:sp><p:nvSpPr><p:cNvPr id="2" name="Notes"/><p:cNvSpPr/><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr>'
                    '<p:spPr/><p:txBody><a:bodyPr/><a:lstStyle/>'
                    + paragraph_xml(notes, size_pt=12, color="111827", cjk_font=cjk_font, latin_font=latin_font)
                    + "</p:txBody></p:sp></p:spTree></p:cSld></p:notes>"
                )
                notes_rels = (
                    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
                    f'<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="../slides/slide{i}.xml"/>'
                    "</Relationships>"
                )
                zf.writestr(f"ppt/notesSlides/notesSlide{i}.xml", notes_xml)
                zf.writestr(f"ppt/notesSlides/_rels/notesSlide{i}.xml.rels", notes_rels)
        for zip_path, data, _ in media_files:
            zf.writestr(zip_path, data)
        for zip_path, c_xml in chart_files:
            zf.writestr(zip_path, c_xml)

    return {
        "ok": True,
        "path": str(out_path.resolve()),
        "bytes": out_path.stat().st_size,
        "theme": theme_name,
        "cjkFont": cjk_font,
        "slides_count": len(slide_entries),
        "images_count": len(media_files),
        "charts_count": len(chart_files),
    }


def inspect_pptx(pptx_path: Path) -> dict:
    a_ns = "{http://schemas.openxmlformats.org/drawingml/2006/main}"
    with zipfile.ZipFile(pptx_path, "r") as zf:
        slide_names = sorted(
            [n for n in zf.namelist() if n.startswith("ppt/slides/slide") and n.endswith(".xml")],
            key=lambda s: int("".join(ch for ch in Path(s).stem if ch.isdigit()) or 0),
        )
        fonts: set[str] = set()
        slides = []
        for sname in slide_names:
            root = ET.fromstring(zf.read(sname))
            texts = [t.text.strip() for t in root.iter(f"{a_ns}t") if t.text and t.text.strip()]
            for tag in ("ea", "latin"):
                for el in root.iter(f"{a_ns}{tag}"):
                    tf = el.get("typeface")
                    if tf:
                        fonts.add(tf)
            slides.append({"slide": Path(sname).stem, "texts": texts[:12]})
        notes_count = len([n for n in zf.namelist() if n.startswith("ppt/notesSlides/notesSlide") and n.endswith(".xml")])
    return {
        "ok": True,
        "path": str(pptx_path.resolve()),
        "slides_count": len(slides),
        "notes_count": notes_count,
        "fonts": sorted(fonts),
        "slides": slides,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Zero-dependency PPTX builder & inspector.")
    sub = parser.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build")
    b.add_argument("spec")
    b.add_argument("output")
    i = sub.add_parser("inspect")
    i.add_argument("file")
    args = parser.parse_args()
    if args.cmd == "build":
        spec_path = Path(args.spec).resolve()
        spec = json.loads(spec_path.read_text(encoding="utf-8"))
        print(json.dumps(build_pptx(spec, Path(args.output), spec_path.parent), ensure_ascii=False, indent=2))
        return 0
    print(json.dumps(inspect_pptx(Path(args.file)), ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
