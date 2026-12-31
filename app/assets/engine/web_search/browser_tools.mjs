// SPDX-License-Identifier: MIT
//
// Workspace Pilot built-in Agent Browser tools (`browser_open`, `browser_read`,
// `browser_click`, `browser_scroll`, `browser_show`).
//
// Drives Workspace Pilot's embedded WebView (via the loopback AgentBrowserPlugin bridge)
// so AI webpage inspection, JS-rendered pages, and user takeovers happen 100%
// inside Workspace Pilot without ever launching an external phone/tablet browser.

import fs from 'node:fs'
import path from 'node:path'

export const BROWSER_TOOLS_SYSTEM_PROMPT = `Built-in AI Browser Policy:
- Workspace Pilot includes an embedded browser dedicated exclusively to you (\`browser_open\`, \`browser_read\`, \`browser_click\`, \`browser_type\`, \`browser_scroll\`, \`browser_back\`, \`browser_request_user\`).
- Whenever the user gives you a URL or asks you to find info/check a site/log in, operate these built-in browser tools directly instead of asking them to open Chrome.
- Never fill passwords/OTPs automatically or bypass CAPTCHAs/login walls; call \`browser_request_user\` with a clear instruction so the user can log in via the in-app assistance sheet and hand control back to you.`

function isPrivateIpv4Octets(a, b, c, d) {
  if ([a, b, c, d].some((n) => !Number.isInteger(n) || n < 0 || n > 255)) return true
  if (a === 0 || a === 10 || a === 127) return true
  if (a === 100 && b >= 64 && b <= 127) return true // RFC 6598 CGNAT / Tailscale
  if (a === 169 && b === 254) return true // Link-local
  if (a === 172 && b >= 16 && b <= 31) return true
  if (a === 192 && b === 168) return true
  if (a === 192 && b === 0 && (c === 0 || c === 2)) return true
  if (a === 198 && (b === 18 || b === 19 || (b === 51 && c === 100))) return true
  if (a === 203 && b === 0 && c === 113) return true
  if (a >= 224) return true // Multicast / reserved / broadcast
  return false
}

function parseIpv6Groups(rawAddr) {
  let addr = rawAddr
  // Convert optional trailing dotted-quad IPv4 into two 16-bit hex groups.
  const v4Tail = addr.match(/^(.*:)(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/u)
  if (v4Tail) {
    const a = Number(v4Tail[2])
    const b = Number(v4Tail[3])
    const c = Number(v4Tail[4])
    const d = Number(v4Tail[5])
    if ([a, b, c, d].some((n) => !Number.isInteger(n) || n < 0 || n > 255)) return null
    addr = `${v4Tail[1]}${((a << 8) | b).toString(16)}:${((c << 8) | d).toString(16)}`
  }
  const halves = addr.split('::')
  if (halves.length > 2) return null
  const left = halves[0] ? halves[0].split(':') : []
  const right = halves.length === 2 && halves[1] ? halves[1].split(':') : []
  if (halves.length === 1 && left.length !== 8) return null
  if (halves.length === 2 && left.length + right.length > 7) return null
  const zeros = halves.length === 2 ? Array(8 - left.length - right.length).fill('0') : []
  const full = [...left, ...zeros, ...right]
  if (full.length !== 8) return null
  const groups = []
  for (const part of full) {
    if (!/^[0-9a-f]{1,4}$/iu.test(part)) return null
    groups.push(Number.parseInt(part, 16))
  }
  return groups
}

function isPrivateIpv6(rawAddr) {
  const groups = parseIpv6Groups(rawAddr)
  if (!groups) return true
  const [g0, g1, g2, g3, g4, g5, g6, g7] = groups
  if (groups.every((g) => g === 0)) return true // ::
  if (g0 === 0 && g1 === 0 && g2 === 0 && g3 === 0 && g4 === 0 && g5 === 0 && g6 === 0 && g7 === 1) return true // ::1
  if ((g0 & 0xffc0) === 0xfe80) return true // fe80::/10 link-local
  if ((g0 & 0xfe00) === 0xfc00) return true // fc00::/7 unique local
  if ((g0 & 0xff00) === 0xff00) return true // ff00::/8 multicast
  if (g0 === 0x2001 && g1 === 0x0db8) return true // 2001:db8::/32 documentation
  if (g0 === 0x0064 && g1 === 0xff9b && ((g2 === 0 && g3 === 0 && g4 === 0 && g5 === 0) || g2 === 1)) {
    return true // 64:ff9b::/96 & 64:ff9b:1::/48 NAT64
  }
  if (g0 === 0 && g1 === 0 && g2 === 0 && g3 === 0 && g4 === 0 && (g5 === 0xffff || g5 === 0)) {
    return isPrivateIpv4Octets(g6 >> 8, g6 & 0xff, g7 >> 8, g7 & 0xff)
  }
  if (g0 === 0 && g1 === 0 && g2 === 0 && g3 === 0 && g4 === 0xffff && g5 === 0) {
    return isPrivateIpv4Octets(g6 >> 8, g6 & 0xff, g7 >> 8, g7 & 0xff) // RFC 2765 IPv4-translated
  }
  if (g0 === 0x2002) {
    return isPrivateIpv4Octets(g1 >> 8, g1 & 0xff, g2 >> 8, g2 & 0xff) // 6to4
  }
  return false
}

export function isAllowedBrowserUrl(raw) {
  if (typeof raw !== 'string' || raw.trim().length === 0) return false
  let parsed
  try {
    parsed = new URL(raw.trim())
  } catch {
    return false
  }
  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return false
  const rawHost = parsed.hostname.toLowerCase()
  if (!rawHost) return false

  if (rawHost.startsWith('[') && rawHost.endsWith(']')) {
    return !isPrivateIpv6(rawHost.slice(1, -1))
  }

  const host = rawHost.replace(/\.+$/u, '')
  if (!host) return false
  if (host === 'localhost' || host.endsWith('.localhost') || host.endsWith('.local') || host.endsWith('.internal')) {
    return false
  }
  if (/^\d+$/u.test(host) || /^0x[0-9a-f]+$/iu.test(host)) {
    return false
  }
  const v4 = host.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/u)
  if (v4) {
    return !isPrivateIpv4Octets(Number(v4[1]), Number(v4[2]), Number(v4[3]), Number(v4[4]))
  }
  if (/^[0-9.xabcdef]+$/iu.test(host) && !/[g-z]/iu.test(host) && /^\d/.test(host)) {
    return false
  }
  return true
}

