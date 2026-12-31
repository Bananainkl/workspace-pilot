import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import test from 'node:test'

import { createBrowserToolDefinitions } from '../../app/assets/engine/web_search/browser_tools.mjs'
import {
  autoSyncProjectHandoff,
  ensureProjectScaffold,
  executeProjectMemoryUpdate,
} from '../../app/assets/engine/web_search/project_memory.mjs'

test('project_memory preserves >25K files and literal $&/$1 tokens on RMW updates', () => {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'wp-mem-v361-'))
  try {
    const { rootMemPath } = ensureProjectScaffold(dir)
    const longTail = '\n## 5. 長尾歷史\n' + '重要歷史紀錄內容。'.repeat(2800) + '\nTAIL_MARKER_END\n'
    writeFileSync(
      rootMemPath,
      '# 项目记忆：Test\n\n## 1. 核心目标\n初始目标\n\n## 2. 当前状态（自动交接）\n- 初始\n' + longTail,
      'utf8',
    )
    executeProjectMemoryUpdate({ goal: '预算 $100,000 ($& / $1 保留)' }, { cwd: dir })
    autoSyncProjectHandoff({ cwd: dir, summary: '完成 $& 校验', touchedFiles: ['assets/a.png'] })
    const saved = readFileSync(rootMemPath, 'utf8')
    assert.ok(saved.includes('TAIL_MARKER_END'), 'RMW must never truncate tail past 20K chars')
    assert.ok(saved.includes('预算 $100,000 ($& / $1 保留)'), 'Dollar tokens must stay literal')
    assert.ok(saved.includes('完成 $& 校验'), 'Handoff summary must not expand $&')
    assert.ok(!saved.includes('(已截断'), 'Truncation banner must never be persisted to disk')
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('autoSyncProjectHandoff merges parallel touchedFiles and preserves verifiedFacts', () => {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'wp-handoff-v361-'))
  try {
    ensureProjectScaffold(dir)
    autoSyncProjectHandoff({
      cwd: dir,
      summary: 'initial facts',
      touchedFiles: ['assets/cover.png'],
      verifiedFacts: ['IRR 6.8% guaranteed? NO, non-guaranteed'],
      nextSteps: ['Build PPTX'],
    })
    autoSyncProjectHandoff({ cwd: dir, summary: 'img1 done', touchedFiles: ['assets/s1.png'] })
    autoSyncProjectHandoff({ cwd: dir, summary: 'img2 done', touchedFiles: ['assets/s2.png'] })
    autoSyncProjectHandoff({ cwd: dir, summary: 'img3 done', touchedFiles: ['assets/s3.png'] })
    const handoff = readFileSync(path.join(dir, '.workspace-pilot/HANDOFF.md'), 'utf8')
    for (const f of ['assets/cover.png', 'assets/s1.png', 'assets/s2.png', 'assets/s3.png']) {
      assert.ok(handoff.includes(f), `Missing merged touched file: ${f}`)
    }
    assert.ok(handoff.includes('IRR 6.8%'), 'Must preserve prior verifiedFacts')
    assert.ok(handoff.includes('Build PPTX'), 'Must preserve prior nextSteps')
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('browser_tools propagate AbortSignal to fetchImpl', async () => {
  let seenSignal = null
  const defs = createBrowserToolDefinitions({
    configResolver: () => ({ port: 12345, token: 'tok' }),
    fetchImpl: async (_url, init) => {
      seenSignal = init.signal
      return new Response(JSON.stringify({ title: 'ok', url: 'https://example.com', text: 'hi' }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      })
    },
  })
  const openTool = defs.find((d) => d.name === 'browser_open')
  const ac = new AbortController()
  await openTool.execute({ url: 'https://example.com' }, { signal: ac.signal })
  assert.ok(seenSignal instanceof AbortSignal)
  ac.abort()
  assert.equal(seenSignal.aborted, true)
})
