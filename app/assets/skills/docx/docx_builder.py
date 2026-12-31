#!/usr/bin/env python3
"""Zero-dependency Word (.docx) builder & inspector for Workspace Pilot.

Uses only Python 3.12 stdlib (zipfile, xml, struct, json).
Defaults to A4 layout, Hong Kong Traditional Chinese typography, and PingFang HK
(w:eastAsia + w:ascii + w:hAnsi) with proper DXA dual table widths, clear shading,
real numbering lists, headers/footers with dynamic PAGE numbers, callout boxes,
and embedded PNG/JPEG images.

Usage:
  python3 docx_builder.py build spec.json output.docx
  python3 docx_builder.py inspect document.docx
"""

import argparse
import json
import re
import struct
import sys
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path
from xml.sax.saxutils import escape

_ILLEGAL_XML_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]")
_HEX6_RE = re.compile(r"^[0-9A-F]{6}$")
_HEX3_RE = re.compile(r"^[0-9A-F]{3}$")


def clean_hex_color(val: str | None, default: str = "1E2761") -> str:
    raw = str(val or "").strip().lstrip("#").upper()
    if _HEX6_RE.match(raw):
        return raw
    if _HEX3_RE.match(raw):
        return "".join(ch * 2 for ch in raw)
    return default


def xattr(val: str) -> str:
    return escape(_ILLEGAL_XML_RE.sub("", str(val)), {'"': "&quot;", "'": "&apos;"})


def xtext(val: str) -> str:
    return escape(_ILLEGAL_XML_RE.sub("", str(val)))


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
    return 1200, 800, path.suffix.lstrip(".").lower() or "png"


def make_run(
    text: str,
    *,
    font: str = "PingFang HK",
    size_pt: float = 11.0,
    bold: bool = False,
    italic: bool = False,
    color: str | None = None,
) -> str:
    sz = int(round(size_pt * 2))
    rpr = [
        f'<w:rFonts w:ascii="{xattr(font)}" w:hAnsi="{xattr(font)}" w:eastAsia="{xattr(font)}" w:cs="{xattr(font)}"/>',
        f'<w:sz w:val="{sz}"/><w:szCs w:val="{sz}"/>',
    ]
    if bold:
        rpr.append("<w:b/><w:bCs/>")
    if italic:
        rpr.append("<w:i/><w:iCs/>")
    if color:
        clean = clean_hex_color(color, "1F2937")
        rpr.append(f'<w:color w:val="{clean}"/>')
    return f'<w:r><w:rPr>{"".join(rpr)}</w:rPr><w:t xml:space="preserve">{xtext(text)}</w:t></w:r>'


def render_runs(item: dict, *, default_font: str, default_size: float = 11.0, default_color: str = "1F2937") -> str:
    runs = item.get("runs")
    if isinstance(runs, list) and runs:
        out = []
        for r in runs:
            out.append(
                make_run(
                    r.get("text", ""),
                    font=r.get("font", default_font),
                    size_pt=float(r.get("size", default_size)),
                    bold=bool(r.get("bold", False)),
                    italic=bool(r.get("italic", False)),
                    color=r.get("color", default_color),
                )
            )
        return "".join(out)
    return make_run(
        item.get("text", ""),
        font=item.get("font", default_font),
        size_pt=float(item.get("size", default_size)),
        bold=bool(item.get("bold", False)),
        italic=bool(item.get("italic", False)),
        color=item.get("color", default_color),
    )


