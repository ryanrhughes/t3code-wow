// Read static renderer modules from the local T3 web client. No session,
// workspace, attachment or diagram text goes to this endpoint. Code runs
// only in the offline browser, never in Node or in a published HTML card.
import { readRuntime } from './t3.js';

let cache;
const scripts = (source) => new Set(Array.from(source.matchAll(/(?:\/?assets\/|\.\/)([a-zA-Z0-9_.-]+\.(?:js|mjs))\b/g), (m) => m[1]));

function asset(source, name) {
  const file = [...scripts(source)].find((s) => s.startsWith(name + '-') && /^[\w-]+\.(?:js|mjs)$/.test(s.slice(name.length + 1)));
  if (!file) throw new Error('T3 renderer unavailable');
  return file;
}

async function read(origin, file) {
  const response = await fetch(new URL(file ? '/assets/' + file : '/', origin), {
    signal: AbortSignal.timeout(4000), redirect: 'error',
  });
  if (!response.ok || (file && !/javascript/.test(response.headers.get('content-type')))) throw new Error('T3 client asset unavailable');
  const chunks = [];
  let total = 0;
  for await (const chunk of response.body) {
    if ((total += chunk.length) > 6 * 1024 * 1024) throw new Error('T3 client asset too large');
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString('utf8');
}

async function client(origin) {
  const index = await read(origin, asset(await read(origin), 'index'));
  const main = await read(origin, asset(index, 'main'));
  return { markdown: asset(main, 'ChatMarkdown'), documents: asset(main, 'pageScrollController') };
}

async function load(origin, client, kind) {
  const modules = new Map();
  if (kind === 'pdf') {
    const view = await read(origin, asset(await read(origin, client.documents), 'PdfViewer'));
    // The PDF viewer embeds the standalone PDF.js library between the
    // React imports and its UI. Only load the library and its matching
    // worker, never the rest of the application. Fail closed on new builds.
    const start = view.search(/\b[\w$]+=typeof process==[\x60"]object[\x60"]&&process\+/);
    const end = view.indexOf('};', view.indexOf('globalThis.pdfjsLib={'));
    if (start < 0 || end <= start || !view.slice(start, end).includes('globalThis.pdfjsLib={')) throw new Error('PDF renderer unavailable');
    modules.set('pdf.js', 'var ' + view.slice(start, end + 2));
    modules.set('worker.mjs', await read(origin, asset(view, 'pdf.worker.min')));
    return { modules, entry: 'pdf.js' };
  }
  const md = await read(origin, client.markdown);
  const entry = asset(md, kind === 'math' ? 'katex' : 'lazy');
  const pending = new Set([entry]);
  let bytes = 0;
  while (pending.size) {
    if (pending.size + modules.size > 96) throw new Error('Unexpected renderer dependencies');
    await Promise.all([...pending].slice(0, 6).map(async (file) => {
      const src = await read(origin, file);
      if ((bytes += src.length) > 8 * 1024 * 1024) throw new Error('Renderer too large');
      modules.set(file, src);
      pending.delete(file);
      for (const f of scripts(src)) if (!modules.has(f) && /^[\w-]+\.js$/.test(f)) pending.add(f);
    }));
  }
  return { modules, entry };
}

export async function rendererAssets(kind) {
  const url = new URL(readRuntime().origin);
  if (!['127.0.0.1', '[::1]', 'localhost'].includes(url.hostname) || !['http:', 'https:'].includes(url.protocol)) {
    throw new Error('Local T3 client unavailable');
  }
  if (cache?.origin !== url.origin) cache = { origin: url.origin, client: client(url.origin), renderers: new Map() };
  const c = cache;
  try {
    const names = await c.client;
    if (!c.renderers.has(kind)) c.renderers.set(kind, load(c.origin, names, kind));
    return await c.renderers.get(kind);
  } catch (err) {
    if (c === cache) cache = null;
    throw err;
  }
}
