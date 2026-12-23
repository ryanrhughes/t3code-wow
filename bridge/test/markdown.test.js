import { test } from 'node:test';
import assert from 'node:assert/strict';
import { formatMessage, inlineSelection, markdownToSpeech, markdownToWow, selectionText } from '../src/format.js';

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

test('output file citations are selectable labels backed by opt-in document previews', () => {
  const text = 'Read :codex-file-citation{path="C:/Work Dir/ferry-pass.pdf" purpose="output"} and ' +
    ':codex-file-citation[Captain’s log]{purpose="output" path="C:\\Work Dir\\captain.docx" page_number="1"}.';
  const { b, t, requests } = render(text);
  assert.deepEqual(requests, [
    { media: 'pdf', src: 'C:/Work Dir/ferry-pass.pdf' }, { media: 'office', src: 'C:/Work Dir/captain.docx' },
  ]);
  assert.deepEqual(b[0].runs.filter((r) => r[4]).map((r) => b.find((item) => item.file === r[4]).image.alt),
    ['ferry-pass.pdf', 'captain.docx']);
  const visible = 'Read ferry-pass.pdf and Captain’s log.';
  assert.equal(selectionText(text), visible);
  assert.equal(markdownToSpeech(text), visible);
  assert.equal(t.replace(/\|c[\da-f]{8}|\|r/g, ''), visible);
  assert.doesNotMatch(JSON.stringify({ t, b }), /Work Dir|codex-file-citation|purpose=/);
  const from = visible.indexOf('Captain');
  const cite = inlineSelection(text, 12000, from, Buffer.byteLength(visible) - 1, Buffer.byteLength(visible));
  assert.equal(cite.text.slice(cite.start, cite.end), 'Captain’s log');
});

test('styled links and table cells reuse the same file as a Windows citation', () => {
  const { b, requests } = render('[**Round** trip](/C:/Work Dir/ferry-pass.pdf)\n\n' +
    '| Read |\n| --- |\n| [Notes](notes.md) |\n| :codex-file-citation{path="C:/Work Dir/ferry-pass.pdf"} |');
  assert.equal(requests.length, 2);
  const table = b.find((block) => block.rows);
  const file = table.rows[2][0][0][4];
  assert.ok(file && b[0].runs.every((r) => r[4] === file));
  assert.equal(b[0].runs[0][2], '/C:/Work Dir/ferry-pass.pdf');
  assert.equal(b.find((block) => block.file === file).image.media, 'pdf');
  assert.equal(b.find((block) => block.file === table.rows[1][0][0][4]).image.media, 'text');
});

test('literal, unfinished and non-local file references never initiate a preview', () => {
  const tag = ':codex-file-citation{path="/work/log.docx" purpose="output"}';
  for (const text of ['`' + tag + '`', '~~~md\n' + tag + '\n~~~', '\\' + tag]) {
    assert.equal(selectionText(text), tag);
    assert.deepEqual(render(text).requests, []);
  }
  assert.equal(render(tag, { role: 'user' }).t, tag);
  const partial = render('See ' + tag.slice(0, -2), { streaming: true });
  assert.doesNotMatch(partial.t, /codex-file|\/work/);
  assert.deepEqual(partial.requests, []);
  for (const src of ['https://example.org/file.pdf', '//server/file.pdf', 'file://server/file.pdf', 'data:x.docx', 't3-context:1.pdf']) {
    assert.deepEqual(render('[File](' + src + ') :codex-file-citation{path="' + src + '"}').requests, []);
  }
});

