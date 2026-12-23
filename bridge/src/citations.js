// A T3 citation names the source message in its own environment. Only opaque
// keys and the words the player can see need to travel over the game link.
import { createHash } from 'node:crypto';
import { escapeWow, inlineSelection, selectionText } from './format.js';

const digest = (...args) => createHash('sha256').update(JSON.stringify(args)).digest('base64url').slice(0, 20);
const MAX_QUOTE = 8000;
const MAX_READER = 48000;
const localText = (text) => text.replace(/\|/g, '||');
const normalize = (text) => text.replace(/\s+/g, ' ');
const short = (text) => normalize(text).slice(0, 240).replace(/[\ud800-\udbff]$/, '');
const pathPart = (id) => encodeURIComponent(id).replace(/[!'()*]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase());

export function messageKey(thread, m) {
  const id = m.id || m.attachmentId || m.itemId;
  return id && digest(thread, id);
}

export function sourceAddress(fleet, key) {
  const { env, id } = fleet.split(key);
  const environmentId = env.client.config?.environment?.environmentId || (env.local ? fleet.localEnvironmentId : env.id);
  return { threadId: id, environmentId };
}

// Treat a citation as quoted text, never as Markdown supplied by the
// referenced message. In particular it cannot create an image or a link.
export function readCitations(text, fleet, thread, selections) {
  if (!text?.includes('t3-citation:')) return;
  const { env } = fleet.split(thread);
  const { environmentId } = sourceAddress(fleet, thread);
  const quotes = [];
  const comments = [];
  const body = text.replace(/\[Assistant quote\]\(t3-citation:\/\/v1\/([^?\s)]{1,40000})\?([^\s)]{1,220000})\)/g, (_, path, query) => {
    try {
      const ids = path.split('/').map(decodeURIComponent);
      const fields = new URLSearchParams(query);
      const quote = fields.get('text');
      const comment = fields.get('comment');
      const start = Number(fields.get('start')), end = Number(fields.get('end'));
      if (ids.length !== 3 || ids.some((id) => !id || id.length > 4096) || !quote?.trim() || quote.length > MAX_QUOTE ||
          !fields.has('start') || !Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start < 0 || end <= start ||
          comment?.length > MAX_QUOTE || fields.get('prefix')?.length > 32 || fields.get('suffix')?.length > 32) return '[Quote unavailable]';
      if (quotes.length >= 8) return '[Another quote]';
      const source = fleet.key(env, ids[1]);
      const known = ids[0] === environmentId && (source === thread || fleet.threads.get(source)?._env === env);
      const key = known ? messageKey(source, { id: ids[2] }) : undefined;
      if (comment?.trim()) comments.push(comment.trim());
      quotes.push({
        text: escapeWow(short(quote)),
        comment: comment ? escapeWow(short(comment)) : undefined,
        key,
        jump: key && selections?.remember(key, quote, start),
        thread: known && source !== thread ? source : undefined,
      });
      return '';
    } catch {
      return '[Quote unavailable]';
    }
  }).trim();
  // A prompt can consist entirely of a comment attached to a quote.
  // Recall the player's words, never paste assistant text as instructions.
  return { text: body, quotes, prompt: body || comments.join('\n') };
}

// EditBox reports UTF-8 byte positions in the escaped text it displays.
// Reject partial characters, split pipes and out-of-date selections.
function offsets(display, from, to) {
  const a = Number(from), b = Number(to);
  const bytes = Buffer.from(display);
  if (!Number.isInteger(a) || !Number.isInteger(b) || a < 0 || b > bytes.length || b <= a) return;
  const valid = (at) => {
    if ((bytes[at] & 0xc0) === 0x80) return false;
    let pipes = 0;
    while (bytes[at - 1 - pipes] === 124) pipes++;
    return pipes % 2 === 0;
  };
  if (!valid(a) || !valid(b)) return;
  const prefix = bytes.toString('utf8', 0, a).replace(/\|\|/g, '|');
  const selected = bytes.toString('utf8', a, b).replace(/\|\|/g, '|');
  return { start: prefix.length, end: prefix.length + selected.length };
}

// T3 matches text in the rendered document, with whitespace runs folded
// for offsets and up to 32 UTF-16 units on either side for repeated words.
export function citationLink(source, from, to, comment) {
  const { environmentId, threadId, messageId, text } = source;
  const range = source.range || offsets(localText(text), from, to);
  const selected = range && text.slice(range.start, range.end);
  if (!selected?.trim()) throw new Error('Select a passage to cite.');
  if (selected.length > MAX_QUOTE) throw new Error('Select a shorter passage. A quote can contain up to 8,000 characters.');
  if (!environmentId || !threadId || !messageId) throw new Error('Wait for T3 Code to connect, then cite that reply again.');
  const plain = normalize(text);
  let start = normalize(text.slice(0, range.start)).length;
  if (/\s/.test(text[range.start - 1]) && /\s/.test(text[range.start])) start--;
  const end = normalize(text.slice(0, range.end)).length;
  const prefix = plain.slice(Math.max(0, start - 32), start).replace(/^[\udc00-\udfff]/, '');
  const suffix = plain.slice(end, end + 32).replace(/[\ud800-\udbff]$/, '');
  const query = new URLSearchParams({ text: selected, start, end, prefix, suffix });
  if (comment?.trim()) query.set('comment', comment.trim());
  const path = [environmentId, threadId, messageId].map(pathPart).join('/');
  return '[Assistant quote](t3-citation://v1/' + path + '?' + query + ')';
}

