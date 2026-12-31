// SPDX-License-Identifier: Apache-2.0
//
// Codex-style local project folder anchor & anti-forgetting disk memory for Workspace Pilot Android.
// Automatically reads `.workspace-pilot/PROJECT_MEMORY.md` + `.workspace-pilot/TASK_LEDGER.md` + compact file listing
// from the active session `cwd` and injects it at every turn via `system-prompt/assemble` and
// `refreshContext`, eliminating long-chain forgetting and contradicting facts/numbers.

import { createHash, randomUUID } from 'node:crypto'
import { existsSync, lstatSync, mkdirSync, readdirSync, readFileSync, realpathSync, renameSync, statSync, unlinkSync, writeFileSync } from 'node:fs'
import os from 'node:os'
import path from 'node:path'

export const ROOT_PROJECT_MEMORY_REL = 'MEMORY.md'
export const PROJECT_MEMORY_REL = '.workspace-pilot/PROJECT_MEMORY.md'
export const PROJECT_HANDOFF_REL = '.workspace-pilot/HANDOFF.md'
export const TASK_LEDGER_REL = '.workspace-pilot/TASK_LEDGER.md'
export const PROJECT_META_REL = '.workspace-pilot/project.json'
export const PROJECT_ANCHOR_CONTEXT_NAME = 'workspace-pilot:project-anchor'
export const SESSION_LEDGER_CONTEXT_NAME = 'workspace-pilot:session-ledger'
export const LONG_TERM_MEMORY_CONTEXT_NAME = 'workspace-pilot:long-term-memory'
export const RETROSPECTION_INTERVAL = 8

export const PROJECT_MEMORY_SYSTEM_PROMPT =
  'Default Memory & Auto-Handoff Protocol: (1) Every project folder automatically includes `MEMORY.md`, `.workspace-pilot/HANDOFF.md`, `.workspace-pilot/TASK_LEDGER.md`, `.workspace-pilot/project.json`, `inputs/`, `assets/`, and `outputs/`. Call `project_create_or_switch` when the user asks to start a new project folder. (2) Keep verified figures, product specs, file paths, and step progress locked via `session_memory_update` / `project_memory_update` and summarize meaningful milestones via `project_handoff_update` (Workspace Pilot also auto-syncs handoffs on file/tool mutations). (3) When the user states a lasting preference, style rule, or workflow habit, record it via `long_term_memory_update` (never store API keys, tokens, passwords, or private IPs).'

const SECRET_REDACTION_PATTERNS = [
  /sk-[A-Za-z0-9_-]{16,}/gu,
  /gh[pousr]_[A-Za-z0-9_]{20,}/gu,
  /github_pat_[A-Za-z0-9_]{20,}/gu,
  /AIza[0-9A-Za-z_-]{20,}/gu,
  /AKIA[0-9A-Z]{16}/gu,
  /xox[baprs]-[A-Za-z0-9-]{16,}/gu,
  /eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9._-]{10,}/gu,
  /Bearer\s+[A-Za-z0-9._-]{16,}/giu,
  /-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|$)/gu,
  /(api[_-]?key|password|secret|access[_-]?token|auth[_-]?token)\s*[:=]\s*["']?[^\s"',;]{8,}/giu,
]

export function sanitizeMemorySecrets(raw) {
  let out = String(raw ?? '')
  for (const re of SECRET_REDACTION_PATTERNS) {
    out = out.replace(re, '[REDACTED]')
  }
  return out
}

function readFullSafe(filePath) {
  try {
    if (!existsSync(filePath)) return ''
    return readFileSync(filePath, 'utf8')
  } catch {
    return ''
  }
}

