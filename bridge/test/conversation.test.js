import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { Bridge } from '../src/bridge.js';
import { citationLink, messageKey, readCitations, Selections } from '../src/citations.js';
import { inlineSelection, selectionText } from '../src/format.js';
import { History, historicalMessages } from '../src/history.js';
import { Fleet } from '../src/fleet.js';

function setup(t, messages, cursor) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 't3-conversation-'));
  const logs = [];
  const b = new Bridge({ addonsDir: dir, stateDir: dir, config: {}, log: (line) => logs.push(line) });
  b.markDirty = () => {};
  b.voiceInfo = {};
  t.after(() => {
    b.stop();
    fs.rmSync(dir, { recursive: true, force: true });
  });
  b.t3.local.client.config = { environment: { environmentId: 'local-id' } };
  b.t3.threads.set('parent', { id: 'parent', title: 'Route', _env: b.t3.local });
  const p = { thread: { id: 'parent' }, messages, historyCursor: cursor, turnItems: [] };
  b.views.set('parent', { projection: p });
  b.client = { view: 'parent', encrypted: true, flags: 'o' };
  const calls = [];
  b.t3.sendMessage = async (...args) => calls.push(args);
  let id = 0;
  const command = async (verb, ...args) => {
    await b.runCommand({ id: ++id, verb, args: [b.client.view, ...args] });
    return b.results.at(-1);
  };
  const snapshot = () => b.buildSnapshot();
  return { b, p, calls, command, snapshot, logs };
}

const agent = (id, text) => ({ id, role: 'assistant', text });
const user = (id, text) => ({ id, role: 'user', text, createdBy: 'user' });
const row = (id, text, type = 'assistant_message') => ({
  sourceThreadId: 'parent', item: { id: 'turn-' + id, messageId: id, type, text },
});

