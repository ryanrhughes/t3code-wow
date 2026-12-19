import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { Bridge } from '../src/bridge.js';
import { Fleet } from '../src/fleet.js';
import { encodePNG } from '../src/codec.js';
import { decodePNG, imageTexture, inspectImage, MAX_IMAGE_BYTES, texture } from '../src/image-codec.js';
import { publicAddress, readImage, website } from '../src/image-source.js';
import { clearImages, Images, prepareImages } from '../src/images.js';
import { luaAssignment } from '../src/luaser.js';
import { T3Client } from '../src/t3.js';

function sandbox(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 't3wow-images-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

const pixels = Buffer.from([255, 0, 0, 0, 255, 0, 0, 0, 255]);
const png = encodePNG({ width: 3, height: 1, data: pixels });

test('the in-game calibration pattern retains its aspect ratio, colors and transparent margins', async () => {
  const pattern = fs.readFileSync(new URL('../../tools/texture-check.png', import.meta.url));
  const { w, h, tw, th, tga } = await imageTexture(pattern);
  const pixel = (x, y) => [...tga.subarray(18 + (y * tw + x) * 4, 22 + (y * tw + x) * 4)];
  assert.deepEqual([w, h, tw, th], [384, 84, 512, 128]);
  assert.deepEqual(pixel(0, 0), [111, 106, 245, 255]);
  assert.deepEqual(pixel(64, 42), [252, 252, 252, 255]);
  assert.deepEqual(pixel(383, 83), [249, 161, 90, 255]);
  assert.equal(pixel(384, 0)[3], 0);
  assert.equal(pixel(0, 84)[3], 0);
});

test('native and portable decoders produce a top-left TGA with the right channels and UV bounds', async () => {
  const portable = texture(await decodePNG(png));
  const native = await imageTexture(png);
  for (const { tga, w, h, tw, th } of [portable, native]) {
    assert.deepEqual([w, h, tw, th], [3, 1, 8, 8]);
    assert.equal(tga.readUInt16LE(12), tw);
    assert.equal(tga.readUInt16LE(14), th);
    assert.equal(tga[17], 0x28);
    assert.deepEqual([...tga.subarray(18, 30)], [0, 0, 255, 255, 0, 255, 0, 255, 255, 0, 0, 255]);
    assert.ok(tga.subarray(30).every((n) => !n));
  }
});

test('rejects oversized, corrupt or non-raster content before using it as a texture', async () => {
  const huge = Buffer.from(png);
  huge.writeUInt32BE(16000, 16);
  huge.writeUInt32BE(16000, 20);
  assert.throws(() => inspectImage(huge));
  assert.throws(() => inspectImage(Buffer.from('<svg><script></script></svg>')));
  assert.throws(() => inspectImage(Buffer.alloc(MAX_IMAGE_BYTES + 1)));
  const corrupt = Buffer.from(png);
  corrupt[corrupt.length - 14] ^= 1;
  await assert.rejects(decodePNG(corrupt));
});

test('relative, absolute and file URI sources stay inside the local worktree, including through links', async (t) => {
  const tmp = sandbox(t);
  const root = path.join(tmp, 'work');
  fs.mkdirSync(root);
  const file = path.join(root, 'my file.png');
  fs.writeFileSync(file, png);
  fs.writeFileSync(path.join(tmp, 'other.png'), png);
  fs.symlinkSync(tmp, path.join(root, 'out'), 'junction');
  const fleet = new Fleet({ localTokens: () => null });
  fleet.threads.set('view', { projectId: 'p', worktreePath: root });
  fleet.projects.set('p', { workspaceRoot: tmp });
  for (const src of ['my%20file.png', 'my file.png?v=1', file, pathToFileURL(file).href, pathToFileURL(file).pathname]) {
    assert.deepEqual(await readImage(fleet, 'view', { src }), png);
  }
  for (const src of ['../other.png', '%2E%2e/other.png', 'out/other.png', '//server/share.png', 'file://server/a.png', 'a.png:stream.png']) {
    await assert.rejects(readImage(fleet, 'view', { src }));
  }
  const bytes = await readImage(fleet, 'view', { src: 'data:image/png;base64,' + png.toString('base64') });
  assert.deepEqual(bytes, png);
});

test('attachments use the owning T3 asset API and refuse arbitrary download locations and oversized bodies', async () => {
  const fleet = new Fleet({ localTokens: () => null });
  const calls = [];
  fleet.envs.push({ code: 'e2', client: { imageAsset: (r) => { calls.push(r); return new Response(png); } } });
  assert.deepEqual(await readImage(fleet, 'e2~child', { attachmentId: 'image-id' }), png);
  assert.deepEqual(await readImage(fleet, 'e2~child', { src: 'example.png' }), png);
  assert.deepEqual(calls, [
    { _tag: 'attachment', attachmentId: 'image-id' },
    { _tag: 'media-file', threadId: 'child', path: 'example.png' },
  ]);
  fleet.imageAsset = () => new Response(png, { headers: { 'content-length': String(MAX_IMAGE_BYTES + 1) } });
  await assert.rejects(readImage(fleet, 'view', { attachmentId: 'id' }));
  const client = new T3Client({});
  client.origin = 'https://example.org';
  for (const relativeUrl of ['//other.example/api/assets/a/file', '/api/assets/../settings', 'file:///x', '/api/other']) {
    client.request = async () => ({ relativeUrl });
    await assert.rejects(client.imageAsset({ _tag: 'attachment', attachmentId: 'id' }), /invalid asset location/);
  }
});

test('website previews require a click on a current image and never accept a private address', async (t) => {
  for (const src of ['file:///a.png', 'http://a.example/a.png', 'https://localhost/x', 'https://a.local/x', 'https://user:pass@example.org/x',
    'https://example.org:9443/x', 'https://0x7f000001/x', 'https://[::1]/x']) assert.equal(website(src), undefined);
  for (const ip of ['0.0.0.0', '10.0.0.9', '100.64.1.2', '127.0.0.1', '169.254.169.254', '172.31.1.2', '192.168.0.1', 'ff00::', '::ffff:127.0.0.1']) assert.equal(publicAddress(ip), false);
  assert.equal(publicAddress('8.8.8.8'), true);
  const calls = [];
  const cache = new Images({ addonsDir: sandbox(t), slots: [], read: async (...args) => { calls.push(args); return png; }, changed: () => {} });
  cache.select('view', true);
  const source = { src: 'https://example.org/a.png?secret' };
  const image = cache.preview(source);
  assert.equal(calls.length, 0);
  assert.ok(image.load && !JSON.stringify(image).includes('secret'));
  assert.throws(() => cache.load('other', image.load));
  cache.load('view', image.load);
  await cache.running;
  assert.deepEqual(calls, [['view', source, true]]);
  assert.ok(cache.preview(source).n);
  cache.select('other', true);
  assert.throws(() => cache.load('other', image.load));
});

test('deduplicate immutable names across restarts, abandon old views, clear on game exit', async (t) => {
  const addonsDir = sandbox(t);
  prepareImages(addonsDir);
  const slots = [];
  const make = (read) => new Images({ addonsDir, slots, read, changed: () => {} });
  let resolve;
  const slow = make(() => new Promise((r) => { resolve = r; }));
  slow.select('a', true);
  slow.preview({ attachmentId: 'slow' });
  await Promise.resolve();
  slow.select('b', true);
  resolve(png);
  await slow.running;
  assert.equal(slots.length, 0);
  const source = { attachmentId: 'pic' };
  const first = make(async () => png);
  first.select('a', true);
  first.preview(source);
  await first.running;
  const file = path.join(addonsDir, 'T3Code', 'Media', 'Previews', '001.tga');
  const original = fs.readFileSync(file);
  assert.ok(original.length > 18);
  prepareImages(addonsDir);
  const again = make(async (_, { attachmentId }) => attachmentId === 'other' ? encodePNG({ width: 1, height: 1, data: pixels }) : png);
  again.select('a', true);
  again.preview(source);
  again.preview({ attachmentId: 'other' });
  await again.running;
  assert.equal(again.preview(source).n, 1);
  assert.equal(again.preview({ attachmentId: 'other' }).n, 2);
  assert.deepEqual(fs.readFileSync(file), original);
  clearImages(addonsDir);
  assert.equal(fs.statSync(file).size, 0);
  const recovered = make(async () => png);
  recovered.select('a', true);
  recovered.preview(source);
  await recovered.running;
  assert.equal(recovered.preview(source).n, 3, 'an empty file cannot back an old reservation');
});

test('attachment-only messages, speech numbering, rich plans and preview arrival share one view hash', async (t) => {
  const dir = sandbox(t);
  const bridge = new Bridge({ addonsDir: dir, stateDir: dir, log: () => {} });
  t.after(() => bridge.stop());
  bridge.proc = { pid: 1, startTicks: 1 };
  bridge.client = { view: 't', flags: 'o', encrypted: true };
  bridge.t3.threads.set('t', { id: 't', title: 'Demo', projectId: 'p', hasActionableProposedPlan: true });
  bridge.t3.imageAsset = async () => new Response(png);
  bridge.markDirty = () => {};
  const projection = {
    messages: [
      { role: 'user', text: 'notice', notification: {} },
      { role: 'user', text: '', attachments: [{ type: 'image', id: 'private-id', name: 'First' }] },
      { role: 'assistant', text: '**Second**' },
      { role: 'assistant', text: 'Third' },
    ],
    turnItems: [{ type: 'proposed_plan', markdown: '# Plan\n- [ ] Draw it' }],
  };
  bridge.views.set('t', { projection, fetchedAt: Date.now() });
  const first = bridge.buildSnapshot();
  assert.equal(first.view.msgs.length, 3);
  assert.equal(first.view.msgs[0].b[0].image.loading, true);
  assert.equal(first.view.planBlocks[1].lead, '[ ]');
  await bridge.images.running;
  const ready = bridge.buildSnapshot();
  assert.notEqual(first.x.v, ready.x.v);
  assert.ok(Bridge.slimSnapshot(ready, { view: first.x.v }).view);
  assert.equal(Bridge.slimSnapshot(ready, { view: ready.x.v }).view, undefined);
  assert.equal(ready.view.msgs[0].b[0].image.n, 1);
  assert.doesNotMatch(luaAssignment('T3Code_Inbox', ready).toString(), /private-id|data:image|api\/assets/);
  assert.match(await bridge.speechFor('t', ready.view.msgs[1].n), /Second$/);
  assert.ok(JSON.stringify(bridge.persist.images).length < 250);
});

test('a visible tool picture loads on demand at its position, without exposing tool output or changing the speaker', async (t) => {
  const dir = sandbox(t);
  const bridge = new Bridge({ addonsDir: dir, stateDir: dir, log: () => {} });
  t.after(() => bridge.stop());
  bridge.proc = { pid: 1, startTicks: 1 };
  bridge.client = { view: 't', flags: 'o', encrypted: true };
  bridge.markDirty = () => {};
  const calls = [];
  bridge.t3.local.client.imageAsset = async (r) => { calls.push(r); return new Response(png); };
  const tool = { type: 'dynamic_tool', id: 'tool-one', output: { content: [{ type: 'text', text: 'private tool details' }, { type: 'image', mimeType: 'image/png' }] } };
  const projection = {
    thread: { id: 't' },
    messages: [{ role: 'user', id: 'a', text: 'Draw it' }, { role: 'assistant', id: 'b', text: 'Here it is' }],
    visibleTurnItems: [
      { item: { messageId: 'a' } },
      { item: tool, sourceThreadId: 't' },
      { item: tool, sourceThreadId: 'some-other-thread' },
      { item: { ...tool, outputOmitted: true } },
      { item: { messageId: 'b' } },
    ],
  };
  bridge.views.set('t', { projection, fetchedAt: Date.now() });
  const { msgs } = bridge.buildSnapshot().view;
  assert.deepEqual(msgs.map((m) => m.r), ['u', 't', 'a']);
  assert.doesNotMatch(JSON.stringify(msgs), /private tool details|tool-one/);
  assert.equal(calls.length, 0);
  await bridge.runCommand({ verb: 'image', id: 3, args: ['t', msgs[1].b[0].image.load] });
  await bridge.images.running;
  assert.deepEqual(calls, [{ _tag: 'tool-output-image', threadId: 't', itemId: 'tool-one', index: 0 }]);
  assert.ok(bridge.buildSnapshot().view.msgs[1].b[0].image.n);
  assert.equal(await bridge.speechFor('t', msgs[2].n), 'Here it is');
});

test('a rewritten project image gets a fresh name only when its bytes change', async (t) => {
  const request = { src: 'diagram.png' };
  let content = png, publishes = 0;
  const images = new Images({
    addonsDir: sandbox(t), slots: [], read: async () => content, changed: () => publishes++,
  });
  for (const revision of ['first', 'same']) {
    images.select('thread', true, revision);
    images.preview(request);
    await images.running;
    assert.equal(images.preview(request).n, 1);
    assert.equal(publishes, 1);
  }
  content = encodePNG({ width: 2, height: 1, data: pixels });
  images.select('thread', true, 'updated');
  assert.equal(images.preview(request).n, 1);
  await images.running;
  assert.equal(images.preview(request).n, 2);
  assert.equal(publishes, 2);
});
