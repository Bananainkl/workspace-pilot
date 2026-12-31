// SPDX-License-Identifier: Apache-2.0
//
// Zero-dependency native Office/CSV reader, batch directory document scanner, and
// Codex-compatible `apply_patch` tool for Workspace Pilot Android runtime (`dsh web`).
// Loaded via `app/assets/engine/web_search/index.mjs` with zero shell approval prompts.

import { createHash } from 'node:crypto'
import {
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { inflateRawSync } from 'node:zlib'

const MAX_OFFICE_FILE_BYTES = 32 * 1024 * 1024
const MAX_ZIP_ENTRIES = 2048
const MAX_ENTRY_UNCOMPRESSED_BYTES = 16 * 1024 * 1024
const MAX_TOTAL_UNCOMPRESSED_BYTES = 48 * 1024 * 1024
const MAX_PATCH_FILE_BYTES = 2 * 1024 * 1024

export const OFFICE_PATCH_SYSTEM_PROMPT =
  'When analyzing multiple PDF, Excel (`.xlsx`), Word (`.docx`), PowerPoint (`.pptx`), CSV, or code files in a project or directory, call `scan_documents_directory` FIRST to map the full file tree, sheet names, and line/page counts, then call `read_office_document` / `read_pdf_document` (can run in parallel) instead of fragile bash Python one-liners. When creating or modifying code or project text files, prefer `apply_patch` (`*** Begin Patch` ... `*** End Patch`) for crisp context-verified edits without accidental truncation.'

// ---------------------------------------------------------------------------
// Path Resolution & Boundary Guard
// ---------------------------------------------------------------------------

function normalizeRootList(cwd) {
  const roots = new Set(['/root', '/sdcard', '/tmp'])
  try {
    const cacheDir = path.join(os.tmpdir(), 'workspace_pilot_corpus_cache')
    roots.add(path.resolve(cacheDir))
    if (existsSync(cacheDir)) roots.add(realpathSync(cacheDir))
  } catch {}
  if (typeof cwd === 'string' && cwd.trim()) {
    try {
      const resolved = path.resolve(cwd.trim())
      roots.add(resolved)
      if (existsSync(resolved)) roots.add(realpathSync(resolved))
    } catch {
      // Keep base roots.
    }
  }
  const home = process.env.DSH_HOME?.trim()
  if (home) {
    try {
      const p = path.resolve(home)
      roots.add(p)
      if (existsSync(p)) roots.add(realpathSync(p))
    } catch {}
  }
  return [...roots]
}

function isInsideRoots(candidatePath, roots) {
  const resolved = path.resolve(candidatePath)
  for (const root of roots) {
    const base = path.resolve(root)
    if (resolved === base || resolved.startsWith(base.endsWith(path.sep) ? base : base + path.sep)) {
      return true
    }
  }
  return false
}

export async function resolveWorkspacePath(rawPath, { ctx, exec, cwd = process.cwd(), mustExist = true } = {}) {
  const trimmed = String(rawPath || '').trim()
  if (!trimmed || trimmed.includes('\0')) {
    throw new Error('Invalid empty or null-byte file path.')
  }
  const effectiveCwd = typeof cwd === 'string' && cwd.trim() ? path.resolve(cwd.trim()) : process.cwd()
  const roots = normalizeRootList(effectiveCwd)

  let candidate = path.isAbsolute(trimmed) ? path.resolve(trimmed) : path.resolve(effectiveCwd, trimmed)
  if (mustExist && !existsSync(candidate) && ctx?.get) {
    try {
      const dshFs = ctx.get('fs')
      if (dshFs?.resolve && dshFs?.processPath) {
        const resolved = await dshFs.resolve(trimmed, { cwd: effectiveCwd, signal: exec?.signal })
        const proc = dshFs.processPath(resolved)
        if (typeof proc === 'string' && proc.trim()) candidate = path.resolve(proc)
      }
    } catch {
      // Keep candidate for clear error handling below.
    }
  }

  if (existsSync(candidate)) {
    const st = lstatSync(candidate)
    if (st.isSymbolicLink()) {
      const real = realpathSync(candidate)
      if (!isInsideRoots(real, roots)) {
        throw new Error(`Refusing symlink outside allowed workspace boundaries: ${trimmed}`)
      }
      return real
    }
    const real = realpathSync(candidate)
    if (!isInsideRoots(real, roots)) {
      throw new Error(`Path escapes allowed workspace boundaries: ${trimmed}`)
    }
    return real
  }

  if (mustExist) {
    throw new Error(`File or directory not found: ${trimmed}`)
  }

  // Verify closest existing ancestor is not a symlink escaping outside roots.
  let ancestor = path.dirname(candidate)
  while (ancestor && ancestor !== path.dirname(ancestor) && !existsSync(ancestor)) {
    ancestor = path.dirname(ancestor)
  }
  if (existsSync(ancestor)) {
    const realAncestor = realpathSync(ancestor)
    if (!isInsideRoots(realAncestor, roots) && !isInsideRoots(candidate, roots)) {
      throw new Error(`Target path escapes allowed workspace boundaries: ${trimmed}`)
    }
  } else if (!isInsideRoots(candidate, roots)) {
    throw new Error(`Target path escapes allowed workspace boundaries: ${trimmed}`)
  }
  return candidate
}

// ---------------------------------------------------------------------------
// Pure-Node ZIP + XML Helpers (for .xlsx, .docx, .pptx)
// ---------------------------------------------------------------------------

function readZipDirectory(buffer) {
  // Locate End of Central Directory (0x06054b50).
  const minOffset = Math.max(0, buffer.length - 65557)
  let eocd = -1
  for (let i = buffer.length - 22; i >= minOffset; i--) {
    if (buffer[i] === 0x50 && buffer[i + 1] === 0x4b && buffer[i + 2] === 0x05 && buffer[i + 3] === 0x06) {
      eocd = i
      break
    }
  }
  if (eocd < 0) throw new Error('Invalid Office archive: missing ZIP end-of-central-directory record.')
  const totalEntries = buffer.readUInt16LE(eocd + 10)
  const cdOffset = buffer.readUInt32LE(eocd + 16)
  if (totalEntries > MAX_ZIP_ENTRIES) {
    throw new Error(`Archive exceeds entry limit (${totalEntries} > ${MAX_ZIP_ENTRIES}).`)
  }
  if (cdOffset >= buffer.length) throw new Error('Invalid ZIP central directory offset.')

  const entries = new Map()
  let ptr = cdOffset
  for (let i = 0; i < totalEntries && ptr + 46 <= buffer.length; i++) {
    if (buffer.readUInt32LE(ptr) !== 0x02014b50) break
    const method = buffer.readUInt16LE(ptr + 10)
    const compSize = buffer.readUInt32LE(ptr + 20)
    const uncompSize = buffer.readUInt32LE(ptr + 24)
    const nameLen = buffer.readUInt16LE(ptr + 28)
    const extraLen = buffer.readUInt16LE(ptr + 30)
    const commentLen = buffer.readUInt16LE(ptr + 32)
    const localHeaderOffset = buffer.readUInt32LE(ptr + 42)
    const nameStart = ptr + 46
    const nameEnd = nameStart + nameLen
    if (nameEnd > buffer.length) break
    const name = buffer.subarray(nameStart, nameEnd).toString('utf8').replaceAll('\\', '/')
    entries.set(name, { name, method, compSize, uncompSize, localHeaderOffset })
    ptr = nameEnd + extraLen + commentLen
  }
  return entries
}

function extractZipEntryText(buffer, entries, entryName, budgetState) {
  const entry = entries.get(entryName)
  if (!entry) return null
  if (entry.uncompSize > MAX_ENTRY_UNCOMPRESSED_BYTES) {
    throw new Error(`Archive member "${entryName}" exceeds 16 MB safety limit.`)
  }
  const off = entry.localHeaderOffset
  if (off + 30 > buffer.length || buffer.readUInt32LE(off) !== 0x04034b50) {
    throw new Error(`Corrupt local header for "${entryName}".`)
  }
  const nameLen = buffer.readUInt16LE(off + 26)
  const extraLen = buffer.readUInt16LE(off + 28)
  const dataStart = off + 30 + nameLen + extraLen
  const dataEnd = dataStart + entry.compSize
  if (dataEnd > buffer.length) {
    throw new Error(`Truncated data for "${entryName}".`)
  }
  const compressed = buffer.subarray(dataStart, dataEnd)
  let raw
  if (entry.method === 0) {
    raw = compressed
  } else if (entry.method === 8) {
    raw = inflateRawSync(compressed, { maxOutputLength: MAX_ENTRY_UNCOMPRESSED_BYTES })
  } else {
    throw new Error(`Unsupported ZIP compression method ${entry.method} for "${entryName}".`)
  }
  budgetState.totalBytes += raw.length
  if (budgetState.totalBytes > MAX_TOTAL_UNCOMPRESSED_BYTES) {
    throw new Error('Archive total extracted XML exceeds 48 MB safety budget.')
  }
  return raw.toString('utf8')
}

function decodeXmlEntities(str) {
  if (!str) return ''
  return str
    .replace(/&amp;/gu, '&')
    .replace(/&lt;/gu, '<')
    .replace(/&gt;/gu, '>')
    .replace(/&quot;/gu, '"')
    .replace(/&apos;/gu, "'")
    .replace(/&#(\d+);/gu, (_, n) => {
      const cp = Number.parseInt(n, 10)
      return Number.isFinite(cp) && cp > 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : ''
    })
    .replace(/&#x([0-9a-fA-F]+);/gu, (_, h) => {
      const cp = Number.parseInt(h, 16)
      return Number.isFinite(cp) && cp > 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : ''
    })
}

