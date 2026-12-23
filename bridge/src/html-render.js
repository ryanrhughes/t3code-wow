// T3's HTML renderer installs Chrome Headless Shell under its own home.
// Use a private profile and a pair of pipes. Never open a debugging port,
// load HTML from a file URL, or run a script in the bridge's JS context.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { t3Home } from './t3.js';
import { captureMotion } from './card-motion.js';

export const WIDTH = 728;
const HEIGHT = 768;
const PAGE = 'https://t3-render.invalid/page';
const POLICY = [
  'sandbox allow-scripts', "default-src 'none'", "script-src 'unsafe-inline'", "style-src 'unsafe-inline'",
  'img-src data: blob:', 'font-src data:', 'media-src data: blob:', "base-uri 'none'", "form-action 'none'",
].join('; ');
// Only bridge-authored preview documents can import bundled display modules.
// Every request still goes through the offline, exact-name interceptor below.
const MODULE_POLICY = POLICY.replace("script-src 'unsafe-inline'", "script-src 'unsafe-inline' https://t3-render.invalid")
  .replace('font-src data:', 'font-src data: blob:');
const PERMISSIONS = ['camera', 'microphone', 'geolocation', 'display-capture', 'payment', 'usb',
  'clipboard-read', 'clipboard-write'].map((name) => name + '=()').join(', ');

// Keep ordinary in-page anchors and controls. A link out to a website
// would replace the document with an offline error screen.
const RESTRICT = `
  delete window.RTCPeerConnection;
  delete window.webkitRTCPeerConnection;
  addEventListener('click', event => {
    const link = event.composedPath().find(node => node.matches?.('a[href], area[href]'));
    if (link && !link.getAttribute('href').startsWith('#')) event.preventDefault();
  }, true);
`;

// Give the action and the resulting layout a paint each. Finish finite
// transitions so the still frame shows the new state, not an in-between
// chart. Timers and rAF are throttled while the page is hidden.
const SETTLE = `new Promise(resolve => {
  const timeout = setTimeout(() => resolve(true), 90);
  requestAnimationFrame(() => requestAnimationFrame(() => {
    clearTimeout(timeout);
    for (const a of document.getAnimations()) {
      if (a.playState === 'running' && Number.isFinite(a.effect?.getComputedTiming().endTime)) {
        try { a.finish(); } catch {}
      }
    }
    resolve(true);
  }));
})`;

// The bounded projection normally has { htmlRender } directly. Older
// providers keep an MCP envelope or JSON in a text part. Accept references
// only from a completed T3 render, never from message text or tool input.
const TOOL = /^(?:(?:mcp__)?t3[-_]?code(?:[-_]direct)?(?:__|[.:/]| *· *))?html_render$/i;

export function htmlReference(item) {
  if (item?.type !== 'dynamic_tool') return;
  if (item.toolName !== 'execute' && !TOOL.test(item.toolName)) return;
  if (item.status && item.status !== 'completed') return;
  let value = item.output;
  for (let i = 0; i < 6 && value; i++) {
    if (typeof value === 'string') {
      if (value.length > 16384) return;
      try { value = JSON.parse(value); } catch { return; }
    } else if (Array.isArray(value)) {
      value = value[0]?.text;
    } else {
      if (value.error || value.isError || value.is_error || value._tag === 'OrchestratorMcpFailure') return;
      if (value.htmlRender) {
        const { attachmentId, title, height, heights } = value.htmlRender;
        if (typeof attachmentId !== 'string' || !/^[a-z0-9_-]{1,256}$/i.test(attachmentId)
          || typeof title !== 'string' || !Number.isFinite(height) || height <= 0) return;
        const measured = Array.isArray(heights) && heights.find((pair) => Array.isArray(pair) && pair[0] === WIDTH)?.[1];
        return { attachmentId, title: title.trim() || 'HTML', height: Number.isFinite(measured) && measured > 0 ? measured : height };
      }
      value = value.structuredContent ?? value.content ?? value.text;
    }
  }
}

