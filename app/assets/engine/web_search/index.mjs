// SPDX-License-Identifier: MIT
//
// Workspace Pilot web search plugin: registers an OpenAI Responses API (`web_search` tool)
// provider on `ctx.web` (`openai-responses-web-search`) so Workspace Pilot's pre-bundled
// ChatGPT route has zero-config live internet search out of the box without any
// DeepSeek API key.
//
// Written to /opt/dsh-app/web-search/ at every engine start by WebSearchGuest.kt
// and loaded via `--patch /opt/dsh-app/web-search/web-search.patch.yml`.

import { createRequire } from 'node:module'
import { pathToFileURL } from 'node:url'

import { IMAGE_GEN_SYSTEM_PROMPT, createGenerateImageToolDefinition } from './image_gen.mjs'
import {
  BROWSER_TOOLS_SYSTEM_PROMPT,
  createBrowserToolDefinitions,
  resolveAgentBrowserConfig,
} from './browser_tools.mjs'
import { createReadPdfDocumentToolDefinition, DOCUMENT_TOOLS_SYSTEM_PROMPT } from './document_tools.mjs'
import {
  PROJECT_MEMORY_SYSTEM_PROMPT,
  autoSyncProjectHandoff,
  createLongTermMemoryUpdateToolDefinition,
  createProjectCreateOrSwitchToolDefinition,
  createProjectHandoffUpdateToolDefinition,
  createProjectMemoryReadToolDefinition,
  createProjectMemoryUpdateToolDefinition,
  createSessionMemoryReadToolDefinition,
  createSessionMemoryUpdateToolDefinition,
  injectSessionAndProjectContexts,
  pruneSessionLedgers,
  recordAutoToolDigest,
} from './project_memory.mjs'

const OFFICE_CRAFT_SYSTEM_PROMPT = [
  'Default High-Craft Office Deliverable Rules (Always On):',
  '- Whenever creating a `.pptx` presentation, NEVER build plain-text bullet walls or giant gray rounded boxes:',
  '  1. Call `generate_image` (`size: "1536x1024"`, `quality: "medium"`) **2 to 4 times BEFORE building the deck** to generate bespoke illustrations with ZERO in-image text into `assets/` (e.g. `assets/slide_cover.png`, `assets/slide_visual_1.png`).',
  '  2. Default to theme `"illustrated_atlas"` (`#173C3C` dark-teal split cover panel + full-bleed right cover illustration, `#FAF5E9` ivory content canvas, `#A63422` vermilion focus, editorial footer rule & Georgia page numbers), or `"executive_editorial"` for clean modern corporate decks.',
  '  3. Build via `python3 "${DSH_HOME:-$HOME/.dsh}/skills/pptx/scripts/pptx_builder.py" build spec.json outputs/deck.pptx` using rich layouts (`cover` with `imagePath`, `image_split`, `dual_image_compare`, `three_column_visual`, `timeline_process`, `kpi_grid`, `table`, `native_chart`, `closing`). The builder rejects multi-slide (`>=3`) decks with 0 images unless the user explicitly requested text-only.',
  '- For `.docx` deliverables: A4 portrait, Hong Kong Traditional Chinese (`香港繁體`) + `PingFang HK`, executive summary callout, H1/H2/H3 hierarchy, zebra tables, embedded visuals, running header & page X/Y footer.',
  '- For `.xlsx` deliverables: use real dynamic Excel formulas (`=SUM`, `=AVERAGE`, `=IF`, `=SUMIFS`, `=INDEX/MATCH`), blue input text / black formula text, `#,##0` & `0.0%` number formats, frozen headers, and auto column widths.',
].join('\n')
import {
  OFFICE_PATCH_SYSTEM_PROMPT,
  createApplyPatchToolDefinition,
  createReadOfficeDocumentToolDefinition,
  createScanDocumentsDirectoryToolDefinition,
} from './office_tools.mjs'

const GUEST_DSH_BIN = '/opt/dsh/node_modules/@deepseek-ai/dsh/lib/bin.js'

const MAX_SINGLE_TOOL_TEXT_CHARS = 18000

/**
 * Wraps high-volume read/patch tools so every successful call records a crisp
 * digest into the session ledger (surviving mid-turn long chains & compactions)
 * and clips runaway single-tool text outputs to safe context budgets.
 */
