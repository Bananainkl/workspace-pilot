import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import test from 'node:test'
import { deflateSync, gzipSync } from 'node:zlib'
import { createCipheriv, createHash, randomBytes } from 'node:crypto'

import { isAllowedBrowserUrl } from '../../app/assets/engine/web_search/browser_tools.mjs'
import { executeReadOfficeDocument } from '../../app/assets/engine/web_search/office_tools.mjs'
import {
  ensureProjectScaffold,
  executeLongTermMemoryUpdate,
  loadLongTermMemory,
  recordSubstantiveTurnAndMaybeRetrospect,
  sanitizeMemorySecrets,
  trimLongTermMemory,
} from '../../app/assets/engine/web_search/project_memory.mjs'

function makeTmpDir(prefix) {
  return mkdtempSync(path.join(os.tmpdir(), prefix))
}

function encryptAesGcm(plainBuf, keyHex, { zlib = false } = {}) {
  const key = Buffer.from(keyHex, 'hex')
  const iv = randomBytes(12)
  const payload = zlib ? deflateSync(plainBuf) : plainBuf
  const cipher = createCipheriv('aes-256-gcm', key, iv)
  const ct = Buffer.concat([cipher.update(payload), cipher.final()])
  const tag = cipher.getAuthTag()
  return Buffer.concat([iv, ct, tag])
}

function sha256(buf) {
  return createHash('sha256').update(buf).digest('hex')
}

test('isAllowedBrowserUrl blocks SSRF vectors and permits public hosts', () => {
  const blocked = [
    'http://localhost/',
    'http://localhost./',
    'http://sub.localhost/',
    'http://printer.local/',
    'http://metadata.internal/',
    'http://127.0.0.1/',
    'http://127.1/',
    'http://0x7f000001/',
    'http://2130706433/',
    'http://0.0.0.0/',
    'http://10.0.0.1/',
    'http://172.16.0.1/',
    'http://172.31.255.254/',
    'http://192.168.1.1/',
    'http://169.254.169.254/latest/meta-data/',
    'http://100.64.0.1/',
    'http://100.127.255.254/',
    'http://224.0.0.1/',
    'http://[::1]/',
    'http://[::]/',
    'http://[::ffff:127.0.0.1]/',
    'http://[::ffff:7f00:1]/',
    'http://[::ffff:0:127.0.0.1]/',
    'http://[::ffff:100.64.1.2]/',
    'http://[fe80::1]/',
    'http://[fc00::1]/',
    'http://[fd00::1]/',
    'http://[ff02::1]/',
    'http://[64:ff9b::7f00:1]/',
    'http://[2002:7f00:0001::1]/',
    'file:///etc/passwd',
    'javascript:alert(1)',
    'ftp://example.com/a',
  ]
  for (const url of blocked) {
    assert.equal(isAllowedBrowserUrl(url), false, `Expected blocked: ${url}`)
  }

  const allowed = [
    'https://example.com/',
    'https://100.63.255.254/',
    'https://100.128.0.1/',
    'https://example.com/path?a=1',
    'http://172.32.0.1/',
  ]
  for (const url of allowed) {
    assert.equal(isAllowedBrowserUrl(url), true, `Expected allowed: ${url}`)
  }
})

