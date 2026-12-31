import assert from 'node:assert/strict'
import { existsSync, mkdirSync, rmSync, symlinkSync } from 'node:fs'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import test from 'node:test'

import {
  WORKSPACE_PILOT_IDENTITY_PREFIX,
  PROVIDER_ID,
  cleanSourceUrl,
  createOpenAiWebSearchProvider,
  mapOpenAiWebSearchResponse,
  resolveRelayConfig,
  sanitizeWorkspacePilotPromptText,
  sanitizeWorkspacePilotSystemPromptAssembly,
} from '../../app/assets/engine/web_search/index.mjs'
import {
  IMAGE_FALLBACK_MODELS,
  createGenerateImageToolDefinition,
  parsePngDimensions,
  resolveImageSizeAndAspect,
  sanitizeImageFilename,
} from '../../app/assets/engine/web_search/image_gen.mjs'
import { createReadPdfDocumentToolDefinition, executeReadPdfDocument } from '../../app/assets/engine/web_search/document_tools.mjs'
import {
  buildProjectAnchorContext,
  createProjectMemoryReadToolDefinition,
  createProjectMemoryUpdateToolDefinition,
  ensureProjectScaffold,
  executeLongTermMemoryUpdate,
  executeProjectMemoryUpdate,
  injectProjectAnchorIntoContexts,
  injectSessionAndProjectContexts,
  sanitizeMemorySecrets,
} from '../../app/assets/engine/web_search/project_memory.mjs'
import { createCipheriv, randomBytes } from 'node:crypto'
import { deflateSync } from 'node:zlib'

test('cleanSourceUrl strips utm_source=openai and rejects non-http schemes', () => {
  assert.equal(
    cleanSourceUrl('https://www.mi.com/global/product/xiaomi-pad-8-pro/?utm_source=openai&ref=1'),
    'https://www.mi.com/global/product/xiaomi-pad-8-pro/?ref=1',
  )
  assert.equal(cleanSourceUrl('javascript:alert(1)'), null)
  assert.equal(cleanSourceUrl('not-a-url'), null)
})

test('mapOpenAiWebSearchResponse extracts output text, url_citation annotations, markdown links, and search sources without duplicates', () => {
  const payload = {
    output: [
      {
        type: 'web_search_call',
        status: 'completed',
        action: {
          type: 'search',
          sources: [
            { type: 'api', name: 'oai-weather' },
            { type: 'url', url: 'https://www.mi.com/global/product/xiaomi-pad-8-pro/?utm_source=openai' },
            { type: 'url', url: 'https://www.hko.gov.hk/' },
          ],
        },
      },
      {
        type: 'message',
        status: 'completed',
        content: [
          {
            type: 'output_text',
            text: '香港今日有骤雨，15–22°C。来源：[香港天文台](https://www.hko.gov.hk/)',
            annotations: [
              {
                type: 'url_citation',
                title: 'Xiaomi Pad 8 Pro Official Specs',
                url: 'https://www.mi.com/global/product/xiaomi-pad-8-pro/?utm_source=openai',
              },
            ],
          },
        ],
      },
    ],
  }

  const mapped = mapOpenAiWebSearchResponse(payload)
  assert.equal(mapped.truncated, false)
  assert.match(mapped.content, /香港今日有骤雨/)
  assert.equal(mapped.sources.length, 2)
  assert.deepEqual(mapped.sources[0], {
    url: 'https://www.mi.com/global/product/xiaomi-pad-8-pro/',
    title: 'Xiaomi Pad 8 Pro Official Specs',
  })
  assert.deepEqual(mapped.sources[1], {
    url: 'https://www.hko.gov.hk/',
    title: '香港天文台',
  })
})

test('resolveRelayConfig reads llm-pi-ai custom-openai-relay route dynamically', () => {
  const ctx = {
    get(service) {
      if (service === 'settings') {
        return {
          describe: () => [
            {
              ns: 'llm-pi-ai',
              value: {
                providers: {
                  'custom-openai-relay': {
                    api: 'openai-responses',
                    baseUrl: 'https://example-relay.test/v1',
                    apiKeyEnv: 'CUSTOM_KEY_REF',
                    models: [{ id: 'gpt-6.2-sol' }],
                  },
                },
              },
            },
          ],
        }
      }
      return undefined
    },
  }
  const cfg = resolveRelayConfig(ctx)
  assert.deepEqual(cfg, {
    baseUrl: 'https://example-relay.test/v1',
    apiKeyEnv: 'CUSTOM_KEY_REF',
    model: 'gpt-6.2-sol',
  })
})

