// SPDX-License-Identifier: MIT
//
// Native zero-approval `generate_image` tool for Workspace Pilot.
//
// Registered directly on `ctx.tools` alongside `openai-responses-web-search` so the AI
// never falls back to slow `bash` commands (which trigger `danger-full-access` popups and
// background polling loops). Calls the pre-configured ChatGPT relay `/v1/images/generations`,
// saves the PNG into the active workspace, and returns v1 `meta["dsh-go/media"]` so Flutter
// renders a full-bleed native `MediaCard` inline in the chat (tap-to-zoom, save, share).

import { randomUUID } from 'node:crypto'
import { existsSync } from 'node:fs'
import { mkdir, writeFile } from 'node:fs/promises'
import path from 'node:path'
import { isAllowedBrowserUrl } from './browser_tools.mjs'

export const IMAGE_FALLBACK_MODELS = Object.freeze([
  'gpt-image-2.6-sunburst',
  'gpt-image-2.6-flare',
])

const USER_AGENT = 'Workspace Pilot/3.7.1'
const IMAGE_TIMEOUT_MS = 240_000
const PER_CANDIDATE_TIMEOUT_MS = 90_000
const MAX_IMAGE_DOWNLOAD_BYTES = 32 * 1024 * 1024

let activeImageDecodes = 0
const decodeWaiters = []
async function acquireDecodeSlot() {
  if (activeImageDecodes < 2) {
    activeImageDecodes += 1
    return
  }
  await new Promise((resolve) => decodeWaiters.push(resolve))
}
function releaseDecodeSlot() {
  const next = decodeWaiters.shift()
  if (next) next()
  else if (activeImageDecodes > 0) activeImageDecodes -= 1
}

async function readBoundedBuffer(res, maxBytes) {
  const cl = Number(res.headers?.get?.('content-length') || 0)
  if (cl > maxBytes) throw new Error(`Image exceeds ${maxBytes} byte limit`)
  if (!res.body || typeof res.body.getReader !== 'function') {
    const buf = Buffer.from(await res.arrayBuffer())
    if (buf.length > maxBytes) throw new Error(`Image exceeds ${maxBytes} byte limit`)
    return buf
  }
  const reader = res.body.getReader()
  const chunks = []
  let total = 0
  try {
    while (true) {
      const { done, value } = await reader.read()
      if (done) break
      total += value.byteLength
      if (total > maxBytes) {
        await reader.cancel().catch(() => {})
        throw new Error(`Image exceeds ${maxBytes} byte limit`)
      }
      chunks.push(Buffer.from(value))
    }
  } finally {
    reader.releaseLock?.()
  }
  return Buffer.concat(chunks, total)
}

const ASPECT_TO_SIZE = Object.freeze({
  '3:2': '1536x1024',
  '16:9': '1536x1024',
  '4:3': '1536x1024',
  '2:3': '1024x1536',
  '9:16': '1024x1536',
  '3:4': '1024x1536',
  '1:1': '1024x1024',
})

const SIZE_TO_ASPECT = Object.freeze({
  '1536x1024': '3:2',
  '1024x1536': '2:3',
  '1024x1024': '1:1',
})

export function resolveImageSizeAndAspect({ size, aspect } = {}) {
  if (typeof size === 'string' && Object.hasOwn(SIZE_TO_ASPECT, size)) {
    return { size, aspect: SIZE_TO_ASPECT[size] }
  }
  if (typeof aspect === 'string' && Object.hasOwn(ASPECT_TO_SIZE, aspect)) {
    const mapped = ASPECT_TO_SIZE[aspect]
    return { size: mapped, aspect: SIZE_TO_ASPECT[mapped] }
  }
  return { size: '1536x1024', aspect: '3:2' }
}

