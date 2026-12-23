import { HtmlPage } from './html-render.js';
import { rendererAssets } from './render-assets.js';
import { loadClip, sampleVideo, wav } from './clip.js';
import { officeParts } from './document.js';
import { parseMarkdown } from './markdown.js';

// This function runs in a sandboxed synthetic document. Its arguments are
// encoded as data, not interpolated as HTML, paths or executable source.
async function display(kind, entry, data, light, clip) {
  const main = document.querySelector('main');
  const status = document.documentElement.dataset;
  const raw = Uint8Array.fromBase64 ? Uint8Array.fromBase64(data) : Uint8Array.from(atob(data), (c) => c.charCodeAt(0));
  if (kind === 'audio' || kind === 'video') return clip(kind, raw);
  const text = () => new TextDecoder().decode(raw);
  const ready = () => { status.ready = 'yes'; };
  const error = () => { status.ready = 'failed'; };
  if (kind === 'math') {
    const katex = await import('/assets/' + entry);
    const parts = JSON.parse(text());
    const inline = !parts[0].block;
    main.className = inline ? 'formulas' : 'math';
    // Only equations become pixels. Record their bounds and baselines
    // together, so one bad formula can fall back to its own source.
    if (inline) document.body.style.background = 'transparent';
    for (const part of parts) {
      const span = document.createElement('span');
      try {
        katex.render(part.formula, span, {
          output: 'mathml', displayMode: !inline, maxExpand: 400, maxSize: 8, trust: false, throwOnError: true,
        });
      } catch (err) {
        if (!inline) throw err;
        span.hidden = true;
      }
      if (inline) span.append(document.createElement('i'));
      main.append(span);
    }
    await document.fonts.ready;
    if (inline) {
      const clips = Array.from(main.children, (span) => {
        const b = span.getBoundingClientRect();
        if (span.hidden || b.right > innerWidth || b.bottom > innerHeight || b.width < 2 || b.height < 2) return false;
        const x = Math.floor(b.left), y = Math.floor(b.top);
        const baseline = Math.round(span.lastChild.getBoundingClientRect().top - y);
        return [x, y, Math.ceil(b.right) - x, Math.ceil(b.bottom) - y, baseline];
      });
      if (!clips.some(Boolean)) throw Error('No inline formulas');
      status.clips = JSON.stringify(clips);
    } else if (main.scrollWidth > innerWidth) {
      main.style.fontSize = Math.max(12, 23 * (innerWidth - 40) / main.scrollWidth) + 'px';
      if (main.scrollWidth > innerWidth) throw Error('Equation too wide');
    }
  } else if (kind === 'mermaid') {
    const renderer = await import('/assets/' + entry);
    const result = await renderer.renderAsync(text(), {
      links: false, images: false, zoom: false, maxEdges: 300, config: { theme: light ? 'default' : 'dark' },
    });
    const img = document.createElement('img');
    img.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(result.svg);
    img.style.width = Math.min(688, Math.max(250, result.width || 688)) + 'px';
    main.className = 'diagram';
    main.append(img);
    await img.decode();
  } else if (kind === 'pdf') {
    await import('/assets/worker.mjs');
    await import('/assets/' + entry);
    const doc = await globalThis.pdfjsLib.getDocument({
      data: raw, useWorkerFetch: false, useWasm: false, isEvalSupported: false, enableXfa: false,
      disableAutoFetch: true, useSystemFonts: true, maxImageSize: 16000000,
    }).promise;
    const canvas = document.createElement('canvas');
    main.className = 'paper';
    main.append(canvas);
    let current = 0;
    async function draw(n) {
      const page = await doc.getPage(n);
      const size = page.getViewport({ scale: 1 });
      const viewport = page.getViewport({ scale: Math.min(728 / size.width, 768 / size.height) });
      canvas.width = Math.floor(viewport.width);
      canvas.height = Math.floor(viewport.height);
      await page.render({ canvas, viewport, background: 'white' }).promise;
      page.cleanup();
      status.page = current = n;
      status.pages = doc.numPages;
      ready();
    }
    document.addEventListener('next', () => draw(current + 1).catch(error));
    document.addEventListener('prev', () => draw(current - 1).catch(error));
    await draw(1);
    return;
  } else if (kind === 'markdown') {
    // A document is read-only. Only create known presentation elements
    // and text nodes. Even an embedded image is just its caption here.
    const { source, blocks } = JSON.parse(text());
    const append = (parent, tag, value) => {
      const el = document.createElement(tag);
      if (value) el.textContent = value;
      parent.append(el);
      return el;
    };
    const article = append(main, 'article');
    const pre = append(main, 'pre', source);
    pre.hidden = true;
    const runs = (parent, words) => {
      for (const r of words) {
        const tag = r.style.includes('p') ? 'sup' : r.style.includes('d') ? 'sub' : r.style.includes('c') ? 'code' : 'span';
        const part = append(parent, tag, r.text);
        if (r.style.includes('b')) part.style.fontWeight = 'bold';
        if (r.style.includes('i')) part.style.fontStyle = 'italic';
        if (r.style.includes('s')) part.style.textDecoration = 'line-through';
        if (r.style.includes('u')) part.style.textDecoration = 'underline';
        if (r.url) part.className = 'link';
      }
    };
    let quote;
    for (const b of blocks) {
      if (!b.q) quote = null;
      else if (!quote || b.alertTitle || quote.dataset.level !== String(b.q) || quote.dataset.alert !== (b.alert || '')) {
        quote = append(article, 'section');
        quote.dataset.level = b.q;
        quote.dataset.alert = b.alert || '';
      }
      const row = append(quote || article, b.h ? 'h' + b.h : b.rule ? 'hr' : 'div');
      const indent = (b.level || 0) + (b.d || 0);
      if (indent) row.style.marginLeft = indent * 18 + 'px';
      if (b.alertTitle) row.classList.add('alert');
      if (b.summary) row.classList.add('summary');
      if (b.lead === '[x]' || b.lead === '[ ]') {
        append(row, 'span', b.lead === '[x]' ? '✓' : '').className = 'check';
      } else if (b.lead) append(row, 'b', b.lead + ' ');
      if (b.runs) runs(row, b.runs);
      if (b.image) append(row, 'em', '[Image] ' + (b.image.text || b.image.title || ''));
      if (b.code !== undefined) {
        if (b.title || b.lang) append(row, 'small', b.title || b.lang);
        append(row, 'pre', b.code);
      }
      if (b.rows) {
        const table = append(row, 'table');
        b.rows.forEach((cells, y) => {
          const tr = append(table, 'tr');
          cells.forEach((words, x) => {
            const cell = append(tr, y ? 'td' : 'th');
            cell.style.textAlign = b.align[x] === 'r' ? 'right' : b.align[x] === 'c' ? 'center' : 'left';
            runs(cell, words);
          });
        });
      }
    }
    document.addEventListener('source', () => {
      pre.hidden = !pre.hidden;
      article.hidden = !pre.hidden;
      scrollTo(0, 0);
    });
  } else if (kind === 'text' || kind === 'office') {
    let content = document.createElement('pre');
    if (kind === 'text') {
      content.textContent = text();
    } else {
      const lines = [], strings = [];
      const elements = (doc, tag) => Array.from(doc.getElementsByTagNameNS('*', tag));
      for (const { name, xml } of JSON.parse(text())) {
        const doc = new DOMParser().parseFromString(xml, 'application/xml');
        if (name === 'word/document.xml') {
          // Keep the document's reading order and basic outline. Never
          // import nodes, markup, attributes or links from the source.
          content = document.createElement('article');
          content.className = 'word';
          let remaining = 120000;
          for (const p of elements(doc, 'p').slice(0, 4000)) {
            const runs = elements(p, 't');
            const value = (runs.length ? runs.map((t) => t.textContent).join('') : p.textContent).trim();
            if (!value) continue;
            const style = elements(p, 'pStyle')[0];
            const id = style?.getAttributeNS(p.namespaceURI, 'val') || style?.getAttribute('val') || '';
            const heading = /^heading ?([1-6])$/i.exec(id);
            const tag = /^title$/i.test(id) ? 'h1' : heading ? 'h' + Math.min(6, Number(heading[1]) + 1) : 'p';
            const part = document.createElement(tag);
            part.textContent = value.slice(0, remaining);
            content.append(part);
            remaining -= part.textContent.length;
            if (!remaining) break;
          }
          break;
        } else if (name.endsWith('sharedStrings.xml')) {
          for (const si of elements(doc, 'si')) strings.push(si.textContent.slice(0, 2048));
        } else if (name.includes('worksheets/')) {
          for (const row of elements(doc, 'row').slice(0, 500)) {
            const values = elements(row, 'c').slice(0, 30).map((c) => {
              const v = elements(c, 'v')[0]?.textContent ?? c.textContent;
              return c.getAttribute('t') === 's' ? strings[Number(v)] || '' : v;
            });
            lines.push(values.join('   |   ').slice(0, 4096));
          }
        } else {
          for (const p of elements(doc, 'p')) lines.push(p.textContent.trim());
        }
        if (lines.length > 4000) break;
        lines.push('');
      }
      if (content.tagName === 'PRE') content.textContent = lines.join('\n').trim().slice(0, 120000);
    }
    if (!content.textContent?.trim()) throw Error('No text');
    main.append(content);
  }
  await document.fonts.ready;
  ready();
}

