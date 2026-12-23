// Supported attachment types, plus ordinary media links within the active
// workspace. Only the browser sees decoded markup, and only as text/data.
import { inflateRawSync } from 'node:zlib';

const kinds = new Map();
for (const [kind, names] of Object.entries({
  pdf: 'pdf', audio: 'mp3 wav ogg oga flac m4a aac opus', video: 'mp4 m4v webm ogv mov',
  office: 'docx xlsx pptx odt ods odp', text: 'txt md markdown csv tsv json xml yaml yml log',
})) for (const ext of names.split(' ')) kinds.set(ext, kind);

export function mediaKind(name, mime = '') {
  if (mime === 'application/pdf') return 'pdf';
  if (/^text\/markdown(?:;|$)/i.test(mime)) return 'text';
  if (/^(audio|video)\//i.test(mime)) return mime.split('/')[0].toLowerCase();
  if (typeof name !== 'string') return;
  return kinds.get(/\.([a-z0-9]+)$/i.exec(name.split(/[?#]/, 1)[0])?.[1].toLowerCase());
}

// Read selected XML parts from a ZIP central directory. Do not extract
// files, follow relationships or open macros. Cap both count and output.
export function officeParts(data) {
  const end = data.lastIndexOf(Buffer.from([0x50, 0x4b, 5, 6]));
  if (end < 0 || end + 22 > data.length) throw new Error('invalid document');
  const count = data.readUInt16LE(end + 10);
  if (count > 4096) throw new Error('document too complex');
  let pos = data.readUInt32LE(end + 16), left = 4 * 1024 * 1024;
  const parts = [];
  for (let i = 0; i < count; i++) {
    if (pos + 46 > end || data.readUInt32LE(pos) !== 0x02014b50) throw new Error('invalid ZIP entry');
    const method = data.readUInt16LE(pos + 10), size = data.readUInt32LE(pos + 20);
    const length = data.readUInt16LE(pos + 28), offset = data.readUInt32LE(pos + 42);
    const encrypted = data.readUInt16LE(pos + 8) & 1;
    const name = data.toString('utf8', pos + 46, pos + 46 + length);
    pos += 46 + length + data.readUInt16LE(pos + 30) + data.readUInt16LE(pos + 32);
    if (!/^(?:word\/document|content|ppt\/slides\/slide\d+|xl\/(?:sharedStrings|worksheets\/sheet\d+))\.xml$/.test(name)) continue;
    if (parts.length >= 64 || encrypted || (method !== 8 && method !== 0) || offset + 30 > end ||
        data.readUInt32LE(offset) !== 0x04034b50) throw new Error('unsupported document entry');
    const start = offset + 30 + data.readUInt16LE(offset + 26) + data.readUInt16LE(offset + 28);
    if (start + size > end || !left) throw new Error('invalid ZIP data');
    const raw = data.subarray(start, start + size);
    const bytes = method ? inflateRawSync(raw, { maxOutputLength: left }) : raw;
    const xml = bytes.toString('utf8');
    left -= bytes.length;
    if (left < 0 || /<!DOCTYPE|<!ENTITY/i.test(xml)) throw new Error('invalid XML');
    parts.push({ name, xml });
  }
  if (!parts.length) throw new Error('no document text');
  return parts.sort((a, b) => a.name.localeCompare(b.name, 'en', { numeric: true }));
}
