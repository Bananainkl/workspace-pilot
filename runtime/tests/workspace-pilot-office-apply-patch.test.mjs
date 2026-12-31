import assert from 'node:assert/strict'
import { mkdirSync, readFileSync, symlinkSync, writeFileSync } from 'node:fs'
import { mkdtemp, rm } from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { deflateRawSync } from 'node:zlib'

import {
  executeApplyPatch,
  executeReadOfficeDocument,
  executeScanDocumentsDirectory,
} from '../../app/assets/engine/web_search/office_tools.mjs'
import {
  buildSessionLedgerAnchor,
  executeSessionMemoryUpdate,
  injectSessionAndProjectContexts,
  loadSessionLedger,
  recordAutoToolDigest,
} from '../../app/assets/engine/web_search/project_memory.mjs'

/** Builds a minimal valid Stored/Deflated ZIP archive in pure JS for deterministic tests. */
function makeZip(entries) {
  const localChunks = []
  const cdChunks = []
  let offset = 0

  for (const { name, data } of entries) {
    const nameBuf = Buffer.from(name, 'utf8')
    const plain = Buffer.isBuffer(data) ? data : Buffer.from(data, 'utf8')
    const comp = deflateRawSync(plain)

    const local = Buffer.alloc(30 + nameBuf.length)
    local.writeUInt32LE(0x04034b50, 0)
    local.writeUInt16LE(20, 4)
    local.writeUInt16LE(0, 6)
    local.writeUInt16LE(8, 8)
    local.writeUInt32LE(0, 14)
    local.writeUInt32LE(comp.length, 18)
    local.writeUInt32LE(plain.length, 22)
    local.writeUInt16LE(nameBuf.length, 26)
    local.writeUInt16LE(0, 28)
    nameBuf.copy(local, 30)
    localChunks.push(local, comp)

    const cd = Buffer.alloc(46 + nameBuf.length)
    cd.writeUInt32LE(0x02014b50, 0)
    cd.writeUInt16LE(20, 4)
    cd.writeUInt16LE(20, 6)
    cd.writeUInt16LE(0, 8)
    cd.writeUInt16LE(8, 10)
    cd.writeUInt32LE(0, 16)
    cd.writeUInt32LE(comp.length, 20)
    cd.writeUInt32LE(plain.length, 24)
    cd.writeUInt16LE(nameBuf.length, 28)
    cd.writeUInt16LE(0, 30)
    cd.writeUInt16LE(0, 32)
    cd.writeUInt32LE(offset, 42)
    nameBuf.copy(cd, 46)
    cdChunks.push(cd)

    offset += local.length + comp.length
  }

  const cdStart = offset
  const cdBuf = Buffer.concat(cdChunks)
  const eocd = Buffer.alloc(22)
  eocd.writeUInt32LE(0x06054b50, 0)
  eocd.writeUInt16LE(entries.length, 8)
  eocd.writeUInt16LE(entries.length, 10)
  eocd.writeUInt32LE(cdBuf.length, 12)
  eocd.writeUInt32LE(cdStart, 16)
  eocd.writeUInt16LE(0, 20)

  return Buffer.concat([...localChunks, cdBuf, eocd])
}

test('executeReadOfficeDocument extracts XLSX sheets, shared strings, numbers, and formulas', async () => {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'workspace-pilot-xlsx-'))
  try {
    const file = path.join(dir, 'q4-summary.xlsx')
    const xlsx = makeZip([
      {
        name: 'xl/workbook.xml',
        data: '<workbook><sheets><sheet name="项目对比" sheetId="1" r:id="rId1"/><sheet name="Notes" sheetId="2" r:id="rId2"/></sheets></workbook>',
      },
      {
        name: 'xl/_rels/workbook.xml.rels',
        data: '<Relationships><Relationship Id="rId1" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Target="worksheets/sheet2.xml"/></Relationships>',
      },
      {
        name: 'xl/sharedStrings.xml',
        data: '<sst><si><t>計劃名稱</t></si><si><t>保證回報</t></si><si><t>示例项目</t></si></sst>',
      },
      {
        name: 'xl/worksheets/sheet1.xml',
        data: '<worksheet><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row><row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2"><v>4.85</v></c></row></sheetData></worksheet>',
      },
      {
        name: 'xl/worksheets/sheet2.xml',
        data: '<worksheet><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>僅供香港內部核對</t></is></c></row></sheetData></worksheet>',
      },
    ])
    writeFileSync(file, xlsx)

    const res = await executeReadOfficeDocument({ file_path: file }, { cwd: dir })
    assert.equal(res.kind, 'xlsx')
    assert.deepEqual(res.sheets, ['项目对比', 'Notes'])
    assert.match(res.content, /示例项目/)
    assert.match(res.content, /4\.85/)
    assert.match(res.content, /僅供香港內部核對/)

    const filtered = await executeReadOfficeDocument({ file_path: file, sheet_name: '项目对比' }, { cwd: dir })
    assert.match(filtered.content, /示例项目/)
    assert.doesNotMatch(filtered.content, /僅供香港內部核對/)
  } finally {
    await rm(dir, { recursive: true, force: true })
  }
})