export function findRenderer(home = t3Home()) {
  const platform = {
    win32: process.arch === 'ia32' ? 'win32' : 'win64',
    darwin: process.arch === 'arm64' ? 'mac-arm64' : 'mac-x64',
    linux: process.arch === 'arm64' ? 'linux-arm64' : 'linux64',
  }[process.platform];
  if (!platform) return;
  const root = path.join(home, 'tools', 'chrome-headless-shell', platform);
  const exe = process.platform === 'win32' ? 'chrome-headless-shell.exe' : 'chrome-headless-shell';
  try {
    const versions = fs.readdirSync(root).filter((v) => /^\d+(?:\.\d+){3}$/.test(v));
    for (const v of versions.sort((a, b) => b.localeCompare(a, 'en', { numeric: true }))) {
      const file = path.join(root, v, exe);
      if (fs.statSync(file, { throwIfNoEntry: false })?.isFile()) return file;
    }
  } catch {}
}

// Text entry is opt-in and restricted to ordinary editors. Do not expose
// field values, password inputs, file controls or payment/autofill fields.
const EDITOR = `el && el.matches('textarea,input:not([type]),input[type=text],input[type=search],input[type=number],input[type=email],input[type=tel],input[type=url]') &&
  !el.readOnly && !el.disabled && !/password|credit|cc-|one-time/i.test(el.autocomplete || '')`;

// Measure the real document after scripts and fonts settle. Only numeric
// geometry crosses back. Control rectangles support D-pad selection.
const MEASURE = `(() => {
  const root = document.documentElement;
  const scroller = document.scrollingElement || root;
  // The root can end at a fractional pixel beyond the last reachable
  // scroll position. Don't offer another page at the bottom.
  const height = scroller.scrollHeight > innerHeight ? scroller.scrollHeight : Math.min(innerHeight, root.getBoundingClientRect().height);
  const targets = [], fields = [], buttons = [], ranges = [], sliders = [];
  const identities = globalThis.rangeIds ??= { elements: new WeakMap(), next: 0 };
  for (const el of document.querySelectorAll('button, [role=button], input, textarea, summary, [role=tab], [onclick], [tabindex="0"], a[href^="#"]')) {
    if (el.disabled || el.hidden || el.type === 'file' || el.type === 'password') continue;
    const r = el.getBoundingClientRect();
    const x = Math.floor(r.x + r.width / 2), y = Math.floor(r.y + r.height / 2);
    if (r.width && r.height && x >= 0 && x < innerWidth && y >= 0 && y < innerHeight && el.contains(document.elementFromPoint(x, y))) {
      targets.push([x, y]);
      const box = [Math.floor(r.left), Math.floor(r.top), Math.ceil(r.right), Math.ceil(r.bottom)];
      if (${EDITOR}) fields.push(box);
      else if (el.matches('button,[role=button],summary,[role=tab],input[type=button],input[type=submit]')) buttons.push(box);
      else if (el.type === 'range' && r.width >= 36 && r.width > r.height && r.left >= 0 && r.right <= innerWidth
               && r.top >= 0 && r.bottom <= innerHeight && getComputedStyle(el).direction === 'ltr'
               && getComputedStyle(el).appearance === 'auto' && getComputedStyle(el).writingMode === 'horizontal-tb') {
        const low = Number(el.min || 0), high = Number(el.max || 100);
        const step = el.step === 'any' ? 0 : Number(el.step || 1);
        if (Number.isFinite(low) && Number.isFinite(high) && Number.isFinite(step) && Number.isFinite(el.valueAsNumber)
            && high - low >= 0.001 && (step === 0 || step >= 0.001) && Math.max(Math.abs(low), Math.abs(high), step) < 1e9) {
          const rgb = getComputedStyle(el).accentColor.match(/[0-9]+/g);
          // Keep custom sliders in the browser. An ordinary horizontal
          // range is painted by WoW so its thumb can follow the pointer.
          let node = el, selector = '';
          while (node?.parentElement && selector.length <= 500 && node.parentElement.children.length <= 512) {
            selector = '>:nth-child(' + (Array.prototype.indexOf.call(node.parentElement.children, node) + 1) + ')' + selector;
            node = node.parentElement;
          }
          if (node === document.documentElement) {
            sliders.push(':root' + selector);
            // A new control at the exact same coordinates must not inherit
            // a drag that was started on the previous control.
            if (!identities.elements.has(el)) identities.elements.set(el, ++identities.next);
            const color = rgb?.length === 3 ? rgb.map(Number) : [46, 148, 245];
            ranges.push([...box, low, high, step, el.valueAsNumber, ...color, identities.elements.get(el)]);
          }
        }
      }
    }
    if (targets.length === 24) break;
  }
  globalThis.hideSliders = () => {
    const sheet = new CSSStyleSheet();
    sheet.replaceSync(sliders.join(',') + '{opacity:0!important}');
    document.adoptedStyleSheets.push(sheet);
    globalThis.restoreSliders = () => {
      document.adoptedStyleSheets = document.adoptedStyleSheets.filter((s) => s !== sheet);
      delete globalThis.restoreSliders;
    };
  };
  return { height, top: Math.round(scrollY), targets, fields, buttons, ranges };
})()`;