function parseAttributes(raw) {
  const attrs = {}
  const re = /([A-Za-z0-9_:-]+)\s*=\s*"([^"]*)"/gu
  for (const m of raw.matchAll(re)) {
    attrs[m[1]] = decodeXmlEntities(m[2])
  }
  return attrs
}

function columnLettersToIndex(letters) {
  let idx = 0
  for (const ch of letters.toUpperCase()) {
    const code = ch.charCodeAt(0)
    if (code < 65 || code > 90) continue
    idx = idx * 26 + (code - 64)
  }
  return Math.max(0, idx - 1)
}

function normalizeCell(text) {
  return String(text ?? '')
    .replace(/[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]/gu, '')
    .replace(/\r?\n/gu, ' ')
    .replace(/\|/gu, '\\|')
    .trim()
}

function stripPhoneticRuns(xml) {
  return String(xml ?? '').replace(/<rPh\b[^>]*>[\s\S]*?<\/rPh>/gu, '')
}

function findTopLevelTags(xml, tagName) {
  const ranges = []
  const tagRe = new RegExp(`<(\\/?)${tagName}\\b[^>]*?(\\/?)>`, 'gu')
  let depth = 0
  let startIdx = -1
  let innerStart = -1
  for (const m of xml.matchAll(tagRe)) {
    const isClose = m[1] === '/'
    const isSelfClose = m[2] === '/'
    if (isSelfClose) continue
    if (!isClose) {
      if (depth === 0) {
        startIdx = m.index
        innerStart = m.index + m[0].length
      }
      depth++
    } else if (depth > 0) {
      depth--
      if (depth === 0 && startIdx >= 0) {
        ranges.push({
          start: startIdx,
          end: m.index + m[0].length,
          inner: xml.slice(innerStart, m.index),
        })
        startIdx = -1
      }
    }
  }
  return ranges
}

function findTopLevelTables(bodyXml) {
  return findTopLevelTags(bodyXml, 'w:tbl')
}

// ---------------------------------------------------------------------------
// 1. Office / Spreadsheet / CSV Document Extraction
// ---------------------------------------------------------------------------