export function trimLongTermMemory(md, maxChars = 8000) {
  const text = String(md ?? '')
  if (text.length <= maxChars) return text
  const firstSnapshotIdx = text.indexOf('\n### ')
  if (firstSnapshotIdx < 0) {
    return text.slice(text.length - maxChars)
  }
  let prefix = text.slice(0, firstSnapshotIdx).trimEnd()
  // If prefix itself exceeds maxChars, trim oldest bullets inside Section 2 before truncating.
  if (prefix.length >= maxChars && prefix.includes('## 2. 常用工作流与领域重点')) {
    prefix = prefix.replace(
      /(## 2\. 常用工作流与领域重点\r?\n)([\s\S]*?)(?=\r?\n## 3\.|$)/u,
      (_, hdr, body) => {
        const lines = body.split(/\r?\n/u).filter(Boolean)
        while (lines.length > 1 && prefix.length - body.length + lines.join('\n').length >= maxChars - 64) {
          lines.shift()
        }
        return `${hdr}${lines.join('\n')}\n`
      },
    )
  }
  if (prefix.length >= maxChars) {
    return prefix.slice(0, maxChars)
  }
  const rawBlocks = text.slice(firstSnapshotIdx + 1).split(/\n(?=### )/u)
  const kept = []
  let totalLen = prefix.length
  for (let i = rawBlocks.length - 1; i >= 0; i--) {
    const block = rawBlocks[i].trim()
    if (!block) continue
    const needed = 2 + block.length + 1
    if (totalLen + needed <= maxChars) {
      kept.push(block)
      totalLen += needed
    } else {
      if (kept.length === 0) {
        const avail = maxChars - prefix.length - 3
        if (avail > 20) kept.push(block.slice(0, avail))
      }
      break
    }
  }
  if (kept.length === 0) return `${prefix}\n`
  return `${prefix}\n\n${kept.reverse().join('\n\n')}\n`
}

function readSafe(filePath, maxChars = 2600) {
  try {
    if (!existsSync(filePath)) return ''
    const raw = readFileSync(filePath, 'utf8').trim()
    return raw.length > maxChars ? `${raw.slice(0, maxChars)}\n…(已截断，完整内容请用 project_memory_read 查看)` : raw
  } catch {
    return ''
  }
}

function listProjectFiles(rootDir, maxEntries = 36) {
  const entries = []
  const skip = new Set(['node_modules', '.git', '.dart_tool', '__pycache__'])
  const walk = (dir, depth) => {
    if (entries.length >= maxEntries || depth > 2) return
    let items
    try {
      items = readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))
    } catch {
      return
    }
    for (const item of items) {
      if (entries.length >= maxEntries) break
      if (skip.has(item.name) || item.name === '.DS_Store' || item.isSymbolicLink()) continue
      const full = path.join(dir, item.name)
      const rel = path.relative(rootDir, full)
      if (item.isDirectory()) {
        entries.push(`${rel}/`)
        if (item.name !== '.workspace-pilot') walk(full, depth + 1)
      } else {
        let sizeLabel = ''
        try {
          const st = statSync(full)
          sizeLabel = st.size >= 1024 ? ` (${(st.size / 1024).toFixed(1)} KB)` : ` (${st.size} B)`
        } catch {}
        entries.push(`${rel}${sizeLabel}`)
      }
    }
  }
  walk(rootDir, 0)
  return entries
}

function atomicWrite(filePath, content) {
  mkdirSync(path.dirname(filePath), { recursive: true })
  const rand = randomUUID().replace(/-/gu, '').slice(0, 8)
  const tmp = `${filePath}.tmp-${Date.now()}-${rand}`
  writeFileSync(tmp, sanitizeMemorySecrets(content), 'utf8')
  renameSync(tmp, filePath)
}

export function ensureProjectScaffold(projectDir, { displayName, goal } = {}) {
  const dir = path.resolve(projectDir)
  mkdirSync(path.join(dir, 'inputs'), { recursive: true })
  mkdirSync(path.join(dir, 'assets'), { recursive: true })
  mkdirSync(path.join(dir, 'outputs'), { recursive: true })
  const metadataDir = projectMetadataDir(dir, { create: true })
  const nowIso = new Date().toISOString()
  const slug = path.basename(dir)
  const explicitLabel = String(displayName || '').trim()
  const label = explicitLabel || slug
  const explicitGoal = String(goal || '').trim()
  const goalLine = explicitGoal || '（待补充项目核心目标）'

  const metaPath = path.join(metadataDir, 'project.json')
  if (!existsSync(metaPath)) {
    atomicWrite(metaPath, JSON.stringify({ slug, displayName: label, goal: goalLine, createdAt: nowIso, updatedAt: nowIso }, null, 2))
  } else if (explicitGoal || (explicitLabel && explicitLabel !== slug)) {
    let existing = {}
    try {
      existing = JSON.parse(readFileSync(metaPath, 'utf8')) || {}
    } catch {}
    existing.slug = existing.slug || slug
    if (explicitLabel && explicitLabel !== slug) existing.displayName = explicitLabel
    if (explicitGoal) existing.goal = explicitGoal
    existing.createdAt = existing.createdAt || nowIso
    existing.updatedAt = nowIso
    atomicWrite(metaPath, JSON.stringify(existing, null, 2))
  }

  const rootMemPath = path.join(dir, ROOT_PROJECT_MEMORY_REL)
  const legacyMemPath = path.join(metadataDir, path.basename(PROJECT_MEMORY_REL))
  const defaultMem = [
    `# 项目记忆：${label}`,
    '',
    '## 1. 核心目标',
    goalLine,
    '',
    '## 2. 当前状态（自动交接）',
    `- 项目已初始化（${nowIso}），已自动启用跨对话记忆共享与收尾交接机制。`,
    '',
    '## 3. 已确认事实与关键数字（后续步骤必须严格一致）',
    '- （待记录）',
    '',
    '## 4. 输出规范与约束',
    '- 正式交付文档统一采用香港繁體（PingFang HK）',
    '- 制作 PPT 时须先调用 generate_image 生成配图至 assets/，严禁纯文字灰框页',
    '- 产出文件统一保存至 outputs/ 目录',
    '',
  ].join('\n')
  if (!existsSync(rootMemPath)) {
    atomicWrite(rootMemPath, existsSync(legacyMemPath) ? readFullSafe(legacyMemPath) : defaultMem)
  } else if (explicitGoal) {
    const cur = readFullSafe(rootMemPath)
    const next = cur.replace(/(## 1\. 核心目标\r?\n)([\s\S]*?)(?=\r?\n## |$)/u, (_, hdr) => `${hdr}${explicitGoal}\n`)
    if (next !== cur) atomicWrite(rootMemPath, next)
  }
  if (!existsSync(legacyMemPath)) {
    atomicWrite(legacyMemPath, readFullSafe(rootMemPath))
  } else if (explicitGoal) {
    const cur = readFullSafe(legacyMemPath)
    const next = cur.replace(/(## 1\. 核心目标\r?\n)([\s\S]*?)(?=\r?\n## |$)/u, (_, hdr) => `${hdr}${explicitGoal}\n`)
    if (next !== cur) atomicWrite(legacyMemPath, next)
  }

  const handoffPath = path.join(metadataDir, 'HANDOFF.md')
  if (!existsSync(handoffPath)) {
    atomicWrite(
      handoffPath,
      [
        `# 跨对话自动交接：${label}`,
        '',
        `- 最近更新时间：${nowIso}`,
        '- 当前阶段：已初始化',
        '',
        '## 最新完成工作',
        '- 已自动创建标准项目结构（inputs/、assets/、outputs/、MEMORY.md、.workspace-pilot/HANDOFF.md、.workspace-pilot/TASK_LEDGER.md）。',
        '',
        '## 产出与变动文件',
        '- （暂无）',
        '',
        '## 下一步待办',
        '- 开始执行任务后，系统会在关键变动与收尾时自动更新本交接文档。',
        '',
      ].join('\n'),
    )
  }

  const ledgerPath = path.join(metadataDir, path.basename(TASK_LEDGER_REL))
  if (!existsSync(ledgerPath)) {
    atomicWrite(
      ledgerPath,
      [
        `# 任务进度与文件账本：${label}`,
        '',
        '## 步骤清单',
        '- [ ] 明确目标并检查 inputs/ 输入文件',
        '',
        '## 关键文件索引',
        '- MEMORY.md（跨对话项目总记忆）',
        '- .workspace-pilot/HANDOFF.md（每轮自动更新的跨对话交接）',
        '- inputs/（待分析的本地文件）',
        '- assets/（AI 生成的配图与视觉资产）',
        '- outputs/（存放最终产出文件）',
        '',
      ].join('\n'),
    )
  }
  return { dir, metadataDir, rootMemPath, legacyMemPath, handoffPath, ledgerPath }
}

function projectMetadataDir(projectDir, { create = false } = {}) {
  const requestedRoot = path.resolve(projectDir)
  if (!existsSync(requestedRoot)) {
    if (!create) return null
    mkdirSync(requestedRoot, { recursive: true })
  }
  const root = realpathSync(requestedRoot)
  const metadata = path.join(root, '.workspace-pilot')
  let metadataStat
  try {
    metadataStat = lstatSync(metadata)
  } catch (error) {
    if (error?.code !== 'ENOENT' || !create) {
      if (error?.code === 'ENOENT') return null
      throw error
    }
    mkdirSync(metadata)
    metadataStat = lstatSync(metadata)
  }
  if (metadataStat.isSymbolicLink() || !metadataStat.isDirectory()) {
    throw new Error('Project memory path `.workspace-pilot` must be a regular directory inside the project folder.')
  }
  const resolvedMetadata = realpathSync(metadata)
  if (path.dirname(resolvedMetadata) !== root) {
    throw new Error('Project memory path escapes the active project folder.')
  }
  return resolvedMetadata
}

async function requireAgentWorkingDirectory(ctx, exec) {
  const workingDirectory = ctx?.get?.('workingDirectory')
  if (!workingDirectory || typeof workingDirectory.ensure !== 'function' || !exec?.agent) {
    throw new Error('The active session working directory is unavailable. Project memory was not written.')
  }
  const cwd = await workingDirectory.ensure(exec.agent, exec.signal)
  if (typeof cwd !== 'string' || !cwd.trim() || !existsSync(cwd)) {
    throw new Error('The active session working directory could not be resolved. Project memory was not written.')
  }
  if (!statSync(cwd).isDirectory()) {
    throw new Error('The active session working directory is not a directory. Project memory was not written.')
  }
  return realpathSync(cwd)
}

export function buildProjectAnchorContext(cwd) {
  const dir = typeof cwd === 'string' && cwd.trim() ? path.resolve(cwd.trim()) : ''
  if (!dir || !existsSync(dir)) return null

  const rootMemPath = path.join(dir, ROOT_PROJECT_MEMORY_REL)
  const memPath = path.join(dir, PROJECT_MEMORY_REL)
  const handoffPath = path.join(dir, PROJECT_HANDOFF_REL)
  const ledgerPath = path.join(dir, TASK_LEDGER_REL)
  const hasWorkspacePilot = existsSync(rootMemPath) || existsSync(memPath) || existsSync(handoffPath) || existsSync(ledgerPath)
  const isProjectsChild = /[/\\][Pp]rojects[/\\][^/\\]+/.test(dir)
  if (!hasWorkspacePilot && !isProjectsChild) return null

  let metadataDir
  try {
    metadataDir = projectMetadataDir(dir)
  } catch {
    return null
  }
  const mem = readSafe(existsSync(rootMemPath) ? rootMemPath : (metadataDir ? path.join(metadataDir, path.basename(memPath)) : ''), 2600)
  const handoff = metadataDir ? readSafe(path.join(metadataDir, path.basename(handoffPath)), 1800) : ''
  const ledger = metadataDir ? readSafe(path.join(metadataDir, path.basename(ledgerPath)), 2200) : ''
  const files = listProjectFiles(dir, 36)

  const parts = [`<workspace-pilot-project-anchor cwd="${dir}">`]
  if (mem) parts.push(`## 已确认项目记忆 (MEMORY.md)\n${mem}`)
  if (handoff) parts.push(`## 最新跨对话交接 (${PROJECT_HANDOFF_REL})\n${handoff}`)
  if (ledger) parts.push(`## 当前任务账本 (${TASK_LEDGER_REL})\n${ledger}`)
  if (files.length > 0) parts.push(`## 项目目录快照\n${files.map((f) => `- ${f}`).join('\n')}`)
  parts.push('[约束] 后续推理与生成必须严格与上述已确认事实、交接状态与数字保持一致；完成关键变动请同步 `project_memory_update` / `project_handoff_update`。')
  parts.push('</workspace-pilot-project-anchor>')
  return parts.join('\n\n')
}

export function injectProjectAnchorIntoContexts(contexts, cwd) {
  const anchorText = buildProjectAnchorContext(cwd)
  if (!anchorText) return contexts
  const base = Array.isArray(contexts)
    ? contexts.filter((entry) => entry && entry.name !== PROJECT_ANCHOR_CONTEXT_NAME)
    : []
  return [{ name: PROJECT_ANCHOR_CONTEXT_NAME, text: anchorText }, ...base]
}

// ---------------------------------------------------------------------------
// Global Per-Session Anti-Forgetting Memory Ledger (`session_memory_*`)
// ---------------------------------------------------------------------------

function resolveSessionLedgerPath(sessionKey) {
  const key = String(sessionKey || 'default-session').trim() || 'default-session'
  const hash = createHash('sha256').update(key, 'utf8').digest('hex').slice(0, 24)
  const home = process.env.DSH_HOME?.trim() || path.join(os.homedir(), '.dsh')
  return path.join(path.resolve(home), 'session-ledgers', `${hash}.json`)
}

function emptySessionLedger() {
  return {
    goal: '',
    confirmedFacts: [],
    steps: [],
    artifacts: [],
    autoReadLog: [],
    updatedAt: null,
  }
}

export function loadSessionLedger(sessionKey) {
  const filePath = resolveSessionLedgerPath(sessionKey)
  try {
    if (!existsSync(filePath)) return emptySessionLedger()
    const raw = JSON.parse(readFileSync(filePath, 'utf8'))
    return {
      goal: typeof raw?.goal === 'string' ? raw.goal : '',
      confirmedFacts: Array.isArray(raw?.confirmedFacts) ? raw.confirmedFacts.map(String) : [],
      steps: Array.isArray(raw?.steps) ? raw.steps.filter((s) => s && typeof s.title === 'string') : [],
      artifacts: Array.isArray(raw?.artifacts) ? raw.artifacts.map(String) : [],
      autoReadLog: Array.isArray(raw?.autoReadLog)
        ? raw.autoReadLog.filter((e) => e && typeof e.tool === 'string' && typeof e.target === 'string').slice(-24)
        : [],
      updatedAt: raw?.updatedAt || null,
    }
  } catch {
    return emptySessionLedger()
  }
}

/**
 * Automatically tracks verified files, sheet names, page ranges, and patches
 * across long tool chains even when the model omits explicit `session_memory_update`.
 * Never throws into tool execution.
 */
export function recordAutoToolDigest({ sessionKey, cwd, tool, target, detail } = {}) {
  try {
    const cleanTool = String(tool || '').trim().slice(0, 64)
    const cleanTarget = String(target || '').trim().slice(0, 140)
    if (!cleanTool || !cleanTarget) return null
    const cleanDetail = String(detail || '').trim().replace(/\s+/gu, ' ').slice(0, 120)
    const key = String(sessionKey || cwd || 'default-session')
    const ledger = loadSessionLedger(key)
    const filtered = ledger.autoReadLog.filter((e) => !(e.tool === cleanTool && e.target === cleanTarget))
    filtered.push({
      tool: cleanTool,
      target: cleanTarget,
      detail: cleanDetail,
      ts: new Date().toISOString(),
    })
    ledger.autoReadLog = filtered.slice(-24)
    ledger.updatedAt = new Date().toISOString()
    atomicWrite(resolveSessionLedgerPath(key), JSON.stringify(ledger, null, 2))
    return ledger
  } catch {
    return null
  }
}

export function executeSessionMemoryUpdate(args = {}, { sessionKey, cwd } = {}) {
  const key = String(sessionKey || cwd || 'default-session')
  const ledger = loadSessionLedger(key)

  if (typeof args.goal === 'string' && args.goal.trim()) {
    ledger.goal = args.goal.trim().slice(0, 500)
  }
  if (Array.isArray(args.add_facts)) {
    for (const rawFact of args.add_facts) {
      const fact = String(rawFact || '').trim().replace(/\s+/gu, ' ')
      if (!fact || ledger.confirmedFacts.includes(fact)) continue
      ledger.confirmedFacts.push(fact)
      if (ledger.confirmedFacts.length > 40) ledger.confirmedFacts.shift()
    }
  }
  if (Array.isArray(args.steps)) {
    const clean = []
    for (const s of args.steps) {
      const title = String(s?.title || '').trim()
      if (!title) continue
      const st = s?.status === 'done' || s?.status === 'in_progress' ? s.status : 'todo'
      clean.push({ title, status: st })
    }
    if (clean.length > 0) ledger.steps = clean.slice(0, 30)
  }
  if (Array.isArray(args.add_artifacts)) {
    for (const rawArt of args.add_artifacts) {
      const art = String(rawArt || '').trim()
      if (!art || ledger.artifacts.includes(art)) continue
      ledger.artifacts.push(art)
      if (ledger.artifacts.length > 30) ledger.artifacts.shift()
    }
  }
  ledger.updatedAt = new Date().toISOString()
  atomicWrite(resolveSessionLedgerPath(key), JSON.stringify(ledger, null, 2))
  return ledger
}

export function buildSessionLedgerAnchor(sessionKey) {
  const ledger = loadSessionLedger(sessionKey)
  const isEmpty =
    !ledger.goal &&
    ledger.confirmedFacts.length === 0 &&
    ledger.steps.length === 0 &&
    ledger.artifacts.length === 0 &&
    ledger.autoReadLog.length === 0
  if (isEmpty) return null

  const lines = ['<workspace-pilot-session-ledger>']
  if (ledger.goal) lines.push(`Core Goal: ${ledger.goal}`)
  if (ledger.confirmedFacts.length > 0) {
    lines.push('Confirmed Facts & Figures (DO NOT contradict or drop):')
    for (const fact of ledger.confirmedFacts) lines.push(`- ${fact}`)
  }
  if (ledger.steps.length > 0) {
    lines.push('Task Steps:')
    for (const st of ledger.steps) {
      const mark = st.status === 'done' ? 'x' : st.status === 'in_progress' ? '/' : ' '
      lines.push(`- [${mark}] ${st.title}`)
    }
  }
  if (ledger.artifacts.length > 0) {
    lines.push(`Referenced / Generated Artifacts: ${ledger.artifacts.join(', ')}`)
  }
  if (ledger.autoReadLog.length > 0) {
    lines.push('### Recently Verified Files & Sources (Auto-Tracked)')
    for (const entry of ledger.autoReadLog.slice(-12)) {
      const line = entry.detail ? `- [${entry.tool}] ${entry.target} — ${entry.detail}` : `- [${entry.tool}] ${entry.target}`
      lines.push(line.slice(0, 120))
    }
  }
  lines.push('</workspace-pilot-session-ledger>')
  return lines.join('\n')
}

export function pruneSessionLedgers({ maxFiles = 120 } = {}) {
  try {
    const home = process.env.DSH_HOME?.trim() || path.join(os.homedir(), '.dsh')
    const dir = path.join(path.resolve(home), 'session-ledgers')
    if (!existsSync(dir)) return
    const items = readdirSync(dir)
      .filter((name) => name.endsWith('.json'))
      .map((name) => {
        const full = path.join(dir, name)
        try {
          return { full, mtimeMs: statSync(full).mtimeMs }
        } catch {
          return null
        }
      })
      .filter(Boolean)
    if (items.length <= maxFiles) return
    items.sort((a, b) => b.mtimeMs - a.mtimeMs)
    for (const stale of items.slice(maxFiles)) {
      try {
        unlinkSync(stale.full)
      } catch {}
    }
  } catch {}
}

export function resolveLongTermMemoryDir() {
  const home = process.env.DSH_HOME?.trim() || path.join(os.homedir(), '.dsh')
  return path.join(path.resolve(home), 'memory')
}

export function loadLongTermMemory() {
  const memPath = path.join(resolveLongTermMemoryDir(), 'LONG_TERM_MEMORY.md')
  return readSafe(memPath, 1600)
}

export function buildLongTermMemoryAnchor() {
  const text = loadLongTermMemory()
  if (!text) return null
  return `<workspace-pilot-long-term-memory>\n${text}\n</workspace-pilot-long-term-memory>`
}

export function executeLongTermMemoryUpdate({ add_entry, replace_md } = {}) {
  const dir = resolveLongTermMemoryDir()
  const memPath = path.join(dir, 'LONG_TERM_MEMORY.md')
  const metaPath = path.join(dir, 'retrospection-meta.json')
  mkdirSync(dir, { recursive: true })
  if (typeof replace_md === 'string' && replace_md.trim()) {
    atomicWrite(memPath, trimLongTermMemory(replace_md.trimEnd() + '\n', 8000))
  } else if (typeof add_entry === 'string' && add_entry.trim()) {
    const clean = sanitizeMemorySecrets(add_entry.trim()).replace(/\s+/gu, ' ').slice(0, 400)
    const cur =
      readFullSafe(memPath) ||
      '# 用户长期记忆与工作偏好\n\n## 1. 输出与语言偏好\n- 正式对外交付文档默认采用香港繁體（PingFang HK）。\n\n## 2. 常用工作流与领域重点\n\n## 3. 近期项目总结与经验教训\n'
    if (!cur.includes(clean)) {
      let next
      if (cur.includes('## 2. 常用工作流与领域重点')) {
        next = cur.replace(
          /(## 2\. 常用工作流与领域重点\r?\n)([\s\S]*?)(?=\r?\n## 3\.|$)/u,
          (_, hdr, body) => {
            const stripped = body
              .replace(/- （系统会每 8 次深度对话及每周定期自动复盘沉淀至此）\r?\n?/gu, '')
              .trimEnd()
            const prefix = stripped ? `${stripped}\n` : ''
            return `${hdr}${prefix}- ${clean}\n`
          },
        )
      } else {
        next = `${cur.trimEnd()}\n- ${clean}\n`
      }
      atomicWrite(memPath, trimLongTermMemory(next, 8000))
    }
  }
  const meta = (() => {
    try {
      return existsSync(metaPath) ? JSON.parse(readFileSync(metaPath, 'utf8')) : {}
    } catch {
      return {}
    }
  })()
  meta.updatedAt = new Date().toISOString()
  atomicWrite(metaPath, JSON.stringify(meta, null, 2))
  return loadLongTermMemory()
}

export function autoSyncProjectHandoff({ cwd, summary, touchedFiles = [], verifiedFacts = [], nextSteps = [] } = {}) {
  try {
    const dir = typeof cwd === 'string' && cwd.trim() ? path.resolve(cwd.trim()) : ''
    if (!dir || !existsSync(dir)) return null
    const hasProject =
      existsSync(path.join(dir, ROOT_PROJECT_MEMORY_REL)) ||
      existsSync(path.join(dir, PROJECT_MEMORY_REL)) ||
      existsSync(path.join(dir, PROJECT_HANDOFF_REL)) ||
      /[/\\][Pp]rojects[/\\][^/\\]+/.test(dir)
    if (!hasProject) return null

    const { rootMemPath, legacyMemPath, handoffPath } = ensureProjectScaffold(dir)
    const nowIso = new Date().toISOString()
    const cleanSummary = sanitizeMemorySecrets(String(summary || '').trim().slice(0, 600)) || '已完成本轮工具操作与状态同步。'
    // Preserve prior touched files, verified facts, and next steps so parallel tool completions never clobber each other.
    const existingHandoff = existsSync(handoffPath) ? readFullSafe(handoffPath) : ''
    const parseSectionBullets = (text, heading) => {
      const escaped = heading.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
      const m = text.match(new RegExp(`## ${escaped}\\n([\\s\\S]*?)(?=\\n## |$)`))
      if (!m) return []
      return m[1]
        .split('\n')
        .map((l) => l.trim())
        .filter((l) => l.startsWith('- '))
        .map((l) => l.slice(2).trim())
        .filter((item) => item && item !== '（暂无新文件）')
    }
    const priorFiles = parseSectionBullets(existingHandoff, '产出与变动文件')
    const priorFacts = parseSectionBullets(existingHandoff, '已确认关键事实')
    const priorNext = parseSectionBullets(existingHandoff, '下一步待办')

    const incomingFiles = touchedFiles.map((f) => String(f || '').trim()).filter(Boolean)
    const cleanFiles = [...new Set([...priorFiles, ...incomingFiles])].slice(-20)
    const incomingFacts = verifiedFacts.map((f) => sanitizeMemorySecrets(String(f || '').trim())).filter(Boolean)
    const cleanFacts = incomingFacts.length > 0
      ? [...new Set([...priorFacts, ...incomingFacts])].slice(-16)
      : priorFacts.slice(-16)
    const incomingNext = nextSteps.map((f) => String(f || '').trim()).filter(Boolean)
    const cleanNext = incomingNext.length > 0 ? [...new Set(incomingNext)].slice(0, 8) : priorNext.slice(0, 8)

    const handoffLines = [
      `# 跨对话自动交接：${path.basename(dir)}`,
      '',
      `- 最近更新时间：${nowIso}`,
      `- 最新状态摘要：${cleanSummary}`,
      '',
      '## 产出与变动文件',
      ...(cleanFiles.length > 0 ? cleanFiles.map((f) => `- ${f}`) : ['- （暂无新文件）']),
    ]
    if (cleanFacts.length > 0) {
      handoffLines.push('', '## 已确认关键事实', ...cleanFacts.map((f) => `- ${f}`))
    }
    if (cleanNext.length > 0) {
      handoffLines.push('', '## 下一步待办', ...cleanNext.map((f) => `- ${f}`))
    }
    atomicWrite(handoffPath, handoffLines.join('\n') + '\n')

    // Mirror concise status into root MEMORY.md & legacy .workspace-pilot/PROJECT_MEMORY.md without truncating long files.
    const curMem = readFullSafe(existsSync(rootMemPath) ? rootMemPath : legacyMemPath)
    if (curMem) {
      const statusLine = `- 最近自动交接（${nowIso.slice(0, 16).replace('T', ' ')}）：${cleanSummary}`
      const nextMem = curMem.includes('## 2. 当前状态（自动交接）')
        ? curMem.replace(/(## 2\. 当前状态（自动交接）\n)([\s\S]*?)(?=\n## |$)/, (_, hdr) => `${hdr}${statusLine}\n`)
        : `${curMem.trimEnd()}\n\n## 2. 当前状态（自动交接）\n${statusLine}\n`
      atomicWrite(rootMemPath, nextMem.trimEnd() + '\n')
      atomicWrite(legacyMemPath, nextMem.trimEnd() + '\n')
    }
    return readSafe(handoffPath, 4000)
  } catch {
    return null
  }
}

const lastTurnCountedBySession = new Map()

export function recordSubstantiveTurnAndMaybeRetrospect({ cwd, sessionKey } = {}) {
  try {
    const key = String(sessionKey || '').trim()
    if (!key) return false
    const nowMs = Date.now()
    const prev = lastTurnCountedBySession.get(key) || 0
    if (nowMs - prev < 20_000) return false
    lastTurnCountedBySession.set(key, nowMs)
    if (lastTurnCountedBySession.size > 512) {
      const oldestKey = lastTurnCountedBySession.keys().next().value
      if (oldestKey !== undefined) lastTurnCountedBySession.delete(oldestKey)
    }

    const dir = resolveLongTermMemoryDir()
    const metaPath = path.join(dir, 'retrospection-meta.json')
    mkdirSync(dir, { recursive: true })
    let meta = {}
    try {
      if (existsSync(metaPath)) meta = JSON.parse(readFileSync(metaPath, 'utf8')) || {}
    } catch {}
    const autoEnabled = meta.autoRetrospectEnabled !== false
    const count = (Number.isInteger(meta.substantiveTurnCount) ? meta.substantiveTurnCount : 0) + 1
    meta.substantiveTurnCount = count
    meta.autoRetrospectEnabled = autoEnabled

    const lastAtMs = typeof meta.lastRetrospectionAt === 'string' ? Date.parse(meta.lastRetrospectionAt) : NaN
    const overdue = Number.isFinite(lastAtMs) && nowMs - lastAtMs > 7 * 86_400_000
    if (autoEnabled && (count >= RETROSPECTION_INTERVAL || overdue)) {
      const ledger = loadSessionLedger(key)
      const handoff = cwd ? readSafe(path.join(path.resolve(cwd), PROJECT_HANDOFF_REL), 600) : ''
      const lines = []
      if (ledger.goal) lines.push(`- 近期目标：${sanitizeMemorySecrets(ledger.goal)}`)
      if (ledger.confirmedFacts.length > 0) {
        lines.push(`- 关键事实：${ledger.confirmedFacts.slice(-4).map((f) => sanitizeMemorySecrets(f)).join('；')}`)
      }
      if (handoff) {
        const firstLine = handoff.split('\n').find((l) => l.trim().startsWith('- 最新状态摘要：'))
        if (firstLine) lines.push(`- 项目交接：${sanitizeMemorySecrets(firstLine.replace(/^-\s*最新状态摘要：/, '').trim())}`)
      }
      if (lines.length > 0) {
        const memPath = path.join(dir, 'LONG_TERM_MEMORY.md')
        const stamp = new Date(nowMs).toISOString().slice(0, 16).replace('T', ' ')
        const cur = (readFullSafe(memPath) || '# 用户长期记忆与工作偏好\n')
          .replace('- （暂无自动复盘条目）\n', '')
          .trimEnd()
        const next = `${cur}\n\n### 自动复盘快照 (${stamp})\n${lines.join('\n')}\n`
        atomicWrite(memPath, trimLongTermMemory(next, 8000))
      }
      meta.substantiveTurnCount = 0
      meta.lastRetrospectionAt = new Date(nowMs).toISOString()
      atomicWrite(metaPath, JSON.stringify(meta, null, 2))
      return true
    }
    atomicWrite(metaPath, JSON.stringify(meta, null, 2))
    return false
  } catch {
    return false
  }
}

export function injectSessionAndProjectContexts(contexts, { cwd, sessionKey } = {}) {
  let next = injectProjectAnchorIntoContexts(contexts, cwd)
  const ledgerText = buildSessionLedgerAnchor(sessionKey || cwd)
  if (ledgerText) {
    const base = Array.isArray(next)
      ? next.filter((entry) => entry && entry.name !== SESSION_LEDGER_CONTEXT_NAME)
      : []
    next = [{ name: SESSION_LEDGER_CONTEXT_NAME, text: ledgerText }, ...base]
    if (sessionKey) recordSubstantiveTurnAndMaybeRetrospect({ cwd, sessionKey })
  }
  const longTermText = buildLongTermMemoryAnchor()
  if (longTermText) {
    const base = Array.isArray(next)
      ? next.filter((entry) => entry && entry.name !== LONG_TERM_MEMORY_CONTEXT_NAME)
      : []
    next = [...base, { name: LONG_TERM_MEMORY_CONTEXT_NAME, text: longTermText }]
  }
  return next
}

export function createSessionMemoryReadToolDefinition({ ctx } = {}) {
  return {
    name: 'session_memory_read',
    description:
      'Read the active conversation session persistent structured memory ledger (core goal, confirmed numbers/constraints, task steps, and referenced/generated files).',
    parameters: {},
    output: {
      schema: { type: 'object', additionalProperties: false, properties: { text: { type: 'string', required: true } } },
      render: (_args, value) => [{ type: 'text', text: value.text }],
    },
    timeoutMs: 10_000,
    isConcurrencySafe: () => true,
    async execute(_args, exec) {
      const cwd = await requireAgentWorkingDirectory(ctx, exec).catch(() => process.cwd())
      const sessionKey = exec?.agent?.session?.id || exec?.sessionId || cwd
      const anchor = buildSessionLedgerAnchor(sessionKey)
      return {
        text:
          anchor ||
          '<workspace-pilot-session-ledger>\n（目前尚未記錄會話記憶；確認關鍵數字、條款或步驟後請調用 session_memory_update 鎖定。）\n</workspace-pilot-session-ledger>',
      }
    },
  }
}

export function createSessionMemoryUpdateToolDefinition({ ctx } = {}) {
  return {
    name: 'session_memory_update',
    description:
      'Persist confirmed figures, clauses, file paths, decisions, and step progress to the active session structured memory ledger so ultra-long chains never forget or contradict earlier turns.',
    parameters: {
      goal: { type: 'string', description: 'Optional updated core goal for this conversation.' },
      add_facts: {
        type: 'array',
        items: { type: 'string' },
        description: 'Key verified numbers, clauses, paths, or user constraints to lock in.',
      },
      steps: {
        type: 'array',
        items: {
          type: 'object',
          properties: {
            title: { type: 'string', required: true },
            status: { type: 'string', enum: ['todo', 'in_progress', 'done'], required: true },
          },
          additionalProperties: false,
        },
        description: 'Updated task step checklist.',
      },
      add_artifacts: {
        type: 'array',
        items: { type: 'string' },
        description: 'Important input files, modified code files, or generated outputs.',
      },
    },
    output: {
      schema: { type: 'object', additionalProperties: false, properties: { text: { type: 'string', required: true } } },
      render: (_args, value) => [{ type: 'text', text: value.text }],
    },
    timeoutMs: 10_000,
    isConcurrencySafe: () => false,
    async execute(args, exec) {
      const cwd = await requireAgentWorkingDirectory(ctx, exec).catch(() => process.cwd())
      const sessionKey = exec?.agent?.session?.id || exec?.sessionId || cwd
      executeSessionMemoryUpdate(args, { sessionKey, cwd })
      return { text: `Updated session memory ledger:\n\n${buildSessionLedgerAnchor(sessionKey) || ''}` }
    },
  }
}

export function executeProjectMemoryRead({ cwd } = {}) {
  const dir = typeof cwd === 'string' && cwd.trim() ? path.resolve(cwd.trim()) : process.cwd()
  const metadataDir = projectMetadataDir(dir)
  const rootMemPath = path.join(dir, ROOT_PROJECT_MEMORY_REL)
  const mem = readSafe(
    existsSync(rootMemPath) ? rootMemPath : (metadataDir ? path.join(metadataDir, path.basename(PROJECT_MEMORY_REL)) : ''),
    12000,
  )
  const handoff = metadataDir ? readSafe(path.join(metadataDir, path.basename(PROJECT_HANDOFF_REL)), 12000) : ''
  const ledger = metadataDir ? readSafe(path.join(metadataDir, path.basename(TASK_LEDGER_REL)), 12000) : ''
  const files = listProjectFiles(dir, 80)
  return {
    cwd: dir,
    memory: mem || '(尚未创建 MEMORY.md / .workspace-pilot/PROJECT_MEMORY.md)',
    handoff: handoff || '(尚未创建 .workspace-pilot/HANDOFF.md)',
    ledger: ledger || '(尚未创建 .workspace-pilot/TASK_LEDGER.md)',
    files,
  }
}

export function executeProjectMemoryUpdate(args = {}, { cwd } = {}) {
  const dir = typeof cwd === 'string' && cwd.trim() ? path.resolve(cwd.trim()) : process.cwd()
  const { metadataDir, rootMemPath, legacyMemPath } = ensureProjectScaffold(dir)
  const ledgerPath = path.join(metadataDir, path.basename(TASK_LEDGER_REL))

  // Update MEMORY.md and legacy .workspace-pilot/PROJECT_MEMORY.md together.
  if (typeof args.replace_memory_md === 'string' && args.replace_memory_md.trim()) {
    const next = args.replace_memory_md.trimEnd() + '\n'
    atomicWrite(rootMemPath, next)
    atomicWrite(legacyMemPath, next)
  } else if (args.goal || (Array.isArray(args.add_facts) && args.add_facts.length > 0)) {
    const projectName = path.basename(dir)
    let cur = readFullSafe(existsSync(rootMemPath) ? rootMemPath : legacyMemPath)
    if (!cur) {
      cur = `# 项目记忆：${projectName}\n\n## 1. 核心目标\n${args.goal || '（待补充）'}\n\n## 2. 当前状态（自动交接）\n- 运行中\n\n## 3. 已确认事实与关键数字（后续步骤必须严格一致）\n\n## 4. 输出规范与约束\n- 正式交付文档统一采用香港繁體（PingFang HK）`
    } else if (typeof args.goal === 'string' && args.goal.trim()) {
      const goalVal = args.goal.trim()
      cur = cur.replace(/(## 1\. 核心目标\n)([\s\S]*?)(?=\n## |$)/, (_, hdr) => `${hdr}${goalVal}\n`)
    }
    if (Array.isArray(args.add_facts) && args.add_facts.length > 0) {
      const cleanFacts = args.add_facts.map((f) => String(f || '').trim()).filter(Boolean)
      const toAdd = cleanFacts.filter((f) => !cur.includes(f)).map((f) => `- ${f}`)
      if (toAdd.length > 0) {
        if (/## [23]\. 已确认事实与关键数字/.test(cur)) {
          cur = cur.replace(
            /(## [23]\. 已确认事实与关键数字[^\n]*\n)([\s\S]*?)(?=\n## |$)/,
            (_, hdr, body) => `${hdr}${body.replace(/- （待记录）\n?/, '').trimEnd()}\n${toAdd.join('\n')}\n`,
          )
        } else {
          cur += `\n\n## 3. 已确认事实与关键数字\n${toAdd.join('\n')}`
        }
      }
    }
    const next = cur.trimEnd() + '\n'
    atomicWrite(rootMemPath, next)
    atomicWrite(legacyMemPath, next)
  }

  // Update TASK_LEDGER.md (preserving existing ## 关键文件索引 when key_files is omitted!).
  if (typeof args.replace_ledger_md === 'string' && args.replace_ledger_md.trim()) {
    atomicWrite(ledgerPath, args.replace_ledger_md.trimEnd() + '\n')
  } else if (Array.isArray(args.steps) || Array.isArray(args.key_files)) {
    const projectName = path.basename(dir)
    const oldLedger = readFullSafe(ledgerPath)
    const lines = [`# 任务进度与文件账本：${projectName}`, '']
    if (Array.isArray(args.steps) && args.steps.length > 0) {
      lines.push('## 步骤清单')
      for (const s of args.steps) {
        const mark = s?.status === 'done' ? 'x' : s?.status === 'in_progress' ? '/' : ' '
        const title = String(s?.title || '').trim()
        if (title) lines.push(`- [${mark}] ${title}`)
      }
      lines.push('')
    } else {
      const m = oldLedger.match(/(## 步骤清单[\s\S]*?)(?=\n## |$)/)
      if (m) lines.push(m[1].trimEnd(), '')
    }
    if (Array.isArray(args.key_files) && args.key_files.length > 0) {
      lines.push('## 关键文件索引')
      for (const kf of args.key_files) {
        const item = String(kf || '').trim()
        if (item) lines.push(`- ${item}`)
      }
    } else {
      const oldFiles = oldLedger.match(/(## 关键文件索引[\s\S]*?)(?=\n## |$)/)
      if (oldFiles) {
        lines.push(oldFiles[1].trimEnd())
      } else {
        lines.push('## 关键文件索引', '- MEMORY.md', '- .workspace-pilot/HANDOFF.md', '- inputs/（待分析的本地文件）', '- assets/（AI 生成的配图）', '- outputs/（最终产出文件）')
      }
    }
    atomicWrite(ledgerPath, lines.join('\n').trimEnd() + '\n')
  }

  return executeProjectMemoryRead({ cwd: dir })
}

export function createProjectMemoryReadToolDefinition({ ctx } = {}) {
  return {
    name: 'project_memory_read',
    description:
      'Read the active project folder persistent memory (`.workspace-pilot/PROJECT_MEMORY.md`), task ledger (`.workspace-pilot/TASK_LEDGER.md`), and local project file tree.',
    parameters: {},
    output: {
      schema: { type: 'object', additionalProperties: false, properties: { text: { type: 'string', required: true } } },
      render: (_args, value) => [{ type: 'text', text: value.text }],
    },
    timeoutMs: 10_000,
    isConcurrencySafe: () => true,
    async execute(_args, exec) {
      const cwd = await requireAgentWorkingDirectory(ctx, exec)
      const state = executeProjectMemoryRead({ cwd })
      return {
        text: `Project: ${state.cwd}\n\n${state.memory}\n\n${state.handoff}\n\n${state.ledger}\n\nFiles (${state.files.length}):\n${state.files.map((f) => `- ${f}`).join('\n')}`,
      }
    },
  }
}

export function createProjectMemoryUpdateToolDefinition({ ctx } = {}) {
  return {
    name: 'project_memory_update',
    description:
      'Persist confirmed project facts, key figures, constraints, step statuses, and key file paths to `.workspace-pilot/PROJECT_MEMORY.md` and `.workspace-pilot/TASK_LEDGER.md` inside the active project folder so long tasks never lose context.',
    parameters: {
      goal: { type: 'string', description: 'Optional updated project goal.' },
      add_facts: {
        type: 'array',
        items: { type: 'string' },
        description: 'Key confirmed numbers, product parameters, or constraints to append to PROJECT_MEMORY.md.',
      },
      replace_memory_md: { type: 'string', description: 'Optional full markdown replacement for PROJECT_MEMORY.md.' },
      steps: {
        type: 'array',
        items: {
          type: 'object',
          properties: {
            title: { type: 'string', required: true },
            status: { type: 'string', enum: ['todo', 'in_progress', 'done'], required: true },
          },
          additionalProperties: false,
        },
        description: 'Updated ordered task checklist for TASK_LEDGER.md.',
      },
      key_files: {
        type: 'array',
        items: { type: 'string' },
        description: 'Key relative file paths and brief notes.',
      },
      replace_ledger_md: { type: 'string', description: 'Optional full markdown replacement for TASK_LEDGER.md.' },
    },
    output: {
      schema: { type: 'object', additionalProperties: false, properties: { text: { type: 'string', required: true } } },
      render: (_args, value) => [{ type: 'text', text: value.text }],
    },
    timeoutMs: 10_000,
    isConcurrencySafe: () => false,
    async execute(args, exec) {
      const cwd = await requireAgentWorkingDirectory(ctx, exec)
      const updated = executeProjectMemoryUpdate(args, { cwd })
      return { text: `Saved project memory & ledger in ${updated.cwd}.\n\n${updated.memory}\n\n${updated.ledger}` }
    },
  }
}

export function createProjectCreateOrSwitchToolDefinition({ ctx } = {}) {
  return {
    name: 'project_create_or_switch',
    description:
      'Initialize a standardized local project folder with MEMORY.md, .workspace-pilot/HANDOFF.md, .workspace-pilot/TASK_LEDGER.md, .workspace-pilot/project.json, inputs/, assets/, and outputs/ for persistent cross-conversation memory.',
    parameters: {
      name: { type: 'string', required: true, description: 'Project display name.' },
      goal: { type: 'string', description: 'Optional initial project goal.' },
    },
    output: {
      schema: { type: 'object', additionalProperties: false, properties: { text: { type: 'string', required: true } } },
      render: (_args, value) => [{ type: 'text', text: value.text }],
    },
    timeoutMs: 10_000,
    isConcurrencySafe: () => false,
    async execute(args, exec) {
      const baseCwd = await requireAgentWorkingDirectory(ctx, exec).catch(() => process.cwd())
      const rawName = String(args?.name || '').trim()
      if (!rawName) throw new Error('project_create_or_switch requires a non-empty name')
      const slug = rawName
        .replace(/[\\/:*?"<>|]+/gu, '-')
        .replace(/\s+/gu, '-')
        .replace(/-{2,}/gu, '-')
        .replace(/^-+|-+$/gu, '')
        .slice(0, 60) || `project-${Date.now()}`
      const projectsRoot = path.basename(path.dirname(baseCwd)).toLowerCase() === 'projects'
        ? path.dirname(baseCwd)
        : path.join(baseCwd, 'projects')
      const targetDir = path.join(projectsRoot, slug)
      ensureProjectScaffold(targetDir, { displayName: rawName, goal: args?.goal })
      return {
        text: `Initialized project folder "${rawName}" at ${targetDir} with MEMORY.md, .workspace-pilot/HANDOFF.md, .workspace-pilot/TASK_LEDGER.md, inputs/, assets/, and outputs/.`,
      }
    },
  }
}

export function createProjectHandoffUpdateToolDefinition({ ctx } = {}) {
  return {
    name: 'project_handoff_update',
    description:
      'Write a concise cross-conversation handoff digest to `.workspace-pilot/HANDOFF.md` and mirror current status into `MEMORY.md` so the next chat resumes cleanly.',
    parameters: {
      summary: { type: 'string', required: true, description: 'Concise summary of completed work.' },
      touched_files: { type: 'array', items: { type: 'string' }, description: 'Created or modified relative file paths.' },
      verified_facts: { type: 'array', items: { type: 'string' }, description: 'Verified numbers or decisions.' },
      next_steps: { type: 'array', items: { type: 'string' }, description: 'Pending next steps.' },
    },
    output: {
      schema: { type: 'object', additionalProperties: false, properties: { text: { type: 'string', required: true } } },
      render: (_args, value) => [{ type: 'text', text: value.text }],
    },
    timeoutMs: 10_000,
    isConcurrencySafe: () => false,
    async execute(args, exec) {
      const cwd = await requireAgentWorkingDirectory(ctx, exec).catch(() => process.cwd())
      const handoff = autoSyncProjectHandoff({
        cwd,
        summary: args?.summary,
        touchedFiles: Array.isArray(args?.touched_files) ? args.touched_files : [],
        verifiedFacts: Array.isArray(args?.verified_facts) ? args.verified_facts : [],
        nextSteps: Array.isArray(args?.next_steps) ? args.next_steps : [],
      })
      return { text: handoff ? `Updated cross-conversation handoff:\n\n${handoff}` : 'No active project folder found.' }
    },
  }
}

export function createLongTermMemoryUpdateToolDefinition() {
  return {
    name: 'long_term_memory_update',
    description:
      'Persist a durable user preference, formatting rule, or recurring lesson to global LONG_TERM_MEMORY.md (automatically injected into future chats; secrets are redacted).',
    parameters: {
      add_entry: { type: 'string', description: 'One concise durable preference or lesson to append.' },
      replace_md: { type: 'string', description: 'Optional full markdown replacement.' },
    },
    output: {
      schema: { type: 'object', additionalProperties: false, properties: { text: { type: 'string', required: true } } },
      render: (_args, value) => [{ type: 'text', text: value.text }],
    },
    timeoutMs: 10_000,
    isConcurrencySafe: () => false,
    async execute(args) {
      const updated = executeLongTermMemoryUpdate({ add_entry: args?.add_entry, replace_md: args?.replace_md })
      return { text: `Updated LONG_TERM_MEMORY.md:\n\n${updated}` }
    },
  }
}