test('Cite converts WoW bytes to a T3 selection, preserving Unicode, repeated words and comments', () => {
  const text = selectionText('# Heading\n\n**Café** 🏞️\n\nSee the [river](https://example.org).\n\nSee the river | 例.');
  assert.equal(text, 'Heading\nCafé 🏞️\nSee the river.\nSee the river | 例.');
  const source = { environmentId: 'machine/id', threadId: "thread('one')", messageId: 'msg?2', text };
  const from = Buffer.byteLength(text.slice(0, text.lastIndexOf('river')));
  const to = from + Buffer.byteLength('river || 例');
  const link = citationLink(source, from, to, '  Keep + & (this)  ');
  assert.match(link, /^\[Assistant quote\]\(t3-citation:\/\/v1\/machine%2Fid\/thread%28%27one%27%29\/msg%3F2\?/);
  const q = new URL(link.slice(link.indexOf('(') + 1, -1)).searchParams;
  assert.equal(q.get('text'), 'river | 例');
  assert.equal(q.get('comment'), 'Keep + & (this)');
  assert.equal(Number(q.get('start')), text.lastIndexOf('river'));
  assert.equal(Number(q.get('end')), text.length - 1);
  assert.equal(q.get('suffix'), '.');
  assert.ok(q.get('prefix').endsWith('See the river. See the '));
  assert.throws(() => citationLink(source, from, to - 1), /passage/, 'reject a partial UTF-8 character');
  assert.throws(() => citationLink(source, from, from + 7), /passage/, 'reject a split WoW pipe');
  assert.throws(() => citationLink(source, from, from), /passage/);
  assert.throws(() => citationLink({ ...source, text: 'x'.repeat(8001) }, 0, 8001), /shorter/);
});

test('inline selection maps painted words, glyph substitutions, pipes, tables and tabs to the original passage', () => {
  const md = '### Path → café\n\nTake **this** [route](https://example.org) | 例.\n\n' +
    '| A | B |\n|---|---|\n| one | two |\n\n~~~lua\n\tprint(1)\n~~~';
  const visible = 'Path -> café\nTake this route || 例.\nA\nB\none\ntwo\n    print(1)';
  const length = Buffer.byteLength(visible);
  const selected = inlineSelection(md, 12000, 5, length, length);
  assert.equal(selected.text.slice(selected.start, selected.end), '→ café\nTake this route | 例.\nA\nB\none\ntwo\n\tprint(1)');
  assert.throws(() => inlineSelection(md, 12000, 0, length, length + 1), /changed/);
});

test('Cite can be followed immediately by Send, without a reader round trip or a copy of the selection in the strip', async (t) => {
  const { b, p, calls, command, snapshot } = setup(t, [agent('message', '**Take** the river → north.')]);
  const reply = snapshot().view.msgs[0];
  const bytes = Buffer.byteLength('Take the river -> north.');
  const pin = command('cite', reply.k, reply.rev, '9', String(bytes - 1), String(bytes));
  const send = command('reply', 'Explain.', 'auto', 'q1', '9', String(bytes - 1), 'Plan a route');
  await Promise.all([pin, send]);
  assert.equal(snapshot().reader, undefined);
  assert.equal(calls.length, 1);
  assert.match(calls[0][1], /text=river\+%E2%86%92\+north/);
  p.messages[0] = agent('message', 'Replaced in the meantime');
  snapshot();
  assert.equal((await command('cite', reply.k, reply.rev, 0, 1, bytes)).ok, false);
  assert.equal(b.client.selections.sources.size, 1);
});

test('the same direct-selection path opens a plan in a side chat with no automatic message', async (t) => {
  const { b, p, calls, command, snapshot } = setup(t, []);
  b.t3.threads.get('parent').hasActionableProposedPlan = true;
  p.turnItems = [{ id: 'plan-item', type: 'proposed_plan', markdown: '## Check the bridge' }];
  const v = snapshot().view;
  b.t3.forkSideChat = async () => 'child';
  assert.equal((await command('side', v.planKey, v.planRev, 10, 16, 16)).open, 'child');
  assert.deepEqual(calls, []);
  b.client.view = 'child';
  await command('reply', 'How?', 'auto', 'q1', 10, 16, '');
  assert.match(calls[0][1], /parent\/plan-item\?text=bridge/);
});

test('inspect is on demand, a streamed edit does not retarget the quote, and send is scoped to the intended thread', async (t) => {
  const { b, p, calls, command, snapshot, logs } = setup(t, [agent('first', 'a **quick** fox')]);
  const initial = snapshot();
  const key = initial.view.msgs[0].k;
  assert.ok(key);
  assert.equal(initial.reader, undefined);
  assert.equal((await command('inspect', key)).ok, true);
  const { reader } = snapshot();
  assert.equal(reader.text, 'a quick fox');
  assert.ok(reader.token);
  assert.equal(initial.x.v, snapshot().x.v, 'selecting text does not invalidate the transcript');
  p.messages = [user('u', 'Hello'), agent('first', 'different words now')];
  assert.equal(snapshot().view.msgs[1].k, key);
  b.client.view = 'another-thread';
  assert.equal((await command('reply', 'private draft', 'auto', reader.token, '2', '7', 'secret note')).ok, false);
  assert.equal(calls.length, 0);
  b.client.view = 'parent';
  assert.equal((await command('reply', 'private draft', 'steer', reader.token, '2', '7', 'secret note')).ok, true);
  assert.equal(calls.length, 1);
  const [thread, text, mode] = calls[0];
  assert.equal(thread, 'parent');
  assert.equal(mode, 'steer');
  assert.match(text, /local-id\/parent\/first\?text=quick&start=2&end=7/);
  assert.ok(text.endsWith('\nprivate draft'));
  assert.doesNotMatch(logs.join(' '), /private draft|secret note|frozen/);
  p.messages.push(user('reply', text));
  const sent = snapshot().view.msgs.at(-1);
  assert.equal(sent.t, 'private draft');
  assert.equal(sent.quotes[0].key, key);
  assert.equal(sent.quotes[0].comment, 'secret note');
  assert.doesNotMatch(JSON.stringify(sent), /t3-citation:|local-id/);
  b.client.encrypted = false;
  assert.equal((await command('inspect', key)).ok, false);
});

test('side chats use the source machine, keep the original address and do not send until the player submits', async () => {
  const fleet = new Fleet({ localTokens: async () => '', environments: [{ code: 'e1', id: 'remote', label: 'remote' }] });
  const env = fleet.envs[1];
  const commands = [];
  env.client.dispatch = async (cmd) => commands.push(cmd);
  const child = await fleet.forkSideChat('e1~parent');
  assert.equal(commands.length, 1);
  assert.equal(commands[0].type, 'thread.fork');
  assert.equal(commands[0].sideChat, true);
  assert.deepEqual(commands[0].sourcePoint, { type: 'latest_stable' });
  assert.equal(commands[0].sourceThreadId, 'parent');
  assert.equal(child, 'e1~' + commands[0].targetThreadId);
  const selections = new Selections();
  const { token } = selections.inspect(fleet, 'e1~parent', agent('a1', 'A route'));
  assert.throws(() => selections.get('parent', token), /expired/);
  selections.get('e1~parent', token).targets.add(child);
  selections.inspect(fleet, 'e1~parent', agent('a1', 'A route'));
  const body = selections.reply(child, 'How long?', [token, 2, 7, '']);
  assert.ok(body.includes('v1/remote/parent/a1?'));
  fleet.threads.set('e1~parent', { _env: env });
  const parsed = readCitations(body, fleet, child);
  assert.equal(parsed.quotes[0].thread, 'e1~parent');
  assert.equal(parsed.quotes[0].key, messageKey('e1~parent', { id: 'a1' }));
  assert.equal(readCitations(body, fleet, 'parent').quotes[0].key, undefined);
});

test('both pending and sent quotes locate the selected occurrence after it leaves the live view', async (t) => {
  const source = agent('a1', 'Café 🏞️\n\n**river**   | 例\n\n**river**   | 例');
  const { p, b, snapshot, command, calls } = setup(t, [source]);
  const key = snapshot().view.msgs[0].k;
  await command('inspect', key);
  const { reader } = snapshot();
  const end = Buffer.byteLength(reader.text);
  const start = end - Buffer.byteLength('river   || 例');
  assert.ok((await command('history', 'jump', key, reader.token, start, end)).ok);
  assert.match(snapshot().view.history.match, /river \|\| 例 .*river \|\| 例\|r/);
  await command('reply', 'Which river?', 'auto', reader.token, start, end, 'Use the second');
  p.messages = [user('u', calls[0][1])];
  p.historyCursor = 'before';
  b.t3.threadHistory = async () => ({ items: [row('a1', source.text)] });
  const q = snapshot().view.msgs[0].quotes[0];
  assert.ok(q.jump);
  await command('history', 'jump', q.key, q.jump);
  const page = snapshot().view;
  assert.equal(page.history.focus, key);
  assert.match(page.history.match, /river \|\| 例 .*river \|\| 例\|r/);
  await command('inspect', key);
  const selected = snapshot().reader;
  assert.equal(selected.from, start);
  assert.equal(selected.to, end);
});

test('closed or switched views cannot open a side chat or inspect a stale source', async (t) => {
  const { b, command, snapshot, calls } = setup(t, [agent('first', 'hello')]);
  const key = snapshot().view.msgs[0].k;
  await command('inspect', key);
  const { reader } = snapshot();
  let forked = 0;
  b.t3.forkSideChat = async () => { forked++; return 'child'; };
  b.client.flags = '';
  assert.equal((await command('side', reader.token)).ok, false);
  b.client.flags = 'o';
  assert.equal((await command('side', 'invented-token')).ok, false);
  assert.equal((await command('inspect', 'other-key')).ok, false);
  assert.equal(forked, 0);
  assert.equal((await command('side', reader.token)).open, 'child');
  assert.equal(forked, 1);
  assert.deepEqual(calls, []);
  b.client.view = 'child';
  assert.ok((await command('reply', 'Question', 'auto', reader.token, '0', '5', '')).ok);
  assert.equal(calls[0][0], 'child');
  assert.ok(calls[0][1].includes('local-id/parent/first?text=hello'));
});

test('read back on demand, discard overlaps and unrelated rows, keep the page steady while messages arrive, and return to live', async (t) => {
  const { b, p, command, snapshot } = setup(t, [user('b', 'new'), agent('c', 'Latest')], 'page-2');
  const requests = [];
  b.t3.threadHistory = async (id, cursor) => {
    assert.equal(id, 'parent');
    requests.push(cursor);
    if (cursor === 'page-2') return { items: [
      { ...row('other', 'Private'), sourceThreadId: 'elsewhere' },
      row('a', 'Old **river** [.*] path'), row('b', 'new', 'user_message'),
    ], hasMoreHistory: true, nextCursor: 'page-1' };
    return { items: [row('start', 'First river [.*]', 'user_message')], hasMoreHistory: false };
  };
  const live = snapshot().view;
  assert.equal(live.more, true);
  assert.deepEqual(requests, []);
  assert.ok((await command('history', 'older', live.msgs[0].k)).ok);
  const page = snapshot().view;
  assert.deepEqual(page.msgs.map((m) => m.r), ['a']);
  assert.equal(page.history.newer, true);
  assert.deepEqual(requests, ['page-2']);
  const old = page.msgs[0];
  p.messages.push(agent('d', 'Another reply'));
  assert.equal(snapshot().view.msgs.at(-1).k, old.k);
  assert.match(await b.speechFor('parent', 'msg:' + old.k), /Old.+river/);
  assert.ok((await command('history', 'newer', old.k)).ok);
  assert.deepEqual(snapshot().view.msgs.map((m) => m.t), ['new', 'Latest']);
  assert.ok((await command('history', 'find', 'RIVER [.*]')).ok);
  assert.equal(snapshot().view.history.focus, old.k);
  assert.ok((await command('history', 'prev')).ok);
  assert.equal(snapshot().view.msgs.at(-1).t, 'First river [.*]');
  assert.ok((await command('history', 'next')).ok);
  assert.equal(snapshot().view.history.focus, old.k);
  assert.equal((await command('history', 'find', 'Private')).ok, false);
  assert.ok((await command('history', 'jump', old.k)).ok);
  assert.equal(snapshot().view.history.focus, old.k);
  assert.deepEqual(requests, ['page-2', 'page-1']);
  assert.ok((await command('history', 'latest')).ok);
  assert.equal(snapshot().view.history, undefined);
  assert.equal(snapshot().view.msgs.at(-1).t, 'Another reply');
});

test('paging across a byte-limited transcript preserves the exact boundary in both directions', async (t) => {
  const messages = Array.from({ length: 52 }, (_, i) => agent(String(i), 'reply' + i + 'a'.repeat(3100)));
  const { command, snapshot } = setup(t, messages);
  const live = snapshot().view;
  assert.ok(live.msgs.length < 40);
  let prev = live;
  const keys = [];
  for (let i = 0; i < 10; i++) {
    keys.unshift(...prev.msgs.map((m) => m.k));
    if (!prev.more) break;
    assert.ok((await command('history', 'older', prev.msgs[0].k)).ok);
    prev = snapshot().view;
  }
  assert.deepEqual(keys, messages.map((m) => messageKey('parent', m)));
  const all = [...prev.msgs];
  while (prev.history.newer && all.length < 60) {
    assert.ok((await command('history', 'newer', prev.msgs.at(-1).k)).ok);
    prev = snapshot().view;
    all.push(...prev.msgs);
  }
  assert.deepEqual(all.map((m) => m.k), keys);
});

test('recall crosses a history cursor and skips automatic notices without paging the active transcript', async (t) => {
  const { b, snapshot, command } = setup(t, [user('u2', 'new prompt'), { ...user('n', 'notice'), notification: {} }], 'older');
  b.t3.threadHistory = async () => ({ items: [row('u1', 'first prompt', 'user_message'), row('a1', 'reply')], hasMoreHistory: false });
  const initial = snapshot().x.v;
  await command('recall', 'older', '');
  const latest = snapshot().reader;
  assert.equal(latest.text, 'new prompt');
  await command('recall', 'older', latest.key);
  const first = snapshot().reader;
  assert.equal(first.text, 'first prompt');
  assert.equal(snapshot().x.v, initial);
  await command('recall', 'newer', first.key);
  assert.equal(snapshot().reader.key, latest.key);
  await command('recall', 'newer', latest.key);
  assert.equal(snapshot().reader.text, undefined);
});

test('a bare quote cannot trap prompt recall or turn assistant text into user instructions', async (t) => {
  const source = { environmentId: 'local-id', threadId: 'parent', messageId: 'a', text: 'reference material' };
  const comment = citationLink(source, 0, 9, 'What comes next?');
  const bare = citationLink(source, 0, 9);
  const { snapshot, command } = setup(t, [user('u1', 'First'), user('u2', comment), user('u3', bare)]);
  const messages = snapshot().view.msgs;
  assert.ok(messages[1].actions);
  assert.equal(messages[2].actions, undefined);
  assert.ok((await command('recall', 'older', '')).ok);
  assert.equal(snapshot().reader.text, 'What comes next?');
  await command('recall', 'older', snapshot().reader.key);
  assert.equal(snapshot().reader.text, 'First');
});

test('abandoning a slow search cannot reopen it, and a stalled history cursor stops after one request', async (t) => {
  const { b, snapshot, command } = setup(t, [agent('a', 'now')], 'old');
  let finish;
  b.t3.threadHistory = () => new Promise((resolve) => { finish = resolve; });
  const slow = command('history', 'find', 'before');
  await command('history', 'latest');
  finish({ items: [row('b', 'before')] });
  await slow;
  assert.equal(snapshot().view.history, undefined);
  const h = new History('thread', [], 'same', async () => ({ messages: [], nextCursor: 'same' }));
  await assert.rejects(h.navigate('find', 'before', () => true), /same page/);
});

test('history retains actual plan ids and omits internal image and context destinations from selections', () => {
  const rows = historicalMessages([{ item: { type: 'proposed_plan', id: 'turn-plan', planId: 'plan', markdown: '# Build' } }], 't', () => {});
  assert.equal(rows[0].id, 'turn-plan');
  assert.equal(rows[0].role, 'plan');
  const raw = selectionText('![shot](data:image/png;base64,BBBB)\n\n![x](attachment://private) [y](t3-context://v1/file/secret)', true);
  assert.doesNotMatch(raw, /BBBB|private|secret/);
});