// Freeze only a message the player opened. Streaming, pruning and switching
// threads must never silently change the meaning of a draft.
export class Selections {
  sources = new Map();
  passages = new Map();

  remember(key, text, start) {
    const token = digest(key, text, start);
    this.passages.delete(token);
    this.passages.set(token, { key, text, start });
    if (this.passages.size > 320) this.passages.delete(this.passages.keys().next().value);
    return token;
  }

  // An incoming quote uses desktop text positions. A draft still refers
  // to the UTF-8 selection in the reader the player opened.
  locate(thread, m, token, from, to) {
    const key = messageKey(thread, m);
    const text = selectionText(m.text);
    const source = this.sources.get(token);
    if (source?.thread === thread && source.messageId === m.id) {
      const range = source.range || offsets(localText(source.text), from, to);
      if (range && text.slice(range.start, range.end) === source.text.slice(range.start, range.end)) return range;
    }
    const q = this.passages.get(token);
    if (q?.key !== key) return;
    const plain = normalize(text);
    const words = normalize(q.text);
    let at = q.start;
    if (!plain.startsWith(words, at)) {
      at = plain.indexOf(words);
      if (at < 0 || at !== plain.lastIndexOf(words)) return;
    }
    const expand = (position) => {
      let extra = 0;
      for (const match of text.matchAll(/\s{2,}/g)) {
        if (match.index >= position + extra) break;
        extra += match[0].length - 1;
      }
      return position + extra;
    };
    return { start: expand(at), end: expand(at + words.length) };
  }

  inspect(fleet, thread, m, raw = false, range) {
    if (!m?.id || !['assistant', 'plan', 'user'].includes(m.role)) throw new Error('That message is no longer in view.');
    const key = messageKey(thread, m);
    const { threadId, environmentId } = sourceAddress(fleet, thread);
    const user = m.role === 'user';
    const text = selectionText(m.text, raw || user);
    const cut = text.length > MAX_READER;
    const shown = cut ? text.slice(0, MAX_READER).replace(/[\ud800-\udbff]$/, '') : text;
    if (!shown.trim()) throw new Error('There is no text to select in this message.');
    const reader = { key, role: m.role[0], text: localText(shown), cut: cut || undefined, raw: raw || undefined };
    if (!raw && !user && range && range.end <= shown.length) {
      reader.from = Buffer.byteLength(localText(shown.slice(0, range.start)));
      reader.to = Buffer.byteLength(localText(shown.slice(0, range.end)));
    }
    if (!raw && !user && environmentId) {
      const token = digest(key, environmentId, shown);
      const targets = this.sources.get(token)?.targets || new Set([thread]);
      this.sources.delete(token);
      this.sources.set(token, { thread, threadId, environmentId, messageId: m.id, text: shown, targets });
      if (this.sources.size > 64) this.sources.delete(this.sources.keys().next().value);
      reader.token = token;
    }
    return reader;
  }

  pin(fleet, thread, m, token, limit, from, to, length) {
    const { environmentId, threadId } = sourceAddress(fleet, thread);
    if (!environmentId || !m.id || !['assistant', 'plan'].includes(m.role)) throw new Error('Choose a reply or a plan to cite.');
    const { text, start, end } = inlineSelection(m.text, limit, Number(from), Number(to), Number(length));
    const source = { thread, threadId, environmentId, messageId: m.id, text, range: { start, end }, targets: new Set([thread]) };
    this.sources.set(token, source);
    if (this.sources.size > 64) this.sources.delete(this.sources.keys().next().value);
    return source;
  }

  get(thread, token) {
    const source = this.sources.get(token);
    if (!source?.targets.has(thread)) throw new Error('This quote expired. Open the reply and cite it again.');
    return source;
  }

  reply(thread, text, args) {
    if (!args.length || args.length % 4 || args.length > 32) throw new Error('Check the selected quotes and try again.');
    const quotes = [];
    for (let i = 0; i < args.length; i += 4) {
      const [token, from, to, comment] = args.slice(i, i + 4);
      quotes.push(citationLink(this.get(thread, token), from, to, comment));
    }
    const body = [...quotes, text].join('\n').trim();
    if (body.length > 120000) throw new Error('This message is too long for T3 Code. Shorten the quotes and try again.');
    return body;
  }
}