function extractXlsxWorkbook(buffer, { sheet_name, start_row = 1, max_rows = 120, max_chars = 18000 } = {}) {
  const entries = readZipDirectory(buffer)
  const budget = { totalBytes: 0 }

  // Shared strings
  const sharedStrings = []
  const ssXml = extractZipEntryText(buffer, entries, 'xl/sharedStrings.xml', budget)
  if (ssXml) {
    for (const siMatch of ssXml.matchAll(/<si\b[^>]*>([\s\S]*?)<\/si>/gu)) {
      const cleanedSi = stripPhoneticRuns(siMatch[1])
      const parts = []
      for (const tMatch of cleanedSi.matchAll(/<t(?:\s[^>]*)?>([\s\S]*?)<\/t>/gu)) {
        parts.push(decodeXmlEntities(tMatch[1]))
      }
      sharedStrings.push(parts.join(''))
    }
  }

  // Relationships & workbook sheet index
  const relMap = new Map()
  const relXml = extractZipEntryText(buffer, entries, 'xl/_rels/workbook.xml.rels', budget)
  if (relXml) {
    for (const m of relXml.matchAll(/<Relationship\b([^>]+?)\/?>/gu)) {
      const attrs = parseAttributes(m[1])
      if (attrs.Id && attrs.Target) {
        const cleanTarget = attrs.Target.startsWith('/') ? attrs.Target.slice(1) : `xl/${attrs.Target.replace(/^\.\//u, '')}`
        relMap.set(attrs.Id, cleanTarget.replace(/\/+/gu, '/'))
      }
    }
  }

  const sheets = []
  const wbXml = extractZipEntryText(buffer, entries, 'xl/workbook.xml', budget)
  if (wbXml) {
    for (const m of wbXml.matchAll(/<sheet\b([^>]+?)\/?>/gu)) {
      const attrs = parseAttributes(m[1])
      const rid = attrs['r:id'] || attrs.id
      const target = (rid && relMap.get(rid)) || `xl/worksheets/sheet${sheets.length + 1}.xml`
      sheets.push({ name: attrs.name || `Sheet${sheets.length + 1}`, entry: target })
    }
  }
  if (sheets.length === 0) {
    const fallback = [...entries.keys()]
      .filter((k) => /^xl\/worksheets\/sheet\d+\.xml$/iu.test(k))
      .sort()
    for (const entryName of fallback) {
      sheets.push({ name: path.basename(entryName, '.xml'), entry: entryName })
    }
  }

  if (sheets.length === 0) throw new Error('No worksheets found inside XLSX workbook.')

  const selectedSheets = sheet_name
    ? sheets.filter((s) => s.name.toLowerCase() === String(sheet_name).trim().toLowerCase())
    : sheets
  const targetSheets = selectedSheets.length > 0 ? selectedSheets : sheets

  const sRow = Math.max(1, Number.isInteger(start_row) ? start_row : 1)
  const rCap = Math.max(1, Math.min(400, Number.isInteger(max_rows) ? max_rows : 120))
  const cCap = Math.max(1000, Math.min(28000, Number.isInteger(max_chars) ? max_chars : 18000))

  const sections = []
  let usedChars = 0
  let truncated = false

  for (const sheet of targetSheets) {
    const xml = extractZipEntryText(buffer, entries, sheet.entry, budget)
    if (!xml) continue

    const parsedRows = []
    let maxCols = 0
    for (const rowMatch of xml.matchAll(/<row\b([^>]*)>([\s\S]*?)<\/row>/gu)) {
      const rowAttrs = parseAttributes(rowMatch[1])
      const rowNum = Number.parseInt(rowAttrs.r || '', 10) || parsedRows.length + 1
      const cells = new Map()
      for (const cellMatch of rowMatch[2].matchAll(/<c\b([^>]*?)(?:\/>|>([\s\S]*?)<\/c>)/gu)) {
        const cAttrs = parseAttributes(cellMatch[1])
        const cBody = cellMatch[2] || ''
        const refMatch = (cAttrs.r || '').match(/^([A-Za-z]+)\d+$/u)
        const colIdx = refMatch ? columnLettersToIndex(refMatch[1]) : cells.size
        if (colIdx + 1 > maxCols) maxCols = colIdx + 1

        let val = ''
        const type = cAttrs.t || ''
        if (type === 'inlineStr') {
          const cleanedInline = stripPhoneticRuns(cBody)
          const tParts = [...cleanedInline.matchAll(/<t(?:\s[^>]*)?>([\s\S]*?)<\/t>/gu)].map((m) => decodeXmlEntities(m[1]))
          val = tParts.join('')
        } else {
          const vMatch = cBody.match(/<v\b[^>]*>([\s\S]*?)<\/v>/u)
          const rawV = vMatch ? decodeXmlEntities(vMatch[1]) : ''
          if (type === 's') {
            const idx = Number.parseInt(rawV, 10)
            val = Number.isInteger(idx) && sharedStrings[idx] !== undefined ? sharedStrings[idx] : rawV
          } else if (type === 'b') {
            val = rawV === '1' ? 'TRUE' : 'FALSE'
          } else {
            val = rawV
          }
          if (!val) {
            const fMatch = cBody.match(/<f\b[^>]*>([\s\S]*?)<\/f>/u)
            if (fMatch) val = `=${decodeXmlEntities(fMatch[1])}`
          }
        }
        if (val !== '') cells.set(colIdx, val)
      }
      if (cells.size > 0) parsedRows.push({ rowNum, cells })
    }

    const colCap = Math.min(24, Math.max(1, maxCols))
    const slice = parsedRows.filter((r) => r.rowNum >= sRow).slice(0, rCap)
    const lines = [`### Sheet: ${sheet.name} (非空列 ${parsedRows.length} 行, ${colCap} 欄)`]
    if (slice.length === 0) {
      lines.push('(無符合範圍的資料列)')
    } else {
      for (let i = 0; i < slice.length; i++) {
        const r = slice[i]
        const arr = []
        for (let c = 0; c < colCap; c++) arr.push(normalizeCell(r.cells.get(c) ?? ''))
        lines.push(`R${r.rowNum}: | ${arr.join(' | ')} |`)
      }
      const lastDisplayed = slice[slice.length - 1].rowNum
      const totalLast = parsedRows[parsedRows.length - 1]?.rowNum ?? 0
      if (totalLast > lastDisplayed) {
        truncated = true
        lines.push(`…(此工作表還有第 ${lastDisplayed + 1}–${totalLast} 行，可傳入 start_row=${lastDisplayed + 1} 繼續讀取)`)
      }
    }
    const block = lines.join('\n')
    if (usedChars + block.length > cCap && sections.length > 0) {
      truncated = true
      break
    }
    sections.push(block)
    usedChars += block.length
  }

  return {
    kind: 'xlsx',
    sheets: sheets.map((s) => s.name),
    hasMore: truncated,
    content: sections.join('\n\n'),
  }
}

