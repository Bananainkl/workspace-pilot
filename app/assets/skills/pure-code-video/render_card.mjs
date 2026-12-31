#!/usr/bin/env node
/**
 * Zero-install 1920x1080 graphic card renderer for pure-code-video.
 * Reuses Workspace Pilot's preinstalled /opt/dsh/node_modules/sharp when present;
 * falls back to clean SVG export if sharp is unavailable on the host.
 *
 * Usage:
 *   node render_card.mjs --spec card.json --out out.png
 *   node render_card.mjs --preset alert --title "..." --metric "-52.4%" --subtitle "..." --out out.png
 */
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);

const PRESETS = {
  frontpage: {
    bg: '#F6F1E7',
    cardBg: '#FFFFFF',
    border: '#D9CFC1',
    title: '#18181B',
    accent: '#9B1C1C',
    muted: '#52525B',
    badgeBg: '#18181B',
    badgeFg: '#F6F1E7',
  },
  alert: {
    bg: '#09090B',
    cardBg: '#181014',
    border: '#7F1D1D',
    title: '#FAFAFA',
    accent: '#EF4444',
    muted: '#D4D4D8',
    badgeBg: '#991B1B',
    badgeFg: '#FFFFFF',
  },
  breakout: {
    bg: '#071324',
    cardBg: '#0E223D',
    border: '#1D4ED8',
    title: '#F8FAFC',
    accent: '#F59E0B',
    muted: '#CBD5E1',
    badgeBg: '#1E3A8A',
    badgeFg: '#FDE68A',
  },
  quote: {
    bg: '#050507',
    cardBg: 'transparent',
    border: '#27272A',
    title: '#FAFAFA',
    accent: '#E4E4E7',
    muted: '#A1A1AA',
    badgeBg: '#27272A',
    badgeFg: '#E4E4E7',
  },
};