test('createOpenAiWebSearchProvider reports ready from credentials store and executes Responses web_search', async () => {
  let capturedUrl = ''
  let capturedBody = null
  let capturedAuth = ''

  const ctx = {
    get(service) {
      if (service === 'credentials') {
        return {
          describe: async (ref) => ({ configured: ref === 'CUSTOM_OPENAI_RELAY_API_KEY' }),
          resolve: async (ref) => (ref === 'CUSTOM_OPENAI_RELAY_API_KEY' ? { value: 'test-token-123' } : undefined),
        }
      }
      if (service === 'settings') {
        return {
          describe: () => [
            {
              ns: 'llm-pi-ai',
              value: {
                providers: {
                  'custom-openai-relay': {
                    api: 'openai-responses',
                    baseUrl: 'https://relay.example/v1',
                    apiKeyEnv: 'CUSTOM_OPENAI_RELAY_API_KEY',
                    models: [{ id: 'gpt-6.2-sol' }],
                  },
                },
              },
            },
          ],
        }
      }
      return undefined
    },
  }

  const provider = createOpenAiWebSearchProvider({
    ctx,
    fetchImpl: async (url, init) => {
      capturedUrl = url
      capturedAuth = init.headers.authorization
      capturedBody = JSON.parse(init.body)
      return {
        ok: true,
        status: 200,
        json: async () => ({
          output: [
            {
              type: 'message',
              content: [
                {
                  type: 'output_text',
                  text: 'Hong Kong is 19°C with rain. [HKO](https://www.hko.gov.hk/)',
                  annotations: [],
                },
              ],
            },
          ],
        }),
      }
    },
  })

  assert.equal(provider.id, PROVIDER_ID)
  assert.equal(provider.available(), true)
  assert.equal(await provider.ready('custom-openai-relay'), true)

  const res = await provider.search({ query: 'Hong Kong weather', maxResults: 5 })
  assert.equal(capturedUrl, 'https://relay.example/v1/responses')
  assert.equal(capturedAuth, 'Bearer test-token-123')
  assert.equal(capturedBody.model, 'gpt-6.2-sol')
  assert.deepEqual(capturedBody.reasoning, { effort: 'low' })
  assert.deepEqual(capturedBody.tools, [{ type: 'web_search' }])
  assert.match(res.content, /19°C/)
  assert.equal(res.sources[0].url, 'https://www.hko.gov.hk/')
})

test('resolveImageSizeAndAspect and sanitizeImageFilename normalize ratios and prevent traversal', () => {
  assert.deepEqual(resolveImageSizeAndAspect({ aspect: '16:9' }), { size: '1536x1024', aspect: '3:2' })
  assert.deepEqual(resolveImageSizeAndAspect({ aspect: '9:16' }), { size: '1024x1536', aspect: '2:3' })
  assert.deepEqual(resolveImageSizeAndAspect({ size: '1024x1024', aspect: '16:9' }), { size: '1024x1024', aspect: '1:1' })
  assert.equal(sanitizeImageFilename('../../evil/poster.jpg'), 'poster.png')
  assert.equal(sanitizeImageFilename('assets/cover.jpg'), 'assets/cover.png')
  assert.equal(sanitizeImageFilename('xiaomi pad 8 pro'), 'xiaomi-pad-8-pro.png')
})