function extractDocxDocument(buffer, { offset_chars = 0, max_chars = 18000 } = {}) {
  const entries = readZipDirectory(buffer)
  const budget = { totalBytes: 0 }
  const docXml = extractZipEntryText(buffer, entries, 'word/document.xml', budget)
  if (!docXml) throw new Error('word/document.xml missing from DOCX file.')

  const paragraphs = []
  // Match top-level paragraphs and tables sequentially
  const bodyMatch = docXml.match(/<w:body\b[^>]*>([\s\S]*?)<\/w:body>/u)
  const body = bodyMatch ? bodyMatch[1] : docXml

  const extractParaText = (pXml) => {
    const tokens = []
    for (const m of pXml.matchAll(/<(w:t|w:tab|w:br|w:cr)\b[^>]*?(?:\/>|>([\s\S]*?)<\/\1>)/gu)) {
      if (m[1] === 'w:tab') tokens.push('\t')
      else if (m[1] === 'w:br' || m[1] === 'w:cr') tokens.push('\n')
      else tokens.push(decodeXmlEntities(m[2] || ''))
    }
    return tokens.join('').trim()
  }

  // Tokenize top-level tables vs standalone paragraphs using balanced tag depth
  // so nested tables inside Word cells never truncate the outer table.
  let cursor = 0
  for (const tbl of findTopLevelTables(body)) {
    const pre = body.slice(cursor, tbl.start)
    for (const p of pre.matchAll(/<w:p\b[^>]*>([\s\S]*?)<\/w:p>/gu)) {
      const txt = extractParaText(p[1])
      if (txt) paragraphs.push(txt)
    }
    const rows = []
    for (const tr of findTopLevelTags(tbl.inner, 'w:tr')) {
      const cols = []
      for (const tc of findTopLevelTags(tr.inner, 'w:tc')) {
        const cellLines = []
        for (const cp of tc.inner.matchAll(/<w:p\b[^>]*>([\s\S]*?)<\/w:p>/gu)) {
          const ct = extractParaText(cp[1])
          if (ct) cellLines.push(ct)
        }
        cols.push(normalizeCell(cellLines.join(' ')))
      }
      if (cols.some(Boolean)) rows.push(`| ${cols.join(' | ')} |`)
    }
    if (rows.length > 0) paragraphs.push(rows.join('\n'))
    cursor = tbl.end
  }
  const tail = body.slice(cursor)
  for (const p of tail.matchAll(/<w:p\b[^>]*>([\s\S]*?)<\/w:p>/gu)) {
    const txt = extractParaText(p[1])
    if (txt) paragraphs.push(txt)
  }

  const full = paragraphs.join('\n\n')
  const off = Math.max(0, Number.isInteger(offset_chars) ? offset_chars : 0)
  const cap = Math.max(1000, Math.min(28000, Number.isInteger(max_chars) ? max_chars : 18000))
  const sliced = full.slice(off, off + cap)
  const hasMore = off + sliced.length < full.length
  return {
    kind: 'docx',
    totalChars: full.length,
    offset: off,
    nextOffset: hasMore ? off + sliced.length : null,
    hasMore,
    content: sliced || '(空白 Word 文件)',
  }
}

function extractPptxPresentation(buffer, { start_slide = 1, end_slide, max_chars = 18000 } = {}) {
  const entries = readZipDirectory(buffer)
  const budget = { totalBytes: 0 }
  const slideNames = [...entries.keys()]
    .filter((k) => /^ppt\/slides\/slide(\d+)\.xml$/iu.test(k))
    .sort((a, b) => {
      const na = Number.parseInt(a.match(/(\d+)/u)[1], 10)
      const nb = Number.parseInt(b.match(/(\d+)/u)[1], 10)
      return na - nb
    })

  const sSlide = Math.max(1, Number.isInteger(start_slide) ? start_slide : 1)
  const eSlide = Number.isInteger(end_slide) && end_slide >= sSlide ? Math.min(slideNames.length, end_slide) : slideNames.length
  const cap = Math.max(1000, Math.min(28000, Number.isInteger(max_chars) ? max_chars : 18000))

  const chunks = []
  let used = 0
  let hasMore = false
  for (let i = sSlide - 1; i < eSlide && i < slideNames.length; i++) {
    const slideXml = extractZipEntryText(buffer, entries, slideNames[i], budget)
    if (!slideXml) continue
    const num = Number.parseInt(slideNames[i].match(/(\d+)/u)[1], 10)
    const texts = []
    for (const p of slideXml.matchAll(/<a:p\b[^>]*>([\s\S]*?)<\/a:p>/gu)) {
      const runs = [...p[1].matchAll(/<a:t\b[^>]*>([\s\S]*?)<\/a:t>/gu)].map((m) => decodeXmlEntities(m[1]))
      const line = runs.join('').trim()
      if (line) texts.push(line)
    }
    const notesXml = extractZipEntryText(buffer, entries, `ppt/notesSlides/notesSlide${num}.xml`, budget)
    let notesLine = ''
    if (notesXml) {
      const nRuns = [...notesXml.matchAll(/<a:t\b[^>]*>([\s\S]*?)<\/a:t>/gu)]
        .map((m) => decodeXmlEntities(m[1]).trim())
        .filter((t) => t && t !== String(num))
      if (nRuns.length > 0) notesLine = `\n[備註] ${nRuns.join(' ')}`
    }
    const block = `=== 第 ${i + 1} / ${slideNames.length} 頁 ===\n${texts.join('\n') || '(無文字內容)'}${notesLine}`
    if (used + block.length > cap && chunks.length > 0) {
      hasMore = true
      break
    }
    chunks.push(block)
    used += block.length
  }

  return {
    kind: 'pptx',
    slideCount: slideNames.length,
    hasMore: hasMore || eSlide < slideNames.length,
    content: chunks.join('\n\n'),
  }
}