function esc(s) {
  return String(s ?? '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
}

function wrapLines(text, maxChars) {
  const lines = [];
  for (const para of String(text ?? '').split('\n')) {
    let cur = '';
    for (const ch of para) {
      cur += ch;
      if (cur.length >= maxChars) {
        lines.push(cur);
        cur = '';
      }
    }
    if (cur) lines.push(cur);
  }
  return lines.length ? lines : [''];
}

function buildSvg(spec) {
  const width = Number(spec.width || 1920);
  const height = Number(spec.height || 1080);
  const preset = PRESETS[spec.preset] || PRESETS.frontpage;
  const transparent = Boolean(spec.transparent);
  const font = 'PingFang HK, Noto Sans CJK HK, Noto Sans CJK SC, WenQuanYi Zen Hei, Arial, sans-serif';
  const badge = spec.badge ? String(spec.badge) : '';
  const titleLines = wrapLines(spec.title || '', 18).slice(0, 3);
  const subtitleLines = wrapLines(spec.subtitle || '', 30).slice(0, 3);
  const metric = spec.metric ? String(spec.metric) : '';
  const metricLabel = spec.metricLabel ? String(spec.metricLabel) : '';
  const bullets = Array.isArray(spec.bullets) ? spec.bullets.slice(0, 5) : [];

  if (spec.preset === 'quote') {
    const qLines = wrapLines(spec.title || '', 16).slice(0, 4);
    const startY = Math.round(height / 2 - (qLines.length * 92) / 2 + 54);
    return `<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}" viewBox="0 0 ${width} ${height}">
  ${transparent ? '' : `<rect width="${width}" height="${height}" fill="${preset.bg}"/>`}
  <line x1="${width / 2 - 80}" y1="${startY - 90}" x2="${width / 2 + 80}" y2="${startY - 90}" stroke="${preset.border}" stroke-width="4"/>
  ${qLines
    .map(
      (line, i) =>
        `<text x="${width / 2}" y="${startY + i * 94}" text-anchor="middle" font-family="${font}" font-size="68" font-weight="700" fill="${preset.title}">${esc(line)}</text>`,
    )
    .join('\n  ')}
  ${
    spec.subtitle
      ? `<text x="${width / 2}" y="${startY + qLines.length * 94 + 34}" text-anchor="middle" font-family="${font}" font-size="32" fill="${preset.muted}">${esc(spec.subtitle)}</text>`
      : ''
  }
</svg>`;
  }

  let y = 165;
  const parts = [];
  if (!transparent) {
    parts.push(`<rect width="${width}" height="${height}" fill="${preset.bg}"/>`);
  }
  parts.push(
    `<rect x="96" y="84" width="${width - 192}" height="${height - 168}" rx="28" fill="${preset.cardBg}" stroke="${preset.border}" stroke-width="3"/>`,
  );
  if (badge) {
    const bw = Math.min(540, Math.max(200, badge.length * 30 + 64));
    parts.push(`<rect x="160" y="136" width="${bw}" height="56" rx="28" fill="${preset.badgeBg}"/>`);
    parts.push(
      `<text x="${160 + bw / 2}" y="175" text-anchor="middle" font-family="${font}" font-size="28" font-weight="700" fill="${preset.badgeFg}">${esc(badge)}</text>`,
    );
    y = 264;
  } else {
    y = 210;
  }

  for (const line of titleLines) {
    parts.push(
      `<text x="160" y="${y}" font-family="${font}" font-size="76" font-weight="800" fill="${preset.title}">${esc(line)}</text>`,
    );
    y += 96;
  }

  if (metric) {
    y += 18;
    parts.push(
      `<text x="160" y="${y + 84}" font-family="${font}" font-size="118" font-weight="900" fill="${preset.accent}">${esc(metric)}</text>`,
    );
    if (metricLabel) {
      parts.push(
        `<text x="160" y="${y + 138}" font-family="${font}" font-size="34" font-weight="600" fill="${preset.muted}">${esc(metricLabel)}</text>`,
      );
      y += 176;
    } else {
      y += 126;
    }
  }

  for (const line of subtitleLines) {
    if (!line) continue;
    parts.push(
      `<text x="160" y="${y + 20}" font-family="${font}" font-size="38" fill="${preset.muted}">${esc(line)}</text>`,
    );
    y += 56;
  }

  if (bullets.length) {
    y += 28;
    for (const item of bullets) {
      parts.push(`<circle cx="176" cy="${y - 12}" r="8" fill="${preset.accent}"/>`);
      parts.push(
        `<text x="206" y="${y}" font-family="${font}" font-size="36" fill="${preset.title}">${esc(item)}</text>`,
      );
      y += 62;
    }
  }

  return `<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}" viewBox="0 0 ${width} ${height}">
  ${parts.join('\n  ')}
</svg>`;
}

function loadSharp() {
  for (const mod of ['/opt/dsh/node_modules/sharp', 'sharp']) {
    try {
      return require(mod);
    } catch (_) {}
  }
  return null;
}

function parseArgs(argv) {
  const out = {};
  for (let i = 2; i < argv.length; i++) {
    const k = argv[i];
    if (k.startsWith('--')) {
      const name = k.slice(2);
      const next = argv[i + 1];
      if (!next || next.startsWith('--')) {
        out[name] = true;
      } else {
        out[name] = next;
        i++;
      }
    }
  }
  return out;
}

async function main() {
  const args = parseArgs(process.argv);
  const spec = args.spec ? JSON.parse(fs.readFileSync(args.spec, 'utf8')) : {
    preset: args.preset || 'frontpage',
    badge: args.badge || '',
    title: args.title || '',
    subtitle: args.subtitle || '',
    metric: args.metric || '',
    metricLabel: args.metricLabel || '',
    transparent: Boolean(args.transparent),
    width: Number(args.width || 1920),
    height: Number(args.height || 1080),
  };
  const outPath = args.out || 'card.png';
  fs.mkdirSync(path.dirname(path.resolve(outPath)), { recursive: true });
  const svg = buildSvg(spec);
  if (outPath.endsWith('.svg')) {
    fs.writeFileSync(outPath, svg, 'utf8');
    console.log(JSON.stringify({ ok: true, format: 'svg', path: path.resolve(outPath) }));
    return;
  }
  const sharp = loadSharp();
  if (sharp) {
    await sharp(Buffer.from(svg, 'utf8')).png().toFile(outPath);
    console.log(JSON.stringify({ ok: true, format: 'png', engine: 'sharp', path: path.resolve(outPath) }));
    return;
  }
  const svgFallback = outPath.replace(/\.png$/i, '.svg');
  fs.writeFileSync(svgFallback, svg, 'utf8');
  console.log(
    JSON.stringify({
      ok: true,
      format: 'svg-fallback',
      path: path.resolve(svgFallback),
      note: 'sharp not found; saved vector SVG (convert via ffmpeg or Pillow)',
    }),
  );
}

main().catch((err) => {
  console.error(err?.message || String(err));
  process.exit(1);
});
