// The same Markdown as layout blocks for the window, WoW text for older
// addons and the game's voice, and plain text for the desktop voice.
import { mediaKind } from './document.js';
import { fileName, localFile, parseMarkdown } from './markdown.js';

const GOLD = 'ffffd100';
const WHITE = 'ffffffff';
const CODE = 'ffa8c7fa';
const DIM = 'ff9d9d9d';

const color = (hex, s) => `|c${hex}${s}|r`;

// Characters agents use often that the game's fonts don't have (they show as
// empty boxes), with plain stand-ins. Arrows, check marks and crosses were seen as
// boxes in game; punctuation such as — … • · “ ” and math such as ≥ draw fine.
const GLYPHS = {
  '→': '->', '⟶': '->', '➜': '->', '➔': '->', '➡': '->',
  '←': '<-', '⟵': '<-', '⬅': '<-',
  '↔': '<->', '⟷': '<->',
  '⇒': '=>', '⟹': '=>', '⇐': '<=', '⇔': '<=>',
  '↑': '^', '⬆': '^', '↓': 'v', '⬇': 'v',
  '✓': 'OK', '✔': 'OK', '✅': 'OK', '✗': 'X', '✘': 'X', '❌': 'X',
  '⚠': '!', '️': '',
};
const GLYPH_RE = new RegExp(`[${Object.keys(GLYPHS).join('')}]`, 'gu');

// The game's fonts draw Latin-1 letters (â î é ü ...) but not Latin Extended ones:
// Romanian ă ș ț (and ş ţ), Czech ě ř, Polish ą ę ő ... show as boxes. Drop their
// accents instead (ă -> a, ș -> s). Letters with no decomposition (ł đ ı) get a
// plain stand-in.
const LATIN_EXT_RE = /[Ā-ɏḀ-ỿ]/gu;
const LATIN_EXT_PLAIN = { 'ł': 'l', 'Ł': 'L', 'đ': 'd', 'Đ': 'D', 'ı': 'i', 'ħ': 'h', 'Ħ': 'H', 'ŧ': 't', 'Ŧ': 'T', 'ŀ': 'l', 'Ŀ': 'L' };
const foldLatinExt = (c) => LATIN_EXT_PLAIN[c] ?? c.normalize('NFD').replace(/\p{M}/gu, '');

// WoW treats "|" as an escape character; double it so text can't inject markup.
// Also swaps in stand-ins for characters the game can't draw.
export function escapeWow(s) {
  return String(s ?? '')
    .normalize('NFC')
    .replace(/\|/g, '||')
    .replace(GLYPH_RE, (c) => GLYPHS[c])
    .replace(LATIN_EXT_RE, foldLatinExt);
}

// Never split a surrogate pair at a snapshot or speech boundary.
function cut(text, limit) {
  return text.slice(0, limit).replace(/[\ud800-\udbff]$/, '');
}

// A data URI can be much longer than the message. Account for its position
// in the text, not its bytes. Never put the bytes into a Lua string.
function withoutImageData(md, data) {
  return String(md ?? '').replace(/data:image\/[\w.+-]+;base64,[a-z0-9+/]+=*/gi, (uri) => {
    if (!data) return '[image]';
    const key = 'data:image/' + data.size;
    if (data.size < 16 && uri.length <= 16 * 1024 * 1024) data.set(key, uri);
    return key;
  });
}

function source(md, maxChars, options) {
  const data = new Map();
  const input = withoutImageData(md, data);
  return { blocks: parseMarkdown(cut(input, maxChars), options), truncated: input.length > maxChars, data };
}