function parseCsvRows(text, delimiter = ',') {
  const clean = text.startsWith('\uFEFF') ? text.slice(1) : text
  const rows = []
  let row = []
  let cell = ''
  let inQuotes = false

  for (let i = 0; i < clean.length; i++) {
    const ch = clean[i]
    if (inQuotes) {
      if (ch === '"' && clean[i + 1] === '"') {
        cell += '"'
        i++
      } else if (ch === '"') {
        inQuotes = false
      } else {
        cell += ch
      }
      continue
    }
    if (ch === '"') {
      inQuotes = true
    } else if (ch === delimiter) {
      row.push(cell)
      cell = ''
    } else if (ch === '\r' || ch === '\n') {
      if (ch === '\r' && clean[i + 1] === '\n') i++
      row.push(cell)
      rows.push(row)
      row = []
      cell = ''
    } else {
      cell += ch
    }
  }
  if (cell.length > 0 || row.length > 0) {
    row.push(cell)
    rows.push(row)
  }
  return rows
}

export async function executeReadOfficeDocument(
  { file_path, sheet_name, start_row = 1, max_rows = 120, offset_chars = 0, max_chars = 18000 } = {},
  { ctx, exec, cwd = process.cwd() } = {},
) {
  const targetPath = await resolveWorkspacePath(file_path, { ctx, exec, cwd, mustExist: true })
  const info = statSync(targetPath)
  if (!info.isFile()) throw new Error(`Not a file: ${file_path}`)
  if (info.size === 0) throw new Error(`File is empty: ${file_path}`)
  if (info.size > MAX_OFFICE_FILE_BYTES) {
    throw new Error(`File exceeds 32 MB limit (${Math.round(info.size / 1048576)} MB)`)
  }

  const ext = path.extname(targetPath).toLowerCase()
  const rawBuf = readFileSync(targetPath)

  if (ext === '.xlsx' || ext === '.xlsm') {
    const res = extractXlsxWorkbook(rawBuf, { sheet_name, start_row, max_rows, max_chars })
    return { filePath: targetPath, ...res }
  }
  if (ext === '.docx') {
    const res = extractDocxDocument(rawBuf, { offset_chars, max_chars })
    return { filePath: targetPath, ...res }
  }
  if (ext === '.pptx') {
    const res = extractPptxPresentation(rawBuf, { start_slide: start_row, max_chars })
    return { filePath: targetPath, ...res }
  }
  if (ext === '.csv' || ext === '.tsv') {
    const rows = parseCsvRows(rawBuf.toString('utf8'), ext === '.tsv' ? '\t' : ',')
    const sRow = Math.max(1, Number.isInteger(start_row) ? start_row : 1)
    const rCap = Math.max(1, Math.min(400, Number.isInteger(max_rows) ? max_rows : 120))
    const slice = rows.slice(sRow - 1, sRow - 1 + rCap)
    const cCap = Math.max(1000, Math.min(28000, Number.isInteger(max_chars) ? max_chars : 18000))
    const lines = slice.map((r, idx) => `R${sRow + idx}: | ${r.slice(0, 24).map(normalizeCell).join(' | ')} |`)
    let content = lines.join('\n')
    const hasMore = sRow - 1 + slice.length < rows.length || content.length > cCap
    if (content.length > cCap) content = content.slice(0, cCap) + '\n…(已達字符上限)'
    return {
      filePath: targetPath,
      kind: ext.slice(1),
      totalRows: rows.length,
      hasMore,
      content,
    }
  }
  throw new Error(`Unsupported office format "${ext}". Supported: .xlsx, .xlsm, .docx, .pptx, .csv, .tsv`)
}

// ---------------------------------------------------------------------------
// 2. Batch Directory Document & Code Scanner
// ---------------------------------------------------------------------------

function quickFileSummary(fullPath, relPath, size) {
  const ext = path.extname(fullPath).toLowerCase()
  const base = { relPath, ext: ext || '(no ext)', size }
  try {
    if (size > MAX_OFFICE_FILE_BYTES) return { ...base, meta: '超过32MB上限' }
    if (ext === '.xlsx' || ext === '.xlsm') {
      const buf = readFileSync(fullPath)
      const entries = readZipDirectory(buf)
      const budget = { totalBytes: 0 }
      const wbXml = extractZipEntryText(buf, entries, 'xl/workbook.xml', budget)
      const names = wbXml
        ? [...wbXml.matchAll(/<sheet\b([^>]+?)\/?>/gu)].map((m) => parseAttributes(m[1]).name).filter(Boolean)
        : []
      return { ...base, meta: `Excel ${names.length} 表: ${names.slice(0, 6).join(', ')}` }
    }
    if (ext === '.pptx') {
      const buf = readFileSync(fullPath)
      const entries = readZipDirectory(buf)
      const slides = [...entries.keys()].filter((k) => /^ppt\/slides\/slide\d+\.xml$/iu.test(k)).length
      return { ...base, meta: `PPTX ${slides} 页` }
    }
    if (ext === '.docx') {
      const buf = readFileSync(fullPath)
      const entries = readZipDirectory(buf)
      const docXml = extractZipEntryText(buf, entries, 'word/document.xml', { totalBytes: 0 })
      const paras = docXml ? (docXml.match(/<w:p\b/gu) || []).length : 0
      return { ...base, meta: `Word ~${paras} 段` }
    }
    if (ext === '.pdf') {
      // Lightweight page hint via PDF `/Type /Page` markers without full pdfjs spinup per scan item
      const buf = readFileSync(fullPath)
      const text = buf.subarray(0, Math.min(buf.length, 4 * 1024 * 1024)).toString('latin1')
      const matches = text.match(/\/Type\s*\/Page\b(?!s)/gu)
      const approxPages = matches ? matches.length : '?'
      return { ...base, meta: `PDF ~${approxPages} 頁` }
    }
    if (size <= 1024 * 1024) {
      const raw = readFileSync(fullPath)
      if (!raw.includes(0)) {
        const text = raw.toString('utf8')
        const lines = text.split('\n').length
        const firstNonEmpty = text.split('\n').map((l) => l.trim()).find(Boolean) || ''
        return { ...base, meta: `${lines} 行 | ${firstNonEmpty.slice(0, 48)}` }
      }
    }
  } catch {
    // Keep clean size-only metadata on malformed file.
  }
  return { ...base, meta: `${size} B` }
}

