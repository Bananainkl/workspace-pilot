// SPDX-License-Identifier: Apache-2.0
// Generic PDF text extraction for user-provided project documents.

import { existsSync } from 'node:fs'
import { readFile, stat } from 'node:fs/promises'
import { createRequire } from 'node:module'
import path from 'node:path'
import { pathToFileURL } from 'node:url'
import { resolveWorkspacePath } from './office_tools.mjs'

export const DOCUMENT_TOOLS_SYSTEM_PROMPT =
  'When the user asks to inspect a PDF they provided or a PDF in the project workspace, use `read_pdf_document` to extract the requested pages and cite the page numbers. If the PDF is scanned and has no selectable text, ask for page images or an OCR-enabled copy.'

let cachedPdfJs = null
let cachedPdfRoot = null
async function loadPdfJs() {
  if (cachedPdfJs && cachedPdfRoot) return { pdfjs: cachedPdfJs, pdfRoot: cachedPdfRoot }
  const anchors = [
    import.meta.url,
    '/opt/dsh-app/web-search/package.json',
    '/opt/dsh-go/dsh-go-bridge/package.json',
    '/opt/dsh/node_modules/@deepseek-ai/dsh/package.json',
    path.resolve(process.cwd(), 'runtime/bridge/dsh-go-bridge/package.json'),
  ]
  let pkgPath = null
  for (const anchor of anchors) {
    try {
      const req = createRequire(anchor)
      pkgPath = req.resolve('pdfjs-dist/package.json')
      if (pkgPath) break
    } catch {
      // Try next resolution root.
    }
  }
  if (!pkgPath) {
    throw new Error('pdfjs-dist package not found inside runtime')
  }
  const pdfRoot = path.dirname(pkgPath)
  const pdfjs = await import(pathToFileURL(path.join(pdfRoot, 'legacy', 'build', 'pdf.min.mjs')).href)
  pdfjs.GlobalWorkerOptions.workerSrc = pathToFileURL(
    path.join(pdfRoot, 'legacy', 'build', 'pdf.worker.min.mjs')
  ).href
  cachedPdfJs = pdfjs
  cachedPdfRoot = pdfRoot
  return { pdfjs, pdfRoot }
}

