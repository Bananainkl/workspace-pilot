#!/usr/bin/env node
/**
 * Zero-dependency ChatGPT image generator for Workspace Pilot (Node 24 built-in fetch).
 * Automatically discovers the user's configured standard OpenAI relay URL and API key
 * from $DSH_HOME (never logs or echoes any secret value).
 *
 * Usage:
 *   node generate_image.mjs --prompt "..." --out assets/hero.png [--model gpt-image-2.6-sunburst] [--size 1536x1024] [--quality medium]
 *   node generate_image.mjs --dry-run
 */
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const FALLBACK_MODELS = ['gpt-image-2.6-sunburst', 'gpt-image-2.6-flare'];
const KEY_REFS = ['DSH_MEDIA_OPENAI_API_KEY', 'CUSTOM_OPENAI_RELAY_API_KEY', 'OPENAI_API_KEY'];

function parseArgs(argv) {
  const out = {};
  for (let i = 2; i < argv.length; i++) {
    const token = argv[i];
    if (token.startsWith('--')) {
      const k = token.slice(2);
      const next = argv[i + 1];
      if (!next || next.startsWith('--')) {
        out[k] = true;
      } else {
        out[k] = next;
        i++;
      }
    }
  }
  return out;
}

function unquote(v) {
  const s = String(v ?? '').trim();
  if ((s.startsWith('"') && s.endsWith('"')) || (s.startsWith("'") && s.endsWith("'"))) {
    return s.slice(1, -1);
  }
  return s;
}

function normalizeBaseUrl(raw) {
  const trimmed = String(raw ?? '').trim().replace(/\/+$/, '');
  if (!trimmed) return '';
  try {
    const u = new URL(trimmed);
    const p = u.pathname.replace(/\/+$/, '');
    return p === '' ? `${trimmed}/v1` : trimmed;
  } catch {
    return trimmed;
  }
}

function readTextSafe(file) {
  try {
    return fs.readFileSync(file, 'utf8');
  } catch {
    return '';
  }
}