export async function executeScanDocumentsDirectory(
  { dir_path = '.', extensions, query, max_depth = 3, max_files = 40 } = {},
  { ctx, exec, cwd = process.cwd() } = {},
) {
  const targetDir = await resolveWorkspacePath(dir_path || '.', { ctx, exec, cwd, mustExist: true })
  if (!statSync(targetDir).isDirectory()) throw new Error(`Not a directory: ${dir_path}`)

  const depthCap = Math.max(1, Math.min(5, Number.isInteger(max_depth) ? max_depth : 3))
  const fileCap = Math.max(1, Math.min(80, Number.isInteger(max_files) ? max_files : 40))
  const extFilter = Array.isArray(extensions) && extensions.length > 0
    ? new Set(extensions.map((e) => String(e).trim().toLowerCase().replace(/^\./u, '')).filter(Boolean))
    : null
  const qLower = typeof query === 'string' && query.trim() ? query.trim().toLowerCase() : ''

  const skip = new Set(['node_modules', '.git', '.dart_tool', '__pycache__', '.gradle', 'build'])
  const matched = []
  let totalScanned = 0

  const walk = (dir, depth) => {
    if (matched.length >= fileCap || depth > depthCap) return
    let items
    try {
      items = readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))
    } catch {
      return
    }
    for (const item of items) {
      if (matched.length >= fileCap) break
      if (skip.has(item.name) || item.name === '.DS_Store' || item.isSymbolicLink()) continue
      const full = path.join(dir, item.name)
      const rel = path.relative(targetDir, full)
      if (item.isDirectory()) {
        if (item.name !== '.workspace-pilot') walk(full, depth + 1)
      } else if (item.isFile()) {
        totalScanned++
        const ext = path.extname(item.name).toLowerCase().replace(/^\./u, '')
        if (extFilter && !extFilter.has(ext)) continue
        if (qLower && !rel.toLowerCase().includes(qLower)) continue
        const st = statSync(full)
        matched.push(quickFileSummary(full, rel, st.size))
      }
    }
  }
  walk(targetDir, 1)

  const lines = matched.map((m, idx) => {
    const kb = m.size >= 1024 ? `${(m.size / 1024).toFixed(1)} KB` : `${m.size} B`
    return `${idx + 1}. \`${m.relPath}\` (${kb}) — ${m.meta}`
  })

  return {
    directory: targetDir,
    totalScanned,
    count: matched.length,
    truncated: matched.length >= fileCap,
    items: matched,
    text: matched.length === 0
      ? `No matching files found under ${targetDir}.`
      : `Directory: ${targetDir} (${matched.length} files listed)\n\n${lines.join('\n')}`,
  }
}

// ---------------------------------------------------------------------------
// 3. Codex-Compatible `apply_patch` Tool
// ---------------------------------------------------------------------------

export function parseApplyPatchInput(patchText) {
  const raw = String(patchText || '').replace(/\r\n/gu, '\n')
  const lines = raw.split('\n')
  const beginIdx = lines.findIndex((l) => l.trim() === '*** Begin Patch')
  const endIdx = lines.findIndex((l, idx) => idx > beginIdx && l.trim() === '*** End Patch')
  if (beginIdx < 0 || endIdx < 0) {
    throw new Error('Patch must be wrapped in `*** Begin Patch` and `*** End Patch`.')
  }

  const ops = []
  let i = beginIdx + 1
  while (i < endIdx) {
    const line = lines[i]
    if (line.startsWith('*** Update File: ')) {
      const filePath = line.slice('*** Update File: '.length).trim()
      i++
      let moveTo = null
      if (i < endIdx && lines[i].startsWith('*** Move to: ')) {
        moveTo = lines[i].slice('*** Move to: '.length).trim()
        i++
      }
      const hunks = []
      let currentHunk = null
      while (i < endIdx && !lines[i].startsWith('*** ')) {
        const cur = lines[i]
        if (cur.startsWith('@@')) {
          if (currentHunk && currentHunk.lines.length > 0) hunks.push(currentHunk)
          currentHunk = { header: cur, lines: [] }
        } else if (cur.startsWith(' ') || cur.startsWith('+') || cur.startsWith('-')) {
          if (!currentHunk) currentHunk = { header: '@@', lines: [] }
          currentHunk.lines.push(cur)
        } else if (cur === '*** End of File') {
          // Optional marker; ignore.
        } else if (cur === '' && currentHunk) {
          currentHunk.lines.push(' ')
        }
        i++
      }
      if (currentHunk && currentHunk.lines.length > 0) hunks.push(currentHunk)
      ops.push({ type: 'update', filePath, moveTo, hunks })
      continue
    }
    if (line.startsWith('*** Add File: ')) {
      const filePath = line.slice('*** Add File: '.length).trim()
      i++
      const contentLines = []
      while (i < endIdx && !lines[i].startsWith('*** ')) {
        const cur = lines[i]
        if (cur.startsWith('+')) contentLines.push(cur.slice(1))
        else contentLines.push(cur)
        i++
      }
      ops.push({ type: 'add', filePath, content: contentLines.join('\n') })
      continue
    }
    if (line.startsWith('*** Delete File: ')) {
      const filePath = line.slice('*** Delete File: '.length).trim()
      ops.push({ type: 'delete', filePath })
      i++
      continue
    }
    i++
  }

  if (ops.length === 0) throw new Error('Patch contains no file operations.')
  return ops
}