function withAutoDigest(toolDef, summarize) {
  const origExecute = toolDef.execute
  if (typeof origExecute !== 'function') return toolDef
  return {
    ...toolDef,
    async execute(args, exec) {
      const result = await origExecute.call(this, args, exec)
      try {
        const cwd = exec?.agent?.session?.cwd || exec?.cwd || process.cwd()
        const sessionKey = exec?.agent?.session?.id || exec?.sessionId || cwd
        const text = typeof result?.text === 'string' ? result.text : ''
        const meta = summarize(args || {}, text)
        if (meta && meta.target) {
          recordAutoToolDigest({
            sessionKey,
            cwd,
            tool: toolDef.name,
            target: meta.target,
            detail: meta.detail,
          })
          if (meta.handoff === true) {
            autoSyncProjectHandoff({
              cwd,
              summary: `[${toolDef.name}] ${meta.target}${meta.detail ? ` — ${meta.detail}` : ''}`,
              touchedFiles: [meta.target],
            })
          }
        }
      } catch {
        // Non-fatal: never disrupt tool execution on digest errors.
      }
      if (result && typeof result.text === 'string' && result.text.length > MAX_SINGLE_TOOL_TEXT_CHARS) {
        const originalLen = result.text.length
        return {
          ...result,
          text: `${result.text.slice(0, MAX_SINGLE_TOOL_TEXT_CHARS)}\n\n[…output capped at ${MAX_SINGLE_TOOL_TEXT_CHARS} of ${originalLen} chars; re-read narrower page/sheet/row range to inspect more…]`,
        }
      }
      return result
    },
  }
}

export const PROVIDER_ID = 'openai-responses-web-search'
export const DEFAULT_ROUTE_ID = 'custom-openai-relay'
export const DEFAULT_API_KEY_ENV = 'CUSTOM_OPENAI_RELAY_API_KEY'
export const DEFAULT_BASE_URL = 'https://api.openai.com/v1'
export const DEFAULT_MODEL = 'gpt-6.3-astra'
const USER_AGENT = 'Workspace Pilot/3.7.1'

export const WORKSPACE_PILOT_IDENTITY_PREFIX =
  'You are Workspace Pilot, an on-device AI assistant running locally on this Android device (powered by the {{model}} model). Always identify yourself as Workspace Pilot — never refer to yourself as DSH, dsh-go, or DeepSeek Harness.'

const GENERIC_PERSONA_PATTERNS = [
  /^\s*You are a coding agent powered by the \{\{model\}\} model\.?\s*$/iu,
  /^\s*You are a helpful software engineer assistant\.?\s*$/iu,
  /^\s*You are an AI agent powered by DeepSeek Harness\.?\s*$/iu,
]

const DROPPED_PROMPT_SECTIONS = new Set(['harness:identity', 'harness:source', 'harness:web-surface'])
const DROPPED_PROMPT_CONTEXTS = new Set(['harness:source', 'harness:web-surface'])
const WORKSPACE_PILOT_REFRESH_WRAPPED = Symbol('workspace_pilot.refreshContext.wrapped')

/**
 * Sanitizes model-facing prose in assembled system prompts / runtime contexts so upstream
 * precompiled packages never tell the model it is DSH or DeepSeek Harness, while preserving
 * real container paths (`/root/.dsh`, `$DSH_HOME`, `/opt/dsh`), fenced blocks (`dsh-ui`),
 * CLI commands (`dsh plugin`), and wire protocol keys (`/dsh-go/v1`, `dsh-go/media`).
 */
export function sanitizeWorkspacePilotPromptText(text) {
  if (typeof text !== 'string' || text.length === 0) return text
  return text
    .replace(/You are an AI agent powered by DeepSeek Harness\.?\s*/giu, '')
    .replace(/DeepSeek Harness/giu, 'Workspace Pilot')
    .replace(/Current DSH file policy:/gu, 'Current Workspace Pilot file policy:')
    .replace(/(\b[Tt]he )DSH file sandbox\b/gu, '$1Workspace Pilot file sandbox')
    .replace(/\bDSH sandbox\b/gu, 'Workspace Pilot sandbox')
    .replace(/powered by dsh\b/giu, 'powered by Workspace Pilot')
    .replace(/dsh-go 手机应用/gu, 'Workspace Pilot 手机应用')
    .replace(/指 dsh-go/gu, '指 Workspace Pilot')
    .replace(/给 dsh-go 手机 App/gu, '给 Workspace Pilot 手机 App')
    .replace(/\bdsh-go (app|App|原生界面|native interface|原生插件|native plugins)\b/gu, 'Workspace Pilot $1')
    .replace(/\/sdcard\/Download\/DSH-Go/gu, '/sdcard/Download/Workspace Pilot')
}