export class HtmlPage {
  constructor(executable = findRenderer(), height = 80, live = false) {
    this.live = live;
    this.executable = executable;
    this.minHeight = Math.max(80, Math.min(Math.ceil(height), HEIGHT));
    this.pending = new Map();
    this.nextId = 1;
    this.buffer = '';
  }

  // Chrome's pipe protocol carries NUL-terminated UTF-8 JSON. No output
  // from a document is evaluated as a bridge command.
  receive(chunk) {
    this.buffer += chunk;
    if (this.buffer.length > 8 * 1024 * 1024) return this.close();
    let end;
    while ((end = this.buffer.indexOf('\0')) !== -1) {
      const json = this.buffer.slice(0, end);
      this.buffer = this.buffer.slice(end + 1);
      let message;
      try { message = JSON.parse(json); } catch { return this.close(); }
      const { id, result, error, method, params } = message;
      if (id && this.pending.has(id)) {
        const waiter = this.pending.get(id);
        this.pending.delete(id);
        if (error) waiter.reject(new Error('preview command failed: ' + waiter.method));
        else waiter.resolve(result);
      } else if (method === 'Fetch.requestPaused') {
        // Fulfil only the initial synthetic navigation. Block every other
        // request, including navigations initiated by links or scripts.
        const requestId = params.requestId;
        const script = this.modules && /^https:\/\/t3-render\.invalid\/assets\/([\w.-]+)$/.exec(params.request.url)?.[1];
        if (this.html && params.request.url === PAGE && params.resourceType === 'Document') {
          const body = this.html;
          this.html = null;
          this.send('Fetch.fulfillRequest', {
            requestId, responseCode: 200, body,
            responseHeaders: [
              { name: 'Content-Type', value: 'text/html; charset=utf-8' },
              { name: 'Content-Security-Policy', value: this.modules ? MODULE_POLICY : POLICY },
              { name: 'Permissions-Policy', value: PERMISSIONS },
              { name: 'Referrer-Policy', value: 'no-referrer' },
              { name: 'Cache-Control', value: 'no-store' },
            ],
          }).catch(() => this.close());
        } else if (script && this.modules.has(script) && params.resourceType === 'Script') {
          this.send('Fetch.fulfillRequest', {
            requestId, responseCode: 200, body: Buffer.from(this.modules.get(script)).toString('base64'),
            responseHeaders: [{ name: 'Content-Type', value: 'text/javascript' }, { name: 'Access-Control-Allow-Origin', value: '*' }],
          }).catch(() => this.close());
        } else {
          this.send('Fetch.failRequest', { requestId, errorReason: 'BlockedByClient' }).catch(() => {});
        }
      } else if (method === 'Page.loadEventFired' && this.html === null) {
        this.loaded?.();
      } else if (method === 'Page.javascriptDialogOpening') {
        this.send('Page.handleJavaScriptDialog', { accept: false }).catch(() => {});
      }
    }
  }

  send(method, params = {}) {
    return new Promise((resolve, reject) => {
      if (this.closed || !this.child) return reject(new Error('preview closed'));
      const id = this.nextId++;
      this.pending.set(id, { method, resolve, reject });
      this.child.stdio[3].write(JSON.stringify({ id, method, params, sessionId: this.sessionId }) + '\0');
    });
  }