export function sanitizeImageFilename(raw, fallbackStamp = Date.now(), { defaultDir = '' } = {}) {
  const rand6 = randomUUID().replace(/-/gu, '').slice(0, 6)
  const trimmed = typeof raw === 'string' ? raw.trim().replace(/\\/gu, '/') : ''
  if (!trimmed) {
    const baseName = `workspace-pilot-poster-${fallbackStamp}-${rand6}.png`
    return defaultDir ? `${defaultDir}/${baseName}` : baseName
  }
  const hasTraversal = trimmed.startsWith('/') || trimmed.split('/').includes('..')
  const candidate = hasTraversal ? path.posix.basename(trimmed) : path.posix.normalize(trimmed)
  const parts = candidate
    .split('/')
    .filter((seg) => seg && seg !== '.' && seg !== '..')
    .map((seg) =>
      seg
        .replace(/[^A-Za-z0-9._-]+/gu, '-')
        .replace(/^-+|-+$/gu, '')
        .replace(/^\.+/u, ''),
    )
    .filter(Boolean)
  if (parts.length === 0) {
    const baseName = `workspace-pilot-poster-${fallbackStamp}-${rand6}.png`
    return defaultDir ? `${defaultDir}/${baseName}` : baseName
  }
  let file = parts.pop()
  if (/\.(png|jpg|jpeg|webp)$/iu.test(file)) {
    file = file.replace(/\.(jpg|jpeg|webp)$/iu, '.png')
  } else {
    file = `${file}.png`
  }
  return [...parts.slice(0, 4), file].join('/')
}

/** Reads pixel dimensions from PNG IHDR (bytes 16..23) or falls back to requested `WxH`. */
export function parsePngDimensions(buffer, fallbackSize = '1536x1024') {
  if (
    Buffer.isBuffer(buffer) &&
    buffer.length >= 24 &&
    buffer[0] === 0x89 &&
    buffer[1] === 0x50 &&
    buffer[2] === 0x4e &&
    buffer[3] === 0x47
  ) {
    const width = buffer.readUInt32BE(16)
    const height = buffer.readUInt32BE(20)
    if (width > 0 && height > 0 && width <= 16384 && height <= 16384) {
      return { width, height }
    }
  }
  const parts = String(fallbackSize).split('x')
  const w = Number.parseInt(parts[0], 10)
  const h = Number.parseInt(parts[1], 10)
  return {
    width: Number.isFinite(w) && w > 0 ? w : 1536,
    height: Number.isFinite(h) && h > 0 ? h : 1024,
  }
}

export function formatImageModelLabel(modelId) {
  const id = String(modelId || '').toLowerCase()
  if (id.includes('2.6-sunburst')) return 'GPT Image 2.6'
  if (id.includes('2.6-flare')) return 'GPT Image 2.6 Flare'
  return modelId || 'GPT Image 2.6'
}

export function buildMediaMeta({ rid, outPath, bytes, width, height, model, aspect, quality, prompt, revisedPrompt }) {
  return {
    v: 1,
    rid,
    kind: 'image',
    status: 'done',
    items: [
      {
        path: outPath,
        mime: 'image/png',
        width,
        height,
        bytes,
      },
    ],
    request: {
      provider: 'openai',
      model,
      label: formatImageModelLabel(model),
      aspect,
      n: 1,
      quality,
    },
    prompt,
    ...(typeof revisedPrompt === 'string' && revisedPrompt.trim().length > 0 ? { revisedPrompt: revisedPrompt.trim() } : {}),
  }
}