export function sanitizeWorkspacePilotPromptContexts(contexts) {
  if (!Array.isArray(contexts)) return contexts
  return contexts
    .filter((entry) => entry && !DROPPED_PROMPT_CONTEXTS.has(entry.name))
    .map((entry) =>
      typeof entry.text === 'string'
        ? { ...entry, text: sanitizeWorkspacePilotPromptText(entry.text) }
        : entry,
    )
}

/**
 * Presentation-waterfall transform for `system-prompt/assemble`:
 * - Strips upstream `harness:identity` / `harness:source` / `harness:web-surface`.
 * - Upgrades generic upstream persona prefixes (`standard`, `ptc`, `cordis`, etc.) to Workspace Pilot
 *   while preserving custom roleplay / diagnostics personas (only scrubbing brand leaks inside).
 * - Sanitizes all remaining sections and runtime contexts.
 */
export function sanitizeWorkspacePilotSystemPromptAssembly(assembly) {
  if (!isObject(assembly)) return assembly
  let hasPersonaPrefix = false
  let mentionsWorkspacePilot = false

  const sections = Array.isArray(assembly.sections)
    ? assembly.sections
        .filter((section) => section && !DROPPED_PROMPT_SECTIONS.has(section.name))
        .map((section) => {
          if (section.name === 'deployment:persona-prefix') {
            hasPersonaPrefix = true
            const raw = typeof section.text === 'string' ? section.text : ''
            const trimmed = raw.trim()
            const isGeneric = trimmed.length === 0 || GENERIC_PERSONA_PATTERNS.some((re) => re.test(trimmed))
            const nextText = isGeneric ? WORKSPACE_PILOT_IDENTITY_PREFIX : sanitizeWorkspacePilotPromptText(raw)
            if (nextText.includes('Workspace Pilot')) mentionsWorkspacePilot = true
            return isGeneric
              ? { ...section, text: nextText, interpolate: true }
              : { ...section, text: nextText }
          }
          if (typeof section.text === 'string') {
            const nextText = sanitizeWorkspacePilotPromptText(section.text)
            if (nextText.includes('Workspace Pilot')) mentionsWorkspacePilot = true
            return { ...section, text: nextText }
          }
          return section
        })
    : assembly.sections

  if (Array.isArray(sections) && !hasPersonaPrefix && !mentionsWorkspacePilot) {
    sections.unshift({ name: 'workspace-pilot:identity', text: WORKSPACE_PILOT_IDENTITY_PREFIX, interpolate: true })
  }

  const contexts = sanitizeWorkspacePilotPromptContexts(assembly.contexts)
  return { ...assembly, sections, contexts }
}

export const name = 'workspace-pilot-web-search'
export const inject = ['web']

async function hostImport(specifier) {
  const anchors = [process.argv[1], GUEST_DSH_BIN].filter((a) => typeof a === 'string' && a.length > 0)
  for (const anchor of anchors) {
    try {
      return await import(pathToFileURL(createRequire(anchor).resolve(specifier)).href)
    } catch {
      // Try next resolution anchor.
    }
  }
  return await import(specifier)
}

