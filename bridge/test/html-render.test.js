import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { Bridge } from '../src/bridge.js';
import { Fleet } from '../src/fleet.js';
import { HtmlPage, findRenderer, htmlReference, WIDTH } from '../src/html-render.js';
import { decodePNG } from '../src/image-codec.js';
import { readImage } from '../src/image-source.js';
import { Images } from '../src/images.js';
import { luaAssignment } from '../src/luaser.js';
import { T3Client } from '../src/t3.js';

function sandbox(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 't3wow-render-test-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

const render = { attachmentId: 'private-html', title: ' Chart | test ', height: 380, heights: [[320, 200], [728, 324]] };
const tool = {
  type: 'dynamic_tool', id: 'tool-one', toolName: 't3-code.html_render', status: 'completed',
  outputOmitted: true, output: { htmlRender: render },
};
const request = { html: true, attachmentId: render.attachmentId, height: 324 };
const html = '<!doctype html><button>Private content</button>';
const response = () => new Response(html, { headers: { 'Content-Type': 'text/html; charset=utf-8' } });

test('recognize published pages in a bounded T3 projection and MCP envelopes, never a draft or arbitrary HTML', () => {
  const ref = { attachmentId: render.attachmentId, title: 'Chart | test', height: 324 };
  assert.deepEqual(htmlReference(tool), ref);
  assert.deepEqual(htmlReference({ ...tool, toolName: 'mcp__t3_code__html_render', output: { structuredContent: tool.output } }), ref);
  const content = [{ type: 'text', text: JSON.stringify(tool.output) }];
  assert.deepEqual(htmlReference({ ...tool, toolName: 'execute', output: { content } }), ref);
  for (const fields of [
    { type: 'message' }, { toolName: 't3-code.html_preview' }, { toolName: 'some.other.html_render' },
    { status: 'running' }, { status: 'failed' }, { output: { isError: true, content } },
    { output: html }, { input: tool.output, output: null }, { output: { htmlRender: { ...render, attachmentId: '../secret' } } },
  ]) assert.equal(htmlReference({ ...tool, ...fields }), undefined);
});

test('signed HTML comes from the owning T3 environment and only a text/html attachment can be rendered', async () => {
  const fleet = new Fleet({ localTokens: () => null });
  const calls = [];
  fleet.envs.push({ code: 'e2', client: { imageAsset(r) { calls.push(r); return response(); } } });
  const bytes = await readImage(fleet, 'e2~thread', request);
  assert.equal(bytes.toString(), html);
  assert.deepEqual(calls, [{ _tag: 'attachment', attachmentId: render.attachmentId, fileName: 'Page.html', mimeType: 'text/html', disposition: 'inline' }]);
  await assert.rejects(readImage(fleet, 'e2~thread', { html: true, src: 'https://example.org/foo' }, true));
  fleet.imageAsset = () => new Response(html, { headers: { 'Content-Type': 'text/plain' } });
  await assert.rejects(readImage(fleet, 'e2~thread', request));
});

// Stable pixels for identical states, so a repeated click also exercises
// the case where the game has already cached that exact texture.
const convert = () => ({ w: 80, h: 32, tw: 128, th: 32, tga: Buffer.alloc(18 + 128 * 32 * 4) });
function fakePage() {
  return {
    close() { this.closed = true; },
    async capture(bytes, light, action) {
      if (bytes) assert.equal(bytes.toString(), html);
      if (action?.type === 'click') this.clicked = true;
      this.top = action?.type === 'next' ? 32 : action?.type === 'prev' ? 0 : this.top || 0;
      return { data: Buffer.from([+!!light, this.top, +!!this.clicked]), top: this.top, full: 64, targets: [[12, 7]] };
    },
  };
}

test('a real tool timeline puts the card between messages, without copying HTML, identifiers or draft previews into Lua', async (t) => {
  const dir = sandbox(t);
  const b = new Bridge({ addonsDir: dir, stateDir: dir, log: () => {} });
  t.after(() => b.stop());
  b.proc = { pid: 1, startTicks: 1 };
  b.client = { view: 't', flags: 'o', encrypted: true };
  b.markDirty = () => {};
  let requests = 0;
  b.t3.imageAsset = () => { requests++; return response(); };
  const projection = {
    thread: { id: 't' },
    messages: [{ id: 'a', role: 'user', text: 'Draw' }, { id: 'b', role: 'assistant', text: 'Done' }],
    visibleTurnItems: [
      { item: { messageId: 'a' } },
      { item: { ...tool, toolName: 't3-code.html_preview', outputOmitted: false, output: [{ type: 'image', mimeType: 'image/png' }] } },
      { item: { ...tool, output: { htmlRender: { ...render, attachmentId: 'other-html' } } }, sourceThreadId: 'elsewhere' },
      { item: tool, sourceThreadId: 't' }, { item: tool }, { item: { messageId: 'b' } },
    ],
  };
  b.views.set('t', { projection, fetchedAt: Date.now() });
  const loading = b.buildSnapshot();
  assert.deepEqual(loading.view.msgs.map((m) => m.r), ['u', 'h', 'a']);
  assert.ok(loading.view.msgs[1].b[0].image.loading);
  b.images.createPage = fakePage;
  b.images.convert = convert;
  await b.images.running;
  const ready = b.buildSnapshot();
  assert.equal(requests, 1);
  assert.notEqual(loading.x.v, ready.x.v);
  const page = ready.view.msgs[1].b[0].image;
  assert.ok(page.html && page.n && page.down && !page.up);
  assert.equal(page.alt, 'Chart || test');
  assert.doesNotMatch(luaAssignment('T3Code_Inbox', ready).toString(), /private-html|private content|tool-one|api\/assets|<!doctype/i);
  assert.equal(await b.speechFor('t', ready.view.msgs[2].n), 'Done');
  const args = ['t', page.page, String(page.n), 'click', '12', '7'];
  b.client.encrypted = false;
  await b.runCommand({ id: 1, verb: 'page', args });
  assert.equal(b.results.at(-1).ok, false);
  b.client.encrypted = true;
  await b.runCommand({ id: 2, verb: 'page', args });
  await b.images.running;
  const after = b.buildSnapshot();
  const updated = after.view.msgs[1].b[0].image;
  assert.notEqual(after.x.v, ready.x.v);
  assert.notEqual(updated.n, page.n);
  assert.equal(updated.done, 2);
  assert.equal(requests, 1);
  const instance = b.images.pages.get(page.page);
  projection.visibleTurnItems = [];
  b.buildSnapshot();
  assert.ok(instance.closed);
});

function cache(t, options) {
  const images = new Images({ addonsDir: sandbox(t), slots: [], read: async () => Buffer.from(html),
    changed() {}, convert, createPage: fakePage, ...options });
  t.after(() => images.select(null, false));
  images.select('thread', true);
  return images;
}

test('interactions are restricted to the current page and screen, with one result per accepted action', async (t) => {
  const events = [];
  const images = cache(t, { changed: (immediate) => events.push(immediate) });
  const { page } = images.preview(request);
  await images.running;
  const first = images.preview(request);
  assert.throws(() => images.interact('other', page, first.n, 'click', 1, 1, 1));
  assert.throws(() => images.interact('thread', 'unknown', first.n, 'reset'));
  for (const args of [['click', 80, 1], ['click', 0, 32], ['click', -1, 1], ['click', 0.2, 0], ['prev'], ['execute']]) {
    assert.throws(() => images.interact('thread', page, first.n, ...args));
  }
  images.interact('thread', page, first.n, 'click', 12, 7, 2);
  assert.throws(() => images.interact('thread', page, first.n, 'click', 12, 7, 3));
  await images.running;
  const current = images.preview(request);
  assert.throws(() => images.interact('thread', page, first.n, 'reset'));
  images.interact('thread', page, current.n, 'click', 12, 7, 4);
  await images.running;
  assert.equal(images.preview(request).done, 4);
  assert.equal(images.preview(request).n, current.n);
  assert.equal(images.slots.length, 2);
  assert.deepEqual(events, [false, true, true]);
  images.interact('thread', page, current.n, 'next', null, null, 5);
  await images.running;
  const bottom = images.preview(request);
  assert.ok(bottom.up && !bottom.down);
  const old = images.pages.get(page);
  images.interact('thread', page, bottom.n, 'reset', null, null, 6);
  await images.running;
  assert.ok(old.closed);
  assert.equal(images.preview(request).n, first.n);
  images.closePages();
  assert.throws(() => images.interact('thread', page, first.n, 'reset'));
});

test('closing mid-download and returning to the same thread cannot resurrect the first job', async (t) => {
  let resolve, opened = 0, reads = 0;
  const images = cache(t, {
    read: () => ++reads === 1 ? new Promise((r) => { resolve = r; }) : Buffer.from(html),
    createPage() { opened++; return fakePage(); },
  });
  const { page } = images.preview(request);
  await Promise.resolve();
  images.closePages();
  images.select('thread', true);
  assert.ok(images.preview(request).loading);
  resolve(Buffer.from(html));
  await images.running;
  assert.equal(reads, 2);
  assert.equal(opened, 1);
  assert.ok(images.preview(request).n);
  const instance = images.pages.get(page);
  images.select('thread', true, null, true);
  const light = images.preview(request);
  assert.ok(instance.closed);
  assert.notEqual(light.page, page);
  await images.running;
  assert.equal(images.preview(request).n, 2);
  images.select('thread', false);
  assert.equal(images.pages.size, 0);
});

test('extra pages load on demand and clicking an expired interactive page safely resets it', async (t) => {
  const images = cache(t);
  const gallery = Array.from({ length: 4 }, (_, i) => ({ ...request, attachmentId: 'chart-' + i }));
  const refs = gallery.map((r) => images.preview(r));
  await images.running;
  assert.equal(images.pages.size, 3);
  const first = images.preview(gallery[0]);
  images.interact('thread', first.page, first.n, 'click', 13, 8, 23);
  await images.running;
  const previous = images.preview(gallery[0]);
  const instance = images.pages.get(first.page);
  const manual = refs[3];
  assert.ok(manual.load);
  images.load('thread', manual.load);
  await images.running;
  assert.equal(images.pages.size, 3);
  assert.ok(images.preview(gallery[3]).n);
  assert.ok(!instance.closed, 'keep the most recently used page');
  instance.close();
  images.interact('thread', previous.page, previous.n, 'next', null, null, 24);
  await images.running;
  const restored = images.preview(gallery[0]);
  assert.ok(restored.note && restored.down && !restored.up);
  assert.equal(restored.n, first.n);
  assert.equal(restored.done, 24);
});

test('missing renderer leaves a retryable caption, and an exhausted texture pool does not offer a futile retry', async (t) => {
  const images = cache(t, { createPage: () => new HtmlPage(null) });
  images.preview(request);
  await images.running;
  const failed = images.preview(request);
  assert.ok(failed.error && failed.load && !failed.n);
  images.createPage = fakePage;
  images.load('thread', failed.load);
  await images.running;
  assert.ok(images.preview(request).n);
  const full = cache(t, { slots: Array(128).fill(null) });
  full.preview(request);
  await full.running;
  const capped = full.preview(request);
  assert.ok(capped.error && !capped.load && !capped.n);
  assert.equal(full.pages.size, 0);
});

test('keep a card next to its message after T3 rolls it out of the activity window, without reloading old tool bodies', async (t) => {
  const dir = sandbox(t);
  const b = new Bridge({ addonsDir: dir, stateDir: dir, log() {} });
  t.after(() => b.stop());
  b.client = { view: 't', flags: 'o', encrypted: true };
  b.markDirty = () => {};
  const messages = ['first', 'middle', 'last'].map((id) => ({ id, text: id, role: 'assistant' }));
  const row = (item) => ({ sourceThreadId: 't', item });
  const first = row({ id: 'start', messageId: 'first' });
  const middle = row({ id: 'mid', messageId: 'middle' });
  const last = row({ id: 'end', messageId: 'last' });
  const older = row({ ...tool, input: { secret: 'omit older tool parameters' } });
  const newer = row({ ...tool, id: 'page2', output: { htmlRender: { ...render, attachmentId: 'second-page', title: 'New' } } });
  const activity = row({ id: 'working', type: 'command_execution' });
  const client = new T3Client({});
  let requests = 0;
  let current = [middle, newer, activity, last];
  client.http = async (pathname) => {
    if (pathname.endsWith('/bounded')) {
      return { historyCursor: 'offset&more?', hasMoreHistory: true, projection: { thread: { id: 't' }, messages, visibleTurnItems: current } };
    }
    const url = new URL(pathname, 'https://example.org');
    assert.equal(url.pathname, '/api/orchestration/threads/t/history');
    assert.equal(url.searchParams.get('cursor'), 'offset&more?');
    requests++;
    return { items: [row({ ...tool, id: 'outside' }), first, older], hasMoreHistory: false };
  };
  b.t3.local.client = client;
  const refresh = async () => {
    await b.refreshView('t', true);
    const msgs = b.buildSnapshot().view.msgs;
    assert.deepEqual(msgs.map((m) => m.t), ['first', 'Chart || test', 'middle', 'New', 'last']);
    assert.equal(await b.speechFor('t', msgs.at(-1).n), 'last');
    assert.doesNotMatch(JSON.stringify(b.views.get('t').projection), /omit older tool parameters/);
  };
  await refresh();
  current = [activity, last];
  await refresh();
  await refresh();
  assert.equal(requests, 1);
  current = [first, middle, last];
  await b.refreshView('t', true);
  assert.deepEqual(b.buildSnapshot().view.msgs.map((m) => m.t), ['first', 'middle', 'last'], 'a rewind removes the old cards');
});

test('failure to fetch optional history does not hide the live reply or retry on every token', async (t) => {
  const dir = sandbox(t);
  const b = new Bridge({ addonsDir: dir, stateDir: dir, log() {} });
  t.after(() => b.stop());
  b.markDirty = () => {};
  b.client = { view: 't', flags: '', encrypted: true };
  b.t3.threadProjection = async () => ({
    historyCursor: 'before', messages: [{ id: 'm', text: 'Live', role: 'assistant' }], visibleTurnItems: [{ item: tool }],
  });
  let requests = 0;
  b.t3.threadHistory = async () => { requests++; throw new Error('history not supported'); };
  await b.refreshView('t', true);
  assert.equal(requests, 0);
  b.client.flags = 'o';
  await b.refreshView('t', true);
  await b.refreshView('t', true);
  assert.equal(requests, 1);
  assert.ok(b.buildSnapshot().view.msgs.some((m) => m.t === 'Live'));
});

test('only the pending page command can briefly hold its ack for a new frame', async (t) => {
  const dir = sandbox(t);
  const b = new Bridge({ addonsDir: dir, stateDir: dir, log() {} });
  t.after(() => b.stop());
  b.markDirty = () => {};
  b.client = { view: 't', flags: 'o', encrypted: true, seq: 3, ackedSeq: 2 };
  b.images = cache(t);
  b.images.select('t', true);
  b.images.preview(request);
  await b.images.running;
  const ready = b.images.preview(request);
  const action = b.runCommand({ id: 3, verb: 'page', args: ['t', ready.page, String(ready.n), 'click', '2', '3'] });
  assert.ok(b.pacedDelay() > 0);
  b.client.seq++;
  assert.equal(b.pacedDelay(), 0, 'new strip input is independent of the old click');
  b.client.seq--;
  b.client.pageAck.until = Date.now() - 1;
  assert.equal(b.pacedDelay(), 0, 'a slow render still gets an ack');
  await action;
  await b.images.running;
});

test('cached Markdown cannot hide an edited reply or a new image on the same text', (t) => {
  const dir = sandbox(t);
  const b = new Bridge({ addonsDir: dir, stateDir: dir, log() {} });
  t.after(() => b.stop());
  b.client = { view: 't', flags: 'o', encrypted: true };
  const message = { role: 'assistant', id: 'a', text: '**Old**' };
  b.views.set('t', { projection: { messages: [message] } });
  const body = () => b.buildSnapshot().view.msgs[0].b;
  assert.equal(body()[0].runs[0][0], 'Old');
  message.text = '**New**';
  assert.equal(body()[0].runs[0][0], 'New');
  message.attachments = [{ id: 'pic', type: 'image', name: 'Caption' }];
  assert.equal(body()[1].image.alt, 'Caption');
  message.attachments = [];
  assert.equal(body().length, 1);
  message.text = 'one **two**\nthree';
  assert.equal(body()[0].runs.at(-1)[0], ' three');
  message.role = 'user';
  assert.equal(body()[0].runs.at(-1)[0], '\nthree', 'the same prompt and answer have different line break rules');
});

test('a live card separates motion from the still, paints an ordinary range locally and reuses unchanged pixels',
  { skip: !findRenderer() && 'T3 Chrome Headless Shell is unavailable', timeout: 20000 }, async (t) => {
    const dir = sandbox(t);
    const source = Buffer.from(`<!doctype html>
      <style>
        html, body { margin:0; background:#123456; }
        @keyframes drift { from { transform:translateY(0) } to { transform:translateY(-16px) } }
        .dot { position:absolute; top:60px; left:120px; width:12px; height:12px;
               animation:drift 2s linear infinite alternate; background:#ffcc22 }
        input { margin:0; position:absolute; top:120px; left:100px; width:300px; height:32px; accent-color:#ed3511 }
      </style>
      <div class="dot"></div><button onclick="const r=document.querySelector('input'); r.replaceWith(r.cloneNode())">Toggle</button>
      <input type="range" min="0" max="12" step="1" value="6">`);
    const slots = [], pages = [];
    const images = new Images({
      addonsDir: dir, slots, read: () => source, changed() {},
      createPage({ live }) {
        const page = new HtmlPage(undefined, 200, live);
        pages.push(page);
        return page;
      },
    });
    t.after(async () => { images.closePages(); await Promise.all(pages.map((p) => p.exited)); });
    const select = async (live = true) => {
      images.select('t', true, 'revision', false, live);
      images.preview(request);
      images.finishSelection();
      await images.running;
      return images.preview(request);
    };
    const first = await select();
    assert.ok(images.hasLiveCard);
    assert.equal(first.motion.actors.length, 1);
    const [x, y, w, h, u, v] = first.motion.actors[0];
    assert.ok(u > first.w && u + w <= first.tw && v + h <= first.th);
    const [track] = first.motion.tracks;
    assert.equal(track.duration, 4000);
    assert.equal(Math.min(...track.points), -160);
    assert.equal(first.buttons.length, 1);
    assert.deepEqual(first.ranges, [[100, 120, 400, 152, 0, 12, 1, 6, 237, 53, 17, 1]]);
    const pixel = (n, x, y) => {
      const bytes = fs.readFileSync(path.join(dir, 'T3Code', 'Media', 'Previews', String(n).padStart(3, '0') + '.tga'));
      const at = 18 + (y * first.tw + x) * 4;
      return [...bytes.subarray(at, at + 4)];
    };
    assert.deepEqual(pixel(first.n, 126, 66), [0x56, 0x34, 0x12, 255]);
    assert.deepEqual(pixel(first.n, 250, 136), [0x56, 0x34, 0x12, 255]);
    assert.deepEqual(pixel(first.n, u + 126 - x, v + 66 - y), [0x22, 0xcc, 0xff, 255]);
    assert.equal(pixel(first.n, u, v)[3], 0, 'transparent margin around the moving part');
    images.interact('t', first.page, first.n, 'drag', 250, 136, 42, '392', '136');
    await images.running;
    const moved = await select();
    assert.equal(moved.done, 42);
    assert.equal(moved.ranges[0][7], 12);
    assert.equal(moved.n, first.n, 'moving only the native control does not need a new texture');
    assert.equal(slots.length, 1);
    const [bx, by] = moved.targets[0];
    images.interact('t', moved.page, moved.n, 'click', bx, by, 43);
    await images.running;
    const replaced = await select();
    assert.notEqual(replaced.ranges[0][11], moved.ranges[0][11], 'replacement invalidates an in-flight slider gesture');
    const still = await select(false);
    assert.equal(images.hasLiveCard, false);
    assert.equal(still.motion, undefined);
    assert.equal(still.ranges, undefined);
    assert.notDeepEqual(pixel(still.n, 250, 136), [0x56, 0x34, 0x12, 255], 'older addons still get the slider in the picture');
  });

test('the T3 browser runs offline scripts, paints CSS, clicks a real control and scrolls a long document',
  { skip: !findRenderer() && 'T3 Chrome Headless Shell is unavailable', timeout: 20000 }, async (t) => {
    const page = new HtmlPage();
    t.after(async () => { page.close(); await page.exited; });
    // Color samples reflect document state. The first green pixel requires
    // opaque storage, a blocked connection and dark mode, all in the page.
    const source = Buffer.from(`<!doctype html>
      <style>
        html, body { margin: 0; }
        body { background: red; height: 1700.125px; }
        button, a { display: block; box-sizing: border-box; width: 100px; height: 40px; }
        @media(prefers-color-scheme:dark) { body.offline { background: lime; } }
      </style>
      <button onclick="requestAnimationFrame(() => {document.body.style.transition='background-color 1s';document.body.style.background='blue'})">Change</button>
      <a href="https://not-a-site.invalid/">Outside</a>
      <button style="margin-top:800px">Lower</button>
      <script>
        let blocked = false;
        try { localStorage.setItem('test', 'test'); } catch { blocked = true; }
        fetch('https://t3-render.invalid/extra').catch(() => {
          if (blocked && !window.RTCPeerConnection) document.body.className='offline';
        });
      </script>`);
    const sample = async ({ data }) => {
      const decoded = await decodePNG(data);
      assert.equal(decoded.width, WIDTH);
      assert.equal(decoded.height, 768);
      return [...decoded.data.subarray((WIDTH - 1) * 4, WIDTH * 4)];
    };
    const initial = await page.capture(source, false);
    assert.deepEqual(initial.targets, [[50, 20]]);
    assert.deepEqual(await sample(initial), [0, 255, 0, 255]);
    const clicked = await page.capture(null, false, { type: 'click', x: 50, y: 20 });
    assert.deepEqual(await sample(clicked), [255, 0, 0, 255]); // BGRA
    const link = await page.capture(null, false, { type: 'click', x: 50, y: 60 });
    assert.deepEqual(await sample(link), [255, 0, 0, 255]);
    const next = await page.capture(null, false, { type: 'next' });
    assert.ok(next.top > 0 && next.top < 768);
    assert.deepEqual(next.targets, [[50, 900 - next.top]]);
    const last = await page.capture(null, false, { type: 'next' });
    assert.equal(last.top + 768, last.full, 'a fractional document height must not leave a phantom page');
    await page.capture(null, false, { type: 'prev' });
    const back = await page.capture(null, false, { type: 'prev' });
    assert.equal(back.top, 0);
    assert.deepEqual(await sample(back), [255, 0, 0, 255]);
  });