  async start(bytes, light) {
    if (!this.executable) throw Object.assign(new Error('no HTML renderer'), { code: 'NO_RENDERER' });
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 't3wow-page-'));
    const args = [
      '--headless=new', '--remote-debugging-pipe', '--user-data-dir=' + dir, '--no-first-run', '--no-default-browser-check',
      '--disable-background-networking', '--disable-component-update', '--disable-extensions', '--disable-sync',
      '--hide-scrollbars', '--disable-gpu', '--mute-audio', '--block-new-web-contents',
      // A card has no display to sync to. Do not spend a screen refresh
      // per mouse event or screenshot. The target is frozen between actions.
      ...(this.live ? ['--disable-frame-rate-limit'] : []),
      '--host-resolver-rules=MAP * ~NOTFOUND', '--force-webrtc-ip-handling-policy=disable_non_proxied_udp',
      '--js-flags=--max-old-space-size=96', 'about:blank',
    ];
    const child = this.child = spawn(this.executable, args, { stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'], windowsHide: true });
    this.exited = new Promise((resolve) => child.once('close', () => {
      this.close();
      fs.promises.rm(dir, { force: true, recursive: true, maxRetries: 4, retryDelay: 100 }).catch(() => {}).then(resolve);
    }));
    for (const emitter of [child, child.stdio[3], child.stdio[4]]) emitter.on('error', () => this.close());
    child.stdio[4].setEncoding('utf8').on('data', (chunk) => this.receive(chunk));
    const { targetId } = await this.send('Target.createTarget', { url: 'about:blank' });
    await this.send('Browser.setDownloadBehavior', { behavior: 'deny' });
    this.sessionId = (await this.send('Target.attachToTarget', { targetId, flatten: true })).sessionId;
    await this.send('Page.enable');
    await this.send('Page.setInterceptFileChooserDialog', { enabled: true });
    await this.send('Page.addScriptToEvaluateOnNewDocument', { source: RESTRICT });
    await this.send('Emulation.setDeviceMetricsOverride', { width: WIDTH, height: HEIGHT, deviceScaleFactor: 1, mobile: false });
    await this.send('Emulation.setEmulatedMedia', { features: [
      { name: 'prefers-color-scheme', value: light ? 'light' : 'dark' },
      { name: 'prefers-reduced-motion', value: this.live ? 'no-preference' : 'reduce' },
    ] });
    await this.send('Network.emulateNetworkConditions', { offline: true, latency: 0, downloadThroughput: 0, uploadThroughput: 0 });
    await this.send('Fetch.enable', { patterns: [{ urlPattern: '*' }] });
    this.html = bytes.toString('base64');
    const loaded = new Promise((resolve) => { this.loaded = resolve; });
    const nav = await this.send('Page.navigate', { url: PAGE });
    if (nav.errorText) throw new Error('preview navigation failed');
    await loaded;
    const world = await this.send('Page.createIsolatedWorld', { frameId: nav.frameId, worldName: 't3wow-measure' });
    this.world = world.executionContextId;
    await this.evaluate('document.fonts.ready.then(() => true)');
  }

  async evaluate(expression) {
    const { result, exceptionDetails } = await this.send('Runtime.evaluate', {
      expression, contextId: this.world, returnByValue: true, awaitPromise: true,
    });
    if (exceptionDetails) throw new Error('preview layout failed');
    return result.value;
  }

  async input(action) {
    const { type, x, y } = action;
    const point = (a, b) => Number.isInteger(a) && Number.isInteger(b) && a >= 0 && a < WIDTH && b >= 0 && b < HEIGHT;
    if (type === 'text') {
      if (!point(x, y) || typeof action.text !== 'string' || action.text.length > 1000) throw new Error('invalid field');
      const allowed = await this.evaluate(`(() => {
        const el = document.elementFromPoint(${x},${y});
        if (!(${EDITOR})) return false;
        el.focus();
        if (document.activeElement !== el || !(${EDITOR})) return false;
        el.select();
        return true;
      })()`);
      if (!allowed) throw new Error('field no longer available');
      if (action.text) await this.send('Input.insertText', { text: action.text });
      else await this.send('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Backspace', windowsVirtualKeyCode: 8 });
      await this.evaluate('document.activeElement?.blur()');
    } else if (type === 'click' || type === 'drag') {
      const { endX = x, endY = y } = action;
      if (!point(x, y) || !point(endX, endY)) throw new Error('invalid point');
      const mouse = (type, x, y, buttons) => this.send('Input.dispatchMouseEvent', {
        type, x, y, button: 'left', buttons, clickCount: 1,
      });
      await mouse('mousePressed', x, y, 1);
      if (type === 'drag') {
        // A slider needs only its release position. Await each step on
        // custom controls or the browser may coalesce the whole gesture.
        const steps = this.ranges?.some(([l, t, r, b]) => x >= l && x < r && y >= t && y < b) ? 1 : 12;
        for (let i = 1; i <= steps; i++) await mouse('mouseMoved', x + (endX - x) * i / steps, y + (endY - y) * i / steps, 1);
      }
      await mouse('mouseReleased', endX, endY, 0);
    } else if (type === 'next' || type === 'prev') {
      await this.evaluate(type === 'next' ? 'scrollBy({ top: 704, behavior: "instant" })' : 'scrollBy({ top: -704, behavior: "instant" })');
    } else throw new Error('invalid action');
  }

  // Record a short loop only on request. The game plays it from texture
  // sheets without a stream of slot writes or activity in the idle browser.
  async motion(clip) {
    const frames = [], start = Date.now();
    const scale = 254 / Math.max(clip.width, clip.height);
    for (let i = 0; i < 24; i++) {
      const wait = start + 125 * i - Date.now();
      if (wait > 0) await delay(wait);
      const frame = await this.send('Page.captureScreenshot', { format: 'png', fromSurface: true, clip: { ...clip, scale } });
      frames.push(Buffer.from(frame.data, 'base64'));
    }
    return { frames, seconds: Math.max(3, (Date.now() - start) / 1000) };
  }

  // Freeze the document between captures.
  async capture(bytes, light, action) {
    clearTimeout(this.idle);
    const timeout = setTimeout(() => this.close(), this.renderTimeout || 8000);
    try {
      if (!this.child) await this.start(bytes, light);
      else await this.send('Page.setWebLifecycleState', { state: 'active' });
      // Thawing a headless page alone leaves document.visibilityState
      // hidden. Emulate focus only within this isolated browser target.
      await this.send('Emulation.setFocusEmulationEnabled', { enabled: true });
      const animate = action?.type === 'animate';
      if (animate) {
        await this.send('Emulation.setEmulatedMedia', { features: [
          { name: 'prefers-color-scheme', value: light ? 'light' : 'dark' },
          { name: 'prefers-reduced-motion', value: 'no-preference' },
        ] });
      } else if (action) {
        await this.input(action);
        await this.evaluate(SETTLE);
      } else if (!this.generated) await delay(120);
      let info = await this.evaluate(MEASURE);
      const motion = animate && await this.motion({
        x: 0, y: info.top, width: WIDTH, height: Math.min(HEIGHT, Math.max(this.minHeight, Math.ceil(info.height))),
      });
      if (animate) info = await this.evaluate(MEASURE);
      // T3 measures a page at several widths when publishing. Keep its
      // height as a floor for canvases with no in-flow content.
      const full = Math.min(20000, Math.max(this.minHeight, Math.ceil(info.height)));
      const height = Math.min(HEIGHT, full);
      const clip = { x: 0, y: info.top, width: WIDTH, height, scale: 1 };
      const screenshot = async (area) => {
        const { data } = await this.send('Page.captureScreenshot', {
          format: 'png', fromSurface: true, clip: area, optimizeForSpeed: true,
        });
        return Buffer.from(data, 'base64');
      };
      this.ranges = info.ranges;
      const live = this.live && !animate;
      const ranges = live && info.ranges.length ? info.ranges : undefined;
      let layer, data;
      try {
        if (ranges) await this.evaluate('hideSliders()');
        if (live) layer = await captureMotion(this, clip, screenshot).catch(() => null);
        data = layer?.data ?? await screenshot(clip);
      } finally {
        if (ranges && !this.closed) await this.evaluate('restoreSliders()');
      }
      await this.send('Emulation.setFocusEmulationEnabled', { enabled: false });
      await this.send('Page.setWebLifecycleState', { state: 'frozen' });
      this.idle = setTimeout(() => this.close(), 120000);
      this.idle.unref();
      const targets = info.targets.filter(([, y]) => y < height);
      return { data, top: info.top, full, targets, fields: info.fields, buttons: info.buttons, ranges,
        ...(layer && { layer }), ...motion };
    } catch (err) {
      this.close();
      throw err;
    } finally {
      clearTimeout(timeout);
    }
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    clearTimeout(this.idle);
    this.loaded?.();
    this.html = null;
    for (const waiter of this.pending.values()) waiter.reject(new Error('preview closed'));
    this.pending.clear();
    this.child?.kill();
  }
}