// A selection is made in visible text, before glyph substitutions and WoW
// escapes. List bullets, code headers and link targets aren't selectable.
export function selectionText(md, raw = false, options) {
  const input = withoutImageData(md).replace(/\0/g, '�').replace(/\r\n?/g, '\n')
    .replace(/!?\[([^\]\n]*)\]\((?:t3-context:|attachment:|t3-citation:)[^)\n]*\)/gi, '$1');
  if (raw) return input;
  const read = (runs) => runs.map((r) => r.text).join('');
  return parseMarkdown(input, options).flatMap((b) => {
    if (b.code !== undefined) return [b.code];
    if (b.rows) return b.rows.flat().map(read);
    if (b.runs) return [read(b.runs)];
    return [];
  }).join('\n');
}

// The addon selects bytes in the strings it paints. Recover the original
// characters here, including a glyph displayed as several ASCII characters
// and a tab expanded for code. Do this work only when a quote is attached.
export function inlineSelection(md, limit, from, to, length) {
  const blocks = source(md, limit).blocks;
  let text = '', bytes = 0, start, end;
  const render = (s, code) => {
    if (!code) return escapeWow(s);
    const literal = s.replace(/\|/g, '||');
    return code === 'block' ? literal.replace(/\t/g, '    ') : literal;
  };
  function append(raw, code = false) {
    const s = code ? raw : raw.normalize('NFC');
    const shown = render(s, code);
    const next = bytes + Buffer.byteLength(shown);
    if ((from >= bytes && from < next) || (to > bytes && to <= next)) {
      let pos = bytes, offset = text.length;
      for (const ch of s) {
        const after = pos + Buffer.byteLength(render(ch, code));
        if (pos === from) start = offset;
        if (after === to) end = offset + ch.length;
        pos = after;
        offset += ch.length;
      }
    }
    text += s;
    bytes = next;
  }
  let first = true;
  function line(runs, code) {
    if (!first) append('\n');
    first = false;
    if (code !== undefined) append(code, 'block');
    else for (const run of runs) append(run.text, run.style?.includes('c'));
  }
  for (const block of blocks) {
    if (block.code !== undefined || block.runs) line(block.runs, block.code);
    if (block.rows) for (const cells of block.rows) for (const cell of cells) line(cell);
  }
  if (bytes !== length || start === undefined || end === undefined || !text.slice(start, end).trim()) {
    throw new Error('The text changed. Select the passage again.');
  }
  if (end - start > 8000) throw new Error('Select up to 8,000 characters to cite.');
  return { text, start, end };
}

