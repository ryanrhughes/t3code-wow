// The game caches textures by filename. Give each distinct image its own
// name until the client exits, including across /reload and bridge restarts.
// Nothing here consumes a live-update slot or changes a slot manifest.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { ADDON, replaceFile } from './slots.js';
import { encodePNG } from './codec.js';
import { imageTexture } from './image-codec.js';
import { website } from './image-source.js';
import { HtmlPage } from './html-render.js';
import { MediaPage } from './media-render.js';
import { sheets } from './clip.js';
import { packMotion } from './card-motion.js';

const paged = (request) => request.html || ['pdf', 'text', 'office'].includes(request.media);

const COUNT = 128;
const PER_VIEW = 12;
const LIVE_PAGES = 3;
const folder = (addonsDir) => path.join(addonsDir, ADDON, 'Media', 'Previews');
const name = (i, ext = '.tga') => String(i).padStart(3, '0') + ext;
const hash = (data) => createHash('sha256').update(data).digest('hex');

// Give the game a fixed set of names to index at launch. An install during
// play must not replace any textures the running client has already used.
export function prepareImages(addonsDir) {
  const dir = folder(addonsDir);
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  for (let i = 1; i <= COUNT; i++) {
    for (const ext of ['.tga', '.wav']) {
      const file = path.join(dir, name(i, ext));
      if (!fs.existsSync(file)) fs.writeFileSync(file, '', { flag: 'wx', mode: 0o600 });
    }
  }
}

export function clearImages(addonsDir) {
  const dir = folder(addonsDir);
  if (!fs.existsSync(dir)) return;
  for (let i = 1; i <= COUNT; i++) {
    for (const ext of ['.tga', '.wav']) {
      const file = path.join(dir, name(i, ext));
      try {
        if (fs.statSync(file).size) replaceFile(file, '');
      } catch {} // A file still open stays reserved until the next client.
    }
  }
}

export class Images {
  constructor({ addonsDir, slots, read, changed, convert = imageTexture, createPage = ({ media, drawing, markdown, height, live }) => media || drawing ? new MediaPage(markdown ? 'markdown' : media || drawing) : new HtmlPage(undefined, height, live) }) {
    this.dir = folder(addonsDir);
    this.slots = slots;
    this.read = read;
    this.convert = convert;
    this.changed = changed;
    this.results = new Map();
    this.onDemand = new Map();
    this.queue = [];
    this.checked = new Map();
    this.createPage = createPage;
    this.pages = new Map();
    this.references = new Map();
    this.jobs = new Map();
  }

  // Build a synchronous snapshot from ready previews. Pending work is
  // serialized so a gallery can't monopolize the capture helper or memory.
  select(threadId, enabled, revision, light = false, live = false) {
    this.live = live;
    if (!enabled || this.threadId !== threadId || this.light !== light) this.closePages();
    if (this.threadId !== threadId) {
      this.threadId = threadId;
      this.results.clear();
      this.checked.clear();
      this.jobs.clear();
      this.queue.length = 0;
    }
    this.enabled = enabled;
    this.revision = revision;
    this.light = light;
    this.wanted = new Set();
    this.onDemand.clear();
    this.references.clear();
  }

  closePages() {
    this.enabled = false;
    for (const page of this.pages.values()) page.close();
    this.pages.clear();
    this.references.clear();
    // A download may finish after a close and reopen of the same view.
    // Detach that job so it can't start a browser or replace a new result.
    for (const [key, job] of this.jobs) {
      if (!paged(job.request) && !job.request.media && !job.request.drawing) continue;
      this.jobs.delete(key);
      if (this.results.get(key)?.loading) this.results.delete(key);
    }
  }

  get hasLiveCard() {
    if (!this.enabled || !this.live) return false;
    for (const [key, request] of this.references) {
      if (request.html && this.results.get(key)?.n) return true;
    }
    return false;
  }

  finishSelection() {
    for (const [key, page] of this.pages) {
      if (!this.references.has(key)) {
        page.close();
        this.pages.delete(key);
      }
    }
  }