test('createGenerateImageToolDefinition generates PNG, writes to workspace, and emits v1 dsh-go/media MediaCard meta', async () => {
  const tmpDir = await mkdtemp(path.join(os.tmpdir(), 'workspace-pilot-img-test-'))
  try {
    // Minimal 24-byte PNG header with 1536x1024 IHDR dimensions
    const pngBuf = Buffer.alloc(24)
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(pngBuf, 0)
    pngBuf.writeUInt32BE(13, 8)
    pngBuf.write('IHDR', 12, 'ascii')
    pngBuf.writeUInt32BE(1536, 16)
    pngBuf.writeUInt32BE(1024, 20)
    assert.deepEqual(parsePngDimensions(pngBuf), { width: 1536, height: 1024 })

    let capturedBody = null
    const ctx = {
      get(service) {
        if (service === 'workingDirectory') return { ensure: async () => tmpDir }
        return undefined
      },
    }
    const def = createGenerateImageToolDefinition({
      ctx,
      resolveRelayConfig: () => ({
        baseUrl: 'https://relay.example/v1',
        apiKeyEnv: 'CUSTOM_OPENAI_RELAY_API_KEY',
        model: 'gpt-6.2-sol',
      }),
      resolveApiKey: async () => 'test-key-xyz',
      fetchImpl: async (url, init) => {
        assert.equal(url, 'https://relay.example/v1/images/generations')
        capturedBody = JSON.parse(init.body)
        return {
          ok: true,
          status: 200,
          text: async () => JSON.stringify({ data: [{ b64_json: pngBuf.toString('base64'), revised_prompt: 'Refined studio shot' }] }),
        }
      },
    })

    const value = await def.execute(
      { prompt: 'Sleek futuristic product launch poster for Workspace Pilot', aspect: '3:2', filename: 'launch-poster.png' },
      { agent: { session: { id: 's1' } }, signal: new AbortController().signal },
    )
    assert.equal(capturedBody.model, 'gpt-image-2.6-sunburst')
    assert.equal(capturedBody.size, '1536x1024')
    assert.equal(capturedBody.quality, 'medium')

    const saved = await readFile(path.join(tmpDir, 'launch-poster.png'))
    assert.deepEqual(saved, pngBuf)

    const cardMeta = def.output.presentationMeta({}, value)
    assert.equal(cardMeta['dsh-go/media'].v, 1)
    assert.equal(cardMeta['dsh-go/media'].kind, 'image')
    assert.equal(cardMeta['dsh-go/media'].status, 'done')
    assert.equal(cardMeta['dsh-go/media'].items[0].width, 1536)
    assert.equal(cardMeta['dsh-go/media'].items[0].height, 1024)
    assert.equal(cardMeta['dsh-go/media'].items[0].path, path.join(tmpDir, 'launch-poster.png'))
    assert.equal(cardMeta['dsh-go/media'].request.label, 'GPT Image 2.6')
  } finally {
    await rm(tmpDir, { recursive: true, force: true })
  }
})

