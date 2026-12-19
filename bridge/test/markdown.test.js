import { test } from 'node:test';
import assert from 'node:assert/strict';
import { formatMessage, markdownToSpeech, markdownToWow } from '../src/format.js';

function render(text, extra) {
  const requests = [];
  const result = formatMessage({ text, ...extra }, { preview: (source) => ({ n: requests.push(source) }) });
  return { ...result, requests };
}

test('inline runs preserve nested styles, literal delimiters, hard breaks and balanced links', () => {
  const { b, t } = render('One **bold and _italic_** ~~old~~ \\*ok\\*  \n[`file(a)`](<src/file(a).lua> "file") &amp; foo_bar_baz');
  assert.deepEqual(b[0].runs, [
    ['One '], ['bold and ', 'b'], ['italic', 'ib'], [' '], ['old', 's'], [' *ok*\n'],
    ['file(a)', 'c', 'src/file(a).lua'], [' & foo_bar_baz'],
  ]);
  assert.doesNotMatch(t, /src\/|&amp;|~~/);
  assert.equal(markdownToWow('line one\\\nline two\nsoft'), 'line one\nline two soft');
  assert.match(markdownToSpeech('~~~sh\nsecret()\n~~~\n[guide](https://example.org)'), /^\(code block\)\nguide$/);
});

test('heading levels, nested lists, tasks, quotes, rules and aligned table cells survive the slot format', () => {
  const { b } = render([
    'Title', '===', '### Next ###', '> - [x] done', '>   1. subtask', '> - [ ] pending', '',
    '---', 'Name | Code | Count', ':--- | :---: | ---:', 'A\\|B | `x\\|y` | **2**', 'Short | row',
  ].join('\n'));
  assert.equal(b[0].h, 1);
  assert.equal(b[1].h, 3);
  assert.deepEqual(b.slice(2, 5).map(({ d, q, lead }) => [d, q, lead]), [[1, 1, '[x]'], [2, 1, '1.'], [1, 1, '[ ]']]);
  assert.ok(b[5].rule);
  assert.equal(b[6].align, 'lcr');
  assert.deepEqual(b[6].rows[1], [[['A||B']], [['x||y', 'c']], [['2', 'b']]]);
  assert.deepEqual(b[6].rows[2][2], []);
});

test('images stay in reading order, references resolve late and code never requests a preview', () => {
  const { b, t, requests } = render([
    'Before ![graph][P] after.', '![second](<images/file (v2).png>)', '[![third](a.png)](https://example.org)',
    '', '[p]: ./graph.png "Caption"', '', '``here `![no](one.png)``', '',
    '~~~~lua', '```', '![no](two.png) |Tunsafe|t', '~~~~', '',
    '    ![no](three.png)', '', '<img src="photo.jpg" alt="A &amp; B">',
  ].join('\n'));
  assert.deepEqual(requests, [{ src: './graph.png' }, { src: 'images/file (v2).png' }, { src: 'a.png' }, { src: 'photo.jpg' }]);
  const images = b.filter((x) => x.image).map((x) => x.image);
  assert.equal(images[0].title, 'Caption');
  assert.equal(images[2].href, 'https://example.org');
  assert.equal(images[3].alt, 'A & B');
  assert.equal(b[1].image.n, 1);
  assert.match(b[2].runs[0][0], /after/);
  assert.ok(b.some((x) => x.code === '```\n![no](two.png) ||Tunsafe||t'));
  assert.match(t, /Before [\s\S]*graph[\s\S]*after/);
  assert.doesNotMatch(t, /https:|\.\/graph/);
});

test('T3 context images and attachments are shown once, even without message text', () => {
  const attachments = [
    { type: 'image', id: 'im-1', name: 'graph.png' },
    { type: 'file', id: 'plain', name: 'doc.txt', mimeType: 'text/plain' },
    { type: 'image', id: 'im-2', name: 'screenshot.jpg' },
  ];
  const context = { records: [{ kind: 'image', attachmentId: 'im-1', contextId: 'x', name: 'graph.png' }] };
  const { requests, b } = render('![My graph](t3-context://v1/image/x)', { attachments, context });
  assert.deepEqual(requests, [{ attachmentId: 'im-1' }, { attachmentId: 'im-2' }]);
  assert.deepEqual(b.map((block) => block.image.alt), ['My graph', 'screenshot.jpg']);
  assert.deepEqual(render('', { attachments }).requests, requests);
  assert.deepEqual(render('', { context }).requests, [{ attachmentId: 'im-1' }]);
});

test('untrusted text, including titles and copy targets, cannot introduce WoW escapes', () => {
  const { b } = render('# |Hbad|h\n[|cffffffff](https://example.org/|Tbad|t)\n![|rbad](p.png "|Afoo|a")\n```|r\n|cffffffff\n```');
  assert.equal(b[0].runs[0][0], '||Hbad||h');
  assert.equal(b[1].runs[0][2], 'https://example.org/||Tbad||t');
  assert.equal(b[2].image.alt, '||rbad');
  assert.equal(b[2].image.title, '||Afoo||a');
  assert.equal(b[3].code, '||cffffffff');
  assert.equal(b[3].lang, '||r');
});

test('inline data does not displace the rest of a reply or leak into the slot or speech', () => {
  const bytes = 'R0lG'.repeat(10000);
  const text = '![map](data:image/gif;base64,' + bytes + ') **Finished.**';
  const { requests, ...message } = render(text);
  assert.equal(requests[0].src, 'data:image/gif;base64,' + bytes);
  assert.match(message.t, /Finished/);
  assert.doesNotMatch(JSON.stringify(message), /R0lG|data:image/);
  assert.doesNotMatch(markdownToSpeech(text), /R0lG|base64/);
  assert.doesNotMatch(markdownToWow('ok😀', { maxChars: 3 }), /[\ud800-\udfff]/);
});

test('message anchors match forward links and footnotes, with separate targets for repeated headings', () => {
  const { b } = render('[Next](#next-step) [^1]\n\n## Next *step*\n## Next step\n\n[^1]: A `literal` note.');
  assert.equal(b[0].runs[0][2], b[1].anchor);
  assert.equal(b[2].anchor, '#next-step-1');
  assert.equal(b[0].runs[2][2], b[3].anchor);
  assert.equal(b[3].lead, '[1]');
});

test('presentational tags keep text styles, ignore handlers and leave verbatim examples alone', () => {
  const { b, requests } = render('<strong>A <i>nested</i></strong><br><kbd>F1</kbd> <a href="https://example.org" onclick="oops">help</a><!-- ![no](ignored.png) -->\n\n```lua\n\tlocal t = "<i>|x</i>"\n```');
  assert.deepEqual(b[0].runs, [['A ', 'b'], ['nested', 'ib'], ['\n'], ['F1', 'c'], [' '], ['help', '', 'https://example.org']]);
  assert.equal(b[1].code, '\tlocal t = "<i>||x</i>"');
  assert.deepEqual(requests, []);
});
