// Small, repeating CSS translations can play at UI speed without streaming
// screenshots. Sample the browser's own easing and SVG coordinate transforms.
// Only positions and pixels leave the offline renderer. No CSS is sent to WoW.
import { decodePNG, texture } from './image-codec.js';

// Runs in the private measurement world. Ignore complex, overlapping or
// clipped elements. They stay in the still frame, with Play as a fallback.
function sample(width, height) {
  const steps = 24, candidates = [];
  const animations = document.getAnimations();
  if (!animations.length || animations.length > 128) return;
  const allowed = new Set(['offset', 'computedOffset', 'easing', 'composite', 'transform', 'translate']);
  for (const a of animations) {
    const el = a.effect?.target;
    if (!el || a.playState !== 'running' || a.playbackRate <= 0 || el.closest('defs,button,a,input,textarea,select,[contenteditable]')) continue;
    if (el.getAnimations({ subtree: true }).length !== 1 || el.matches('canvas,video') || el.querySelector('canvas,video')) continue;
    const timing = a.effect.getTiming();
    if (timing.iterations !== Infinity || !(timing.duration >= 200 && timing.duration <= 30000)) continue;
    const keys = a.effect.getKeyframes();
    if (keys.length > 40 || keys.some((k) => Object.keys(k).some((name) => !allowed.has(name)))) continue;
    if (keys.some((k) => k.transform && !/^(?:translate(?:[XYZ]|3d)?\([^()]+\)\s*)+$|^none$/.test(k.transform))) continue;
    const rect = el.getBoundingClientRect();
    if (rect.width < 2 || rect.height < 2 || rect.width > 96 || rect.height > 96) continue;
    let node = el, selector = '', paint = '';
    while (node && node !== document.documentElement) {
      const style = getComputedStyle(node);
      if (+style.opacity === 0 || style.visibility !== 'visible' || node.parentElement?.children.length > 512) break;
      paint += '|' + style.opacity + '|' + style.filter;
      selector = '>:nth-child(' + (1 + Array.prototype.indexOf.call(node.parentElement.children, node)) + ')' + selector;
      node = node.parentElement;
      if (selector.length > 520) break;
    }
    if (node !== document.documentElement) continue;
    const period = timing.duration * (timing.direction.startsWith('alternate') ? 2 : 1);
    // Chromium clamps the sampled position if an animation is seeking
    // before its active time. Start on an equivalent, positive cycle.
    const start = timing.delay + Math.ceil(Math.max(0, -timing.delay) / period) * period;
    candidates.push({ el, a, time: a.currentTime, delay: timing.delay, start, period, selector: ':root' + selector, paint, path: [] });
    if (candidates.length >= 16) break;
  }
  if (!candidates.length) return;
  const actors = [], tracks = [], selectors = [], painted = [];
  // A referenced SVG definition can animate independently in every <use>
  // shadow tree. Freeze those copies for a stable, reusable background.
  const symbols = [];
  for (const a of animations) {
    const el = a.effect?.target;
    if (el?.closest('defs') && el.classList.length && el.classList[0].length <= 128 && a.effect.getTiming().iterations === Infinity) {
      const selector = CSS.escape(el.localName) + '.' + CSS.escape(el.classList[0]);
      if (!document.querySelector(selector + ':not(defs *)')) symbols.push(selector);
    }
  }
  const sheet = new CSSStyleSheet();
  // Hold a single pose while separating the foreground and background.
  // Resume the original timeline even if an optional layer cannot be read.
  globalThis.restoreMotion = () => {
    document.adoptedStyleSheets = document.adoptedStyleSheets.filter((s) => s !== sheet);
    for (const c of candidates) {
      if (c.a.playState === 'idle') continue;
      c.a.currentTime = c.time;
      c.a.play();
    }
    delete globalThis.showBackdrop;
    delete globalThis.restoreMotion;
  };
  for (const c of candidates) c.a.pause();
  for (let i = steps - 1; i >= 0; i--) {
    for (const c of candidates) c.a.currentTime = c.start + c.period * i / steps;
    for (const c of candidates) c.path[i] = c.el.getBoundingClientRect();
  }

  // Use the unused columns of this picture's power-of-two texture.
  let u = width + 2, v = 1, row = 0;
  const tw = 2 ** Math.ceil(Math.log2(width)), th = 2 ** Math.ceil(Math.log2(height));
  const ids = new Map();
  for (const c of candidates) {
    const r = c.path[0], x = Math.floor(r.x) - 1, y = Math.floor(r.y) - 1;
    const w = Math.ceil(r.right) - x + 1, h = Math.ceil(r.bottom) - y + 1;
    if (c.path.some((b) => b.left < 2 || b.top < 2 || b.right > width - 2 || b.bottom > height - 2 ||
        Math.abs(b.width - r.width) > 0.1 || Math.abs(b.height - r.height) > 0.1)) continue;
    if (actors.some(([l, t, sw, sh]) => l < x + w && x < l + sw && t < y + h && y < t + sh)) continue;
    const points = c.path.flatMap((b) => [Math.round(10 * (b.x - r.x)), Math.round(10 * (b.y - r.y))]);
    if (!points.some((n) => n !== 0)) continue;
    if (u + w >= tw) { v += row + 2; u = width + 2; row = 0; }
    if (u + w >= tw || v + h >= th) break;
    const duration = Math.round(c.period / c.a.playbackRate);
    if (!(duration > 0 && duration < 120000)) continue;
    const key = duration + '/' + points.join(',');
    if (!ids.has(key)) ids.set(key, tracks.push({ duration, points }));
    actors.push([x, y, w, h, u, v, ids.get(key), Math.round(-c.delay / c.a.playbackRate)]);
    selectors.push(c.selector);
    // The isolated world keeps DOM identity and paint information private.
    // Reuse only pixels of unchanged, simple elements at the same position.
    let signature;
    if (c.el.getElementsByTagName('*').length <= 8 && c.el.textContent.length <= 128) {
      const styles = [c.el, ...c.el.querySelectorAll('*')].map((el) => {
        const s = getComputedStyle(el);
        return [s.color, s.background, s.fill, s.stroke, s.opacity, s.filter, s.boxShadow].join('|');
      });
      const markup = c.el.outerHTML;
      if (markup.length <= 2048) signature = [r.x, r.y, r.width, r.height, c.paint, ...styles, markup].join('|');
    }
    painted.push({ el: c.el, signature });
    row = Math.max(row, h);
    u += w + 2;
  }
  if (!actors.length) { globalThis.restoreMotion(); return; }
  document.adoptedStyleSheets.push(sheet);
  const items = selectors.flatMap((s) => [s, s + ' *']).join(',');
  const reuse = painted.every(({ el, signature }) => signature && globalThis.t3Ink?.get(el) === signature);
  globalThis.showBackdrop = () => {
    sheet.replaceSync(items + '{visibility:hidden!important}' + (symbols.length ? symbols.join(',') + '{animation:none!important}' : ''));
  };
  sheet.replaceSync('*{visibility:hidden!important}html,body{background:transparent!important}' +
    items + '{visibility:visible!important}');
  if (reuse) {
    // Even when the ink is cached, flush the hidden pose once. Otherwise
    // SVG <use> copies can retain a different glow on each identical click.
    document.documentElement.getBoundingClientRect();
    globalThis.showBackdrop();
  } else {
    globalThis.t3Ink = new WeakMap(painted.map(({ el, signature }) => [el, signature]));
  }
  return { actors, tracks, reuse };
}