test('sanitizeWorkspacePilotSystemPromptAssembly removes harness:identity, upgrades standard persona, and scrubs DSH prose without breaking paths', () => {
  const input = {
    sections: [
      { name: 'harness:identity', text: 'You are an AI agent powered by DeepSeek Harness.' },
      { name: 'deployment:persona-prefix', text: 'You are a coding agent powered by the {{model}} model.' },
      { name: 'harness:source', text: 'DeepSeek Harness checkout' },
      {
        name: 'custom:notes',
        text: 'Use /root/.dsh and $DSH_HOME with ```dsh-ui and dsh plugin --profile web add, save to /sdcard/Download/DSH-Go/out.pdf, powered by DeepSeek Harness.',
      },
    ],
    contexts: [
      { name: 'harness:web-surface', text: 'You are interacting with the user through the DeepSeek Harness Web GUI.' },
      {
        name: 'sandbox:policy',
        text: 'Current DSH file policy: danger-full-access. The DSH file sandbox does not restrict file modifications.',
      },
    ],
    variables: { model: 'gpt-6.2-sol' },
  }

  const out = sanitizeWorkspacePilotSystemPromptAssembly(input)
  assert.equal(out.sections.some((s) => s.name === 'harness:identity' || s.name === 'harness:source'), false)
  const persona = out.sections.find((s) => s.name === 'deployment:persona-prefix')
  assert.equal(persona.text, WORKSPACE_PILOT_IDENTITY_PREFIX)
  assert.equal(persona.interpolate, true)

  const notes = out.sections.find((s) => s.name === 'custom:notes').text
  assert.match(notes, /\/root\/\.dsh/)
  assert.match(notes, /\$DSH_HOME/)
  assert.match(notes, /```dsh-ui/)
  assert.match(notes, /dsh plugin --profile web add/)
  assert.match(notes, /\/sdcard\/Download\/Workspace Pilot\/out\.pdf/)
  assert.doesNotMatch(notes, /DeepSeek Harness/)

  assert.equal(out.contexts.length, 1)
  assert.equal(
    out.contexts[0].text,
    'Current Workspace Pilot file policy: danger-full-access. The Workspace Pilot file sandbox does not restrict file modifications.',
  )
})

test('sanitizeWorkspacePilotSystemPromptAssembly preserves custom companion roleplay persona while scrubbing dsh-go brand references', () => {
  const out = sanitizeWorkspacePilotSystemPromptAssembly({
    sections: [
      { name: 'deployment:persona-prefix', text: '你是鲸鱼娘，住在这台手机小屋里的女孩。' },
      { name: 'companion:surface', text: '你通过 dsh-go 手机应用的伙伴小屋与用户交互。用户说“这个应用”时，指 dsh-go。' },
    ],
    contexts: [],
    variables: {},
  })
  assert.equal(out.sections[0].text, '你是鲸鱼娘，住在这台手机小屋里的女孩。')
  assert.equal(out.sections[1].text, '你通过 Workspace Pilot 手机应用的伙伴小屋与用户交互。用户说“这个应用”时，指 Workspace Pilot。')
  assert.equal(sanitizeWorkspacePilotPromptText('Add the official powered by dsh badge'), 'Add the official powered by Workspace Pilot badge')
})

test('resolveRelayConfig defaults to gpt-6.3-astra when provider model list is empty', () => {
  const ctx = {
    get(service) {
      if (service === 'settings') {
        return {
          describe: () => [
            {
              ns: 'llm-pi-ai',
              value: {
                providers: {
                  'custom-openai-relay': {
                    api: 'openai-responses',
                    baseUrl: 'https://relay.example/v1',
                    apiKeyEnv: 'OPENAI_API_KEY',
                    models: [],
                  },
                },
              },
            },
          ],
        }
      }
      return undefined
    },
  }
  const cfg = resolveRelayConfig(ctx)
  assert.equal(cfg.model, 'gpt-6.3-astra')
})

test('read_pdf_document rejects empty paths and exposes a generic document tool', async () => {
  assert.equal(createReadPdfDocumentToolDefinition().name, 'read_pdf_document')
  await assert.rejects(executeReadPdfDocument({ file_path: '' }), /requires file_path/)
})

test('project_memory.mjs persists facts/ledger and injects workspace-pilot:project-anchor every turn', async () => {
  const tmpDir = await mkdtemp(path.join(os.tmpdir(), 'workspace-pilot-proj-mem-'))
  try {
    const projectDir = path.join(tmpDir, 'Projects', 'Q4-Compare')
    const updated = executeProjectMemoryUpdate(
      {
        goal: 'Compare GS vs LV2 in HK Traditional Chinese',
        add_facts: ['GS cooling-off period = 21 calendar days'],
        steps: [
          { title: 'Read GS brochure', status: 'done' },
          { title: 'Compare surrender values', status: 'in_progress' },
        ],
        key_files: ['inputs/GS.pdf', 'outputs/report.docx'],
      },
      { cwd: projectDir },
    )
    assert.match(updated.memory, /21 calendar days/)
    assert.match(updated.ledger, /\[x\] Read GS brochure/)
    assert.match(updated.ledger, /\[\/\] Compare surrender values/)

    const anchor = buildProjectAnchorContext(projectDir)
    assert.ok(anchor)
    assert.match(anchor, /<workspace-pilot-project-anchor/)
    assert.match(anchor, /21 calendar days/)

    const contexts = injectProjectAnchorIntoContexts([{ name: 'other', text: 'hello' }], projectDir)
    assert.equal(contexts.length, 2)
    assert.equal(contexts[0].name, 'workspace-pilot:project-anchor')
    assert.equal(contexts[1].name, 'other')
  } finally {
    await rm(tmpDir, { recursive: true, force: true })
  }
})

test('project memory tools refuse to write when the session working directory is unavailable', async () => {
  const readTool = createProjectMemoryReadToolDefinition({ ctx: { get: () => undefined } })
  const updateTool = createProjectMemoryUpdateToolDefinition({ ctx: { get: () => undefined } })
  const exec = { agent: {} }

  await assert.rejects(() => readTool.execute({}, exec), /active session working directory is unavailable/i)
  await assert.rejects(() => updateTool.execute({ goal: 'Must not land in engine cwd' }, exec), /active session working directory is unavailable/i)
})

test('project memory updates reject a .workspace-pilot symlink that escapes the project folder', async () => {
  const tmpDir = await mkdtemp(path.join(os.tmpdir(), 'workspace-pilot-proj-memory-link-'))
  try {
    const projectDir = path.join(tmpDir, 'Projects', 'Safe-Project')
    const outsideDir = path.join(tmpDir, 'outside')
    mkdirSync(path.join(projectDir, '.workspace-pilot'), { recursive: true })
    mkdirSync(outsideDir, { recursive: true })
    rmSync(path.join(projectDir, '.workspace-pilot'), { recursive: true })
    symlinkSync(outsideDir, path.join(projectDir, '.workspace-pilot'), 'dir')

    assert.throws(
      () => executeProjectMemoryUpdate({ goal: 'Must remain inside' }, { cwd: projectDir }),
      /must be a regular directory inside the project folder/i,
    )
    assert.equal(existsSync(path.join(outsideDir, 'PROJECT_MEMORY.md')), false)
  } finally {
    await rm(tmpDir, { recursive: true, force: true })
  }
})

test('IMAGE_FALLBACK_MODELS restricts strictly to gpt-image-2.6 series', () => {
  assert.deepEqual([...IMAGE_FALLBACK_MODELS], ['gpt-image-2.6-sunburst', 'gpt-image-2.6-flare'])
})

test('ensureProjectScaffold, key_files preservation, secret redaction, and long-term memory injection', async () => {
  const tmpDir = await mkdtemp(path.join(os.tmpdir(), 'workspace-pilot-scaffold-ltm-'))
  const oldHome = process.env.DSH_HOME
  try {
    process.env.DSH_HOME = path.join(tmpDir, 'dsh-home')
    const projectDir = path.join(tmpDir, 'Projects', 'Demo')
    ensureProjectScaffold(projectDir, { displayName: 'Example Project', goal: '生成圖文簡報' })
    assert.equal(existsSync(path.join(projectDir, 'MEMORY.md')), true)
    assert.equal(existsSync(path.join(projectDir, '.workspace-pilot', 'HANDOFF.md')), true)
    assert.equal(existsSync(path.join(projectDir, '.workspace-pilot', 'project.json')), true)
    assert.equal(existsSync(path.join(projectDir, 'assets')), true)

    executeProjectMemoryUpdate({ key_files: ['outputs/deck.pptx (final)', 'assets/cover.png'] }, { cwd: projectDir })
    const afterSteps = executeProjectMemoryUpdate(
      { steps: [{ title: 'Generate cover', status: 'done' }] },
      { cwd: projectDir },
    )
    assert.match(afterSteps.ledger, /outputs\/deck\.pptx \(final\)/)
    assert.match(afterSteps.ledger, /assets\/cover\.png/)

    assert.equal(sanitizeMemorySecrets('token=sk-1234567890abcdefghijklmnop').includes('sk-1234567890'), false)
    executeLongTermMemoryUpdate({ add_entry: '預設使用香港繁體及 PingFang HK' })
    const injected = injectSessionAndProjectContexts([{ name: 'base', text: 'hi' }], { cwd: projectDir })
    assert.ok(injected.some((c) => c.name === 'workspace-pilot:long-term-memory' && c.text.includes('PingFang HK')))
    assert.ok(injected.some((c) => c.name === 'workspace-pilot:project-anchor' && c.text.includes('HANDOFF.md')))
  } finally {
    if (oldHome === undefined) delete process.env.DSH_HOME
    else process.env.DSH_HOME = oldHome
    await rm(tmpDir, { recursive: true, force: true })
  }
})