function findSequenceMatch(haystackLines, needleLines, startHint = 0) {
  if (needleLines.length === 0) return Math.min(startHint, haystackLines.length)

  const matchExactAt = (idx) => {
    if (idx < 0 || idx + needleLines.length > haystackLines.length) return false
    for (let k = 0; k < needleLines.length; k++) {
      if (haystackLines[idx + k] !== needleLines[k]) return false
    }
    return true
  }

  // Exact match near hint first, then whole file
  for (let idx = Math.max(0, startHint); idx <= haystackLines.length - needleLines.length; idx++) {
    if (matchExactAt(idx)) return idx
  }
  for (let idx = 0; idx < Math.min(startHint, haystackLines.length - needleLines.length + 1); idx++) {
    if (matchExactAt(idx)) return idx
  }

  // Trimmed fallback only if unique
  const matchTrimAt = (idx) => {
    if (idx < 0 || idx + needleLines.length > haystackLines.length) return false
    for (let k = 0; k < needleLines.length; k++) {
      if (haystackLines[idx + k].trimEnd() !== needleLines[k].trimEnd()) return false
    }
    return true
  }
  const trimMatches = []
  for (let idx = 0; idx <= haystackLines.length - needleLines.length; idx++) {
    if (matchTrimAt(idx)) trimMatches.push(idx)
  }
  if (trimMatches.length === 1) return trimMatches[0]

  throw new Error(
    `Could not locate unique patch context (${needleLines.length} lines starting with "${needleLines[0].slice(0, 60)}").`,
  )
}

function applyHunksToText(originalText, hunks, filePath) {
  const usesCrlf = originalText.includes('\r\n')
  const hadTrailingNewline = originalText.endsWith('\n')
  const lines = originalText.replace(/\r\n/gu, '\n').split('\n')
  if (hadTrailingNewline && lines[lines.length - 1] === '') lines.pop()

  let cursor = 0
  let added = 0
  let removed = 0

  for (const hunk of hunks) {
    const oldSeq = []
    const newSeq = []
    for (const rawLine of hunk.lines) {
      const prefix = rawLine[0]
      const body = rawLine.slice(1)
      if (prefix === ' ') {
        oldSeq.push(body)
        newSeq.push(body)
      } else if (prefix === '-') {
        oldSeq.push(body)
        removed++
      } else if (prefix === '+') {
        newSeq.push(body)
        added++
      }
    }

    let searchHint = cursor
    const anchor = hunk.header.replace(/^@@\s*/u, '').trim()
    if (anchor && oldSeq.length > 0) {
      const foundAnchor = lines.findIndex((l, idx) => idx >= cursor && l.includes(anchor))
      if (foundAnchor >= 0) searchHint = foundAnchor
    }

    const pos = findSequenceMatch(lines, oldSeq, searchHint)
    lines.splice(pos, oldSeq.length, ...newSeq)
    cursor = pos + newSeq.length
  }

  const eol = usesCrlf ? '\r\n' : '\n'
  const out = lines.join(eol) + (hadTrailingNewline || lines.length > 0 ? eol : '')
  return { content: out, added, removed }
}

function atomicWriteUtf8(filePath, content) {
  mkdirSync(path.dirname(filePath), { recursive: true })
  const tmp = `${filePath}.workspace-pilot-${createHash('sha1').update(filePath).digest('hex').slice(0, 6)}-${Date.now()}.tmp`
  try {
    writeFileSync(tmp, content, 'utf8')
    renameSync(tmp, filePath)
  } finally {
    if (existsSync(tmp)) {
      try {
        unlinkSync(tmp)
      } catch {}
    }
  }
}

export async function executeApplyPatch(input, { ctx, exec, cwd = process.cwd() } = {}) {
  const ops = parseApplyPatchInput(input)
  const staged = []

  // Phase 1: Validate & compute every op in memory before touching disk (atomic-ish multi-file apply).
  for (const op of ops) {
    if (op.type === 'add') {
      const dest = await resolveWorkspacePath(op.filePath, { ctx, exec, cwd, mustExist: false })
      const content = op.content.endsWith('\n') || op.content === '' ? op.content : op.content + '\n'
      staged.push({ kind: 'write', dest, content, label: `A ${op.filePath} (+${content.split('\n').length - 1})` })
    } else if (op.type === 'delete') {
      const target = await resolveWorkspacePath(op.filePath, { ctx, exec, cwd, mustExist: true })
      const st = statSync(target)
      if (!st.isFile()) throw new Error(`Cannot delete non-file: ${op.filePath}`)
      staged.push({ kind: 'delete', target, label: `D ${op.filePath}` })
    } else if (op.type === 'update') {
      const src = await resolveWorkspacePath(op.filePath, { ctx, exec, cwd, mustExist: true })
      const st = statSync(src)
      if (!st.isFile()) throw new Error(`Not a file: ${op.filePath}`)
      if (st.size > MAX_PATCH_FILE_BYTES) {
        throw new Error(`File exceeds 2 MB limit for apply_patch: ${op.filePath}`)
      }
      const orig = readFileSync(src, 'utf8')
      const { content, added, removed } = op.hunks.length > 0
        ? applyHunksToText(orig, op.hunks, op.filePath)
        : { content: orig, added: 0, removed: 0 }
      if (op.moveTo) {
        const dest = await resolveWorkspacePath(op.moveTo, { ctx, exec, cwd, mustExist: false })
        staged.push({
          kind: 'move',
          src,
          dest,
          content,
          label: `M ${op.filePath} -> ${op.moveTo} (+${added}/-${removed})`,
        })
      } else {
        staged.push({ kind: 'write', dest: src, content, label: `U ${op.filePath} (+${added}/-${removed})` })
      }
    }
  }

  // Phase 2: Commit validated changes
  const summaryLines = []
  for (const act of staged) {
    if (act.kind === 'write') {
      atomicWriteUtf8(act.dest, act.content)
    } else if (act.kind === 'delete') {
      unlinkSync(act.target)
    } else if (act.kind === 'move') {
      atomicWriteUtf8(act.dest, act.content)
      if (act.src !== act.dest && existsSync(act.src)) unlinkSync(act.src)
    }
    summaryLines.push(act.label)
  }

  return {
    applied: summaryLines.length,
    summary: `Success. Updated ${summaryLines.length} file(s):\n${summaryLines.join('\n')}`,
  }
}