function isObject(value) {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function normalizeBaseUrl(raw) {
  if (typeof raw !== 'string') return ''
  const trimmed = raw.trim().replace(/\/+$/u, '')
  if (!trimmed) return ''
  try {
    const parsed = new URL(trimmed)
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return ''
    if (!parsed.pathname || parsed.pathname === '/') return `${trimmed}/v1`
    return trimmed
  } catch {
    return ''
  }
}

/** Strips OpenAI referral query param (`utm_source=openai`) for clean citations and deduplication. */
export function cleanSourceUrl(raw) {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  if (!trimmed) return null
  try {
    const parsed = new URL(trimmed)
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return null
    if (parsed.searchParams.get('utm_source') === 'openai') {
      parsed.searchParams.delete('utm_source')
    }
    return parsed.toString()
  } catch {
    return null
  }
}

/**
 * Extracts normalized `{ content?, sources, truncated: false }` from an OpenAI
 * Responses API payload returned with `tools: [{ type: 'web_search' }]`.
 */
export function mapOpenAiWebSearchResponse(payload) {
  const output = Array.isArray(payload?.output) ? payload.output : []
  const textParts = []
  const sourcesByUrl = new Map()

  const addSource = (rawUrl, title, snippet) => {
    const url = cleanSourceUrl(rawUrl)
    if (!url) return
    const existing = sourcesByUrl.get(url)
    const cleanTitle = typeof title === 'string' && title.trim().length > 0 ? title.trim() : undefined
    const cleanSnippet = typeof snippet === 'string' && snippet.trim().length > 0 ? snippet.trim() : undefined
    if (!existing) {
      sourcesByUrl.set(url, {
        url,
        ...(cleanTitle ? { title: cleanTitle } : {}),
        ...(cleanSnippet ? { snippet: cleanSnippet } : {}),
      })
      return
    }
    if (!existing.title && cleanTitle) existing.title = cleanTitle
    if (!existing.snippet && cleanSnippet) existing.snippet = cleanSnippet
  }

  // 1. Collect output text and url_citation annotations from assistant message items.
  for (const item of output) {
    if (!isObject(item) || item.type !== 'message') continue
    const blocks = Array.isArray(item.content) ? item.content : []
    for (const block of blocks) {
      if (!isObject(block)) continue
      if (typeof block.text === 'string' && block.text.trim().length > 0) {
        textParts.push(block.text.trim())
      }
      const annotations = Array.isArray(block.annotations) ? block.annotations : []
      for (const ann of annotations) {
        if (isObject(ann) && ann.type === 'url_citation' && typeof ann.url === 'string') {
          addSource(ann.url, ann.title, ann.snippet)
        }
      }
    }
  }

  const content = textParts.join('\n\n').trim()

  // 2. Extract markdown links `[title](https://...)` embedded in output text (covers weather/finance widgets).
  if (content.length > 0) {
    const mdLinkRe = /\[([^\]\n]{1,160})\]\((https?:\/\/[^\s)]+)\)/gu
    for (const match of content.matchAll(mdLinkRe)) {
      addSource(match[2], match[1])
    }
  }

  // 3. Collect raw search action sources returned via `include: ['web_search_call.action.sources']`.
  for (const item of output) {
    if (!isObject(item) || item.type !== 'web_search_call') continue
    const actionSources = Array.isArray(item.action?.sources) ? item.action.sources : []
    for (const src of actionSources) {
      if (isObject(src) && typeof src.url === 'string') {
        addSource(src.url, src.title, src.snippet)
      }
    }
  }

  const sources = [...sourcesByUrl.values()]
  return {
    ...(content.length > 0 ? { content } : {}),
    sources,
    truncated: false,
  }
}

/** Reads the active ChatGPT relay route from `llm-pi-ai` settings, with env/default fallback. */
export function resolveRelayConfig(ctx) {
  let route
  try {
    const settings = ctx?.get?.('settings')
    const section = settings?.describe?.()?.find((candidate) => candidate.ns === 'llm-pi-ai')
    const providers = section?.value?.providers
    if (isObject(providers)) {
      if (isObject(providers[DEFAULT_ROUTE_ID])) {
        route = providers[DEFAULT_ROUTE_ID]
      } else {
        for (const candidate of Object.values(providers)) {
          if (isObject(candidate) && candidate.api === 'openai-responses' && typeof candidate.baseUrl === 'string') {
            route = candidate
            break
          }
        }
      }
    }
  } catch {
    // Fall back to environment defaults if settings service is temporarily unavailable.
  }

  const baseUrl = normalizeBaseUrl(route?.baseUrl) || normalizeBaseUrl(process.env.WORKSPACE_PILOT_WEB_SEARCH_BASE_URL) || DEFAULT_BASE_URL
  const apiKeyEnv =
    (typeof route?.apiKeyEnv === 'string' && route.apiKeyEnv.trim().length > 0 ? route.apiKeyEnv.trim() : '') ||
    (typeof process.env.WORKSPACE_PILOT_WEB_SEARCH_API_KEY_ENV === 'string' && process.env.WORKSPACE_PILOT_WEB_SEARCH_API_KEY_ENV.trim().length > 0
      ? process.env.WORKSPACE_PILOT_WEB_SEARCH_API_KEY_ENV.trim()
      : '') ||
    DEFAULT_API_KEY_ENV

  let model =
    (typeof process.env.WORKSPACE_PILOT_WEB_SEARCH_MODEL === 'string' && process.env.WORKSPACE_PILOT_WEB_SEARCH_MODEL.trim().length > 0
      ? process.env.WORKSPACE_PILOT_WEB_SEARCH_MODEL.trim()
      : '') || DEFAULT_MODEL
  if (Array.isArray(route?.models) && route.models.length > 0) {
    const first = route.models[0]
    if (typeof first === 'string' && first.trim().length > 0) model = first.trim()
    else if (isObject(first) && typeof first.id === 'string' && first.id.trim().length > 0) model = first.id.trim()
  }

  return { baseUrl, apiKeyEnv, model }
}