test('T3 context images and document attachments are shown once in order, even without message text', () => {
  const attachments = [
    { type: 'image', id: 'im-1', name: 'graph.png' },
    { type: 'file', id: 'plain', name: 'doc.txt', mimeType: 'text/plain' },
    { type: 'image', id: 'im-2', name: 'screenshot.jpg' },
    { type: 'file', id: 'unknown', name: 'opaque.bin', mimeType: 'application/octet-stream' },
  ];
  const context = { records: [{ kind: 'image', attachmentId: 'im-1', contextId: 'x', name: 'graph.png' }] };
  const { requests, b } = render('![My graph](t3-context://v1/image/x)', { attachments, context });
  assert.deepEqual(requests, [{ attachmentId: 'im-1' }, { attachmentId: 'plain', media: 'text' }, { attachmentId: 'im-2' }]);
  assert.deepEqual(b.map((block) => block.image.alt), ['My graph', 'doc.txt', 'screenshot.jpg']);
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

test('sender-specific formatting preserves a pasted example and does not execute an HTML image in a prompt', () => {
  const text = 'A ~path~ and <b>text</b>\n<img src="demo.png"> <details>Example</details> $x_1$';
  const prompt = render(text, { role: 'user' });
  assert.equal(prompt.t, text);
  assert.deepEqual(prompt.requests, []);
  assert.match(render('one\ntwo', { role: 'question' }).t, /one\ntwo/);
  const reply = render(text);
  assert.equal(reply.requests[0].src, 'demo.png');
  assert.equal(reply.requests[1].drawing, 'math');
  assert.equal(reply.b[0].runs[1][1], 's');
});

test('only the active appearance of a picture is requested and document tags cannot supply WoW control codes', () => {
  const text = [
    '<picture>', '<source media="(prefers-color-scheme: dark)" srcset="moon.png 1x, large.png 2x">',
    '<source media="(prefers-color-scheme: light)" srcset="sun.png">',
    '<img alt="Map |T" src="default.png" onerror="no()">', '</picture>',
    '', 'H<sub>2</sub>O <ins>ready</ins> <sup>2</sup> <strike>old</strike>',
  ].join('\n');
  for (const light of [true, false]) {
    const requests = [];
    const { b } = formatMessage({ text }, { light, preview: (r) => ({ ref: requests.push(r) }) });
    assert.deepEqual(requests, [{ src: light ? 'sun.png' : 'moon.png' }]);
    assert.equal(b[0].image.alt, 'Map ||T');
    assert.deepEqual(b[1].runs.filter((r) => r[1]).map((r) => r[1]), ['d', 'u', 'p', 's']);
  }
});

test('one mixed formula span preserves the same original passage through copy, search and citation', () => {
  const md = 'A **café** → $|x|^2$ and [guide](#caf%C3%A9)\n\n## Café';
  const painted = 'A café -> $||x||^2$ and guide\nCafé';
  const from = Buffer.byteLength('A café -> '), to = Buffer.byteLength('A café -> $||x||^2$ and guide');
  const range = inlineSelection(md, 12000, from, to, Buffer.byteLength(painted));
  assert.equal(range.text.slice(range.start, range.end), '$|x|^2$ and guide');
  assert.equal(range.text, selectionText(md));
  const { b } = render(md);
  assert.equal(b[0].runs.at(-1)[2], b[1].anchor);
});

test('inline equations are atomic amid styles, code, tasks, tables and link destinations', () => {
  const { requests, b } = render([
    '# Area $a^2$', 'Use **length** $x_1 + x_2$ with [the guide](docs/guide#cost-$2) and `$literal$`.',
    '', '- [x] Check \\(a^2\\).', '', 'Area | Label', '--- | ---', '$a^2$ | `x_$a$`',
    '', 'Prices $12 and $18 or \\$5.50. Escaped \\$v\\$.',
  ].join('\n'));
  assert.equal(requests.length, 1);
  assert.deepEqual(JSON.parse(requests[0].source), [{ formula: 'a^2' }, { formula: 'x_1 + x_2' }]);
  assert.equal(b[0].equations.n, 1);
  assert.deepEqual(b[0].runs[1], ['$a^2$', 'c', false, 1]);
  assert.deepEqual(b[1].runs.filter((r) => r[1] || r[2]), [
    ['length', 'b'], ['$x_1 + x_2$', 'c', false, 2], ['the guide', '', 'docs/guide#cost-$2'], ['$literal$', 'c'],
  ]);
  assert.equal(b[2].lead, '[x]');
  assert.equal(b[2].runs[1][3], 1);
  assert.equal(b[3].rows[1][0][0][3], 1);
  assert.equal(b[3].rows[1][1][0][3], undefined);
  assert.equal(b[4].runs.length, 1);
  assert.equal(render('**Area** $a^2$ in progress', { streaming: true }).requests.length, 0);
});

test('disclosures respect nested defaults and literal markup inside longer fences', () => {
  const { b, requests } = render([
    '<details><summary>**Heads** up</summary>', '', '> [!TIP]', '> Keep `this` visible.',
    '<details open>', '<summary>More</summary>', '', '~~~~md title="README | example"',
    '</details>', '![literal](inside.png)', '~~~', '~~~~', '</details>', '</details>', '',
    'Outside', '', '★ Insight ─────', 'An **observation**.', '──────────────',
  ].join('\n'));
  assert.deepEqual(requests, []);
  assert.ok(b[0].summary && !b[0].open);
  assert.deepEqual(b[0].runs, [['Heads', 'b'], [' up']]);
  assert.ok(b[1].alertTitle && b[1].alert === 'tip' && b[2].alert === 'tip');
  assert.ok(b[3].summary && b[3].open && b[3].level === 1);
  assert.equal(b[4].level, 2);
  assert.equal(b[4].lang, 'md');
  assert.equal(b[4].title, 'README || example');
  assert.equal(b[4].code, '</details>\n![literal](inside.png)\n~~~');
  assert.equal(b[5].level, undefined);
  assert.ok(b[6].alertTitle && b[7].alert === 'insight');
});

test('fence metadata keeps the language and title separate, and incomplete examples never request pictures', () => {
  const { b, requests } = render('~~~js file=src/app.js\nlet a = 1\n~~~\n~~~mermaid title="Map"\ngraph LR\nA-->B\n~~~\n~~~math\n\\frac{1}{');
  assert.equal(b[0].title, 'src/app.js');
  assert.equal(b[0].lang, 'js');
  assert.deepEqual(requests, [{ drawing: 'mermaid', source: 'graph LR\nA-->B' }]);
  assert.equal(b[1].visual.alt, 'Map');
  assert.ok(b[2].incomplete && !b[2].visual);
  assert.equal(render('[![label](image.png)](javascript:unwanted)').b[0].image.href, undefined);
  assert.equal(render('[x](attachment:internal-token)').t, 'x');
});