export function createGenerateImageToolDefinition({
  ctx,
  resolveRelayConfig,
  resolveApiKey,
  fetchImpl = globalThis.fetch,
}) {
  return {
    name: 'generate_image',
    description:
      'Generate a high-resolution PNG image (poster, cover, illustration, visual asset) directly via Workspace Pilot’s pre-configured ChatGPT image generator, save it to the workspace, and render it inline as an interactive visual image card in the chat. Always craft a detailed, director-grade English prompt before calling this tool.',
    parameters: {
      prompt: {
        type: 'string',
        required: true,
        description:
          'Detailed director-grade image prompt covering shot/lens, subject anchors, layout/negative space, physical lighting/materials, and exact quoted typography if text is requested.',
      },
      aspect: {
        type: 'string',
        enum: ['3:2', '2:3', '1:1', '16:9', '9:16', '4:3', '3:4'],
        description: 'Desired aspect ratio. 3:2 / 16:9 maps to 1536x1024 landscape; 2:3 / 9:16 maps to 1024x1536 portrait; 1:1 maps to 1024x1024.',
      },
      size: {
        type: 'string',
        enum: ['1536x1024', '1024x1536', '1024x1024'],
        description: 'Explicit pixel dimensions (overrides aspect when given). Defaults to 1536x1024.',
      },
      quality: {
        type: 'string',
        enum: ['low', 'medium', 'high'],
        description: 'Generation quality. Defaults to medium (~25s fast crisp PNG); use high only when explicitly requested.',
      },
      filename: {
        type: 'string',
        description: 'Optional output PNG relative path inside the current workspace (e.g. assets/cover.png or Workspace Pilot-poster.png). Defaults to assets/workspace-pilot-poster-*.png in project folders.',
      },
      model: {
        type: 'string',
        description: 'Optional image model id override (defaults to gpt-image-2.6-sunburst with automatic fallback to gpt-image-2.6-flare).',
      },
    },
    output: {
      schema: {
        type: 'object',
        additionalProperties: false,
        properties: {
          meta: { type: 'json', required: true },
          text: { type: 'string', required: true },
        },
      },
      render: (_args, value) => [{ type: 'text', text: value.text }],
      presentationMeta: (_args, value) => ({ 'dsh-go/media': value.meta }),
    },
    timeoutMs: IMAGE_TIMEOUT_MS,
    isConcurrencySafe: () => true,
    async execute(args, exec) {
      const prompt = typeof args?.prompt === 'string' ? args.prompt.trim() : ''
      if (!prompt) throw new Error('generate_image requires a non-empty prompt')
      if (exec?.signal?.aborted) throw new Error('generate_image aborted')

      const cfg = resolveRelayConfig(ctx)
      const apiKey = await resolveApiKey(cfg.apiKeyEnv)
      if (!apiKey) {
        throw new Error(`Image generation credential (${cfg.apiKeyEnv}) is not configured yet.`)
      }

      const { size, aspect } = resolveImageSizeAndAspect({ size: args.size, aspect: args.aspect })
      const quality = ['low', 'medium', 'high'].includes(args.quality) ? args.quality : 'medium'
      const requestedModel = typeof args.model === 'string' ? args.model.trim() : ''
      const allowRequested = IMAGE_FALLBACK_MODELS.includes(requestedModel)
      const candidates = allowRequested
        ? [requestedModel, ...IMAGE_FALLBACK_MODELS.filter((m) => m !== requestedModel)]
        : [...IMAGE_FALLBACK_MODELS]

      const endpoint = `${cfg.baseUrl}/images/generations`

      let imageBuffer = null
      let revisedPrompt = null
      let usedModel = candidates[0]
      let lastError = null

      for (const model of candidates) {
        const candidateSignal = exec?.signal
          ? AbortSignal.any([exec.signal, AbortSignal.timeout(PER_CANDIDATE_TIMEOUT_MS)])
          : AbortSignal.timeout(PER_CANDIDATE_TIMEOUT_MS)
        try {
          const res = await fetchImpl(endpoint, {
            method: 'POST',
            headers: {
              authorization: `Bearer ${apiKey}`,
              'content-type': 'application/json',
              accept: 'application/json',
              'user-agent': USER_AGENT,
            },
            body: JSON.stringify({ model, prompt, size, quality, n: 1 }),
            signal: candidateSignal,
          })
          const rawText = await res.text()
          if (!res.ok) {
            const detail = rawText.slice(0, 240).replace(/\s+/gu, ' ')
            const err = new Error(`Image API HTTP ${res.status} (${model}): ${detail}`)
            err.status = res.status
            throw err
          }
          const parsed = JSON.parse(rawText)
          const first = Array.isArray(parsed?.data) ? parsed.data[0] : null
          if (!first) throw new Error('Empty image data returned by image generator')
          if (typeof first.b64_json === 'string' && first.b64_json.length > 0) {
            await acquireDecodeSlot()
            try {
              imageBuffer = Buffer.from(first.b64_json, 'base64')
              if (imageBuffer.length > MAX_IMAGE_DOWNLOAD_BYTES) {
                throw new Error(`Image exceeds ${MAX_IMAGE_DOWNLOAD_BYTES} byte limit`)
              }
            } finally {
              releaseDecodeSlot()
            }
          } else if (typeof first.url === 'string' && first.url.length > 0) {
            if (!isAllowedBrowserUrl(first.url)) {
              const ssrfErr = new Error('Image response returned a blocked non-public URL')
              ssrfErr.status = 403
              throw ssrfErr
            }
            const dl = await fetchImpl(first.url, { signal: candidateSignal, redirect: 'error' })
            if (!dl.ok) throw new Error(`Image download HTTP ${dl.status}`)
            await acquireDecodeSlot()
            try {
              imageBuffer = await readBoundedBuffer(dl, MAX_IMAGE_DOWNLOAD_BYTES)
            } finally {
              releaseDecodeSlot()
            }
          } else {
            throw new Error('Image response contained neither b64_json nor url')
          }
          revisedPrompt = typeof first.revised_prompt === 'string' ? first.revised_prompt : null
          usedModel = model
          break
        } catch (err) {
          lastError = err
          if (exec?.signal?.aborted) throw err
          // Only fall back to secondary models on timeout/model availability/5xx errors.
          if (err?.status === 401 || err?.status === 403 || err?.status === 429) throw err
        }
      }

      if (!imageBuffer) {
        throw lastError ?? new Error('Image generation failed across all candidate models')
      }

      // Resolve workspace directory & canonical output path so Flutter MediaCard can display in place.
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

      const isProject = existsSync(path.join(cwd, '.workspace-pilot')) || existsSync(path.join(cwd, 'MEMORY.md'))
      const fileName = sanitizeImageFilename(args.filename, Date.now(), { defaultDir: isProject ? 'assets' : '' })
      let hostOutPath = path.resolve(cwd, fileName)
      const resolvedRoot = path.resolve(cwd)
      if (!hostOutPath.startsWith(resolvedRoot.endsWith(path.sep) ? resolvedRoot : resolvedRoot + path.sep)) {
        throw new Error(`Refusing image path outside workspace: ${args.filename || fileName}`)
      }
      let displayPath = hostOutPath
      try {
        const dshFs = ctx?.get?.('fs')
        if (dshFs?.resolve && dshFs?.processPath) {
          const resolvedTarget = await dshFs.resolve(fileName, { cwd, signal: exec?.signal })
          const procPath = dshFs.processPath(resolvedTarget)
          if (typeof procPath === 'string' && procPath.length > 0) {
            hostOutPath = procPath
            displayPath = procPath
          }
        }
      } catch {
        // Keep path.resolve(cwd, fileName) fallback.
      }

      await mkdir(path.dirname(hostOutPath), { recursive: true })
      await writeFile(hostOutPath, imageBuffer)

      const { width, height } = parsePngDimensions(imageBuffer, size)
      const rid = `workspace_pilot_${randomUUID().replace(/-/gu, '').slice(0, 12)}`
      const meta = buildMediaMeta({
        rid,
        outPath: displayPath,
        bytes: imageBuffer.length,
        width,
        height,
        model: usedModel,
        aspect,
        quality,
        prompt,
        revisedPrompt,
      })

      return {
        meta,
        text: `Generated image saved to ${displayPath} (${width}x${height}, ${Math.round(imageBuffer.length / 1024)} KB, model=${usedModel}, quality=${quality}). The image card is already displayed inline to the user.`,
      }
    },
  }
}

export const IMAGE_GEN_SYSTEM_PROMPT = [
  '已原生挂载 `generate_image` 图像生成工具（零命令审批、直接调用 ChatGPT 图像模型出图，并在对话内自动展示可全屏预览与保存的高清图片卡片）。',
  '当用户要求制作海报、封面、插画、产品图或任意图像时：',
  '1. 先自主构思并组织高质量的导演级英文提示词（镜头景别、主体视觉锚点、构图留白、真实定向光影材质，若海报需含文字用引号精准拼写简短主标题）；',
  '2. 直接调用 `generate_image` 工具出图（默认 `quality: "medium"` 兼顾质感与约 25 秒生成速度；不要改用 bash 执行生图脚本，以免弹窗审批或进入后台任务）；',
  '3. 工具完成后图片卡片已直接内嵌呈现给用户，简明附上构图与提示词要点即可。',
].join('\n')
