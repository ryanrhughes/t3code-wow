import { test } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { T3Client, pickModelSelection, modelChoices, chosenModelSelection, effortLevels, effortOf, withEffort } from '../src/t3.js';

const sel = (instanceId, model) => ({ instanceId, model, options: [] });
const providers = [
  { instanceId: 'codex', enabled: true },
  { instanceId: 'claude', enabled: true },
  { instanceId: 'off', enabled: false },
];

test('a configured default wins, project first', () => {
  const settings = { defaultModelSelection: sel('codex', 'a'), fallbackModelSelection: sel('codex', 'b') };
  assert.equal(pickModelSelection({ project: { id: 'p', defaultModelSelection: sel('claude', 'c') }, settings, providers }).model, 'c');
  assert.equal(pickModelSelection({ project: { id: 'p' }, settings, providers }).model, 'a');
  assert.equal(pickModelSelection({ settings: { fallbackModelSelection: sel('codex', 'b') }, providers }).model, 'b');
});

test('without defaults, the latest thread in the project, then anywhere', () => {
  const threads = [
    { projectId: 'p', createdAt: '2026-11-01T00:00:00Z', modelSelection: sel('codex', 'old-here') },
    { projectId: 'p', createdAt: '2026-11-05T00:00:00Z', modelSelection: sel('claude', 'new-here') },
    { projectId: 'q', createdAt: '2026-11-08T00:00:00Z', modelSelection: sel('codex', 'elsewhere') },
    { projectId: 'p', createdAt: '2026-11-09T00:00:00Z', modelSelection: sel('codex', 'deleted'), deletedAt: '2026-11-09T01:00:00Z' },
    { projectId: 'p', createdAt: '2026-11-10T00:00:00Z', modelSelection: sel('codex', 'subagent'), lineage: { parentThreadId: 'x' } },
    { projectId: 'p', createdAt: '2026-11-11T00:00:00Z', modelSelection: sel('codex', 'delegated'), delegatedFrom: { environmentId: 'e2', threadId: 'y' } },
  ];
  const settings = { defaultModelSelection: null, fallbackModelSelection: null };
  assert.equal(pickModelSelection({ project: { id: 'p' }, settings, threads, providers }).model, 'new-here');
  assert.equal(pickModelSelection({ project: { id: 'none' }, settings, threads, providers }).model, 'elsewhere');
  // A fork is the player's own thread, so its model is a choice; a side chat's is not.
  const fork = { projectId: 'p', createdAt: '2026-11-12T00:00:00Z', modelSelection: sel('claude', 'forked'), lineage: { parentThreadId: 'x', relationshipToParent: 'fork' } };
  const sideChat = { projectId: 'p', createdAt: '2026-11-13T00:00:00Z', modelSelection: sel('codex', 'side-chat'), lineage: { parentThreadId: 'x', relationshipToParent: 'fork', sideChat: true } };
  assert.equal(pickModelSelection({ project: { id: 'p' }, settings, threads: [...threads, fork, sideChat], providers }).model, 'forked');
  assert.equal(pickModelSelection({ settings, threads: [], providers }), null);
});

test('models on a switched-off provider are skipped', () => {
  const threads = [
    { projectId: 'p', createdAt: '2026-11-09T00:00:00Z', modelSelection: sel('off', 'x') },
    { projectId: 'p', createdAt: '2026-11-01T00:00:00Z', modelSelection: sel('codex', 'y') },
  ];
  const got = pickModelSelection({ project: { id: 'p' }, settings: { defaultModelSelection: sel('off', 'z') }, threads, providers });
  assert.equal(got.model, 'y');
});

test('the model list leaves out switched-off providers and legacy models', () => {
  const list = modelChoices([
    { instanceId: 'codex', displayName: 'Codex', enabled: true, models: [{ slug: 'a', name: 'A' }, { slug: 'old', name: 'Old', isLegacy: true }] },
    { instanceId: 'off', enabled: false, models: [{ slug: 'z', name: 'Z' }] },
  ]);
  assert.deepEqual(list, [{ instanceId: 'codex', model: 'a', name: 'A', provider: 'Codex', effort: undefined }]);
});