export async function captureMotion(page, clip, screenshot) {
  let sampled = false;
  try {
    const info = await page.evaluate('(' + sample.toString() + ')(' + clip.width + ',' + clip.height + ')');
    if (!info?.actors?.length) return;
    sampled = true;
    const { reuse, ...plan } = info;
    if (reuse && page.lastInk) return { data: await screenshot(clip), ...page.lastInk, plan };
    const left = Math.min(...plan.actors.map((a) => a[0]));
    const top = Math.min(...plan.actors.map((a) => a[1]));
    const right = Math.max(...plan.actors.map((a) => a[0] + a[2]));
    const bottom = Math.max(...plan.actors.map((a) => a[1] + a[3]));
    await page.send('Emulation.setDefaultBackgroundColorOverride', { color: { r: 0, g: 0, b: 0, a: 0 } });
    let ink;
    try {
      ink = await screenshot({ x: left, y: clip.y + top, width: right - left, height: bottom - top, scale: 1 });
    } finally {
      await page.send('Emulation.setDefaultBackgroundColorOverride');
    }
    await page.evaluate('showBackdrop()');
    page.lastInk = { ink, left, top };
    return { data: await screenshot(clip), ...page.lastInk, plan };
  } catch (err) {
    page.lastInk = undefined;
    if (!page.closed) await page.evaluate('delete globalThis.t3Ink; globalThis.restoreMotion?.()');
    sampled = false;
    throw err;
  } finally {
    if (sampled && !page.closed) await page.evaluate('globalThis.restoreMotion?.()');
  }
}

// Assemble a single texture. A button click or slider change still consumes
// at most one new texture name, regardless of how many lights are moving.
export async function packMotion({ data, ink, left, top, plan }) {
  const [picture, overlay] = await Promise.all([decodePNG(data), decodePNG(ink)]);
  const packed = texture(picture);
  for (const [x, y, w, h, u, v] of plan.actors) {
    if (u < picture.width || u + w > packed.tw || v + h > packed.th ||
        x < left || y < top || x - left + w > overlay.width || y - top + h > overlay.height) throw new Error('invalid layer bounds');
    for (let i = 0; i < h; i++) {
      const start = ((y - top + i) * overlay.width + x - left) * 4;
      overlay.data.copy(packed.tga, 18 + ((v + i) * packed.tw + u) * 4, start, start + w * 4);
    }
  }
  return packed;
}