export async function executeReadPdfDocument(
  { file_path, start_page = 1, end_page, max_chars = 16000 } = {},
  { ctx, exec, cwd = process.cwd() } = {},
) {
  const rawPath = String(file_path || '').trim()
  if (!rawPath) throw new Error('read_pdf_document requires file_path')

  let targetPath
  try {
    targetPath = await resolveWorkspacePath(rawPath, {
      ctx,
      exec,
      cwd: cwd || '/root/workspace',
      mustExist: true,
    })
  } catch (err) {
    if (String(err?.message || '').startsWith('File or directory not found:')) {
      throw new Error(`PDF file not found: ${rawPath}`)
    }
    throw err
  }

  const info = await stat(targetPath)
  if (!info.isFile()) throw new Error(`Not a file: ${rawPath}`)
  const MAX_PDF_BYTES = 32 * 1024 * 1024
  if (info.size === 0) throw new Error(`PDF file is empty: ${rawPath}`)
  if (info.size > MAX_PDF_BYTES) {
    throw new Error(`PDF exceeds 32 MB limit (${Math.round(info.size / 1048576)} MB)`)
  }

  const bytes = await readFile(targetPath)
  const { pdfjs, pdfRoot } = await loadPdfJs()

  class LocalBinaryDataFactory {
    async fetch({ kind, filename }) {
      const subdir = { cMapUrl: 'cmaps', standardFontDataUrl: 'standard_fonts' }[kind]
      if (!subdir || typeof filename !== 'string') {
        throw new Error(`Unsupported pdfjs asset request: ${kind}/${filename}`)
      }
      const resolved = path.resolve(pdfRoot, subdir, filename)
      const base = path.resolve(pdfRoot, subdir) + path.sep
      if (!resolved.startsWith(base) || !existsSync(resolved)) {
        throw new Error(`PDF asset unavailable: ${subdir}/${filename}`)
      }
      return new Uint8Array(await readFile(resolved))
    }
  }

  const sPage = Math.max(1, Number.isInteger(start_page) ? start_page : 1)
  const requestedEnd = Number.isInteger(end_page) && end_page >= sPage ? end_page : sPage + 19
  const maxChars = Math.max(1000, Math.min(24000, Number.isInteger(max_chars) ? max_chars : 16000))

  const loading = pdfjs.getDocument({
    data: new Uint8Array(bytes),
    BinaryDataFactory: LocalBinaryDataFactory,
    useWorkerFetch: false,
    useSystemFonts: false,
    useWasm: false,
    isOffscreenCanvasSupported: false,
    isImageDecoderSupported: false,
    disableFontFace: true,
    enableXfa: false,
    stopAtErrors: false,
    verbosity: 0,
  })

  const doc = await loading.promise
  try {
    const numPages = doc.numPages
    if (sPage > numPages) {
      return {
        filePath: targetPath,
        numPages,
        startPage: sPage,
        endPage: numPages,
        hasMore: false,
        emptyTextLayer: false,
        content: `Requested start_page (${sPage}) exceeds PDF page count (${numPages}).`,
      }
    }
    const ePage = Math.min(numPages, requestedEnd, sPage + 39)
    const parts = []
    let usedChars = 0
    let nonWsChars = 0
    let truncated = false
    let lastReadPage = sPage - 1

    for (let pageNo = sPage; pageNo <= ePage; pageNo++) {
      if (exec?.signal?.aborted) throw new Error('read_pdf_document aborted')
      const page = await doc.getPage(pageNo)
      const reader = page.streamTextContent({ disableNormalization: true }).getReader()
      const lines = []
      let cur = ''
      try {
        for (;;) {
          const chunk = await reader.read()
          if (chunk.done) break
          for (const item of chunk.value.items) {
            if (typeof item.str !== 'string') continue
            cur += item.str
            if (item.hasEOL) {
              if (cur.trim().length > 0) lines.push(cur.trimEnd())
              cur = ''
            }
          }
        }
        if (cur.trim().length > 0) lines.push(cur.trimEnd())
      } finally {
        await reader.cancel().catch(() => {})
        reader.releaseLock()
        page.cleanup()
      }

      const pageText = lines.join('\n').trim()
      nonWsChars += pageText.replace(/\s+/gu, '').length
      const section = `=== 第 ${pageNo} / ${numPages} 頁 ===\n${pageText || '(此頁無可提取文字層)'}`
      if (usedChars + section.length > maxChars && parts.length > 0) {
        truncated = true
        break
      }
      parts.push(section)
      usedChars += section.length
      lastReadPage = pageNo
      if (usedChars >= maxChars) {
        truncated = pageNo < numPages
        break
      }
    }

    const emptyTextLayer = nonWsChars < 40
    const content = parts.join('\n\n')
    const hasMore = truncated || lastReadPage < numPages
    return {
      filePath: targetPath,
      numPages,
      startPage: sPage,
      endPage: lastReadPage,
      hasMore,
      emptyTextLayer,
      content,
    }
  } finally {
    await doc?.cleanup?.()?.catch?.(() => {})
    await loading?.destroy?.()?.catch?.(() => {})
  }
}


export function createReadPdfDocumentToolDefinition({ ctx } = {}) {
  return {
    name: 'read_pdf_document',
    description:
      'Extract text page-by-page (supporting HK Traditional/Simplified CJK fonts) from a user-provided or local `.pdf` project document without shell permission prompts.',
    parameters: {
      file_path: {
        type: 'string',
        required: true,
        description: 'Path to the `.pdf` file (attachment path or workspace path).',
      },
      start_page: {
        type: 'integer',
        description: '1-based first page to extract (default 1).',
      },
      end_page: {
        type: 'integer',
        description: '1-based last page to extract (default start_page + 19, max 40 pages/call).',
      },
      max_chars: {
        type: 'integer',
        description: 'Character cap (1000-24000, default 16000).',
      },
    },
    output: {
      schema: {
        type: 'object',
        additionalProperties: false,
        properties: {
          text: { type: 'string', required: true },
        },
      },
      render: (_args, value) => [{ type: 'text', text: value.text }],
    },
    timeoutMs: 60_000,
    isConcurrencySafe: () => true,
    async execute(args, exec) {
      let cwd = '/root/workspace'
      try {
        const wd = ctx?.get?.('workingDirectory')
        if (wd && exec?.agent) {
          const ensured = await wd.ensure(exec.agent, exec.signal)
          if (typeof ensured === 'string' && ensured.length > 0) cwd = ensured
        } else if (process.cwd()) {
          cwd = process.cwd()
        }
      } catch {
        cwd = process.cwd() || '/root/workspace'
      }
      const res = await executeReadPdfDocument(args, { ctx, exec, cwd })
      const note = res.emptyTextLayer
        ? '\n[Notice: Minimal or no selectable text layer detected (this PDF may be a scanned image). Ask the user to send page screenshots/photos if full content is needed.]'
        : ''
      const header = `PDF: ${res.filePath} | Pages ${res.startPage}-${res.endPage} of ${res.numPages} | HasMore: ${res.hasMore}`
      return { text: `${header}${note}\n\n${res.content}` }
    },
  }
}
