// Parse the transcript once, before escaping anything for WoW. Blocks describe
// layout, inline runs describe text. No HTML, user-supplied WoW tags or image
// paths are ever interpreted by the addon.
const PUNCT = /[\p{P}\p{S}]/u;
const ESCAPE = /\\([!-/:-@[-`{-~])/g;
const ENTITIES = {
  amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0', copy: '©', reg: '®',
  mdash: '—', ndash: '–', hellip: '…', laquo: '«', raquo: '»', bull: '•', middot: '·',
  times: '×', le: '≤', ge: '≥', rarr: '→', larr: '←', lsquo: '‘', rsquo: '’', ldquo: '“', rdquo: '”',
};
function entities(text) {
  return text.replace(/&(#x[\da-f]{1,6}|#\d{1,7}|[a-z]\w{1,30});/gi, (match, name) => {
    if (name[0] !== '#') return Object.hasOwn(ENTITIES, name) ? ENTITIES[name] : match;
    const cp = /^#x/i.test(name) ? parseInt(name.slice(2), 16) : Number(name.slice(1));
    return (cp < 32 && ![9, 10, 13].includes(cp)) || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff) ? '�' : String.fromCodePoint(cp);
  });
}

const unescape = (text) => entities(text.replace(ESCAPE, '$1'));
const refKey = (label) => label.trim().replace(/\s+/g, ' ').toLowerCase().toUpperCase();

// Destinations can be angle-delimited, contain balanced parentheses (including
// Windows paths with spaces), and end in an optional quoted title.
function destination(raw) {
  const trimmed = raw.trim();
  const title = /\s+(?:"((?:\\.|[^"\\])*)"|'((?:\\.|[^'\\])*)'|\(([^()]*)\))$/.exec(trimmed);
  const path = (title ? trimmed.slice(0, title.index) : trimmed).trim();
  const angle = path.startsWith('<');
  if (/[\x00-\x1f]/.test(path) || (angle && (!path.endsWith('>') || path.endsWith('\\>')))) return null;
  // T3 also emits local file paths with literal spaces in their names.
  if (!angle && /\s/.test(path) && !/\.[a-z0-9]{1,12}(?:[:?#].*)?$/i.test(path)) return null;
  const url = angle ? path.slice(1, -1) : path;
  return {
    url: /^\/?[a-z]:\\/i.test(url) ? entities(url) : unescape(url),
    title: title && unescape(title[1] ?? title[2] ?? title[3]),
  };
}

function codeSpan(text, at) {
  const mark = /^`+/.exec(text.slice(at))[0];
  let end = at + mark.length;
  while ((end = text.indexOf(mark, end)) >= 0) {
    let next = end + mark.length;
    if (text[next] !== '`') break;
    while (text[next] === '`') next++;
    end = next;
  }
  return { mark, end };
}

function closing(text, start, open, close) {
  let depth = 1;
  for (let i = start + 1; i < text.length; i++) {
    const c = text[i];
    if (c === '\\') i++;
    else if (open === '[' && c === '<') {
      const auto = /^<[a-z][\w+.-]{1,31}:[^\s<>]*>/i.exec(text.slice(i));
      if (auto) i += auto[0].length - 1;
    } else if (open === '[' && c === '`') {
      const { mark, end } = codeSpan(text, i);
      i = (end < 0 ? i : end) + mark.length - 1;
    } else if (open === '(' && c === '<' && i === start + 1) {
      const end = text.indexOf('>', i + 1);
      if (end < 0) return -1;
      i = end;
    } else if (open === '(' && (c === '"' || c === "'") && /\s/.test(text[i - 1])) {
      while (++i < text.length && text[i] !== c) if (text[i] === '\\') i++;
    } else if (c === open) depth++;
    else if (c === close && --depth === 0) return i;
  }
  return -1;
}

function link(text, at, refs) {
  const end = closing(text, at, '[', ']');
  if (end < 0) return;
  const label = text.slice(at + 1, end);
  let stop = end + 1;
  let dest;
  if (text[stop] === '(') {
    const last = closing(text, stop, '(', ')');
    if (last >= 0) dest = destination(text.slice(stop + 1, last));
    if (dest) stop = last + 1;
    else dest = refs.get(refKey(label));
  } else {
    let name = label;
    if (text[stop] === '[') {
      const last = closing(text, stop, '[', ']');
      if (last < 0) return;
      name = text.slice(stop + 1, last) || label;
      stop = last + 1;
    }
    dest = refs.get(refKey(name));
  }
  if (dest) return { ...dest, label, stop };
}

// A link can contain an image but cannot swallow another link. The
// innermost valid link takes precedence.
function nestedLink(label, refs) {
  for (let i = 0; i < label.length; i++) {
    if (label[i] === '\\') i++;
    else if (label[i] === '`') {
      const { mark, end } = codeSpan(label, i);
      i = (end < 0 ? i : end) + mark.length - 1;
    } else if (label[i] === '[' && label[i - 1] !== '!' && link(label, i, refs)) return true;
  }
  return false;
}

function autolink(rest) {
  const angle = /^<((?:[a-z][\w+.-]{1,31}:[^\s<>]*|[\w.+-]+@[\w.-]+\.\w+))>/i.exec(rest);
  const raw = angle?.[1] ?? /^(?:(?:https?:\/\/|www\.)[^\s<>]+|[\w.+-]+@[\w.-]+\.[a-z]{2,}\b)/i.exec(rest)?.[0];
  if (!raw) return;
  let label = raw;
  if (!angle) {
    label = raw.replace(/[.,:;!?*~'"]+$/, '');
    let extra = (label.match(/\)/g) || []).length - (label.match(/\(/g) || []).length;
    while (extra-- > 0 && label.endsWith(')')) label = label.slice(0, -1);
  }
  const url = /^www\./i.test(label) ? 'https://' + label : label.includes(':') ? label : 'mailto:' + label;
  return { label, url, length: angle ? angle[0].length : label.length };
}

function imageAttributes(tag) {
  const attrs = {};
  for (const a of tag.matchAll(/\s(src|srcset|alt|title|media)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/gi)) {
    attrs[a[1].toLowerCase()] = entities(a[2] ?? a[3] ?? a[4]);
  }
  return attrs;
}

// T3 accepts a picture with dark/light sources. Resolve just the selected
// image, with the same opt-in loading and path checks as ![alt](src).
function picture(text, light) {
  const match = /^<picture(?:\s[^>]*)?>([\s\S]*?)<\/picture>/i.exec(text);
  if (!match) return;
  const tag = /<img\s+[^>]+>/i.exec(match[1]);
  if (!tag) return;
  const attrs = imageAttributes(tag[0]);
  let src = attrs.src;
  for (const [source] of match[1].matchAll(/<source\s+[^>]+>/gi)) {
    const { media, srcset } = imageAttributes(source);
    const scheme = /^\s*\(\s*prefers-color-scheme\s*:\s*(dark|light)\s*\)\s*$/i.exec(media || '');
    if (!srcset || (media && scheme?.[1].toLowerCase() !== (light ? 'light' : 'dark'))) continue;
    src = srcset.split(',')[0].trim().replace(/\s+\d+(?:\.\d+)?[wx]$/, '');
    break;
  }
  if (src) return { run: { text: attrs.alt || '', src, title: attrs.title, style: '' }, length: match[0].length };
}

// A small presentational subset sometimes used alongside Markdown. Parse
// only the text and the explicit href. No styles, scripts or event handlers.
const HTML_STYLE = {
  strong: 'b', b: 'b', em: 'i', i: 'i', var: 'i', del: 's', s: 's', strike: 's', ins: 'u',
  sup: 'p', sub: 'd', kbd: 'c', code: 'c', tt: 'c', samp: 'c',
};
function htmlSpan(text, ctx, inLink, depth) {
  const open = /^<(strong|b|em|i|var|del|s|strike|ins|sup|sub|kbd|code|tt|samp|span|a)(\s+[^>]*?)?>/i.exec(text);
  if (!open || depth >= 5) return;
  const tag = open[1].toLowerCase();
  const stop = text.search(new RegExp('</' + tag + '>', 'i'));
  if (stop < 0) return;
  const body = text.slice(open[0].length, stop);
  const style = HTML_STYLE[tag];
  const runs = style === 'c' ? [{ text: entities(body), style }] : inline(body, ctx, inLink || tag === 'a', depth + 1);
  if (tag === 'a' && !inLink) {
    const href = /\shref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(open[0]);
    if (href) for (const run of runs) run.url = entities(href[1] ?? href[2] ?? href[3]);
  } else if (style && style !== 'c') {
    for (const run of runs) if (!run.style.includes(style)) run.style += style;
  }
  return { runs, length: stop + tag.length + 3 };
}

// Pair flanking runs. An opener can leave delimiters for another closer
// (***bold and italic***, **strong *inside***). Code, escapes and link targets
// are already atomic by this point.
function delimit(tokens, c, n, before, after, openers) {
  const left = !!after && !/\s/.test(after) && (!PUNCT.test(after) || !before || /[\s\p{P}\p{S}]/u.test(before));
  const right = !!before && !/\s/.test(before) && (!PUNCT.test(before) || !after || /[\s\p{P}\p{S}]/u.test(after));
  const canOpen = left && (c !== '_' || !right || PUNCT.test(before));
  const canClose = right && (c !== '_' || !left || PUNCT.test(after));
  if (canClose) {
    for (let i = openers.length - 1; i >= 0 && n; i--) {
      const op = openers[i];
      if (op.c !== c || op.index === tokens.length - 1) continue;
      if (c !== '~' && (canOpen || op.close) && (op.n + n) % 3 === 0 && (op.n % 3 || n % 3)) continue;
      if (c === '~' && op.n !== n) continue;
      const count = Math.min(2, op.n, n);
      const flag = c === '~' ? 's' : count === 2 ? 'b' : 'i';
      for (let j = op.index + 1; j < tokens.length; j++) {
        if (!tokens[j].style.includes(flag)) tokens[j].style += flag;
      }
      op.n -= count;
      n -= count;
      tokens[op.index].text = c.repeat(op.n);
      openers.length = op.n ? i + 1 : i;
      if (op.n && n) i++;
    }
  }
  if (!n) return;
  if (canOpen && openers.length < 64) openers.push({ c, n, index: tokens.length, close: canClose });
  tokens.push({ text: c.repeat(n), style: '' });
}

// Treat each formula like a code span. Consume the delimiters before
// escapes and emphasis, but only when there is a closing delimiter on
// this line. In particular, a pair of prices is ordinary text.
function formulaAt(text, start) {
  const tex = text[start] === '\\';
  const count = tex || text[start + 1] === '$' ? 2 : 1;
  if (!tex && (text[start - 1] === '$' || text[start + count] === '$' || (count === 1 && /\s/.test(text[start + 1])))) return;
  const stop = tex ? '\\)' : '$'.repeat(count);
  const first = start + count;
  for (let j = first; j < text.length && j - first <= 2000 && text[j] !== '\n'; j++) {
    if (text.startsWith(stop, j)) {
      if (j === first || (!tex && count === 1 && (/\s/.test(text[j - 1]) || /[\d$]/.test(text[j + 1])))) return;
      const formula = text.slice(first, j).trim();
      if (!formula || (!tex && count === 1 && /^\d+(?:[.,]\d+)*[,;:]?\s+[a-z]{2,}\b/i.test(formula))) return;
      return { text: text.slice(start, j + count), formula, style: 'c' };
    }
    if (text[j] === '\\' && text[j + 1] !== '\n') j++;
  }
}

// T3 emits local file links both as Markdown and as output citations.
// A drive letter may have a leading slash in the Markdown version.
export function localFile(url) {
  if (!url || url.length > 4096 || /[\x00-\x1f]|^[\\/]{2}|^#/.test(url)) return;
  if (/^\/?[a-z]:[\\/]/i.test(url)) return url.replace(/^\//, '').replaceAll('\\', '/');
  if (/^[a-z][\w+.-]*:/i.test(url.trimStart()) && !/^file:\/\/\//i.test(url)) return;
  return url;
}

export function fileName(path) {
  const name = path.split(/[?#]/, 1)[0].split(/[\\/]/).at(-1);
  try { return decodeURIComponent(name).replace(/[\x00-\x1f]/g, '�'); }
  catch { return name; }
}

// Parse only inside prose, so a literal example in code stays copyable.
// Don't show a partially streamed path while the closing brace is in flight.
function fileCitation(text) {
  const start = /^:codex-file-citation(?:\[([^\]\n]*)\])?\{/.exec(text);
  if (!start) return;
  const attr = /[ \t]*([\w-]+)[ \t]*=[ \t]*(?:"((?:[^"\\\n]|\\.)*)"|'((?:[^'\\\n]|\\.)*)'|([^\s{}'"]+))/y;
  let end = start[0].length, path;
  for (;;) {
    attr.lastIndex = end;
    const a = attr.exec(text);
    if (!a) break;
    if (a[1] === 'path') path = entities((a[2] ?? a[3] ?? a[4]).replace(/\\(["'\\])/g, '$1'));
    end = attr.lastIndex;
  }
  const close = /^[ \t]*\}/.exec(text.slice(end));
  if (!close) {
    if (!text.includes('\n', end) && !text.includes('}', end)) return { length: text.length, run: { text: 'File…', style: 'm' } };
    return;
  }
  const url = localFile(path);
  const label = start[1]?.trim() || (url && fileName(url)) || 'File';
  return { length: end + close[0].length, run: { text: label, style: '', url, citation: true } };
}

function inline(text, ctx, inLink = false, depth = 0) {
  const { refs, user, breaks } = ctx;
  const tokens = [], openers = [];
  const add = (s, style = '', url) => tokens.push({ text: s, style, url });
  // Stop looking for pairs in pathological input, without losing the text.
  let scans = 0;
  for (let i = 0; i < text.length;) {
    const c = text[i], prev = text[i - 1], next = text[i + 1];
    if ((c === '$' || (c === '\\' && next === '(')) && ++scans < 512) {
      const math = formulaAt(text, i);
      if (math) {
        if (user) add(math.text);
        else tokens.push(math);
        i += math.text.length;
        continue;
      }
    }
    if (c === '\\' && next && /[!-/:-@[-`{-~\n]/.test(next)) {
      add(next);
      i += 2;
      continue;
    }
    if (c === '`' && ++scans < 512) {
      const { mark, end } = codeSpan(text, i);
      if (end >= 0) {
        let code = text.slice(i + mark.length, end).replace(/\n/g, ' ');
        if (/^ .* $/.test(code) && /\S/.test(code)) code = code.slice(1, -1);
        add(code, 'c');
        i = end + mark.length;
      } else {
        add(mark);
        i += mark.length;
      }
      continue;
    }
    if (c === ':' && !user && !inLink && text.startsWith(':codex-file-citation', i) && ++scans < 512) {
      const citation = fileCitation(text.slice(i));
      if (citation) {
        tokens.push(citation.run);
        i += citation.length;
        continue;
      }
    }
    const image = c === '!' && next === '[';
    if (depth < 5 && (image || (!inLink && c === '[')) && ++scans < 512) {
      const target = link(text, i + (image ? 1 : 0), refs);
      if (target && (image || !target.label.includes('[') || !nestedLink(target.label, refs))) {
        if (image) {
          const alt = inline(target.label, ctx, false, depth + 1).map((r) => r.text).join('');
          tokens.push({ text: alt, src: target.url, title: target.title, style: '' });
        } else if (target.note) {
          add('[' + target.note + ']', '', target.url);
        } else {
          for (const run of inline(target.label || target.url, ctx, true, depth + 1)) tokens.push({ ...run, url: target.url });
        }
        i = target.stop;
        continue;
      }
    }
    if (!user && c === '<') {
      if (text.startsWith('<!--', i)) {
        const end = text.indexOf('-->', i + 4);
        if (end >= 0) {
          i = end + 3;
          continue;
        }
      }
      const image = next?.toLowerCase() === 'p' && picture(text.slice(i), ctx.light);
      if (image) {
        tokens.push(image.run);
        i += image.length;
        continue;
      }
      const span = htmlSpan(text.slice(i), ctx, inLink, depth);
      if (span) {
        tokens.push(...span.runs);
        i += span.length;
        continue;
      }
      const tag = /^<(?:br\s*\/?|img\s+[^>\n]+)>/i.exec(text.slice(i))?.[0];
      if (tag) {
        if (/^<br/i.test(tag)) add('\n');
        else {
          const attrs = imageAttributes(tag);
          if (attrs.src) tokens.push({ text: attrs.alt || '', src: attrs.src, title: attrs.title, style: '' });
          else add(tag);
        }
        i += tag.length;
        continue;
      }
    }
    if (!inLink && (c === '<' || (!prev || /[\s(*_~[]/.test(prev)))) {
      const auto = autolink(text.slice(i));
      if (auto) {
        add(entities(auto.label), '', entities(auto.url));
        i += auto.length;
        continue;
      }
    }
    if (c === '*' || c === '_' || c === '~') {
      let j = i + 1;
      while (text[j] === c) j++;
      if (j - i > 32 || (c === '~' && (j - i > 2 || (user && j - i === 1)))) add(text.slice(i, j));
      else delimit(tokens, c, j - i, prev, text[j], openers);
      i = j;
      continue;
    }
    if (c === '\n') {
      const hard = i >= 2 && text.slice(i - 2, i) === '  ';
      for (let j = tokens.length - 1; j >= 0 && tokens[j].src === undefined; j--) {
        tokens[j].text = tokens[j].text.replace(/ +$/, '');
        if (tokens[j].text) break;
      }
      add(hard || breaks ? '\n' : ' ');
      i++;
      continue;
    }
    let j = i + 1;
    while (j < text.length && !/[\\`!*_[<~$:\n]/.test(text[j]) && !/[\s(]/.test(text[j - 1])) j++;
    add(entities(text.slice(i, j)));
    i = j;
  }
  const out = [];
  for (const token of tokens) {
    const last = out.at(-1);
    if (token.src !== undefined) out.push(token);
    else if (token.text && last && !token.citation && !last.citation && !token.formula && !last.formula && last.src === undefined && last.style === token.style && last.url === token.url) last.text += token.text;
    else if (token.text) out.push(token);
  }
  return out;
}

const FENCE = /^( {0,3})(`{3,}|~{3,})(.*)$/;
const HEADING = /^ {0,3}(#{1,6})(?:\s+|$)(.*)$/;
const RULE = /^ {0,3}(?:(?:-\s*){3,}|(?:_\s*){3,}|(?:\*\s*){3,})$/;
const LIST = /^( {0,3})([-+*]|\d{1,9}[.)])([ \t]+|$)(.*)$/;
const QUOTE = /^ {0,3}> ?/;
const DEFINITION = /^ {0,3}\[((?:\\.|[^\]\\[]){1,999})\]:\s*(.*)$/;
const EQUATION = /^ {0,3}(\$\$|\\\[)(.*)$/;
const DETAILS = /^ {0,3}<details(?:\s[^<>]*)?>/i;
const INSIGHT = /^ {0,3}(\x60?)★ Insight[ \t]+─{3,}\1[ \t]*$/u;
const INSIGHT_END = /^ {0,3}(\x60?)─{3,}\1[ \t]*$/u;

// Recognize only the disclosure and its summary. The body goes through
// the same Markdown parser. A literal </details> in a fence is just code.
function disclosure(lines, start, open) {
  let level = 1, fence;
  const parts = [];
  for (let i = start; i < lines.length; i++) {
    const line = i === start ? lines[i].slice(open.length) : lines[i];
    if (fence) {
      if (fence.test(line)) fence = null;
    } else {
      const mark = FENCE.exec(line);
      if (mark) fence = fenceEnd(mark[2]);
      else {
        if (DETAILS.test(line)) level++;
        const end = /<\/details>\s*$/i.exec(line);
        if (end && --level === 0) {
          parts.push(line.slice(0, end.index));
          const text = parts.join('\n').trim();
          const summary = /^<summary(?:\s[^<>]*)?>([\s\S]*?)<\/summary>/i.exec(text);
          return {
            label: summary?.[1].trim() || 'Details',
            body: text.slice(summary?.[0].length || 0).split('\n'),
            open: /\sopen(?:[\s=>])/i.test(open),
            next: i + 1,
          };
        }
      }
    }
    parts.push(line);
  }
}

function fenceEnd(mark) {
  return new RegExp('^ {0,3}' + mark[0] + '{' + mark.length + ',}\\s*$');
}

function fenceInfo(info) {
  const first = /^(\S+)(?:\s+(.+))?/.exec(info.trim());
  if (!first) return {};
  const lang = first[1].slice(0, 80), meta = first[2] || '';
  const match = /(?:^|\s)(?:title|file(?:name)?)=(?:"([^"]+)"|'([^']+)'|(\S+))/i.exec(meta);
  const title = match ? match[1] || match[2] || match[3] : meta.split(/\s+/).find((s) => /^(?:\.{1,2}\/)*[\w@][\w@./-]*\.[a-z0-9]+$/i.test(s));
  return { lang, ...(title && { title: unescape(title).slice(0, 160) }) };
}

const startsBlock = (line, user) => (!user && (DETAILS.test(line) || INSIGHT.test(line) || EQUATION.test(line))) ||
  FENCE.test(line) || HEADING.test(line) || RULE.test(line) || QUOTE.test(line) || LIST.test(line);
function expandIndent(line) {
  return line.replace(/^[ \t]+/, (s) => {
    let n = 0;
    for (const c of s) n += c === '\t' ? 4 - n % 4 : 1;
    return ' '.repeat(n);
  });
}

function cells(line) {
  let text = line.trim();
  if (text.startsWith('|')) text = text.slice(1);
  if (text.endsWith('|') && !text.endsWith('\\|')) text = text.slice(0, -1);
  // Backslashes escape pipes even in code spans inside a GFM table.
  const out = [''];
  for (let i = 0; i < text.length; i++) {
    if (text[i] === '\\' && text[i + 1] === '|') out[out.length - 1] += text[++i];
    else if (text[i] === '|') out.push('');
    else out[out.length - 1] += text[i];
  }
  return out.map((s) => s.trim());
}

function tableAt(line, next) {
  if (!next || !line.includes('|') || !/^[\s|:-]+$/.test(next)) return;
  const separator = cells(next);
  if (separator.length > 20 || !separator.every((s) => /^:?-+:?$/.test(s))) return;
  const header = cells(line);
  if (header.length !== separator.length) return;
  const align = separator.map((s) => s.endsWith(':') ? (s[0] === ':' ? 'c' : 'r') : 'l').join('');
  return { rows: [header], align };
}

// First collect block structure and reference definitions (including those
// after their uses). Flatten containers into indentation and quote levels so
// even a long list is virtualized by the game's ScrollBox.
function blocks(lines, ctx, outer = {}, depth = 0) {
  const { refs, user } = ctx;
  const result = [];
  const put = (b) => result.push({ ...outer, ...b });
  const lastClose = lines.findLastIndex((s) => /<\/details>\s*$/i.test(s));
  if (depth > 8) return [{ ...outer, text: lines.join('\n') }];
  for (let i = 0; i < lines.length;) {
    const line = expandIndent(lines[i++]);
    if (!line.trim()) continue;
    const details = !user && DETAILS.exec(line);
    if (details && i - 1 <= lastClose) {
      const section = disclosure(lines, i - 1, details[0]);
      if (section) {
        i = section.next;
        put({ text: section.label, summary: true, open: section.open });
        result.push(...blocks(section.body, ctx, { ...outer, level: (outer.level || 0) + 1 }, depth + 1));
        continue;
      }
    }
    if (!user && INSIGHT.test(line)) {
      let end = i;
      while (end < lines.length && !INSIGHT_END.test(lines[end])) end++;
      if (end < lines.length) {
        const box = { ...outer, q: (outer.q || 0) + 1, alert: 'insight' };
        result.push({ ...box, text: '**Insight**', alertTitle: true }, ...blocks(lines.slice(i, end), ctx, box, depth + 1));
        i = end + 1;
        continue;
      }
    }
    const display = !user && EQUATION.exec(line);
    if (display) {
      const end = display[1] === '$$' ? '$$' : '\\]';
      let last = i;
      const math = [display[2]];
      while (!math.at(-1).trimEnd().endsWith(end) && last < lines.length && last - i < 120) {
        const part = lines[last];
        if (part.trim() !== end && part.trimStart().startsWith(display[1])) break;
        math.push(part);
        last++;
      }
      if (math.at(-1).trimEnd().endsWith(end)) {
        i = last;
        put({ code: math.join('\n').trimEnd().slice(0, -2).trim(), lang: 'math' });
        continue;
      }
    }
    const fence = FENCE.exec(line);
    if (fence && !(fence[2][0] === '`' && fence[3].includes('`'))) {
      const end = fenceEnd(fence[2]);
      const code = [];
      while (i < lines.length && !end.test(lines[i])) code.push(lines[i++].replace(/^ +/, (s) => s.slice(fence[1].length)));
      const closed = i < lines.length;
      if (closed) i++;
      put({ code: code.join('\n'), ...fenceInfo(fence[3]), ...(!closed && { incomplete: true }) });
      continue;
    }
    if (line.startsWith('    ')) {
      const code = [line.slice(4)];
      while (i < lines.length && (!lines[i].trim() || expandIndent(lines[i]).startsWith('    '))) code.push(expandIndent(lines[i++]).slice(4));
      while (code.at(-1) === '') code.pop();
      put({ code: code.join('\n') });
      continue;
    }
    if (QUOTE.test(line)) {
      const inner = [line.replace(QUOTE, '')];
      while (i < lines.length && (QUOTE.test(lines[i]) || (inner.at(-1).trim() && lines[i].trim() && !startsBlock(lines[i], user)))) {
        inner.push(lines[i++].replace(QUOTE, ''));
      }
      const alert = /^\[!(NOTE|TIP|WARNING|IMPORTANT|CAUTION|INSIGHT)\]\s*/i.exec(inner[0]);
      const box = { ...outer, q: (outer.q || 0) + 1 };
      if (alert) {
        box.alert = alert[1].toLowerCase();
        const label = box.alert[0].toUpperCase() + box.alert.slice(1);
        result.push({ ...box, text: '**' + label + '**', alertTitle: true });
        inner[0] = inner[0].slice(alert[0].length);
      }
      result.push(...blocks(inner, ctx, box, depth + 1));
      continue;
    }
    const head = HEADING.exec(line);
    if (head) {
      put({ text: head[2].replace(/(?:^|\s+)#+\s*$/, '').trim(), h: head[1].length });
      continue;
    }
    if (RULE.test(line)) {
      put({ rule: true });
      continue;
    }
    const item = LIST.exec(line);
    if (item) {
      const indent = item[1].length + item[2].length + (item[3].length || 1);
      const task = /^\[([ xX])\](?:\s+|$)/.exec(item[4]);
      const inner = [task ? item[4].slice(task[0].length) : item[4]];
      while (i < lines.length) {
        if (expandIndent(lines[i]).startsWith(' '.repeat(indent))) inner.push(expandIndent(lines[i++]).slice(indent));
        else if (!lines[i].trim()) { inner.push(''); i++; }
        else if (inner.at(-1) && !startsBlock(lines[i], user)) inner.push(lines[i++]);
        else break;
      }
      const sub = blocks(inner, ctx, { ...outer, d: (outer.d || 0) + 1 }, depth + 1);
      if (!sub.length) sub.push({ ...outer, d: (outer.d || 0) + 1, text: '' });
      sub[0].lead = task ? (task[1] === ' ' ? '[ ]' : '[x]') : item[2].length === 1 ? '•' : item[2];
      result.push(...sub);
      continue;
    }
    let definition = line, afterLabel = i;
    if (/^ {0,3}\[/.test(line)) {
      while (definition.length < 1000 && !definition.includes(']') && lines[afterLabel]?.trim()) {
        definition += ' ' + lines[afterLabel++].trim();
      }
    }
    const def = DEFINITION.exec(definition);
    if (def && def[1].trim()) {
      const name = refKey(def[1]);
      if (name.startsWith('^')) {
        const body = [def[2]];
        while (lines[i]?.startsWith('    ')) body.push(lines[i++].slice(4));
        const anchor = '#fn-' + name.slice(1).toLowerCase();
        refs.set(name, { url: anchor, note: def[1].slice(1) });
        put({ text: body.join('\n'), lead: '[' + def[1].slice(1) + ']', d: 1, anchor });
        continue;
      }
      let end = afterLabel;
      let raw = def[2] || lines[end++]?.trim();
      if (raw && /^\s*["'(]/.test(lines[end] || '') && destination(raw + ' ' + lines[end].trim())) raw += ' ' + lines[end++].trim();
      const quote = /\s(["'])[^"']*$/.exec(raw || '');
      if (quote) {
        while (lines[end]?.trim()) {
          const more = lines[end++].trim();
          raw += '\n' + more;
          if (more.endsWith(quote[1])) break;
        }
      }
      const target = raw && destination(raw);
      if (target) {
        if (!refs.has(name)) refs.set(name, target);
        i = end;
        continue;
      }
    }
    const table = tableAt(line, lines[i]);
    if (table) {
      i++;
      while (i < lines.length && lines[i].includes('|') && !startsBlock(lines[i], user)) {
        const row = cells(lines[i++]).slice(0, table.align.length);
        while (row.length < table.align.length) row.push('');
        table.rows.push(row);
      }
      put(table);
      continue;
    }
    const paragraph = [line.trimStart()];
    let h;
    while (i < lines.length && lines[i].trim()) {
      if (/^ {0,3}(?:=+|-+)\s*$/.test(lines[i])) {
        h = lines[i++].includes('=') ? 1 : 2;
        break;
      }
      const nextItem = LIST.exec(lines[i]);
      const interrupts = nextItem ? nextItem[4] && (nextItem[2].length === 1 || /^1[.)]$/.test(nextItem[2])) : startsBlock(lines[i], user);
      if (interrupts || tableAt(lines[i], lines[i + 1])) break;
      paragraph.push(lines[i++].trimStart());
    }
    put({ text: paragraph.join('\n').trimEnd(), h });
  }
  return result;
}

export function parseMarkdown(source, { user = false, breaks = user, light = false } = {}) {
  // The T3 composer keeps deliberate line breaks, single tildes and
  // literal HTML in user messages. Examples and replies use full markup.
  const ctx = { refs: new Map(), user, breaks, light };
  const anchors = new Map();
  const lines = source.replace(/\r\n?/g, '\n').replace(/\0/g, '�').split('\n');
  const result = [];
  for (const { text, rows, ...block } of blocks(lines, ctx)) {
    if (rows) {
      const images = [];
      const cells = rows.map((row) => row.map((cell) => inline(cell, ctx).map((run) => {
        if (run.src === undefined) return run;
        images.push(run);
        return { text: run.text || 'Image', style: 'i' };
      })));
      result.push({ ...block, rows: cells });
      for (const image of images) result.push({ image, level: block.level, q: block.q, d: block.d, alert: block.alert });
    } else if (text === undefined) {
      result.push(block);
    } else {
      let runs = [];
      const flush = () => {
        if (runs.length && runs.some((r) => r.text.trim())) {
          if (block.h) {
            const slug = '#' + runs.map((r) => r.text).join('').trim().toLowerCase().replace(/[^\p{L}\p{N}_ -]/gu, '').replace(/ /g, '-');
            let n = anchors.get(slug) || 0;
            let anchor = n ? slug + '-' + n : slug;
            while (anchors.has(anchor)) anchor = slug + '-' + ++n;
            anchors.set(slug, n + 1);
            if (anchor !== slug) anchors.set(anchor, 1);
            block.anchor = anchor;
          }
          result.push({ ...block, runs });
          delete block.lead;
          delete block.anchor;
        }
        runs = [];
      };
      for (const run of inline(text, ctx)) {
        if (block.summary && run.src !== undefined) runs.push({ text: run.text || 'Image', style: 'i' });
        else if (run.src === undefined) runs.push(run);
        else {
          flush();
          result.push({ ...block, image: run });
          delete block.lead;
        }
      }
      flush();
    }
  }
  return result;
}
