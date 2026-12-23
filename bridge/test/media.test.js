import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { deflateRawSync } from 'node:zlib';
import { formatMessage } from '../src/format.js';
import { encodePNG } from '../src/codec.js';
import { decodePNG, imageTexture } from '../src/image-codec.js';
import { readImage } from '../src/image-source.js';
import { clearImages, Images, prepareImages } from '../src/images.js';
import { officeParts } from '../src/document.js';
import { findRenderer, HtmlPage } from '../src/html-render.js';
import { MediaPage } from '../src/media-render.js';
import { sheets, wav } from '../src/clip.js';

function temp(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 't3wow-media-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

const pixel = (w, h, v) => encodePNG({ width: w, height: h, data: Buffer.alloc(w * h * 3, v) });
const browser = findRenderer();

test('Mermaid and TeX retain source, avoid partial renders and leave code, currency and external links alone', () => {
  const code = '```mermaid\nflowchart LR\nA --> B\n```';
  const text = code + '\n\n$$\n\\frac{x_1}{x_2}\n$$\n\nArea $a^2$ or \\(b^2\\).\n\n`$literal$` costs $12 or $18.';
  const calls = [];
  const preview = (r) => ({ ref: calls.push(r) });
  const result = formatMessage({ text }, { preview });
  assert.deepEqual(calls.map((c) => c.drawing), ['mermaid', 'math', 'math']);
  assert.equal(result.b[0].code, 'flowchart LR\nA --> B');
  assert.equal(JSON.parse(calls[1].source)[0].formula, '\\frac{x_1}{x_2}');
  assert.deepEqual(JSON.parse(calls[2].source), [{ formula: 'a^2' }, { formula: 'b^2' }]);
  assert.equal(result.b[2].equations.ref, 3);
  assert.equal(result.b[2].runs.map(([text]) => text).join(''), 'Area $a^2$ or \\(b^2\\).');
  formatMessage({ text: code, streaming: true }, { preview });
  formatMessage({ text: '[external](https://example.org/a.pdf)' }, { preview });
  assert.equal(calls.length, 3);
});

test('file previews are opt-in, bounded to their kind and confined to the source workspace', async (t) => {
  const dir = temp(t);
  const root = path.join(dir, 'project');
  fs.mkdirSync(root);
  fs.writeFileSync(path.join(root, 'readme.md'), 'Hello');
  fs.writeFileSync(path.join(dir, 'outside.md'), 'Private');
  const fleet = { split: () => ({ env: { local: true } }), threads: new Map([['t', { worktreePath: root }]]) };
  const load = (src, media) => readImage(fleet, 't', { src, media });
  assert.equal(String(await load('readme.md', 'text')), 'Hello');
  await assert.rejects(load('../outside.md', 'text'));
  await assert.rejects(load('readme.md', 'video'));
  await assert.rejects(load('readme.md'));
  const lookups = [];
  const images = new Images({ addonsDir: dir, slots: [], read: async (_, r) => lookups.push(r), changed() {} });
  images.select('t', true);
  const result = formatMessage({ text: '[Read](readme.md)', attachments: [
    { type: 'file', id: 'private-document-id', name: 'route.pdf', mimeType: 'application/pdf' },
    { type: 'file', id: 'private-video-id', name: 'notes.mp4', mimeType: 'video/mp4' },
    { type: 'audio', id: 'private-audio-id', name: 'notes.wav', mimeType: 'audio/wav' },
  ] }, { preview: (request) => images.preview(request) });
  const cards = result.b.filter((b) => b.image).map((b) => b.image);
  assert.deepEqual(cards.map((i) => i.media), ['text', 'pdf', 'video', 'audio']);
  assert.ok(cards.every((i) => i.load));
  assert.doesNotMatch(JSON.stringify(cards), /private-/);
  assert.throws(() => images.load('wrong', cards[0].load));
  await images.running;
  assert.equal(lookups.length, 0);
});

test('a retried preview reports the matching click even when the same file fails twice', async (t) => {
  const dir = temp(t), changes = [];
  const images = new Images({ addonsDir: dir, slots: [], changed: (urgent) => changes.push(urgent),
    read: async () => { throw new Error('missing'); } });
  for (const media of ['office', 'audio']) {
    const request = { media, attachmentId: media };
    images.select('t', true);
    const key = images.preview(request).load;
    for (const id of [15, 16]) {
      images.load('t', key, id);
      const loading = images.preview(request);
      assert.ok(loading.loading && (loading.page || loading.resource) === key);
      assert.throws(() => images.load('t', key, id));
      await images.running;
      const retry = images.preview(request);
      assert.ok(retry.error && retry.load === key && retry.done === id);
      assert.equal(changes.pop(), true);
    }
  }
});

test('annotations apply only to a currently visible preview and preserve the original pixels', async (t) => {
  const dir = temp(t);
  const images = new Images({ addonsDir: dir, slots: [], read: async () => pixel(12, 12, 0),
    changed() {}, convert: (data) => imageTexture(data, true) });
  const ref = { attachmentId: 'a' };
  images.select('thread', true);
  images.preview(ref);
  await images.running;
  const n = images.preview(ref).n;
  const file = path.join(dir, 'T3Code', 'Media', 'Previews', '001.tga');
  const before = fs.readFileSync(file);
  const box = ['2,2,11,11'];
  const annotated = await decodePNG(images.annotate('thread', n, box).data);
  const at = (x, y) => annotated.data.readUInt32LE((12 * y + x) * 4);
  assert.equal(at(2, 2), 0xffffb027);
  assert.equal(at(6, 6), 0xff000000);
  assert.deepEqual(before, fs.readFileSync(file));
  assert.throws(() => images.annotate('another', n, box));
  assert.throws(() => images.annotate('thread', n, ['0,0,13,8']));
  images.select('thread', true);
  assert.throws(() => images.annotate('thread', n, box));
});

test('sheets use the correct tile coordinates across a boundary and reject mismatched dimensions', async () => {
  const tiles = [];
  const frames = Array.from({ length: 17 }, (_, i) => pixel(16, 8, i));
  const save = (sheet) => ({ n: tiles.push(sheet), tw: sheet.tw, th: sheet.th });
  const clip = await sheets(frames, 2.1, save);
  assert.deepEqual(clip.sheets, [1, 2]);
  for (const i of [0, 3, 4, 15, 16]) {
    const tile = tiles[Math.floor(i / 16)];
    const offset = tile.tw * (Math.floor(i % 16 / 4) * clip.h) + i % 4 * clip.w;
    assert.equal(tile.tga[18 + offset * 4], i);
  }
  await assert.rejects(sheets([frames[0], pixel(8, 8, 0)], 1, save));
  assert.throws(() => wav(Buffer.alloc(3)));
});

// A single-part ZIP fixture. No office reader or system unzip needed.
function office(name, xml) {
  const compressed = deflateRawSync(xml);
  const local = Buffer.alloc(30), entry = Buffer.alloc(46), end = Buffer.alloc(22);
  local.writeUInt32LE(0x04034b50);
  local.writeUInt16LE(name.length, 26);
  entry.writeUInt32LE(0x02014b50);
  entry.writeUInt16LE(8, 10);
  entry.writeUInt32LE(compressed.length, 20);
  entry.writeUInt16LE(name.length, 28);
  end.writeUInt32LE(0x06054b50);
  end.writeUInt16LE(1, 10);
  end.writeUInt32LE(30 + name.length + compressed.length, 16);
  return Buffer.concat([local, Buffer.from(name), compressed, entry, Buffer.from(name), end]);
}

test('document text reads known XML entries and rejects unbounded expansion, other paths and entities', () => {
  const name = 'word/document.xml', xml = '<document><p>Trail map</p></document>';
  assert.deepEqual(officeParts(office(name, xml)), [{ name, xml }]);
  for (const bad of [office('../' + name, xml), office(name, '<!DOCTYPE root>'), office(name, 'a'.repeat(4200000)), Buffer.from('no')]) {
    assert.throws(() => officeParts(bad));
  }
});

test('a real HTML panel replaces text and drags a slider without exposing password fields or field values', { skip: !browser }, async () => {
  const page = new HtmlPage(browser, 160);
  try {
    const first = await page.capture(Buffer.from('<!doctype html><input value="old"><input type=password value="secret"><br><input type=range>'), false);
    assert.equal(first.fields.length, 1);
    assert.doesNotMatch(JSON.stringify(first.fields), /secret|old/);
    const [x, y] = first.targets[0];
    await page.capture(null, false, { type: 'text', x, y, text: 'café | 例' });
    assert.equal(await page.evaluate('document.querySelector("input").value'), 'café | 例');
    const [rx, ry] = first.targets[1];
    await page.capture(null, false, { type: 'drag', x: rx, y: ry, endX: rx + 44, endY: ry });
    assert.ok(await page.evaluate('document.querySelector("input[type=range]").valueAsNumber > 60'));
    const loop = await page.capture(null, false, { type: 'animate' });
    assert.equal(loop.frames.length, 24);
    assert.ok((await decodePNG(loop.frames[0])).width <= 256);
  } finally {
    page.close();
    await page.exited;
  }
});

test('audio is decoded only on request and saved beside its preview until game exit', { skip: !browser }, async (t) => {
  const dir = temp(t);
  prepareImages(dir);
  const ref = { media: 'audio', attachmentId: 'audio' };
  const images = new Images({ addonsDir: dir, slots: [], read: async () => wav(Buffer.alloc(24000)), changed() {} });
  images.select('sound', true);
  const file = path.join(dir, 'T3Code', 'Media', 'Previews', '001.wav');
  const button = images.preview(ref);
  assert.equal(fs.statSync(file).size, 0);
  images.load('sound', button.load);
  await images.running;
  const clip = images.preview(ref).clip;
  assert.equal(clip.sound, 1);
  assert.equal(clip.seconds, 0.5);
  assert.equal(fs.readFileSync(file).toString('ascii', 0, 4), 'RIFF');
  clearImages(dir);
  assert.equal(fs.statSync(file).size, 0);
});

test('office text remains inert and paragraphs are readable in the generated browser view', { skip: !browser }, async () => {
  const page = new MediaPage('office', browser);
  try {
    const xml = '<w:document xmlns:w="urn:word"><w:p><w:pStyle w:val="Title"/><w:r><w:t>Trail </w:t></w:r><w:r><w:t>notes</w:t></w:r></w:p>' +
      '<w:p><w:pStyle w:val="Heading1"/><w:t>Pier 03</w:t></w:p>' +
      '<w:p><w:pStyle w:val="script"/><w:t>&lt;script&gt;bad()&lt;/script&gt;</w:t></w:p></w:document>';
    await page.capture(office('word/document.xml', xml), false);
    assert.deepEqual(await page.evaluate('Array.from(document.querySelector("main article").children, p => [p.tagName,p.textContent])'),
      [['H1', 'Trail notes'], ['H2', 'Pier 03'], ['P', '<script>bad()</script>']]);
  } finally {
    page.close();
    await page.exited;
  }
});

test('a Markdown preview stays opt-in, inert and reversible, even when the document contains active markup',
  { skip: !browser && 'T3 Chrome Headless Shell is unavailable', timeout: 15000 }, async (t) => {
    const dir = temp(t);
    const source = [
      '# A **title**', '', '> [!TIP]', '> A paragraph.', '', 'a|b', '-|-', '1|2', '',
      '![image](https://example.org/pixel.png)', '<script>document.body.remove()</script>',
      '', '~~~js', 'alert("do not run")', '~~~', '', 'more\n\n'.repeat(35),
    ].join('\n');
    const slots = [], calls = [];
    const pages = [];
    const images = new Images({
      addonsDir: dir, slots, changed() {},
      read: async (thread, request) => {
        calls.push(request.src);
        return Buffer.from(source);
      },
      createPage: (request) => {
        const page = new MediaPage(request.markdown ? 'markdown' : 'text');
        pages.push(page);
        return page;
      },
    });
    t.after(async () => { images.closePages(); await Promise.all(pages.map((p) => p.exited)); });
    const lookup = () => {
      images.select('t', true, 'rev');
      const body = formatMessage({ text: '[Notes](route.md)' }, { preview: (r) => images.preview(r) });
      images.finishSelection();
      return body.b.find((b) => b.image).image;
    };
    const first = lookup();
    assert.deepEqual(calls, []);
    images.load('t', first.load);
    await images.running;
    const ready = lookup();
    assert.ok(ready.n && ready.markdown && ready.down);
    const page = pages[0];
    assert.deepEqual(await page.evaluate('[document.querySelector("h1").textContent,document.querySelectorAll("td").length,document.querySelectorAll("img,article script,a,iframe").length]'), ['A title', 2, 0]);
    assert.throws(() => images.interact('t', ready.page, ready.n, 'click', 21, 15, 40));
    images.interact('t', ready.page, ready.n, 'next', 0, 0, 41);
    await images.running;
    const next = lookup();
    assert.ok(next.up && next.top > ready.top && next.full === ready.full && next.top + next.h <= next.full);
    images.interact('t', next.page, next.n, 'source', 0, 0, 42);
    await images.running;
    const raw = lookup();
    assert.ok(raw.raw && !raw.up && raw.done === 42);
    assert.equal(await page.evaluate('document.querySelector("main > pre").textContent'), source);
    images.interact('t', raw.page, raw.n, 'source', 0, 0, 43);
    await images.running;
    assert.equal(lookup().n, ready.n);
    assert.deepEqual(calls, ['route.md']);
  });