test('a picked model keeps the options last used with it', () => {
  const providers = [
    { instanceId: 'codex', enabled: true, models: [{ slug: 'a' }, { slug: 'b' }] },
    { instanceId: 'off', enabled: false, models: [{ slug: 'z' }] },
  ];
  const high = [{ id: 'reasoningEffort', value: 'high' }];
  const low = [{ id: 'reasoningEffort', value: 'low' }];
  // The selection T3 would have used wins when it's the same model.
  const auto = { instanceId: 'codex', model: 'a', options: high };
  assert.deepEqual(chosenModelSelection({ instanceId: 'codex', model: 'a' }, { providers, candidates: [auto] }).options, high);
  // Otherwise the latest thread on that model.
  const threads = [
    { createdAt: '2026-11-01T00:00:00Z', modelSelection: { instanceId: 'codex', model: 'b', options: high } },
    { createdAt: '2026-11-05T00:00:00Z', modelSelection: { instanceId: 'codex', model: 'b', options: low } },
  ];
  assert.deepEqual(chosenModelSelection({ instanceId: 'codex', model: 'b' }, { providers, candidates: [auto], threads }).options, low);
  // "Latest" is the latest active, the order the game lists threads in.
  threads[0].latestRunStartedAt = '2026-11-08T00:00:00Z';
  assert.deepEqual(chosenModelSelection({ instanceId: 'codex', model: 'b' }, { providers, candidates: [auto], threads }).options, high);
  // A task another machine delegated here runs on what its parent chose: not a choice either.
  const max = [{ id: 'reasoningEffort', value: 'max' }];
  threads.push({ createdAt: '2026-11-09T00:00:00Z', modelSelection: { instanceId: 'codex', model: 'b', options: max }, delegatedFrom: { environmentId: 'e2', threadId: 'y' } });
  assert.deepEqual(chosenModelSelection({ instanceId: 'codex', model: 'b' }, { providers, candidates: [auto], threads }).options, high);
  // A fork is the player's own thread, so its level counts; a subagent's or a side chat's does not.
  const xhigh = [{ id: 'reasoningEffort', value: 'xhigh' }];
  const child = (createdAt, options, lineage) => ({ createdAt, modelSelection: { instanceId: 'codex', model: 'b', options }, lineage: { parentThreadId: 'x', ...lineage } });
  threads.push(child('2026-11-11T00:00:00Z', xhigh, { relationshipToParent: 'fork' }));
  threads.push(child('2026-11-12T00:00:00Z', low, { relationshipToParent: 'subagent' }));
  threads.push(child('2026-11-13T00:00:00Z', low, { relationshipToParent: 'fork', sideChat: true }));
  assert.deepEqual(chosenModelSelection({ instanceId: 'codex', model: 'b' }, { providers, candidates: [auto], threads }).options, xhigh);
  // Never used: no options, so T3 applies the model's defaults.
  assert.deepEqual(chosenModelSelection({ instanceId: 'codex', model: 'b' }, { providers }), { instanceId: 'codex', model: 'b' });
  assert.throws(() => chosenModelSelection({ instanceId: 'off', model: 'z' }, { providers }), /switched off/);
  assert.throws(() => chosenModelSelection({ instanceId: 'codex', model: 'gone' }, { providers }), /no longer offers/);
});

test('reasoning levels: read from the model, set on a selection', () => {
  // Shaped like Claude's descriptor in T3 Code: ultrathink only works typed into a prompt.
  const opus = {
    slug: 'opus',
    name: 'Opus',
    capabilities: {
      optionDescriptors: [
        { id: 'fastMode', type: 'boolean' },
        { id: 'effort', label: 'Reasoning', type: 'select', options: [{ id: 'low', label: 'Low' }, { id: 'medium', label: 'Medium', isDefault: true }, { id: 'ultrathink', label: 'Ultrathink' }], promptInjectedValues: ['ultrathink'] },
      ],
    },
  };
  assert.deepEqual(effortLevels(opus), { id: 'effort', options: [{ id: 'low', label: 'Low' }, { id: 'medium', label: 'Medium' }], default: 'medium' });
  assert.equal(effortLevels({ slug: 'plain' }), undefined);
  const providers = [{ instanceId: 'claude', enabled: true, models: [opus, { slug: 'plain' }] }];
  const sel = { instanceId: 'claude', model: 'opus', options: [{ id: 'effort', value: 'low' }, { id: 'contextWindow', value: '1m' }] };
  assert.equal(effortOf(sel), 'low');
  assert.deepEqual(withEffort(sel, 'medium', providers).options, [{ id: 'contextWindow', value: '1m' }, { id: 'effort', value: 'medium' }], 'other options are kept');
  assert.equal(withEffort(sel, undefined, providers), sel);
  assert.throws(() => withEffort(sel, 'ultrathink', providers), /doesn't offer ultrathink/);
  assert.throws(() => withEffort({ instanceId: 'claude', model: 'plain' }, 'low', providers), /no reasoning levels/);
});

// A server that issues tickets only at `ticketPath`: the client asks the paths in order
// and opens the socket with the ticket it got.
for (const [server, ticketPath, asked] of [
  ['Nightly', '/api/auth/websocket-ticket/rpc', ['/api/auth/websocket-ticket/rpc']],
  ['Beta', '/api/auth/websocket-ticket', ['/api/auth/websocket-ticket/rpc', '/api/auth/websocket-ticket']],
]) {
  test(`gets a websocket ticket from T3 Code ${server}`, { timeout: 5000 }, async (t) => {
    const seen = [];
    const srv = http.createServer((req, res) => {
      seen.push(req.url);
      res.writeHead(req.url === ticketPath ? 200 : 404).end(req.url === ticketPath ? '{"ticket":"tkt-1"}' : '');
    });
    const opened = new Promise((resolve) => srv.on('upgrade', (req, socket) => {
      socket.destroy();
      resolve(new URL(req.url, 'http://x').searchParams.get('wsTicket'));
    }));
    await new Promise((resolve) => srv.listen(0, '127.0.0.1', resolve));
    const client = new T3Client({ tokenProvider: async () => 'tok', originProvider: async () => `http://127.0.0.1:${srv.address().port}` });
    t.after(() => (client.stop(), srv.close()));
    client.connect();
    assert.equal(await opened, 'tkt-1');
    assert.deepEqual(seen, asked);
  });
}
