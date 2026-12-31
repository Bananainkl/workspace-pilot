import { fail } from './errors.js';

const hasNonEmptyString = value => typeof value === 'string' && value.length > 0;

/**
 * Selects the inline base64 or remote URL image payload from a provider item.
 * OpenAI-compatible relays may return both `url` and `b64_json`; when `allowBoth`
 * is true we accept both and prefer `b64_json` to avoid an extra CDN fetch.
 */
export function selectImagePayload(row, { allowBoth = false } = {}) {
  if (!row || typeof row !== 'object' || row.error || row.is_image_safe === false) {
    fail('response');
  }
  const hasBase64 = hasNonEmptyString(row.b64_json);
  const hasUrl = hasNonEmptyString(row.url);
  if (allowBoth) {
    if (!hasBase64 && !hasUrl) fail('response');
  } else if (hasBase64 === hasUrl) {
    fail('response');
  }
  return hasBase64 ? { b64_json: row.b64_json } : { url: row.url };
}