def build_docx(spec: dict, out_path: Path, base_dir: Path) -> dict:
    font = str(spec.get("font") or "PingFang HK")
    accent = clean_hex_color(spec.get("accentColor"), "1E2761")
    orientation = str(spec.get("orientation") or "portrait").lower()
    if orientation == "landscape":
        page_w, page_h = 16838, 11906
        orient_attr = ' w:orient="landscape"'
    else:
        page_w, page_h = 11906, 16838
        orient_attr = ""
    margin = int(spec.get("marginDxa") or 1440)
    content_w = page_w - 2 * margin

    body_parts: list[str] = []
    media_files: list[tuple[str, bytes, str]] = []  # (zip_path, bytes, ext)
    rel_entries: list[tuple[str, str, str]] = []  # (rId, type, target)
    next_rid = 1
    next_docpr = 1

    def add_rel(rel_type: str, target: str) -> str:
        nonlocal next_rid
        rid = f"rId{next_rid}"
        next_rid += 1
        rel_entries.append((rid, rel_type, target))
        return rid

    add_rel("http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles", "styles.xml")
    add_rel("http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering", "numbering.xml")

    header_text = spec.get("header")
    footer_text = spec.get("footer") or "第 {PAGE} 頁"
    header_rid = add_rel("http://schemas.openxmlformats.org/officeDocument/2006/relationships/header", "header1.xml") if header_text else None
    footer_rid = add_rel("http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer", "footer1.xml") if footer_text else None

    # Title block
    if spec.get("title"):
        body_parts.append(
            '<w:p><w:pPr><w:spacing w:before="0" w:after="120"/></w:pPr>'
            + make_run(spec["title"], font=font, size_pt=22, bold=True, color=accent)
            + "</w:p>"
        )
    if spec.get("subtitle"):
        body_parts.append(
            '<w:p><w:pPr><w:spacing w:before="0" w:after="160"/></w:pPr>'
            + make_run(spec["subtitle"], font=font, size_pt=13, color="4B5563")
            + "</w:p>"
        )
    meta = spec.get("meta")
    if isinstance(meta, list) and meta:
        meta_line = "   |   ".join(str(m) for m in meta)
        body_parts.append(
            '<w:p><w:pPr><w:pBdr><w:bottom w:val="single" w:sz="6" w:space="8" w:color="D1D5DB"/></w:pBdr>'
            '<w:spacing w:before="0" w:after="240"/></w:pPr>'
            + make_run(meta_line, font=font, size_pt=9.5, color="6B7280")
            + "</w:p>"
        )

    heading_sizes = {1: 16.0, 2: 13.5, 3: 12.0}
    block_count = 0
    for blk in spec.get("blocks", []):
        btype = str(blk.get("type") or "paragraph").lower()
        block_count += 1
        if btype == "heading":
            lvl = max(1, min(3, int(blk.get("level", 1))))
            sz = heading_sizes[lvl]
            before = 280 if lvl == 1 else 200
            body_parts.append(
                f'<w:p><w:pPr><w:pStyle w:val="Heading{lvl}"/><w:keepNext/>'
                f'<w:spacing w:before="{before}" w:after="100"/></w:pPr>'
                + make_run(blk.get("text", ""), font=font, size_pt=sz, bold=True, color=accent if lvl <= 2 else "111827")
                + "</w:p>"
            )
        elif btype == "paragraph":
            align = str(blk.get("align") or "left").lower()
            jc = f'<w:jc w:val="{xattr(align)}"/>' if align in ("left", "center", "right", "both") else ""
            body_parts.append(
                f'<w:p><w:pPr>{jc}<w:spacing w:before="0" w:after="140" w:line="320" w:lineRule="auto"/></w:pPr>'
                + render_runs(blk, default_font=font)
                + "</w:p>"
            )
        elif btype == "list":
            ordered = bool(blk.get("ordered", False))
            num_id = "2" if ordered else "1"
            for item in blk.get("items", []):
                run_xml = render_runs(item, default_font=font) if isinstance(item, dict) else make_run(str(item), font=font)
                body_parts.append(
                    f'<w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="{num_id}"/></w:numPr>'
                    f'<w:spacing w:before="0" w:after="80" w:line="300" w:lineRule="auto"/></w:pPr>{run_xml}</w:p>'
                )
        elif btype == "callout":
            c_accent = clean_hex_color(blk.get("accent"), accent)
            c_fill = clean_hex_color(blk.get("fill"), "F3F6FA")
            c_title = blk.get("title")
            inner = []
            if c_title:
                inner.append(
                    '<w:p><w:pPr><w:spacing w:before="40" w:after="60"/></w:pPr>'
                    + make_run(str(c_title), font=font, size_pt=11, bold=True, color=c_accent)
                    + "</w:p>"
                )
            inner.append(
                '<w:p><w:pPr><w:spacing w:before="0" w:after="40" w:line="300" w:lineRule="auto"/></w:pPr>'
                + render_runs(blk, default_font=font, default_size=10.5, default_color="1F2937")
                + "</w:p>"
            )
            body_parts.append(
                f'<w:tbl><w:tblPr><w:tblW w:w="{content_w}" w:type="dxa"/>'
                f'<w:tblBorders>'
                f'<w:top w:val="none"/><w:right w:val="none"/><w:bottom w:val="none"/>'
                f'<w:left w:val="single" w:sz="24" w:space="0" w:color="{c_accent}"/>'
                f'<w:insideH w:val="none"/><w:insideV w:val="none"/>'
                f'</w:tblBorders>'
                f'<w:tblCellMar><w:top w:w="120" w:type="dxa"/><w:bottom w:w="120" w:type="dxa"/>'
                f'<w:left w:w="200" w:type="dxa"/><w:right w:w="180" w:type="dxa"/></w:tblCellMar>'
                f'</w:tblPr><w:tblGrid><w:gridCol w:w="{content_w}"/></w:tblGrid>'
                f'<w:tr><w:tc><w:tcPr><w:tcW w:w="{content_w}" w:type="dxa"/>'
                f'<w:shd w:val="clear" w:color="auto" w:fill="{c_fill}"/></w:tcPr>'
                + "".join(inner)
                + "</w:tc></w:tr></w:tbl>"
                + '<w:p><w:pPr><w:spacing w:before="0" w:after="100"/></w:pPr></w:p>'
            )
        elif btype == "table":
            headers = blk.get("headers") or []
            rows = blk.get("rows") or []
            ncols = max(len(headers), max((len(r) for r in rows), default=0))
            if ncols == 0:
                continue
            pcts = blk.get("colWidthsPct")
            if isinstance(pcts, list) and len(pcts) == ncols and sum(pcts) > 0:
                total_p = float(sum(pcts))
                widths = [int(round(content_w * float(p) / total_p)) for p in pcts]
                widths[-1] += content_w - sum(widths)
            else:
                base_w = content_w // ncols
                widths = [base_w] * ncols
                widths[-1] += content_w - sum(widths)
            grid_xml = "".join(f'<w:gridCol w:w="{w}"/>' for w in widths)
            tr_parts = []
            if headers:
                cells = []
                for idx in range(ncols):
                    txt = str(headers[idx]) if idx < len(headers) else ""
                    cells.append(
                        f'<w:tc><w:tcPr><w:tcW w:w="{widths[idx]}" w:type="dxa"/>'
                        f'<w:shd w:val="clear" w:color="auto" w:fill="{accent}"/>'
                        f'<w:vAlign w:val="center"/></w:tcPr>'
                        f'<w:p><w:pPr><w:spacing w:before="40" w:after="40"/></w:pPr>'
                        + make_run(txt, font=font, size_pt=10.0, bold=True, color="FFFFFF")
                        + "</w:p></w:tc>"
                    )
                tr_parts.append(f'<w:tr><w:trPr><w:tblHeader/></w:trPr>{"".join(cells)}</w:tr>')
            for r_idx, row in enumerate(rows):
                fill = "F9FAFB" if r_idx % 2 == 1 else "FFFFFF"
                cells = []
                for idx in range(ncols):
                    txt = str(row[idx]) if idx < len(row) else ""
                    cells.append(
                        f'<w:tc><w:tcPr><w:tcW w:w="{widths[idx]}" w:type="dxa"/>'
                        f'<w:shd w:val="clear" w:color="auto" w:fill="{fill}"/>'
                        f'<w:vAlign w:val="center"/></w:tcPr>'
                        f'<w:p><w:pPr><w:spacing w:before="30" w:after="30"/></w:pPr>'
                        + make_run(txt, font=font, size_pt=10.0, color="1F2937")
                        + "</w:p></w:tc>"
                    )
                tr_parts.append(f'<w:tr>{"".join(cells)}</w:tr>')
            body_parts.append(
                f'<w:tbl><w:tblPr><w:tblW w:w="{content_w}" w:type="dxa"/>'
                f'<w:tblBorders>'
                f'<w:top w:val="single" w:sz="4" w:space="0" w:color="D1D5DB"/>'
                f'<w:bottom w:val="single" w:sz="6" w:space="0" w:color="{accent}"/>'
                f'<w:left w:val="none"/><w:right w:val="none"/>'
                f'<w:insideH w:val="single" w:sz="4" w:space="0" w:color="E5E7EB"/>'
                f'<w:insideV w:val="none"/>'
                f'</w:tblBorders>'
                f'<w:tblCellMar><w:top w:w="90" w:type="dxa"/><w:bottom w:w="90" w:type="dxa"/>'
                f'<w:left w:w="120" w:type="dxa"/><w:right w:w="120" w:type="dxa"/></w:tblCellMar>'
                f'</w:tblPr><w:tblGrid>{grid_xml}</w:tblGrid>{"".join(tr_parts)}</w:tbl>'
                + '<w:p><w:pPr><w:spacing w:before="0" w:after="120"/></w:pPr></w:p>'
            )
        elif btype == "image":
            img_raw = str(blk.get("path") or "")
            img_path = Path(img_raw)
            if not img_path.is_absolute():
                img_path = (base_dir / img_path).resolve()
            if not img_path.is_file():
                raise FileNotFoundError(
                    f"Referenced image file does not exist: {img_raw} (resolved: {img_path})"
                )
            if True:
                pw, ph, ext = read_image_size(img_path)
                ext = "jpeg" if ext == "jpg" else ext
                img_idx = len(media_files) + 1
                media_name = f"media/image{img_idx}.{ext}"
                media_files.append((f"word/{media_name}", img_path.read_bytes(), ext))
                rid = add_rel("http://schemas.openxmlformats.org/officeDocument/2006/relationships/image", media_name)
                width_in = float(blk.get("widthInches") or 5.6)
                cx = int(round(width_in * 914400))
                cy = int(round(cx * (ph / max(pw, 1))))
                docpr_id = next_docpr
                next_docpr += 1
                body_parts.append(
                    f'<w:p><w:pPr><w:jc w:val="center"/><w:spacing w:before="100" w:after="80"/></w:pPr>'
                    f'<w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0">'
                    f'<wp:extent cx="{cx}" cy="{cy}"/>'
                    f'<wp:docPr id="{docpr_id}" name="Image {docpr_id}"/>'
                    f'<a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
                    f'<a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
                    f'<pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">'
                    f'<pic:nvPicPr><pic:cNvPr id="{docpr_id}" name="Image {docpr_id}"/><pic:cNvPicPr/></pic:nvPicPr>'
                    f'<pic:blipFill><a:blip r:embed="{rid}"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
                    f'<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="{cx}" cy="{cy}"/></a:xfrm>'
                    f'<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>'
                    f'</pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>'
                )
                if blk.get("caption"):
                    body_parts.append(
                        '<w:p><w:pPr><w:jc w:val="center"/><w:spacing w:before="0" w:after="160"/></w:pPr>'
                        + make_run(str(blk["caption"]), font=font, size_pt=9.5, color="6B7280")
                        + "</w:p>"
                    )
        elif btype == "page_break":
            body_parts.append('<w:p><w:r><w:br w:type="page"/></w:r></w:p>')

    hdr_ref = f'<w:headerReference w:type="default" r:id="{header_rid}"/>' if header_rid else ""
    ftr_ref = f'<w:footerReference w:type="default" r:id="{footer_rid}"/>' if footer_rid else ""
    sect_pr = (
        f'<w:sectPr>{hdr_ref}{ftr_ref}'
        f'<w:pgSz w:w="{page_w}" w:h="{page_h}"{orient_attr}/>'
        f'<w:pgMar w:top="{margin}" w:right="{margin}" w:bottom="{margin}" w:left="{margin}" w:header="720" w:footer="720" w:gutter="0"/>'
        f"</w:sectPr>"
    )

    document_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing">'
        f'<w:body>{"".join(body_parts)}{sect_pr}</w:body></w:document>'
    )

    styles_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:docDefaults><w:rPrDefault><w:rPr>'
        f'<w:rFonts w:ascii="{xattr(font)}" w:hAnsi="{xattr(font)}" w:eastAsia="{xattr(font)}" w:cs="{xattr(font)}"/>'
        '<w:sz w:val="22"/><w:szCs w:val="22"/><w:lang w:val="en-US" w:eastAsia="zh-HK"/>'
        '</w:rPr></w:rPrDefault></w:docDefaults>'
        '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>'
        '<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:pPr><w:outlineLvl w:val="0"/></w:pPr></w:style>'
        '<w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:pPr><w:outlineLvl w:val="1"/></w:pPr></w:style>'
        '<w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:pPr><w:outlineLvl w:val="2"/></w:pPr></w:style>'
        "</w:styles>"
    )

    numbering_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="bullet"/>'
        '<w:lvlText w:val="•"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="540" w:hanging="270"/></w:pPr></w:lvl></w:abstractNum>'
        '<w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/>'
        '<w:lvlText w:val="%1."/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="540" w:hanging="270"/></w:pPr></w:lvl></w:abstractNum>'
        '<w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>'
        '<w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>'
        "</w:numbering>"
    )

    doc_rels_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        + "".join(f'<Relationship Id="{rid}" Type="{rtype}" Target="{target}"/>' for rid, rtype, target in rel_entries)
        + "</Relationships>"
    )

    root_rels_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
        "</Relationships>"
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
    ct_overrides = [
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>',
        '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>',
        '<Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>',
    ]
    if header_rid:
        ct_overrides.append('<Override PartName="/word/header1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>')
    if footer_rid:
        ct_overrides.append('<Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>')

    content_types_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        + "".join(ct_defaults)
        + "".join(ct_overrides)
        + "</Types>"
    )

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("[Content_Types].xml", content_types_xml)
        zf.writestr("_rels/.rels", root_rels_xml)
        zf.writestr("word/document.xml", document_xml)
        zf.writestr("word/styles.xml", styles_xml)
        zf.writestr("word/numbering.xml", numbering_xml)
        zf.writestr("word/_rels/document.xml.rels", doc_rels_xml)
        if header_rid:
            hdr_xml = (
                '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                '<w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
                '<w:p><w:pPr><w:jc w:val="right"/></w:pPr>'
                + make_run(str(header_text), font=font, size_pt=9.0, color="6B7280")
                + "</w:p></w:hdr>"
            )
            zf.writestr("word/header1.xml", hdr_xml)
        if footer_rid:
            parts = str(footer_text).split("{PAGE}")
            runs_xml = make_run(parts[0], font=font, size_pt=9.0, color="6B7280")
            if len(parts) > 1:
                runs_xml += (
                    '<w:r><w:fldChar w:fldCharType="begin"/></w:r>'
                    '<w:r><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r>'
                    '<w:r><w:fldChar w:fldCharType="separate"/></w:r>'
                    + make_run("1", font=font, size_pt=9.0, color="6B7280")
                    + '<w:r><w:fldChar w:fldCharType="end"/></w:r>'
                    + make_run(parts[1], font=font, size_pt=9.0, color="6B7280")
                )
            ftr_xml = (
                '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                '<w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
                f'<w:p><w:pPr><w:jc w:val="center"/></w:pPr>{runs_xml}</w:p></w:ftr>'
            )
            zf.writestr("word/footer1.xml", ftr_xml)
        for zip_path, data, _ in media_files:
            zf.writestr(zip_path, data)

    return {
        "ok": True,
        "path": str(out_path.resolve()),
        "bytes": out_path.stat().st_size,
        "font": font,
        "blocks": block_count,
        "images": len(media_files),
    }