test('executeReadOfficeDocument extracts DOCX tables, PPTX notes, and CSV with BOM', async () => {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'workspace-pilot-office-'))
  try {
    const docxPath = path.join(dir, 'memo.docx')
    writeFileSync(
      docxPath,
      makeZip([
        {
          name: 'word/document.xml',
          data: '<w:document><w:body><w:p><w:r><w:t>香港繁體報告</w:t></w:r></w:p><w:tbl><w:tr><w:tc><w:p><w:r><w:t>年期</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>總保費</w:t></w:r></w:p></w:tc></w:tr></w:tbl></w:body></w:document>',
        },
      ]),
    )
    const docxRes = await executeReadOfficeDocument({ file_path: docxPath }, { cwd: dir })
    assert.match(docxRes.content, /香港繁體報告/)
    assert.match(docxRes.content, /\| 年期 \| 總保費 \|/)

    const pptxPath = path.join(dir, 'deck.pptx')
    writeFileSync(
      pptxPath,
      makeZip([
        {
          name: 'ppt/slides/slide1.xml',
          data: '<p:sld><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>2026 Q4 重點</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>',
        },
        {
          name: 'ppt/notesSlides/notesSlide1.xml',
          data: '<p:notes><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>強調等候期條款</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:notes>',
        },
      ]),
    )
    const pptxRes = await executeReadOfficeDocument({ file_path: pptxPath }, { cwd: dir })
    assert.equal(pptxRes.slideCount, 1)
    assert.match(pptxRes.content, /2026 Q4 重點/)
    assert.match(pptxRes.content, /\[Notes\] 強調等候期條款/)

    const csvPath = path.join(dir, 'data.csv')
    writeFileSync(csvPath, '\uFEFF"Product, Code",Rate\n"GS",5.25%\n', 'utf8')
    const csvRes = await executeReadOfficeDocument({ file_path: csvPath }, { cwd: dir })
    assert.match(csvRes.content, /Product, Code \| Rate/)
    assert.match(csvRes.content, /GS \| 5\.25%/)

    const scanRes = await executeScanDocumentsDirectory({ dir_path: '.' }, { cwd: dir })
    assert.equal(scanRes.count, 3)
    assert.match(scanRes.text, /memo\.docx/)
    assert.match(scanRes.text, /deck\.pptx/)
    assert.match(scanRes.text, /data\.csv/)
  } finally {
    await rm(dir, { recursive: true, force: true })
  }
})

test('executeApplyPatch supports Add, Update (CRLF preserved), Move, Delete, and prevents boundary escapes', async () => {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'workspace-pilot-patch-'))
  try {
    const srcPath = path.join(dir, 'app.js')
    writeFileSync(srcPath, 'const a = 1\r\nconst b = 2\r\nreturn a + b\r\n', 'utf8')

    const patch = [
      '*** Begin Patch',
      '*** Update File: app.js',
      '@@ const b = 2',
      ' const b = 2',
      '-return a + b',
      '+return a + b + 10',
      '*** Add File: src/helper.js',
      '+export const taxRate = 0.15',
      '*** End Patch',
    ].join('\n')

    const res = await executeApplyPatch(patch, { cwd: dir })
    assert.equal(res.applied, 2)
    assert.equal(readFileSync(srcPath, 'utf8'), 'const a = 1\r\nconst b = 2\r\nreturn a + b + 10\r\n')
    assert.equal(readFileSync(path.join(dir, 'src/helper.js'), 'utf8'), 'export const taxRate = 0.15\n')

    const moveDeletePatch = [
      '*** Begin Patch',
      '*** Update File: src/helper.js',
      '*** Move to: lib/helper.js',
      '*** Delete File: app.js',
      '*** End Patch',
    ].join('\n')
    const res2 = await executeApplyPatch(moveDeletePatch, { cwd: dir })
    assert.equal(res2.applied, 2)
    assert.equal(readFileSync(path.join(dir, 'lib/helper.js'), 'utf8'), 'export const taxRate = 0.15\n')

    // Symlink escape guard
    const outsideDir = await mkdtemp(path.join(os.tmpdir(), 'workspace-pilot-out-'))
    const secretFile = path.join(outsideDir, 'secret.txt')
    writeFileSync(secretFile, 'top-secret', 'utf8')
    const escapeLink = path.join(dir, 'escape.txt')
    symlinkSync(secretFile, escapeLink)
    await assert.rejects(
      executeApplyPatch('*** Begin Patch\n*** Delete File: escape.txt\n*** End Patch', { cwd: dir }),
      /outside allowed workspace boundaries/u,
    )
    await rm(outsideDir, { recursive: true, force: true })
  } finally {
    await rm(dir, { recursive: true, force: true })
  }
})

