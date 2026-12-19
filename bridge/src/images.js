// The game caches textures by filename. Give each distinct image its own
// name until the client exits, including across /reload and bridge restarts.
// Nothing here consumes a live-update slot or changes a slot manifest.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { ADDON, replaceFile } from './slots.js';
import { imageTexture } from './image-codec.js';
import { website } from './image-source.js';
import { HtmlPage } from './html-render.js';

const COUNT = 128;
const PER_VIEW = 12;
const LIVE_PAGES = 3;
const folder = (addonsDir) => path.join(addonsDir, ADDON, 'Media', 'Previews');
const name = (i) => String(i).padStart(3, '0') + '.tga';
const hash = (data) => createHash('sha256').update(data).digest('hex');

// Give the game a fixed set of names to index at launch. An install during
// play must not replace any textures the running client has already used.
export function prepareImages(addonsDir) {
  const dir = folder(addonsDir);
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  for (let i = 1; i <= COUNT; i++) {
    const file = path.join(dir, name(i));
    if (!fs.existsSync(file)) fs.writeFileSync(file, '', { flag: 'wx', mode: 0o600 });
  }
}

export function clearImages(addonsDir) {
  const dir = folder(addonsDir);
  if (!fs.existsSync(dir)) return;
  for (let i = 1; i <= COUNT; i++) {
    const file = path.join(dir, name(i));
    try {
      if (fs.statSync(file).size) replaceFile(file, '');
    } catch {} // A file still open stays reserved until the next client.
  }
}

export class Images {
  constructor({ addonsDir, slots, read, changed, convert = imageTexture, createPage = ({ height }) => new HtmlPage(undefined, height) }) {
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
  select(threadId, enabled, revision, light = false) {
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
      if (!job.request.html) continue;
      this.jobs.delete(key);
      if (this.results.get(key)?.loading) this.results.delete(key);
    }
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
    if (request.html) request = { ...request, light: this.light };
    const key = hash(this.threadId + '\0' + JSON.stringify(request)).slice(0, 24);
    if (!this.wanted.has(key) && this.wanted.size >= PER_VIEW) return { error: 'More images in T3 Code' };
    this.wanted.add(key);
    const site = website(request.src);
    const cached = this.results.get(key);
    if (request.html) {
      this.references.set(key, request);
      if (cached?.error && this.slots.length >= COUNT) return cached;
      if (cached?.error || (!cached && this.references.size > LIVE_PAGES)) {
        this.onDemand.set(key, request);
        return { page: key, ...cached, load: key, host: 'T3 Code' };
      }
      if (!cached && this.enabled) this.enqueue(key, request, false);
      return { page: key, ...cached || { loading: true } };
    }
    if (cached) {
      // A later turn can overwrite a file at the same path. Keep showing
      // its last preview until the new bytes have been checked. Attachments
      // and embedded data already have immutable identities.
      const file = request.src && !site && !/^data:/i.test(request.src);
      if (this.enabled && file && !cached.loading && this.checked.get(key) !== this.revision) {
        this.enqueue(key, request, false);
      }
      return cached;
    }
    if (site || request.itemId) {
      this.onDemand.set(key, request);
      return { load: key, host: site?.hostname || 'T3 Code' };
    }
    if (this.enabled) this.enqueue(key, request, false);
    return { loading: true };
  }

  load(threadId, key) {
    if (threadId !== this.threadId || !this.enabled || !this.onDemand.has(key)) throw new Error('That image is no longer in view.');
    this.results.delete(key);
    this.enqueue(key, this.onDemand.get(key), true);
    this.onDemand.delete(key);
  }

  interact(threadId, key, frame, type, x, y, id) {
    const request = this.references.get(key);
    const current = this.results.get(key);
    if (threadId !== this.threadId || !this.enabled || !request || !current?.n || Number(frame) !== current.n) {
      throw new Error('That page has changed. Try again.');
    }
    if (this.jobs.has(key)) throw new Error('The page is updating.');
    if (type === 'click') {
      if (!Number.isInteger(x) || !Number.isInteger(y) || x < 0 || x >= current.w || y < 0 || y >= current.h) throw new Error('Click inside the page.');
    } else if (type !== 'reset' && !(type === 'next' && current.down) && !(type === 'prev' && current.up)) {
      throw new Error('That page action is unavailable.');
    }
    this.enqueue(key, request, false, { type, x, y, id });
  }

  enqueue(key, request, web, action) {
    this.checked.set(key, this.revision);
    if (!this.results.has(key)) this.results.set(key, { loading: true });
    const job = { threadId: this.threadId, key, request, web, action };
    this.jobs.set(key, job);
    if (action) this.queue.unshift(job);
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
      const bytes = await this.read(threadId, request, false);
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

  async store(data, current, rendered) {
    const digest = hash(data);
    // The service can have restarted after an addon manager removed
    // generated media. Never send a stale reservation for an empty file.
    let index = this.slots.findIndex((s, i) => s?.digest === digest
      && fs.statSync(path.join(this.dir, name(i + 1)), { throwIfNoEntry: false })?.size === 18 + s.tw * s.th * 4);
    if (index < 0) {
      // After an abrupt stop there can be a texture on disk whose
      // reservation never made it to state.json. Don't reuse it.
      fs.mkdirSync(this.dir, { recursive: true, mode: 0o700 });
      while (this.slots.length < COUNT && fs.statSync(path.join(this.dir, name(this.slots.length + 1)), { throwIfNoEntry: false })?.size) {
        this.slots.push(null);
      }
      if (this.slots.length >= COUNT) return { error: 'Restart WoW for more images' };
      const { tga, w, h, tw, th } = await this.convert(data, rendered);
      if (!current()) return;
      index = this.slots.length;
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
        && (!request.html || (this.enabled && this.light === request.light));
      let result;
      try {
        if (!current()) continue;
        const page = request.html && await this.render(job, current);
        if (!current()) continue;
        const data = page ? page.data : await this.read(threadId, request, web);
        if (!current()) continue;
        result = await this.store(data, current, request.html);
        if (result?.n && page) {
          result.up = page.top > 0 || undefined;
          result.down = page.top + result.h < page.full || undefined;
          result.targets = page.targets?.length ? page.targets : undefined;
          result.note = page.note;
        }
      } catch (error) {
        result = { error: request.html ? (error?.code === 'NO_RENDERER' ? 'HTML renderer missing' : 'Page unavailable') : 'Image unavailable' };
      } finally {
        if (this.jobs.get(key) === job) {
          const valid = current();
          this.jobs.delete(key);
          if (valid && result) {
            if (request.html && result.error) {
              this.pages.get(key)?.close();
              this.pages.delete(key);
            }
            const before = this.results.get(key);
            if (action) result.done = action.id;
            this.results.set(key, result);
            if (action || before?.n !== result.n || before?.error !== result.error) this.changed(!!action);
          } else this.results.delete(key);
        }
      }
    }
    this.running = null;
  }
}