def inspect_docx(doc_path: Path) -> dict:
    w_ns = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
    with zipfile.ZipFile(doc_path, "r") as zf:
        names = zf.namelist()
        root = ET.fromstring(zf.read("word/document.xml"))
    paragraphs: list[str] = []
    fonts: set[str] = set()
    for p in root.iter(f"{w_ns}p"):
        txt = "".join(t.text or "" for t in p.iter(f"{w_ns}t"))
        if txt.strip():
            paragraphs.append(txt)
    for rfonts in root.iter(f"{w_ns}rFonts"):
        for k in ("eastAsia", "ascii", "hAnsi"):
            v = rfonts.get(f"{w_ns}{k}")
            if v:
                fonts.add(v)
    tables = len(list(root.iter(f"{w_ns}tbl")))
    return {
        "ok": True,
        "path": str(doc_path.resolve()),
        "parts": len(names),
        "paragraphs_count": len(paragraphs),
        "tables_count": tables,
        "fonts": sorted(fonts),
        "preview": paragraphs[:15],
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Zero-dependency DOCX builder & inspector.")
    sub = parser.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build")
    b.add_argument("spec", help="JSON specification file.")
    b.add_argument("output", help="Output .docx path.")
    i = sub.add_parser("inspect")
    i.add_argument("file", help="Existing .docx path.")
    args = parser.parse_args()

    if args.cmd == "build":
        spec_path = Path(args.spec).resolve()
        spec = json.loads(spec_path.read_text(encoding="utf-8"))
        res = build_docx(spec, Path(args.output), spec_path.parent)
        print(json.dumps(res, ensure_ascii=False, indent=2))
        return 0
    res = inspect_docx(Path(args.file))
    print(json.dumps(res, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