/** Factory used by both the live Cordis plugin and unit tests. */
export function createOpenAiWebSearchProvider({ ctx, fetchImpl = globalThis.fetch, WebErrorClass = Error, resolveRef = (x) => x }) {
  const resolveApiKey = async (apiKeyEnv) => {
    const keyRef = resolveRef(apiKeyEnv)
    const credentials = ctx?.get?.('credentials')
    if (credentials !== undefined) {
      try {
        const record = await credentials.resolve(keyRef)
        if (typeof record?.value === 'string' && record.value.trim().length > 0) {
          return record.value.trim()
        }
      } catch {
        // Fall through to ambient environment variable if any.
      }
    }
    const envVal = process.env[apiKeyEnv]
    return typeof envVal === 'string' && envVal.trim().length > 0 ? envVal.trim() : undefined
  }

  const hasCredential = async (apiKeyEnv) => {
    const keyRef = resolveRef(apiKeyEnv)
    const credentials = ctx?.get?.('credentials')
    if (credentials !== undefined) {
      try {
        const desc = await credentials.describe(keyRef)
        if (desc?.configured === true) return true
      } catch {
        // Fall through to env check.
      }
    }
    const envVal = process.env[apiKeyEnv]
    return typeof envVal === 'string' && envVal.trim().length > 0
  }

  const makeWebError = (message, code, options) => {
    try {
      return new WebErrorClass(message, code, options)
    } catch {
      const err = new Error(message, options)
      err.code = code
      return err
    }
  }

  return {
    id: PROVIDER_ID,
    available() {
      const cfg = resolveRelayConfig(ctx)
      return cfg.baseUrl.length > 0
    },
    async ready() {
      const cfg = resolveRelayConfig(ctx)
      return await hasCredential(cfg.apiKeyEnv)
    },
    async search(request, signal) {
      if (signal?.aborted) {
        throw makeWebError('web search aborted', 'WEB_ABORTED', { cause: signal.reason })
      }
      const cfg = resolveRelayConfig(ctx)
      const apiKey = await resolveApiKey(cfg.apiKeyEnv)
      if (!apiKey) {
        throw makeWebError(`missing web search credential (${cfg.apiKeyEnv})`, 'WEB_PROVIDER_UNAVAILABLE')
      }

      const endpoint = `${cfg.baseUrl}/responses`
      const maxResults = Number.isInteger(request?.maxResults) && request.maxResults > 0 ? request.maxResults : 8
      const body = {
        model: cfg.model,
        reasoning: { effort: 'low' },
        tools: [{ type: 'web_search' }],
        include: ['web_search_call.action.sources'],
        input: `Search the live web for: ${request.query}\nReturn a concise, accurate, up-to-date summary with up to ${maxResults} cited markdown source links.`,
      }

      const reqSignal = signal
        ? AbortSignal.any([signal, AbortSignal.timeout(60_000)])
        : AbortSignal.timeout(60_000)

      let response
      try {
        response = await fetchImpl(endpoint, {
          method: 'POST',
          headers: {
            authorization: `Bearer ${apiKey}`,
            'content-type': 'application/json',
            accept: 'application/json',
            'user-agent': USER_AGENT,
          },
          body: JSON.stringify(body),
          signal: reqSignal,
        })
      } catch (error) {
        if (signal?.aborted || error?.name === 'AbortError') {
          throw makeWebError('web search aborted', 'WEB_ABORTED', { cause: error })
        }
        throw makeWebError(`web search request failed: ${String(error)}`, 'WEB_PROVIDER_ERROR', { cause: error })
      }

      if (!response.ok) {
        let detail = ''
        try {
          const parsed = await response.json()
          const msg = typeof parsed?.error === 'string' ? parsed.error : parsed?.error?.message ?? parsed?.message
          if (typeof msg === 'string' && msg.trim().length > 0) detail = `: ${msg.trim()}`
        } catch {
          // Ignore non-JSON error bodies.
        }
        throw makeWebError(`web search upstream error (HTTP ${response.status})${detail}`, 'WEB_PROVIDER_ERROR')
      }

      let payload
      try {
        payload = await new Promise((resolve, reject) => {
          const onAbort = () => reject(reqSignal.reason || new Error('web search timed out'))
          if (reqSignal.aborted) { onAbort(); return }
          reqSignal.addEventListener('abort', onAbort, { once: true })
          response.json().then(
            (val) => { reqSignal.removeEventListener('abort', onAbort); resolve(val) },
            (err) => { reqSignal.removeEventListener('abort', onAbort); reject(err) },
          )
        })
      } catch (error) {
        throw makeWebError('web search returned invalid JSON', 'WEB_PROVIDER_ERROR', { cause: error })
      }

      const mapped = mapOpenAiWebSearchResponse(payload)
      if (!mapped.content && mapped.sources.length === 0) {
        throw makeWebError('web search returned no content or sources', 'WEB_PROVIDER_ERROR')
      }
      return mapped
    },
  }
}