export function resolveAgentBrowserConfig(env = process.env) {
  const candidates = [
    env.WORKSPACE_PILOT_AGENT_BROWSER_CONFIG,
    env.DSH_HOME ? path.join(env.DSH_HOME, 'dsh-app', 'agent-browser.json') : null,
    '/root/.dsh/dsh-app/agent-browser.json',
  ].filter(Boolean)

  for (const filePath of candidates) {
    try {
      if (!fs.existsSync(filePath)) continue
      const parsed = JSON.parse(fs.readFileSync(filePath, 'utf8'))
      if (parsed && Number.isInteger(parsed.port) && parsed.port > 0 && typeof parsed.token === 'string' && parsed.token.length > 0) {
        return { port: parsed.port, token: parsed.token, filePath }
      }
    } catch {
      // Try next candidate.
    }
  }
  return null
}

async function callAgentBrowser(
  endpoint,
  payload,
  { fetchImpl = globalThis.fetch, configResolver = resolveAgentBrowserConfig, signal, timeoutMs = 28_000 } = {},
) {
  const cfg = configResolver()
  if (!cfg) {
    throw new Error('内置浏览器桥接未就绪，请稍候重试或改用 web_fetch。')
  }
  const reqSignal = signal
    ? AbortSignal.any([signal, AbortSignal.timeout(timeoutMs)])
    : AbortSignal.timeout(timeoutMs)
  const resp = await fetchImpl(`http://127.0.0.1:${cfg.port}${endpoint}`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      authorization: `Bearer ${cfg.token}`,
    },
    body: JSON.stringify(payload ?? {}),
    signal: reqSignal,
  })
  const data = await resp.json().catch(() => ({}))
  if (!resp.ok || data.error) {
    throw new Error(data.error || `内置浏览器调用失败 (HTTP ${resp.status})`)
  }
  return data
}

function formatSnapshot(snap) {
  const lines = []
  if (snap.title) lines.push(`标题: ${snap.title}`)
  if (snap.url) lines.push(`网址: ${snap.url}`)
  if (snap.text) {
    lines.push('')
    lines.push(snap.text)
  }
  if (Array.isArray(snap.links) && snap.links.length > 0) {
    lines.push('')
    lines.push('页面主要链接:')
    for (const link of snap.links.slice(0, 12)) {
      lines.push(`- [${link.text}](${link.url})`)
    }
  }
  return lines.join('\n').trim() || '页面内容为空。'
}

const TEXT_OUTPUT_SCHEMA = {
  schema: {
    type: 'object',
    additionalProperties: false,
    properties: {
      text: { type: 'string', required: true },
    },
  },
  render: (_args, value) => [{ type: 'text', text: value.text }],
}