  preview(request) {
    if (request.html || request.media || request.drawing) request = { ...request, light: this.light };
    if (request.html && this.live) request.live = true;
    const key = hash(this.threadId + '\0' + JSON.stringify(request)).slice(0, 24);
    if (!this.wanted.has(key) && this.wanted.size >= PER_VIEW) return { error: 'More images in T3 Code' };
    this.wanted.add(key);
    const site = website(request.src);
    const cached = this.results.get(key);
    if (paged(request)) {
      this.references.set(key, request);
      if (cached?.error && this.slots.length >= COUNT) return { page: key, ...cached };
      if (cached?.error || (!cached && (request.media || this.references.size > LIVE_PAGES))) {
        this.onDemand.set(key, request);
        return { page: key, ...cached, load: key, host: site?.hostname || 'T3 Code' };
      }
      if (!cached && this.enabled) this.enqueue(key, request, false);
      return { page: key, ...cached || { loading: true } };
    }
    if (cached?.error && request.media && this.slots.length < COUNT) {
      this.onDemand.set(key, request);
      return { ...cached, load: key, host: site?.hostname || 'T3 Code' };
    }
    if (cached) {
      // A later turn can overwrite a file at the same path. Keep showing
      // its last preview until the new bytes have been checked. Attachments
      // and embedded data already have immutable identities.
      const file = request.src && !site && !/^data:/i.test(request.src);
      if (this.enabled && file && !cached.loading && this.checked.get(key) !== this.revision) {
        this.enqueue(key, request, false);
      }
      return request.media ? { resource: key, ...cached } : cached;
    }
    if (site || request.itemId || request.media) {
      this.onDemand.set(key, request);
      return { load: key, host: site?.hostname || 'T3 Code' };
    }
    if (this.enabled) this.enqueue(key, request, false);
    return { loading: true };
  }