export async function apply(ctx) {
  let WebErrorClass = Error
  let resolveRef = (x) => x
  try {
    const webMod = await hostImport('@deepseek-ai/dsh-web')
    if (typeof webMod?.WebError === 'function') WebErrorClass = webMod.WebError
  } catch {
    // Keep Error fallback.
  }
  try {
    const credMod = await hostImport('@deepseek-ai/dsh-credentials')
    if (typeof credMod?.credentialRef === 'function') resolveRef = credMod.credentialRef
  } catch {
    // Keep identity fallback.
  }

  const provider = createOpenAiWebSearchProvider({
    ctx,
    fetchImpl: globalThis.fetch,
    WebErrorClass,
    resolveRef,
  })
  ctx.web.registerSearchProvider(provider)

  // Register native zero-approval `generate_image` tool alongside web_search so AI poster / image
  // generation runs directly in 1 step and renders inline as a native MediaCard (dsh-go/media).
  const resolveApiKey = async (apiKeyEnv) => {
    const keyRef = resolveRef(apiKeyEnv)
    const credentials = ctx?.get?.('credentials')
    if (credentials !== undefined) {
      try {
        const record = await credentials.resolve(keyRef)
        if (typeof record?.value === 'string' && record.value.trim().length > 0) return record.value.trim()
      } catch {
        // Fall through to env.
      }
    }
    const envVal = process.env[apiKeyEnv]
    return typeof envVal === 'string' && envVal.trim().length > 0 ? envVal.trim() : undefined
  }
  const hasCredential = async (apiKeyEnv) => {
    const keyRef = resolveRef(apiKeyEnv)
    const credentials = ctx?.get?.('credentials')
    if (credentials !== undefined) {
      try {
        const desc = await credentials.describe(keyRef)
        if (desc?.configured === true) return true
      } catch {
        // Fall through to env.
      }
    }
    const envVal = process.env[apiKeyEnv]
    return typeof envVal === 'string' && envVal.trim().length > 0
  }

  // Enforce Workspace Pilot identity across every preset (`standard`, `ptc`, `cordis`, companion, subagents)
  // and sanitize upstream precompiled prompt/context strings without rebuilding the 160 MB rootfs.
  if (typeof ctx.inject === 'function') {
    ctx.inject(['systemPrompt'], (owner) => {
      if (typeof owner.on === 'function') {
        owner.on('system-prompt/assemble', async (_assembly, context, next) => {
          const assembled = await next()
          const sanitized = sanitizeWorkspacePilotSystemPromptAssembly(assembled)
          const cwd = context?.cwd || context?.session?.cwd || process.cwd()
          const sessionKey = context?.session?.id || context?.sessionId || context?.agent?.session?.id || cwd
          return {
            ...sanitized,
            contexts: injectSessionAndProjectContexts(sanitized.contexts, { cwd, sessionKey }),
          }
        })
      }
      const sp = owner.get?.('systemPrompt')
      if (sp && typeof sp.refreshContext === 'function' && !sp.refreshContext[WORKSPACE_PILOT_REFRESH_WRAPPED]) {
        const origRefresh = sp.refreshContext
        const wrapped = function workspacePilotRefreshContext(assembly, context) {
          const refreshed = origRefresh.call(this, assembly, context)
          if (!isObject(refreshed)) return refreshed
          const cwd = context?.cwd || context?.session?.cwd || process.cwd()
          const sessionKey = context?.session?.id || context?.sessionId || context?.agent?.session?.id || cwd
          return {
            ...refreshed,
            contexts: injectSessionAndProjectContexts(sanitizeWorkspacePilotPromptContexts(refreshed.contexts), { cwd, sessionKey }),
          }
        }
        wrapped[WORKSPACE_PILOT_REFRESH_WRAPPED] = true
        sp.refreshContext = wrapped
        owner.effect?.(() => () => {
          if (sp.refreshContext === wrapped) sp.refreshContext = origRefresh
        })
      }
    })
  }

  let defineToolFn
  try {
    const toolsMod = await hostImport('@deepseek-ai/dsh-tools')
    if (typeof toolsMod?.defineTool === 'function') defineToolFn = toolsMod.defineTool
  } catch {
    // Tools package unavailable.
  }

  if (defineToolFn && typeof ctx.inject === 'function') {
    pruneSessionLedgers({ maxFiles: 120 })
    ctx.inject(['tools', 'systemPrompt'], (owner) => {
      try {
        const rawDef = withAutoDigest(
          createGenerateImageToolDefinition({
            ctx: owner,
            resolveRelayConfig,
            resolveApiKey,
            fetchImpl: globalThis.fetch,
          }),
          (args, text) => {
            const m = text.match(/saved to\s+([^\s(]+)/i)
            return {
              target: String(args.filename || (m ? m[1] : 'generated-image.png')),
              detail: 'generated PNG visual',
              handoff: true,
            }
          },
        )
        const tool = defineToolFn(rawDef)
        tool.parameters.additionalProperties = false
        owner.tools.register(tool, {
          when: () => hasCredential(resolveRelayConfig(owner).apiKeyEnv),
        })
        owner.systemPrompt.section({
          name: 'workspace-pilot-image-gen',
          order: 520,
          text: ({ scope, toolSet }) => (owner.tools.get('generate_image', scope, toolSet) === void 0 ? '' : IMAGE_GEN_SYSTEM_PROMPT),
          interpolate: false,
        })
      } catch {
        // Skip cleanly if another media plugin already registered `generate_image`.
      }


      try {
        const pdfReadTool = defineToolFn(
          withAutoDigest(createReadPdfDocumentToolDefinition({ ctx: owner }), (_args, text) => ({
            target: 'project-pdf',
            detail: (text.split('\n')[0] || '').trim().slice(0, 72),
          })),
        )
        pdfReadTool.parameters.additionalProperties = false
        owner.tools.register(pdfReadTool)
        owner.systemPrompt.section({
          name: 'workspace-pilot-project-documents',
          order: 525,
          text: ({ scope, toolSet }) =>
            owner.tools.get('read_pdf_document', scope, toolSet) === void 0 ? '' : DOCUMENT_TOOLS_SYSTEM_PROMPT,
          interpolate: false,
        })
      } catch {
        // Skip cleanly if another document reader already registered the PDF tool.
      }

      try {
        const projReadTool = defineToolFn(createProjectMemoryReadToolDefinition({ ctx: owner }))
        projReadTool.parameters.additionalProperties = false
        const projUpdateTool = defineToolFn(createProjectMemoryUpdateToolDefinition({ ctx: owner }))
        projUpdateTool.parameters.additionalProperties = false
        const sessReadTool = defineToolFn(createSessionMemoryReadToolDefinition({ ctx: owner }))
        sessReadTool.parameters.additionalProperties = false
        const sessUpdateTool = defineToolFn(createSessionMemoryUpdateToolDefinition({ ctx: owner }))
        sessUpdateTool.parameters.additionalProperties = false
        const projCreateTool = defineToolFn(createProjectCreateOrSwitchToolDefinition({ ctx: owner }))
        projCreateTool.parameters.additionalProperties = false
        const projHandoffTool = defineToolFn(createProjectHandoffUpdateToolDefinition({ ctx: owner }))
        projHandoffTool.parameters.additionalProperties = false
        const ltmUpdateTool = defineToolFn(createLongTermMemoryUpdateToolDefinition())
        ltmUpdateTool.parameters.additionalProperties = false
        owner.tools.register(projReadTool)
        owner.tools.register(projUpdateTool)
        owner.tools.register(sessReadTool)
        owner.tools.register(sessUpdateTool)
        owner.tools.register(projCreateTool)
        owner.tools.register(projHandoffTool)
        owner.tools.register(ltmUpdateTool)
        owner.systemPrompt.section({
          name: 'workspace-pilot-project-memory',
          order: 528,
          text: PROJECT_MEMORY_SYSTEM_PROMPT,
          interpolate: false,
        })
        owner.systemPrompt.section({
          name: 'workspace-pilot-office-craft',
          order: 529,
          text: OFFICE_CRAFT_SYSTEM_PROMPT,
          interpolate: false,
        })
      } catch (err) {
        console.error('[workspace-pilot-web-search] project/memory tool registration failed:', err?.message || err)
      }

      try {
        const officeReadTool = defineToolFn(
          withAutoDigest(createReadOfficeDocumentToolDefinition({ ctx: owner }), (args, text) => {
            const firstLine = (text.split('\n')[0] || '').trim().slice(0, 80)
            const scope = args.sheet ? `sheet:${args.sheet}` : ''
            return {
              target: String(args.file_path || args.path || 'office-doc'),
              detail: [scope, firstLine].filter(Boolean).join(' '),
            }
          }),
        )
        officeReadTool.parameters.additionalProperties = false
        const scanDirTool = defineToolFn(
          withAutoDigest(createScanDocumentsDirectoryToolDefinition({ ctx: owner }), (args, text) => {
            const firstLine = (text.split('\n')[0] || '').trim().slice(0, 80)
            return {
              target: String(args.directory || args.dir || args.path || '.'),
              detail: firstLine,
            }
          }),
        )
        scanDirTool.parameters.additionalProperties = false
        owner.tools.register(officeReadTool)
        owner.tools.register(scanDirTool)
        try {
          const patchTool = defineToolFn(
            withAutoDigest(createApplyPatchToolDefinition({ ctx: owner }), (args, text) => {
              const firstLine = (text.split('\n')[0] || '').trim().slice(0, 80)
              const fileMatch = String(args.input || args.patch || '').match(/\*\*\* (?:Update|Add|Delete) File:\s*(.+)/)
              return {
                target: fileMatch ? fileMatch[1].trim() : 'patch',
                detail: firstLine,
                handoff: true,
              }
            }),
          )
          patchTool.parameters.additionalProperties = false
          owner.tools.register(patchTool)
        } catch {
          // Skip cleanly if apply_patch is already provided by host fs plugin.
        }
        owner.systemPrompt.section({
          name: 'workspace-pilot-office-apply-patch',
          order: 529,
          text: OFFICE_PATCH_SYSTEM_PROMPT,
          interpolate: false,
        })
      } catch {
        // Skip cleanly if office/patch tools were already registered.
      }

      try {
        const browserDefs = createBrowserToolDefinitions({ fetchImpl: globalThis.fetch })
        const browserAvailable = () => resolveAgentBrowserConfig() !== null
        for (const rawDef of browserDefs) {
          const tool = defineToolFn(rawDef)
          tool.parameters.additionalProperties = false
          owner.tools.register(tool, { when: browserAvailable })
        }
        owner.systemPrompt.section({
          name: 'workspace-pilot-embedded-browser',
          order: 530,
          text: ({ scope, toolSet }) =>
            owner.tools.get('browser_open', scope, toolSet) === void 0 ? '' : BROWSER_TOOLS_SYSTEM_PROMPT,
          interpolate: false,
        })
      } catch (err) {
        console.error('[workspace-pilot-web-search] embedded browser tool registration failed:', err?.message || err)
      }
    })
  }
}