function discoverCredentials(dshHome) {
  for (const envName of ['WORKSPACE_PILOT_RELAY_API_KEY', 'OPENAI_API_KEY', 'DSH_MEDIA_OPENAI_API_KEY', 'CUSTOM_OPENAI_RELAY_API_KEY']) {
    if (process.env[envName] && process.env[envName].trim()) {
      return { key: process.env[envName].trim(), source: `env:${envName}` };
    }
  }
  const credFiles = [
    path.join(dshHome, '.credentials.yaml'),
    path.join(dshHome, '.credentials.yml'),
    path.join(dshHome, 'credentials.yaml'),
  ];
  for (const file of credFiles) {
    const text = readTextSafe(file);
    if (!text) continue;
    for (const ref of KEY_REFS) {
      const re = new RegExp(`(?:^|\\n)\\s*["']?${ref}["']?\\s*:\\s*(.+)`, 'm');
      const m = text.match(re);
      if (m && m[1]) {
        const val = unquote(m[1].split(/\s+#/)[0]);
        if (val && !val.startsWith('{') && !val.startsWith('value:')) {
          return { key: val, source: `credentials:${ref}` };
        }
      }
      // Nested form:
      // KEY_REF:
      //   value: "..."
      const nestedRe = new RegExp(`(?:^|\\n)\\s*["']?${ref}["']?\\s*:\\s*\\n\\s+value\\s*:\\s*(.+)`, 'm');
      const nm = text.match(nestedRe);
      if (nm && nm[1]) {
        const val = unquote(nm[1].split(/\s+#/)[0]);
        if (val) return { key: val, source: `credentials:${ref}` };
      }
    }
  }
  return { key: '', source: 'none' };
}

function discoverBaseUrl(dshHome, explicitUrl) {
  if (explicitUrl) return normalizeBaseUrl(explicitUrl);
  for (const envName of ['WORKSPACE_PILOT_RELAY_BASE_URL', 'OPENAI_BASE_URL']) {
    if (process.env[envName] && process.env[envName].trim()) {
      return normalizeBaseUrl(process.env[envName]);
    }
  }
  const candidateFiles = [];
  for (const sub of ['profiles', 'config', '']) {
    const dir = sub ? path.join(dshHome, sub) : dshHome;
    try {
      for (const entry of fs.readdirSync(dir)) {
        if (entry.endsWith('.yml') || entry.endsWith('.yaml') || entry.endsWith('.json')) {
          if (entry.includes('credentials')) continue;
          candidateFiles.push(path.join(dir, entry));
        }
      }
    } catch {}
  }
  // Prefer openai_relay_image or custom-openai-relay block URLs
  for (const file of candidateFiles) {
    const text = readTextSafe(file);
    if (!text) continue;
    if (text.includes('openai_relay_image') || text.includes('custom-openai-relay')) {
      const m = text.match(/(?:baseURL|baseUrl)\s*:\s*["']?(https?:\/\/[^"'\s,}]+)/i);
      if (m && m[1]) return normalizeBaseUrl(m[1]);
    }
  }
  for (const file of candidateFiles) {
    const text = readTextSafe(file);
    const m = text.match(/(?:baseURL|baseUrl)\s*:\s*["']?(https?:\/\/[^"'\s,}]+)/i);
    if (m && m[1]) return normalizeBaseUrl(m[1]);
  }
  return 'https://api.openai.com/v1';
}

async function callImagesApi({ baseUrl, apiKey, model, prompt, size, quality }) {
  const endpoint = `${baseUrl}/images/generations`;
  const payload = {
    model,
    prompt,
    size,
    quality,
    n: 1,
  };
  const res = await fetch(endpoint, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${apiKey}`,
      'Content-Type': 'application/json',
      'User-Agent': 'Workspace Pilot/2.0',
    },
    body: JSON.stringify(payload),
    signal: AbortSignal.timeout(180_000),
  });
  const text = await res.text();
  if (!res.ok) {
    const preview = text.slice(0, 240).replace(/\s+/g, ' ');
    const err = new Error(`HTTP ${res.status} (${model}): ${preview}`);
    err.status = res.status;
    throw err;
  }
  const data = JSON.parse(text);
  const first = Array.isArray(data?.data) ? data.data[0] : null;
  if (!first) throw new Error('Empty image data in relay response');
  if (first.b64_json) {
    return {
      buffer: Buffer.from(first.b64_json, 'base64'),
      revisedPrompt: first.revised_prompt || null,
      width: first.width || null,
      height: first.height || null,
    };
  }
  if (first.url) {
    const imgRes = await fetch(first.url, { signal: AbortSignal.timeout(60_000) });
    if (!imgRes.ok) throw new Error(`Failed to fetch image URL: HTTP ${imgRes.status}`);
    const arr = await imgRes.arrayBuffer();
    return {
      buffer: Buffer.from(arr),
      revisedPrompt: first.revised_prompt || null,
      width: first.width || null,
      height: first.height || null,
    };
  }
  throw new Error('Relay response contained neither b64_json nor url');
}

async function main() {
  const args = parseArgs(process.argv);
  const dshHome = process.env.DSH_HOME || path.join(os.homedir(), '.dsh');
  const baseUrl = discoverBaseUrl(dshHome, args['base-url']);
  const cred = discoverCredentials(dshHome);
  const size = String(args.size || '1536x1024');
  const quality = String(args.quality || 'medium');
  const requestedModel = args.model ? String(args.model) : FALLBACK_MODELS[0];

  if (args['dry-run']) {
    console.log(
      JSON.stringify(
        {
          ok: true,
          dryRun: true,
          baseUrl,
          model: requestedModel,
          size,
          quality,
          hasApiKey: Boolean(cred.key),
          keySource: cred.source,
        },
        null,
        2,
      ),
    );
    return;
  }

  let prompt = args.prompt ? String(args.prompt) : '';
  if (!prompt && args['prompt-file']) {
    prompt = fs.readFileSync(String(args['prompt-file']), 'utf8').trim();
  }
  if (!prompt) {
    console.error(JSON.stringify({ ok: false, error: 'Missing --prompt or --prompt-file' }));
    process.exit(2);
  }
  if (!cred.key) {
    console.error(
      JSON.stringify({
        ok: false,
        error: '未找到已配置的中转站 API Key。请先在 Workspace Pilot 首屏「ChatGPT 中转站」页面填入并保存一次 API Key。',
      }),
    );
    process.exit(1);
  }

  const outPath = path.resolve(String(args.out || `generated_${Date.now()}.png`));
  fs.mkdirSync(path.dirname(outPath), { recursive: true });

  const candidates = args.model ? [requestedModel] : FALLBACK_MODELS;
  let lastError = null;
  for (const model of candidates) {
    try {
      const result = await callImagesApi({ baseUrl, apiKey: cred.key, model, prompt, size, quality });
      fs.writeFileSync(outPath, result.buffer);
      console.log(
        JSON.stringify(
          {
            ok: true,
            path: outPath,
            model,
            size,
            quality,
            bytes: result.buffer.length,
            width: result.width,
            height: result.height,
            revised_prompt: result.revisedPrompt,
          },
          null,
          2,
        ),
      );
      return;
    } catch (err) {
      lastError = err;
      if (err.status === 401 || err.status === 403) break;
    }
  }
  console.error(JSON.stringify({ ok: false, error: lastError?.message || 'Image generation failed' }));
  process.exit(1);
}

main().catch((err) => {
  console.error(JSON.stringify({ ok: false, error: err?.message || String(err) }));
  process.exit(1);
});
