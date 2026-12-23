// A timeline for the open thread, created only on demand. Freeze its recent
// end while reading back so new replies cannot shift a page or search result.
// The live projection continues updating behind it.
import { messageKey } from './citations.js';
import { escapeWow, selectionText } from './format.js';

export function historicalMessages(rows, threadId, mediaFor) {
  const messages = [];
  for (const row of rows) {
    const { item, sourceThreadId } = row;
    if (!item || (sourceThreadId && sourceThreadId !== threadId)) continue;
    const createdAt = item.startedAt || item.createdAt || item.updatedAt;
    if (item.type === 'assistant_message' || item.type === 'user_message') {
      if (!item.messageId || item.notification || item.delegatedCompletion || item.textOmitted ||
          (!item.text?.trim() && !item.attachments?.length)) continue;
      messages.push({
        id: item.messageId, role: item.type === 'user_message' ? 'user' : 'assistant',
        text: item.text, attachments: item.attachments, context: item.context, createdAt,
        senderThreadId: item.senderThreadId, createdBy: item.createdBy, creationSource: item.creationSource,
      });
    } else if (item.type === 'proposed_plan' && item.id && item.markdown) {
      messages.push({ id: item.id, role: 'plan', text: item.markdown, createdAt });
    } else if (item.type === 'dynamic_tool') {
      const image = mediaFor(row);
      if (image) messages.push(image);
    }
  }
  return messages;
}

export function isPrompt(m) {
  return m.role === 'user' && m.text?.trim() && !m.senderThreadId && !m.linkedSender &&
    !m.workflowScript && (!m.createdBy || m.createdBy === 'user') && m.creationSource !== 'server';
}

function snippet(text, { start: at, end }) {
  const len = Math.min(end - at, 200);
  const before = text.slice(Math.max(0, at - 48), at).replace(/^[\udc00-\udfff]/, '');
  const after = text.slice(at + len, at + len + 70).replace(/[\ud800-\udbff]$/, '');
  const part = (s) => escapeWow(s.replace(/\s+/g, ' ').replace(/^[\udc00-\udfff]|[\ud800-\udbff]$/g, ''));
  return (at > before.length ? '…' : '') + part(before) + '|cffffd100' + part(text.slice(at, at + len)) + '|r' +
    part(after) + (at + len + after.length < text.length ? '…' : '');
}

export class History {
  constructor(thread, items, cursor, load) {
    this.thread = thread;
    this.items = items;
    this.keys = new Map(items.map((m) => [messageKey(thread, m), m]));
    this.cursor = cursor;
    this.load = load;
    this.texts = new WeakMap();
  }

  // T3 can split a turn across pages. Merge by message id, including any
  // pictures recovered earlier for the live view. Only one read at a time.
  async extend() {
    if (this.loading) return this.loading;
    if (!this.cursor) return;
    const cursor = this.cursor;
    this.loading = this.load(cursor).then(({ messages, nextCursor }) => {
      if (nextCursor === cursor) throw new Error('T3 Code returned the same page. Return to Latest and try again.');
      const before = [];
      for (const m of messages) {
        const key = messageKey(this.thread, m);
        if (!key || this.keys.has(key)) continue;
        this.keys.set(key, m);
        before.push(m);
      }
      this.items.unshift(...before);
      this.cursor = nextCursor;
    }).finally(() => { this.loading = null; });
    return this.loading;
  }

  // Stop as soon as a match arrives. Bound even a server that keeps
  // returning new cursors with no messages.
  async walk(anchor, step, test, current) {
    let index = anchor ? this.items.indexOf(this.keys.get(anchor)) : this.items.length;
    if (index < 0) throw new Error('The conversation changed. Return to Latest and try again.');
    let pages = 0;
    while (current()) {
      for (index += step; index >= 0 && index < this.items.length; index += step) {
        const m = this.items[index];
        const match = test(m);
        if (match) return { m, match };
      }
      if (step > 0 || !this.cursor) return;
      if (++pages > 12) throw new Error('More history is available. Repeat the search to keep looking.');
      const size = this.items.length;
      await this.extend();
      index = this.items.length - size;
    }
  }

  async prompt(direction, key, current, editable) {
    const hit = await this.walk(key, direction === 'newer' ? 1 : -1, (m) => {
      if (!isPrompt(m)) return;
      const prompt = editable(m);
      if (prompt.text?.trim()) return prompt;
    }, current);
    if (hit) return hit.match;
    if (direction !== 'newer') throw new Error('No earlier prompts in this thread.');
  }

  async navigate(action, arg, current, locate) {
    if (action === 'older' || action === 'newer') {
      const step = action === 'older' ? -1 : 1;
      const hit = await this.walk(arg, step, () => true, current);
      if (!hit) throw new Error(step > 0 ? 'No newer messages. Choose Latest to follow the thread.' : 'No earlier messages in this thread.');
      return { anchor: hit.m, step };
    }
    if (action === 'jump') {
      const hit = this.keys.get(arg) || (await this.walk(null, -1, (m) => messageKey(this.thread, m) === arg, current))?.m;
      if (!hit) throw new Error('The original message is no longer available.');
      const range = locate?.(hit);
      const match = range && snippet(selectionText(hit.text), range);
      return { anchor: hit, focus: arg, step: -1, range, match };
    }
    if (!['find', 'prev', 'next'].includes(action)) throw new Error('Unknown history action.');
    const query = action === 'find' ? arg?.trim() : this.page?.query;
    if (!query || query.length > 200) throw new Error('Enter up to 200 characters to find.');
    const step = action === 'next' ? 1 : -1;
    const anchor = action === 'find' ? null : this.page.focus;
    const pattern = new RegExp(query.replace(/[.*+?^$(){}|[\]\\]/g, '\\$&'), 'iu');
    const hit = await this.walk(anchor, step, (m) => {
      if (!m.text) return;
      let text = this.texts.get(m);
      if (text === undefined) {
        text = selectionText(m.text, false, { user: m.role === 'user' });
        this.texts.set(m, text);
      }
      const match = pattern.exec(text);
      if (match) return { start: match.index, end: match.index + match[0].length };
    }, current);
    if (!hit) throw new Error(action === 'find' ? 'No matching messages in this thread.' :
      (step > 0 ? 'No newer matching messages.' : 'No older matching messages.'));
    const match = snippet(this.texts.get(hit.m), hit.match);
    return { anchor: hit.m, step: -1, focus: messageKey(this.thread, hit.m), query, match, range: hit.match };
  }
}