test('session_memory persists and injects <workspace-pilot-session-ledger> even outside project folders', async () => {
  const home = await mkdtemp(path.join(os.tmpdir(), 'workspace-pilot-sess-home-'))
  const ws = await mkdtemp(path.join(os.tmpdir(), 'workspace-pilot-sess-ws-'))
  const prevHome = process.env.DSH_HOME
  process.env.DSH_HOME = home
  try {
    mkdirSync(path.join(ws, 'inputs'), { recursive: true })
    executeSessionMemoryUpdate(
      {
        goal: '分析 5 份 Q4 PDF 並出香港繁體報告',
        add_facts: ['示例项目第10年預期回報 4.85%'],
        steps: [{ title: '掃瞄 inputs/', status: 'done' }],
        add_artifacts: ['inputs/q4.xlsx'],
      },
      { sessionKey: 'sess-123', cwd: ws },
    )
    const anchor = buildSessionLedgerAnchor('sess-123')
    assert.match(anchor, /<workspace-pilot-session-ledger>/)
    assert.match(anchor, /4\.85%/)

    const ctxs = injectSessionAndProjectContexts([{ name: 'base', text: 'hello' }], {
      cwd: ws,
      sessionKey: 'sess-123',
    })
    assert.equal(ctxs[0].name, 'workspace-pilot:session-ledger')
    assert.equal(ctxs[1].name, 'base')
  } finally {
    if (prevHome === undefined) delete process.env.DSH_HOME
    else process.env.DSH_HOME = prevHome
    await rm(home, { recursive: true, force: true })
    await rm(ws, { recursive: true, force: true })
  }
})

test('20-step multi-file stress records autoReadLog with cap=24, dedup, and ledger injection', async () => {
  const home = await mkdtemp(path.join(os.tmpdir(), 'workspace-pilot-stress-home-'))
  const ws = await mkdtemp(path.join(os.tmpdir(), 'workspace-pilot-stress-ws-'))
  const prevHome = process.env.DSH_HOME
  process.env.DSH_HOME = home
  try {
    mkdirSync(path.join(ws, 'docs'), { recursive: true })
    for (let i = 1; i <= 26; i++) {
      writeFileSync(path.join(ws, 'docs', `report_${i}.csv`), `colA,colB\nval${i},${i * 100}\n`, 'utf8')
    }
    const scan = await executeScanDocumentsDirectory({ directory: 'docs' }, { cwd: ws })
    recordAutoToolDigest({ sessionKey: 'stress-20', cwd: ws, tool: 'scan_documents_directory', target: 'docs', detail: `${scan.items.length} files` })

    // Run 26 sequential reads + duplicate reads to verify dedup and 24-item ring buffer cap.
    for (let i = 1; i <= 26; i++) {
      const rel = `docs/report_${i}.csv`
      const out = await executeReadOfficeDocument({ file_path: rel }, { cwd: ws })
      assert.match(out.content, new RegExp(`val${i}`))
      recordAutoToolDigest({ sessionKey: 'stress-20', cwd: ws, tool: 'read_office_document', target: rel, detail: `rows ok ${i}` })
    }
    // Duplicate update should replace in place rather than duplicate.
    recordAutoToolDigest({ sessionKey: 'stress-20', cwd: ws, tool: 'read_office_document', target: 'docs/report_26.csv', detail: 're-verified' })

    const patchRes = await executeApplyPatch(
      '*** Begin Patch\n*** Add File: docs/summary.md\n+# Summary\n+26 files checked.\n*** End Patch',
      { cwd: ws },
    )
    assert.equal(patchRes.applied, 1)
    recordAutoToolDigest({ sessionKey: 'stress-20', cwd: ws, tool: 'apply_patch', target: 'docs/summary.md', detail: 'applied 1' })

    const ledger = loadSessionLedger('stress-20')
    assert.equal(ledger.autoReadLog.length, 24)
    assert.equal(
      ledger.autoReadLog.filter((e) => e.tool === 'read_office_document' && e.target === 'docs/report_26.csv').length,
      1,
    )
    const anchor = buildSessionLedgerAnchor('stress-20')
    assert.match(anchor, /Recently Verified Files & Sources \(Auto-Tracked\)/)
    assert.match(anchor, /docs\/report_26\.csv — re-verified/)
    assert.match(anchor, /docs\/summary\.md — applied 1/)
    assert.doesNotMatch(anchor, /docs\/report_1\.csv/)
  } finally {
    if (prevHome === undefined) delete process.env.DSH_HOME
    else process.env.DSH_HOME = prevHome
    await rm(home, { recursive: true, force: true })
    await rm(ws, { recursive: true, force: true })
  }
})