const style = [
  'html,body{margin:0;padding:0;font:17px/1.5 system-ui}main{padding:16px 20px;overflow-wrap:anywhere}',
  'pre{margin:0;font:16px/1.48 monospace;white-space:pre-wrap;tab-size:4}',
  'article{--ink:#8dd5ff;--rule:#8593a150;white-space:pre-wrap}article>*{margin:0 0 10px}',
  '.word{font:18px/1.5 system-ui}.word h1{font-size:27px;line-height:1.25;letter-spacing:-.02em}',
  '.word :is(h2,h3,h4,h5,h6){color:var(--ink);font-size:19px;margin:20px 0 6px}.word h2{font-size:21px}',
  '.word>:first-child{margin-top:0}.word>:last-child{margin-bottom:0}',
  'article .link,article small,article b{color:var(--ink)}article .link{text-decoration:underline}',
  'article section{border-left:3px solid var(--ink);padding-left:12px}article .summary{font-weight:bold}',
  'article .alert{color:var(--ink);font-weight:bold}article section[data-alert="tip"]{--ink:#37b783}',
  'article section[data-alert="warning"]{--ink:#df9127}article section[data-alert="caution"]{--ink:#e16a65}',
  'article .check{display:inline-block;width:14px;height:14px;font:bold 14px/14px system-ui;text-align:center;',
  'border:1px solid currentColor;border-radius:3px;vertical-align:middle;margin:0 7px 2px 0}',
  'article .check:not(:empty){border-color:#42c993;background:#42c993;color:#102a22}',
  'article pre,article code,article th{background:#8593a122}article pre{padding:12px;border-radius:6px}',
  'article code{padding:1px 4px}article table{width:100%;table-layout:fixed;border-collapse:collapse}',
  'article td,article th{border:1px solid var(--rule);padding:5px 8px}article hr{border:0;border-top:1px solid var(--rule)}',
  '@media(prefers-color-scheme:light){article{--ink:#155c88}}',
  '.diagram,.math{display:flex;align-items:center;justify-content:center;min-height:56px}',
  '.diagram{background:#fafafa;color:#151515}.diagram img{display:block;max-height:722px;object-fit:contain}',
  '.math{display:block;white-space:pre-wrap;font:23px/1.7 Georgia,serif;text-align:center}',
  '.formulas{padding:0;display:flex;align-items:flex-start;flex-wrap:wrap;gap:3px;color:white;font:28px/1.05 Georgia,serif}',
  '.formulas>span{padding:3px 5px;white-space:nowrap;flex:none}.formulas i{display:inline-block;width:0;height:0}',
  '.formulas math,.math math{font-family:"Cambria Math","STIX Two Math",math}.paper{padding:0;display:flex;justify-content:center}',
].join('');