  // Draw on a copy of the exact, already decoded preview. The player
  // chooses rectangles, never a file name or a source URL.
  annotate(threadId, n, boxes) {
    const visible = this.enabled && this.threadId === threadId && Number.isInteger(n) && n >= 1 && n <= COUNT &&
      [...this.wanted].some((key) => this.results.get(key)?.n === n);
    if (!visible) throw new Error('Open the image before marking it.');
    const { w, h, tw, th } = this.slots[n - 1];
    if (tw > 1024 || th > 1024 || w > tw || h > th || !boxes.length || boxes.length > 8) throw new Error('Check the marked areas.');
    const input = path.join(this.dir, name(n));
    const stat = fs.lstatSync(input);
    if (!stat.isFile() || stat.size !== 18 + tw * th * 4) throw new Error('Preview unavailable.');
    const tga = fs.readFileSync(input);
    const data = Buffer.alloc(w * h * 4);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const src = 18 + (y * tw + x) * 4, dest = (y * w + x) * 4;
        data[dest] = tga[src + 2];
        data[dest + 1] = tga[src + 1];
        data[dest + 2] = tga[src];
        data[dest + 3] = tga[src + 3];
      }
    }
    for (const box of boxes) {
      if (!/^\d{1,4},\d{1,4},\d{1,4},\d{1,4}$/.test(box)) throw new Error('Invalid mark.');
      const [l, t, r, b] = box.split(',').map(Number);
      if (l >= r || r > w || t >= b || b > h) throw new Error('Draw inside the picture.');
      const edge = Math.max(2, Math.round(Math.max(w, h) / 270));
      for (let y = t; y < b; y++) {
        for (let x = l; x < r; x++) {
          const d = Math.min(y - t, b - 1 - y, x - l, r - 1 - x);
          if (d < edge) data.writeUInt32BE(d === 0 && edge > 2 ? 0x321910ff : 0xffb027ff, (y * w + x) * 4);
        }
      }
    }
    return { data: encodePNG({ width: w, height: h, data }, true), name: 'marked-image.png', mime: 'image/png' };
  }

  load(threadId, key, id) {
    if (threadId !== this.threadId || !this.enabled || !this.onDemand.has(key)) throw new Error('That image is no longer in view.');
    this.results.delete(key);
    this.enqueue(key, this.onDemand.get(key), true, undefined, id);
    this.onDemand.delete(key);
  }

  interact(threadId, key, frame, type, x, y, id, arg, endY) {
    const request = this.references.get(key);
    const current = this.results.get(key);
    if (threadId !== this.threadId || !this.enabled || !request || !current?.n || Number(frame) !== current.n) {
      throw new Error('That page has changed. Try again.');
    }
    if (this.jobs.has(key)) throw new Error('The page is updating.');
    const source = request.markdown && type === 'source';
    if (request.media && !source && !['reset', 'prev', 'next'].includes(type)) throw new Error('Use the document page controls.');
    const input = { type, x, y, id };
    const inside = (a, b) => Number.isInteger(a) && Number.isInteger(b) && a >= 0 && a < current.w && b >= 0 && b < current.h;
    if (['click', 'drag', 'text'].includes(type)) {
      if (!inside(x, y)) throw new Error('Click inside the page.');
      if (type === 'text') {
        if (typeof arg !== 'string' || arg.length > 1000 || !current.fields?.some(([l, t, r, b]) => x >= l && x < r && y >= t && y < b)) {
          throw new Error('Select an editable text field first.');
        }
        input.text = arg;
      } else if (type === 'drag') {
        if (!/^\d+$/.test(arg) || !/^\d+$/.test(endY) || !inside(Number(arg), Number(endY))) throw new Error('Drag inside the page.');
        input.endX = Number(arg);
        input.endY = Number(endY);
      }
    } else if (!source && type !== 'reset' && type !== 'animate' && !(type === 'next' && current.down) && !(type === 'prev' && current.up)) {
      throw new Error('That page action is unavailable.');
    }
    this.enqueue(key, request, false, input);
  }

  enqueue(key, request, web, action, loadId) {
    this.checked.set(key, this.revision);
    if (!this.results.has(key)) this.results.set(key, { loading: true });
    const job = { threadId: this.threadId, key, request, web, action, loadId };
    this.jobs.set(key, job);
    if (action || loadId) this.queue.unshift(job);
    else this.queue.push(job);
    if (!this.running) this.running = Promise.resolve().then(() => this.drain());
  }

  async render(job, current) {
    const { key, threadId, request, action } = job;
    let page = this.pages.get(key);
    const before = this.results.get(key);
    let input = action;
    let note;
    if (action?.type === 'reset') {
      page?.close();
      input = null;
    }
    if (!page || page.closed) {
      // Never direct a click on an old state into a freshly reset document.
      if (before?.done && input) {
        input = null;
        note = 'Page reset after inactivity. Try again.';
      }
      const bytes = await this.read(threadId, request, job.web);
      if (!current()) return;
      this.pages.delete(key);
      if (this.pages.size >= LIVE_PAGES) {
        const oldest = this.pages.keys().next().value;
        this.pages.get(oldest).close();
        this.pages.delete(oldest);
      }
      page = this.createPage(request);
      this.pages.set(key, page);
      return { ...await page.capture(bytes, request.light, input), note };
    }
    this.pages.delete(key);
    this.pages.set(key, page);
    return page.capture(null, request.light, input);
  }

  async still(job, current) {
    const { request } = job;
    const bytes = request.drawing ? Buffer.from(request.source) : await this.read(job.threadId, request, job.web);
    if (!current()) return;
    const page = this.createPage(request);
    try {
      return await page.capture(bytes, request.light);
    } finally {
      page.close();
    }
  }

  async store(data, current, rendered, audio, sheet) {
    const digest = audio ? hash(hash(data) + hash(audio)) : hash(data);
    // The service can have restarted after an addon manager removed
    // generated media. Never send a stale reservation for an empty file.
    let index = this.slots.findIndex((s, i) => s?.digest === digest
      && fs.statSync(path.join(this.dir, name(i + 1)), { throwIfNoEntry: false })?.size === 18 + s.tw * s.th * 4
      && (!audio || fs.statSync(path.join(this.dir, name(i + 1, '.wav')), { throwIfNoEntry: false })?.size === audio.length));
    if (index < 0) {
      // After an abrupt stop there can be a texture on disk whose
      // reservation never made it to state.json. Don't reuse it.
      fs.mkdirSync(this.dir, { recursive: true, mode: 0o700 });
      while (this.slots.length < COUNT && fs.statSync(path.join(this.dir, name(this.slots.length + 1)), { throwIfNoEntry: false })?.size) {
        this.slots.push(null);
      }
      if (this.slots.length >= COUNT) return { error: 'Restart WoW for more images' };
      const { tga, w, h, tw, th } = sheet || await this.convert(data, rendered);
      if (!current()) return;
      index = this.slots.length;
      if (audio && !replaceFile(path.join(this.dir, name(index + 1, '.wav')), audio)) throw new Error('audio in use');
      if (!replaceFile(path.join(this.dir, name(index + 1)), tga)) throw new Error('texture in use');
      this.slots.push({ digest, w, h, tw, th });
    }
    const { w, h, tw, th } = this.slots[index];
    return { n: index + 1, w, h, tw, th };
  }

  async drain() {
    while (this.queue.length) {
      const job = this.queue.shift();
      const { threadId, key, request, web, action } = job;
      const current = () => this.jobs.get(key) === job && this.wanted.has(key)
        && (request.light === undefined || (this.enabled && this.light === request.light));
      let result;
      try {
        if (!current()) continue;
        const page = paged(request) ? await this.render(job, current)
          : request.media || request.drawing ? await this.still(job, current) : null;
        if (!current()) continue;
        const data = page ? page.data : await this.read(threadId, request, web);
        if (!current()) continue;
        if (page?.layer) {
          const packed = await packMotion(page.layer);
          result = await this.store(packed.tga, current, true, null, packed);
          if (result?.n) result.motion = page.layer.plan;
        } else result = await this.store(data, current, !!page, page?.audio);
        if (result?.n && page) {
          result.up = (page.number ? page.number > 1 : page.top > 0) || undefined;
          result.down = (page.number ? page.number < page.pages : page.top + result.h < page.full) || undefined;
          if (page.number) result.pagination = page.number + ' / ' + page.pages;
          else if (request.media === 'text' || request.media === 'office') {
            // Adjacent captures can overlap, especially at the bottom.
            result.top = page.top;
            result.full = page.full;
          }
          result.targets = page.targets?.length ? page.targets : undefined;
          result.fields = page.fields?.length ? page.fields : undefined;
          if (page.buttons?.length) result.buttons = page.buttons;
          if (page.clips) result.clips = page.clips;
          if (request.markdown) {
            result.markdown = true;
            if (page.raw) result.raw = true;
          }
          if (page.ranges?.length) result.ranges = page.ranges;
          result.note = page.note;
          if (page.frames) {
            result.clip = await sheets(page.frames, page.seconds, (sheet) => this.store(sheet.tga, current, true, null, sheet));
            if (!result.clip) result.note = 'Restart WoW for more previews';
          }
          if (page.audio) {
            result.clip ??= { seconds: page.seconds };
            result.clip.sound = result.n;
          }
        }
      } catch (error) {
        result = { error: request.media ? 'Preview unavailable' : request.html ? (error?.code === 'NO_RENDERER' ? 'HTML renderer missing' : 'Page unavailable') : 'Image unavailable' };
      } finally {
        if (this.jobs.get(key) === job) {
          const valid = current();
          this.jobs.delete(key);
          if (valid && result) {
            if (paged(request) && result.error) {
              this.pages.get(key)?.close();
              this.pages.delete(key);
            }
            const before = this.results.get(key);
            // A retry can finish with the same error. Identify the click
            // so the addon can distinguish that from the previous result.
            const interactive = !!(action || job.loadId);
            if (interactive) result.done = action?.id ?? job.loadId;
            this.results.set(key, result);
            if (interactive || before?.n !== result.n || before?.error !== result.error) this.changed(interactive);
          } else this.results.delete(key);
        }
      }
    }
    this.running = null;
  }
}