// ---------------------------------------------------------------------------
// Tool Definitions for Cordis
// ---------------------------------------------------------------------------

async function resolveExecCwd(ctx, exec) {
  try {
    const wd = ctx?.get?.('workingDirectory')
    if (wd && exec?.agent) {
      const ensured = await wd.ensure(exec.agent, exec.signal)
      if (typeof ensured === 'string' && ensured.trim()) return ensured
    }
  } catch {}
  return process.cwd() || '/root/workspace'
}

export function createReadOfficeDocumentToolDefinition({ ctx } = {}) {
  return {
    name: 'read_office_document',
    description:
      'Extract structured tables/text directly from Excel (`.xlsx`/`.xlsm`), Word (`.docx`), PowerPoint (`.pptx`), or `.csv`/`.tsv` files without shell commands or permission prompts. Supports sheet selection and row pagination.',
    parameters: {
      file_path: { type: 'string', required: true, description: 'Path to the `.xlsx`, `.docx`, `.pptx`, `.csv`, or `.tsv` file.' },
      sheet_name: { type: 'string', description: 'Optional exact worksheet name for Excel files.' },
      start_row: { type: 'integer', description: '1-based start row (or start slide for `.pptx`), default 1.' },
      max_rows: { type: 'integer', description: 'Max rows per sheet (1-400, default 120).' },
      offset_chars: { type: 'integer', description: 'Character offset for long `.docx` files.' },
      max_chars: { type: 'integer', description: 'Max output characters (1000-28000, default 18000).' },
    },
    output: {
      schema: { type: 'object', additionalProperties: false, properties: { text: { type: 'string', required: true } } },
      render: (_args, value) => [{ type: 'text', text: value.text }],
    },
    timeoutMs: 30_000,
    isConcurrencySafe: () => true,
    async execute(args, exec) {
      const cwd = await resolveExecCwd(ctx, exec)
      const res = await executeReadOfficeDocument(args, { ctx, exec, cwd })
      const meta = [`File: ${res.filePath}`, `Format: ${res.kind}`]
      if (Array.isArray(res.sheets)) meta.push(`Sheets: ${res.sheets.join(', ')}`)
      if (res.slideCount) meta.push(`Slides: ${res.slideCount}`)
      if (res.totalRows) meta.push(`Rows: ${res.totalRows}`)
      meta.push(`HasMore: ${Boolean(res.hasMore)}`)
      if (res.nextOffset) meta.push(`NextOffset: ${res.nextOffset}`)
      return { text: `${meta.join(' | ')}\n\n${res.content}` }
    },
  }
}

export function createScanDocumentsDirectoryToolDefinition({ ctx } = {}) {
  return {
    name: 'scan_documents_directory',
    description:
      'Batch-scan a directory (such as `inputs/` or a project folder) to list PDF, Excel, Word, PowerPoint, CSV, and code files with sheet lists, slide/paragraph/page counts, and sizes before reading in parallel.',
    parameters: {
      dir_path: { type: 'string', description: 'Directory path to scan (defaults to current project directory `.`).' },
      extensions: {
        type: 'array',
        items: { type: 'string' },
        description: 'Optional extension filter, e.g. ["pdf", "xlsx", "docx", "csv"].',
      },
      query: { type: 'string', description: 'Optional case-insensitive filename substring filter.' },
      max_depth: { type: 'integer', description: 'Directory traversal depth (1-5, default 3).' },
      max_files: { type: 'integer', description: 'Max files returned (1-80, default 40).' },
    },
    output: {
      schema: { type: 'object', additionalProperties: false, properties: { text: { type: 'string', required: true } } },
      render: (_args, value) => [{ type: 'text', text: value.text }],
    },
    timeoutMs: 25_000,
    isConcurrencySafe: () => true,
    async execute(args, exec) {
      const cwd = await resolveExecCwd(ctx, exec)
      const res = await executeScanDocumentsDirectory(args, { ctx, exec, cwd })
      return { text: res.text }
    },
  }
}

export function createApplyPatchToolDefinition({ ctx } = {}) {
  return {
    name: 'apply_patch',
    description:
      'Apply Codex-style unified context patches (`*** Begin Patch` ... `*** Update File:` / `*** Add File:` / `*** Delete File:` / `*** Move to:` ... `*** End Patch`) atomically across one or more project files.',
    parameters: {
      input: {
        type: 'string',
        required: true,
        description: 'Full patch text starting with `*** Begin Patch` and ending with `*** End Patch`.',
      },
    },
    output: {
      schema: { type: 'object', additionalProperties: false, properties: { text: { type: 'string', required: true } } },
      render: (_args, value) => [{ type: 'text', text: value.text }],
    },
    timeoutMs: 20_000,
    isConcurrencySafe: () => false,
    async execute(args, exec) {
      const cwd = await resolveExecCwd(ctx, exec)
      const res = await executeApplyPatch(args?.input, { ctx, exec, cwd })
      return { text: res.summary }
    },
  }
}