export class MediaPage extends HtmlPage {
  constructor(kind, executable) {
    super(executable, 80);
    this.kind = kind;
    this.generated = true;
    this.renderTimeout = 15000;
  }

  async start(bytes, light) {
    const kind = this.kind;
    let entry;
    if (['mermaid', 'math', 'pdf'].includes(kind)) {
      const bundle = await rendererAssets(kind);
      this.modules = bundle.modules;
      entry = bundle.entry;
    }
    if (kind === 'office') bytes = Buffer.from(JSON.stringify(officeParts(bytes)));
    if (kind === 'text' || kind === 'markdown') {
      bytes = bytes.subarray(0, 120000);
      if (bytes.includes(0)) throw new Error('binary document');
      if (kind === 'markdown') {
        const raw = bytes.toString('utf8');
        const excerpt = raw.length <= 24000 ? raw : raw.slice(0, 24000).replace(/[\ud800-\udbff]$/, '') + '\n\n… See source for more.';
        // Strip destinations before passing the tree into the viewer.
        // Repeated reference links need just one bit of styling metadata.
        const blocks = parseMarkdown(excerpt, { light });
        bytes = Buffer.from(JSON.stringify({ source: raw, blocks }, (key, value) =>
          key === 'src' ? undefined : key === 'url' ? !!value : value));
      }
    }
    const args = JSON.stringify([kind, entry, bytes.toString('base64'), light]).replaceAll('<', '\\u003c');
    const html = '<!doctype html><style>' + style + 'body{' + (light ? 'background:#fff;color:#15191e' : 'background:#12171f;color:#e5e9ef') +
      '}</style><main></main><script type="module">(' + display.toString() + ')(...' + args + ', ' + loadClip.toString() +
      ').catch(()=>{document.documentElement.dataset.ready="failed"});</script>';
    await super.start(Buffer.from(html), light);
    await this.ready();
    if (kind === 'math') {
      const clips = await this.evaluate('document.documentElement.dataset.clips');
      if (clips) {
        this.clips = JSON.parse(clips);
        await this.send('Emulation.setDefaultBackgroundColorOverride', { color: { r: 0, g: 0, b: 0, a: 0 } });
      }
    }
    if (kind === 'video' || kind === 'audio') {
      const [seconds, pcm] = await this.evaluate('[Number(document.documentElement.dataset.seconds),document.documentElement.dataset.pcm]');
      this.clip = { seconds, audio: pcm ? wav(Buffer.from(pcm, 'base64')) : undefined };
      if (kind === 'video') {
        // Keep each pipe response under the browser protocol buffer limit,
        // including noisy, nearly incompressible frames.
        this.clip.frames = [];
        for (let i = 0; i < Math.ceil(seconds * 8); i += 12) {
          const frames = await this.evaluate('(' + sampleVideo.toString() + ')(' + i + ')');
          this.clip.frames.push(...frames.map((s) => Buffer.from(s, 'base64')));
        }
      }
    }
  }

  async ready() {
    const result = await this.evaluate('new Promise(resolve=>{const tick=()=>{const d=document.documentElement.dataset;if(d.ready)resolve([d.ready,Number(d.page),Number(d.pages)]);else setTimeout(tick,15)};tick()})');
    if (result[0] !== 'yes') throw new Error('media preview unavailable');
    this.page = result[1];
    this.pages = result[2];
  }

  async input(action) {
    if (this.kind === 'markdown' && action.type === 'source') {
      await this.evaluate('document.dispatchEvent(new Event("source"))');
      return;
    }
    if (action.type !== 'next' && action.type !== 'prev') throw new Error('invalid page action');
    if (this.kind !== 'pdf') return super.input(action);
    await this.evaluate('document.documentElement.dataset.ready="";document.dispatchEvent(new Event("' + action.type + '"))');
    await this.ready();
  }

  async capture(...args) {
    const frame = await super.capture(...args);
    if (this.kind === 'markdown') frame.raw = await this.evaluate('document.querySelector("article").hidden');
    if (this.clips) frame.clips = this.clips;
    if (this.clip) Object.assign(frame, this.clip);
    if (this.page) Object.assign(frame, { number: this.page, pages: this.pages });
    return frame;
  }
}