export function imageAttachments(message) {
  const images = new Map();
  for (const a of message.attachments || []) {
    if (a?.id && (a.type === 'image' || /^image\//i.test(a.mimeType) || mediaKind(a.name, a.mimeType))) images.set(a.id, a);
  }
  for (const r of message.context?.records || []) {
    if ((r.kind === 'image' || mediaKind(r.name, r.mimeType)) && r.attachmentId) {
      const original = images.get(r.attachmentId);
      images.set(r.attachmentId, { ...original, id: r.attachmentId, mimeType: original?.mimeType || r.mimeType, name: r.name || r.label || original?.name, contextId: r.contextId });
    }
  }
  return [...images.values()];
}

function fallback(runs, base) {
  return runs.map(([text, style = '', url]) => {
    const ink = style.includes('c') ? CODE : url ? 'ff71d5ff' : style.includes('b') ? WHITE : style.includes('i') ? GOLD : style.includes('s') ? DIM : base;
    return ink ? color(ink, text) : text;
  }).join('');
}

function fallbackBlock(block) {
  const { image, code, rule, rows, runs, h, d, q, lead } = block;
  const prefix = '  '.repeat(Math.max(0, (d || 0) - 1)) + (lead ? color(GOLD, lead) + ' ' : '');
  if (image) return prefix + '[' + (image.media || 'image') + ': ' + image.alt + ']';
  if (code !== undefined) return prefix + color(CODE, '  ' + code.replace(/\n/g, '\n  '));
  if (rule) return color(DIM, '—————');
  if (rows) return rows.map((row) => row.map((cell) => fallback(cell)).join('  ·  ')).join('\n');
  return prefix + fallback(runs, h ? GOLD : q ? DIM : undefined);
}

// Copy targets are separate from the bridge's preview references.
// Neither a destination nor a title can become a WoW escape.
function copyTarget(url) {
  if (!url || url.length > 2048 || /[\x00-\x1f]/.test(url) ||
      /^(?:javascript|data|vbscript|t3-context|t3-citation|attachment):/i.test(url.trimStart())) return;
  if (url[0] === '#') {
    try {
      const decoded = decodeURIComponent(url);
      if (!/[\x00-\x1f]/.test(decoded)) return escapeWow(decoded);
    } catch {} // Preserve literal percent signs in fragments.
  }
  return url.replace(/\|/g, '||');
}

function pack(runs, formulas, fileFor) {
  return runs.map(({ text, style, url, formula, citation }) => {
    const label = style.includes('c') ? text.replace(/\|/g, '||') : escapeWow(text);
    const file = url && fileFor(url);
    const target = citation ? (file && copyTarget(fileName(url))) : copyTarget(url);
    let math;
    if (formula && formulas && (formulas.has(formula) || formulas.size < 24)) {
      if (!formulas.has(formula)) formulas.set(formula, formulas.size + 1);
      math = formulas.get(formula);
    }
    if (file) return [label, style, target || label, math || false, file];
    if (math) return [label, style, target || false, math];
    if (target) return [label, style, target];
    return style ? [label, style] : [label];
  });
}

export function formatMessage(message, { maxChars = 12000, preview = () => ({}), light = false } = {}) {
  if (message.role === 'html') {
    const t = escapeWow(cut(message.title, 160));
    const request = { html: true, attachmentId: message.attachmentId, height: message.height };
    return { t, b: [{ image: { alt: t, html: true, ...preview(request) } }] };
  }
  if (message.role === 'tool') {
    const t = escapeWow(cut(message.title, 120));
    const b = Array.from({ length: message.count }, (_, index) => ({
      image: { alt: t + (message.count > 1 ? ' ' + (index + 1) : ''), ...preview({ itemId: message.itemId, index }) },
    }));
    return { t, b };
  }
  const { blocks, data, truncated } = source(message.text, maxChars, {
    light, user: message.role === 'user', breaks: message.role === 'user' || message.role === 'question',
  });
  const attachments = imageAttachments(message);
  const used = new Set();
  const out = [];
  const links = new Map(), linked = [];
  // One transparent sheet per message. Keep every original TeX span as
  // copyable text and let the addon lay out all the surrounding Markdown.
  const formulas = !message.streaming && !truncated ? new Map() : null;
  let firstMath;
  function picture(alt, src, attachment, title, href) {
    if (attachment) used.add(attachment.id);
    const request = attachment ? { attachmentId: attachment.id } : { src: data.get(src) || src };
    const media = mediaKind(attachment?.name || src, attachment?.mimeType);
    if (media) request.media = media;
    if (media === 'text' && (/\.(?:md|markdown)(?:[?#]|$)/i.test(attachment?.name || src) ||
        /^text\/markdown(?:;|$)/i.test(attachment?.mimeType))) request.markdown = true;
    return {
      ...(media && { media, html: ['text', 'office', 'pdf'].includes(media) || undefined }),
      alt: escapeWow(cut(alt || attachment?.name || title || 'Image', 180)),
      title: title ? escapeWow(cut(title, 180)) : undefined,
      href: copyTarget(href),
      ...preview(request),
    };
  }
  // Styled runs, repeated links and table cells share one preview. Keep
  // its changing load state out of the runs used for layout and selection.
  function fileFor(url) {
    const src = localFile(url);
    if (!src || !mediaKind(src)) return;
    if (links.has(src)) return links.get(src);
    if (links.size >= 8) return;
    const file = links.size + 1;
    const a = attachments.find((a) => a.name === src);
    linked.push({ file, image: picture(fileName(src), src, a) });
    links.set(src, file);
    return file;
  }
  for (const { image, runs, rows, code, lang, title, lead, incomplete, ...b } of blocks) {
    if (lead) b.lead = escapeWow(lead);
    if (b.anchor) b.anchor = escapeWow(b.anchor);
    if (image) {
      const a = attachments.find((a) => (a.contextId && image.src === 't3-context://v1/image/' + a.contextId)
        || image.src === 'attachment://' + a.id || image.src === 'attachment:' + a.id || image.src === a.name);
      b.image = picture(image.text, image.src, a, image.title, image.url);
    } else if (runs) b.runs = pack(runs, formulas, fileFor);
    else if (rows) b.rows = rows.map((row) => row.map((cell) => pack(cell, formulas, fileFor)));
    else if (code !== undefined) {
      b.code = code.replace(/\|/g, '||');
      if (lang) b.lang = escapeWow(lang);
      if (title) b.title = escapeWow(title);
      if (incomplete || truncated) b.incomplete = true;
    }
    if (!message.streaming && !truncated && !incomplete) {
      const drawing = /^mermaid$/i.test(lang) ? 'mermaid' : /^(?:math|tex|latex)$/i.test(lang) ? 'math' : null;
      if (drawing) {
        const source = drawing === 'mermaid' ? code : JSON.stringify([{ formula: code, block: true }]);
        b.visual = { alt: b.title || (drawing === 'mermaid' ? 'Mermaid diagram' : 'Equation'), ...preview({ drawing, source }) };
      }
    }
    if (!firstMath && formulas?.size) firstMath = b;
    out.push(b);
    for (const item of linked) out.push({ ...item, level: b.level, d: b.d, q: b.q });
    linked.length = 0;
  }
  if (firstMath) {
    const parts = Array.from(formulas.keys(), (formula) => ({ formula }));
    firstMath.equations = preview({ drawing: 'math', source: JSON.stringify(parts) });
  }
  if (truncated) out.push({ runs: [['… (open the thread in T3 Code for the rest)', 'm']], omitted: true });
  for (const a of attachments) {
    if (!used.has(a.id)) out.push({ image: picture(a.name, null, a) });
  }
  // A plain paragraph already fits in the original message field.
  const first = out[0];
  const plain = out.length === 1 && !first.visual && first.runs?.length === 1 && first.runs[0].length === 1 && !first.h && !first.d && !first.q && !first.summary;
  return { t: out.filter((b) => !b.file).map(fallbackBlock).join('\n').trim(), b: plain || !out.length ? undefined : out };
}

export function markdownToWow(md, { maxChars = 3500 } = {}) {
  return formatMessage({ text: md }, { maxChars }).t;
}

export function markdownToSpeech(md, { maxChars = 1500 } = {}) {
  const { blocks } = source(md, Math.max(1000, maxChars * 4));
  const read = (runs) => runs.map(({ text, style }) => style.includes('b') ? ' ' + text + ' ' : text).join('');
  let s = blocks.map((b) => {
    if (b.code !== undefined) return '(code block)';
    if (b.image) return b.image.text || 'Image';
    if (b.rows) return b.rows.map((row) => row.map(read).join(', ')).join('\n');
    if (b.runs) return read(b.runs);
    return '';
  }).join('\n').replace(/https?:\/\/\S+/g, 'a link').replace(/[ \t]+/g, ' ').replace(/\n{2,}/g, '\n').trim();
  if (s.length > maxChars) {
    const stop = s.lastIndexOf('. ', maxChars);
    s = cut(s, stop > maxChars / 2 ? stop + 1 : maxChars);
  }
  return s;
}

export function firstLine(md, max = 140) {
  const plain = markdownToSpeech(md, { maxChars: max * 3 }).split('\n').find((l) => l.trim()) || '';
  return plain.length > max ? plain.slice(0, max - 1) + '…' : plain;
}