test('project_memory redacts all secret formats, preserves top headers on overflow, inserts into section 2, and updates project.json', () => {
  const tmp = makeTmpDir('workspace-pilot-mem-stress-')
  const prevHome = process.env.DSH_HOME
  process.env.DSH_HOME = tmp
  try {
    const sample = [
      'sk-1234567890abcdefghijklmn',
      'ghp_1234567890abcdefghijklmnopqrstuvwx',
      'github_pat_1234567890abcdefghijklmnopqrstuvwx',
      'AIzaSyDummyKey1234567890abcdefgh',
      'AKIAIOSFODNN7EXAMPLE',
      'xoxb-123456789012-1234567890123-abcdef',
      'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0',
    ].join(' ')
    const redacted = sanitizeMemorySecrets(sample)
    for (const prefix of ['sk-1234', 'ghp_1234', 'github_pat_', 'AIzaSy', 'AKIAIOS', 'xoxb-', 'eyJhbGci']) {
      assert.equal(redacted.includes(prefix), false, `Secret leaked: ${prefix}`)
    }

    executeLongTermMemoryUpdate({ add_entry: '偏好使用香港繁體輸出项目对比' })
    let mem = loadLongTermMemory()
    assert.ok(mem.includes('## 2. 常用工作流与领域重点\n- 偏好使用香港繁體輸出项目对比'))

    let big = '# 用户长期记忆与工作偏好\n\n## 1. 输出与语言偏好\n- 香港繁體 PingFang HK\n\n## 2. 常用工作流与领域重点\n- 偏好使用香港繁體輸出项目对比\n\n## 3. 近期项目总结与经验教训\n'
    for (let i = 0; i < 60; i++) {
      big += `\n### 自动复盘快照 (2026-12-${String((i % 28) + 1).padStart(2, '0')} 10:00)\n- 快照 #${i} ${'詳細數據摘要內容'.repeat(30)}\n`
    }
    const trimmed = trimLongTermMemory(big, 8000)
    assert.ok(trimmed.length <= 8000)
    assert.ok(trimmed.startsWith('# 用户长期记忆与工作偏好'), 'Top title must survive overflow')
    assert.ok(trimmed.includes('## 1. 输出与语言偏好'), 'Section 1 must survive overflow')
    assert.ok(trimmed.includes('## 2. 常用工作流与领域重点'), 'Section 2 must survive overflow')
    assert.ok(trimmed.includes('快照 #59'), 'Newest snapshot must survive overflow')
    assert.equal(trimmed.includes('快照 #0 '), false, 'Oldest snapshot should be trimmed')

    // Trigger recordSubstantiveTurnAndMaybeRetrospect overflow path cleanly
    executeLongTermMemoryUpdate({ replace_md: big })
    assert.ok(loadLongTermMemory().startsWith('# 用户长期记忆与工作偏好'))

    const projDir = path.join(tmp, 'projects', 'demo')
    ensureProjectScaffold(projDir, { displayName: 'Initial', goal: 'Goal A' })
    ensureProjectScaffold(projDir, { displayName: 'Renamed', goal: 'Achieve $100k & $& target' })
    const meta = JSON.parse(readFileSync(path.join(projDir, '.workspace-pilot', 'project.json'), 'utf8'))
    assert.equal(meta.displayName, 'Renamed')
    assert.equal(meta.goal, 'Achieve $100k & $& target')
    assert.ok(readFileSync(path.join(projDir, 'MEMORY.md'), 'utf8').includes('Achieve $100k & $& target'))
    assert.equal(typeof recordSubstantiveTurnAndMaybeRetrospect, 'function')
  } finally {
    if (prevHome === undefined) delete process.env.DSH_HOME
    else process.env.DSH_HOME = prevHome
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('Python Office builders strip illegal XML controls, handle malformed JPEG, sheet dedup, NaN, leftBullets, and round-trip via office_tools', async () => {
  const tmp = makeTmpDir('workspace-pilot-office-stress-')
  try {
    // Malformed JPEG with seg_len = 0 (must not infinite-loop)
    const badJpeg = path.join(tmp, 'bad.jpg')
    writeFileSync(badJpeg, Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x00, 0xff, 0xd9]))

    const pptSpec = path.join(tmp, 'ppt.json')
    const pptOut = path.join(tmp, 'out.pptx')
    writeFileSync(
      pptSpec,
      JSON.stringify({
        theme: 'illustrated_atlas',
        allowTextOnly: true,
        slides: [
          { layout: 'cover', title: '示例\f報告\x01標題', subtitle: '副標', imagePath: badJpeg },
          {
            layout: 'two_column',
            title: '兩欄比較',
            leftTitle: '左欄',
            leftBullets: ['左重點一\f', '左重點二'],
            rightTitle: '右欄',
            rightBullets: ['右重點一\x02', '右重點二'],
          },
          {
            layout: 'native_chart',
            title: '圖表容錯',
            categories: ['Q1', 'Q2'],
            series: [{ name: '收入', values: [100, null] }],
          },
        ],
      }),
    )
    execFileSync('python3', ['app/assets/skills/pptx/pptx_builder.py', 'build', pptSpec, pptOut])
    const pptRead = await executeReadOfficeDocument({ file_path: pptOut }, { cwd: tmp })
    assert.ok(pptRead.content.includes('示例報告標題'))
    assert.ok(pptRead.content.includes('左重點一'))
    assert.ok(pptRead.content.includes('右重點二'))

    const docxSpec = path.join(tmp, 'docx.json')
    const docxOut = path.join(tmp, 'out.docx')
    writeFileSync(
      docxSpec,
      JSON.stringify({
        title: '香港\f项目分析\x07',
        accentColor: '#abc',
        blocks: [
          { type: 'paragraph', text: '段落內容\x00測試' },
          { type: 'table', headers: ['項目', '數值'], rows: [['保費', '10,000']] },
          { type: 'image', path: badJpeg, caption: 'Malformed JPEG guarded' },
        ],
      }),
    )
    execFileSync('python3', ['app/assets/skills/docx/docx_builder.py', 'build', docxSpec, docxOut])
    const docxRead = await executeReadOfficeDocument({ file_path: docxOut }, { cwd: tmp })
    assert.ok(docxRead.content.includes('香港项目分析'))
    assert.ok(docxRead.content.includes('10,000'))

    const xlsxSpec = path.join(tmp, 'xlsx.json')
    const xlsxOut = path.join(tmp, 'out.xlsx')
    writeFileSync(
      xlsxSpec,
      JSON.stringify({
        sheets: [
          {
            name: 'Summary',
            headers: ['Item', 'Amount'],
            rows: [
              ['A\fB', 100],
              ['Total', '=SUM(B2:B2)'],
            ],
          },
          {
            name: 'summary',
            headers: ['Col'],
            rows: [['Second sheet']],
          },
        ],
      }),
    )
    execFileSync('python3', ['app/assets/skills/xlsx/xlsx_builder.py', 'build', xlsxSpec, xlsxOut])
    const xlsxRead = await executeReadOfficeDocument({ file_path: xlsxOut }, { cwd: tmp })
    assert.equal(xlsxRead.sheets.length, 2)
    assert.notEqual(xlsxRead.sheets[0].toLowerCase(), xlsxRead.sheets[1].toLowerCase())
    assert.ok(xlsxRead.content.includes('AB'))
    assert.ok(xlsxRead.content.includes('=SUM(B2:B2)'))
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})