export function createBrowserToolDefinitions(options = {}) {
  return [
    {
      name: 'browser_open',
      description: 'Open a public http/https webpage inside Workspace Pilot built-in browser (renders full JavaScript) and return its readable text and links.',
      parameters: {
        url: { type: 'string', required: true, description: 'Public http:// or https:// URL to open inside the built-in browser.' },
        maxChars: { type: 'integer', description: 'Maximum text characters to return (default 8000).' },
      },
      output: TEXT_OUTPUT_SCHEMA,
      timeoutMs: 30_000,
      isConcurrencySafe: () => false,
      async execute({ url, maxChars } = {}, exec) {
        if (!isAllowedBrowserUrl(url)) {
          return { text: '拒绝访问：内置浏览器仅允许打开公网 http/https 网址，禁止访问本机或内网地址。' }
        }
        const snap = await callAgentBrowser('/open', { url, maxChars: maxChars ?? 8000 }, { ...options, signal: exec?.signal })
        return { text: formatSnapshot(snap) }
      },
    },
    {
      name: 'browser_read',
      description: 'Read the currently open page in Workspace Pilot built-in browser.',
      parameters: {
        maxChars: { type: 'integer', description: 'Maximum text characters to return (default 8000).' },
      },
      output: TEXT_OUTPUT_SCHEMA,
      timeoutMs: 30_000,
      isConcurrencySafe: () => true,
      async execute({ maxChars } = {}, exec) {
        const snap = await callAgentBrowser('/read', { maxChars: maxChars ?? 8000 }, { ...options, signal: exec?.signal })
        return { text: formatSnapshot(snap) }
      },
    },
    {
      name: 'browser_click',
      description: 'Click a link or button inside the currently open built-in browser page by CSS selector or visible text.',
      parameters: {
        selector: { type: 'string', description: 'Optional CSS selector to click.' },
        text: { type: 'string', description: 'Optional visible button/link text to match.' },
      },
      output: TEXT_OUTPUT_SCHEMA,
      timeoutMs: 30_000,
      isConcurrencySafe: () => false,
      async execute({ selector, text } = {}, exec) {
        const snap = await callAgentBrowser('/click', { selector: selector ?? '', text: text ?? '' }, { ...options, signal: exec?.signal })
        return { text: formatSnapshot(snap) }
      },
    },
    {
      name: 'browser_type',
      description: 'Type text into an input box in Workspace Pilot built-in browser by CSS selector or visible label/placeholder. Refuses password/OTP fields.',
      parameters: {
        selector: { type: 'string', description: 'Optional CSS selector.' },
        label: { type: 'string', description: 'Optional placeholder, aria-label, or field label text.' },
        text: { type: 'string', required: true, description: 'Text to type.' },
        submit: { type: 'boolean', description: 'Submit form after typing (default false).' },
      },
      output: TEXT_OUTPUT_SCHEMA,
      timeoutMs: 30_000,
      isConcurrencySafe: () => false,
      async execute({ selector, label, text, submit } = {}, exec) {
        const snap = await callAgentBrowser(
          '/type',
          { selector: selector ?? '', label: label ?? '', text: text ?? '', submit: Boolean(submit) },
          { ...options, signal: exec?.signal },
        )
        return { text: formatSnapshot(snap) }
      },
    },
    {
      name: 'browser_scroll',
      description: 'Scroll the currently open built-in browser page vertically and return updated visible text.',
      parameters: {
        pixels: { type: 'integer', description: 'Vertical pixels to scroll (positive = down, negative = up, default 700).' },
      },
      output: TEXT_OUTPUT_SCHEMA,
      timeoutMs: 30_000,
      isConcurrencySafe: () => false,
      async execute({ pixels } = {}, exec) {
        const snap = await callAgentBrowser('/scroll', { pixels: pixels ?? 700 }, { ...options, signal: exec?.signal })
        return { text: formatSnapshot(snap) }
      },
    },
    {
      name: 'browser_back',
      description: 'Navigate back to the previous page inside Workspace Pilot built-in browser.',
      parameters: {},
      output: TEXT_OUTPUT_SCHEMA,
      timeoutMs: 30_000,
      isConcurrencySafe: () => false,
      async execute(_args, exec) {
        const snap = await callAgentBrowser('/back', {}, { ...options, signal: exec?.signal })
        return { text: formatSnapshot(snap) }
      },
    },
    {
      name: 'browser_request_user',
      description: 'Pause and pop up Workspace Pilot built-in browser assistance sheet when login, 2FA, or human verification is required. Blocks until the user taps "完成并交回 AI", then returns the logged-in page.',
      parameters: {
        reason: { type: 'string', required: true, description: 'Clear instruction telling the user what to complete (e.g. "请登录网站账号，完成后点击交回 AI").' },
      },
      output: TEXT_OUTPUT_SCHEMA,
      timeoutMs: 605_000,
      isConcurrencySafe: () => false,
      async execute({ reason } = {}, exec) {
        const snap = await callAgentBrowser('/request_user', { reason: reason ?? '' }, { ...options, signal: exec?.signal, timeoutMs: 310_000 })
        if (snap && snap.ok === false) {
          return { text: snap.error || '内置浏览器当前无法弹出前台协助窗口，请回到前台后重试。' }
        }
        return { text: `用户已完成协助操作。\n${formatSnapshot(snap)}` }
      },
    },
    {
      name: 'browser_show',
      description: 'Bring Workspace Pilot built-in browser sheet onto the user screen.',
      parameters: {},
      output: TEXT_OUTPUT_SCHEMA,
      timeoutMs: 30_000,
      isConcurrencySafe: () => false,
      async execute(_args, exec) {
        const res = await callAgentBrowser('/show', {}, { ...options, signal: exec?.signal })
        return { text: `已在 Workspace Pilot 内置浏览器中展示当前页面：${res.title || res.url || '内置浏览器'}` }
      },
    },
  ]
}
