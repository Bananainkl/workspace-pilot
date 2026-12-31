import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { selectImagePayload } from '../src/image-payload.js';

const PNG_B64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

test('selectImagePayload accepts both url and b64_json when allowBoth is true and prefers b64_json', () => {
  const dual = { url: 'https://cdn.example/img.png', b64_json: PNG_B64, revised_prompt: 'cat' };
  assert.deepEqual(selectImagePayload(dual, { allowBoth: true }), { b64_json: PNG_B64 });
  assert.deepEqual(selectImagePayload({ url: 'https://cdn.example/img.png' }, { allowBoth: true }), { url: 'https://cdn.example/img.png' });
  assert.deepEqual(selectImagePayload({ b64_json: PNG_B64 }, { allowBoth: true }), { b64_json: PNG_B64 });

  assert.throws(() => selectImagePayload({}, { allowBoth: true }), err => err?.code === 'response');
  assert.throws(() => selectImagePayload({ url: '', b64_json: '' }, { allowBoth: true }), err => err?.code === 'response');
  assert.throws(() => selectImagePayload({ error: 'boom', b64_json: PNG_B64 }, { allowBoth: true }), err => err?.code === 'response');
  assert.throws(() => selectImagePayload({ is_image_safe: false, b64_json: PNG_B64 }, { allowBoth: true }), err => err?.code === 'response');
});

test('selectImagePayload keeps strict XOR behavior when allowBoth is false', () => {
  const dual = { url: 'https://cdn.example/img.png', b64_json: PNG_B64 };
  assert.throws(() => selectImagePayload(dual, { allowBoth: false }), err => err?.code === 'response');
  assert.deepEqual(selectImagePayload({ url: 'https://cdn.example/img.png' }, { allowBoth: false }), { url: 'https://cdn.example/img.png' });
  assert.deepEqual(selectImagePayload({ b64_json: PNG_B64 }, { allowBoth: false }), { b64_json: PNG_B64 });
});

test('adapters.js and core.js both wire OpenAI image responses through selectImagePayload', async () => {
  const adaptersSrc = await readFile(new URL('../src/adapters.js', import.meta.url), 'utf8');
  const coreSrc = await readFile(new URL('../src/core.js', import.meta.url), 'utf8');
  assert.match(adaptersSrc, /selectImagePayload\(row, \{ allowBoth \}\)/);
  assert.match(adaptersSrc, /profile === 'openai-gpt-image' \|\| profile === 'openai-compatible'/);
  assert.match(coreSrc, /selectImagePayload\(item, \{ allowBoth: true \}\)/);
});
