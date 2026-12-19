// Transcript images. WoW consumes a power-of-two TGA, not the original
// network or workspace file. All decoders return top-down, straight BGRA.
import { execFile } from 'node:child_process';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { promisify } from 'node:util';
import zlib from 'node:zlib';
import { crc32, parsePPM } from './codec.js';
import { desktop } from './windows.js';

const run = promisify(execFile);
const decompress = promisify(zlib.inflate);
const checksum = zlib.crc32 || crc32; // Node 22.0 and 22.1 use the screenshot encoder's CRC.
export const MAX_IMAGE_BYTES = 12 * 1024 * 1024;
const EDGE = 1024;
const PNG = Buffer.from('89504e470d0a1a0a', 'hex');

function dimensions(format, width, height) {
  if (!width || !height || Math.max(width, height) > 16384 || width * height > 24_000_000) throw new Error('image size');
  return { format, width, height };
}

// Check the actual bytes and bound raster size before invoking a system
// decoder. In particular, never send SVG, HTML, PDF or a URL to one.
export function inspectImage(b) {
  if (b.length > MAX_IMAGE_BYTES || b.length < 14) throw new Error('image size');
  if (b.subarray(0, 8).equals(PNG) && b.toString('ascii', 12, 16) === 'IHDR') {
    return dimensions('png', b.readUInt32BE(16), b.readUInt32BE(20));
  }
  if (/^GIF8[79]a$/.test(b.toString('latin1', 0, 6))) return dimensions('gif', b.readUInt16LE(6), b.readUInt16LE(8));
  if (b[0] === 0xff && b[1] === 0xd8) {
    let pos = 2;
    while (pos < b.length && b[pos] === 0xff) {
      while (b[pos] === 0xff) pos++;
      const marker = b[pos++];
      const size = b.readUInt16BE(pos);
      if (size < 2 || pos + size > b.length || marker === 0xda) break;
      if ([0xc0, 0xc1, 0xc2].includes(marker)) return dimensions('jpeg', b.readUInt16BE(pos + 5), b.readUInt16BE(pos + 3));
      pos += size;
    }
  }
  if (b.toString('latin1', 0, 4) === 'RIFF' && b.toString('latin1', 8, 15) === 'WEBPVP8') {
    if (b[15] === 88) return dimensions('webp', b.readUIntLE(24, 3) + 1, b.readUIntLE(27, 3) + 1);
    if (b[15] === 76 && b[20] === 47) {
      const bits = b.readUInt32LE(21);
      return dimensions('webp', (bits & 16383) + 1, ((bits >>> 14) & 16383) + 1);
    }
    if (b[15] === 32) return dimensions('webp', b.readUInt16LE(26) & 16383, b.readUInt16LE(28) & 16383);
  }
  throw new Error('unsupported image');
}

function paeth(a, b, c) {
  const x = Math.abs(b - c), y = Math.abs(a - c), z = Math.abs(a + b - 2 * c);
  return x <= y && x <= z ? a : y <= z ? b : c;
}

// PNG works on a bare Plasma install too. Undo the five PNG scanline
// filters in place, then sample only the pixels the game will display.
export async function decodePNG(bytes) {
  const { format, width, height } = inspectImage(bytes);
  const type = bytes[25];
  const channels = { 0: 1, 2: 3, 3: 1, 4: 2, 6: 4 }[type];
  const depth = bytes[24];
  if (format !== 'png' || !channels || ![1, 2, 4, 8, 16].includes(depth) || (depth < 8 && channels !== 1)
    || (type === 3 && depth === 16) || bytes[26] || bytes[27] || bytes[28]) throw new Error('PNG format');
  let palette, alpha;
  const chunks = [];
  for (let i = 8; i + 12 <= bytes.length;) {
    const end = i + 8 + bytes.readUInt32BE(i);
    if (end + 4 > bytes.length || checksum(bytes.subarray(i + 4, end)) !== bytes.readUInt32BE(end)) throw new Error('PNG chunk');
    const name = bytes.toString('latin1', i + 4, i + 8);
    const data = bytes.subarray(i + 8, end);
    if (name === 'IDAT') chunks.push(data);
    if (name === 'PLTE') palette = data;
    if (name === 'tRNS') alpha = data;
    if (name === 'IEND') break;
    i = end + 4;
  }
  const step = Math.ceil(channels * depth / 8);
  const stride = 1 + Math.ceil(width * channels * depth / 8);
  const length = stride * height;
  if (length > 96 * 1024 * 1024) throw new Error('PNG size');
  const rows = await decompress(Buffer.concat(chunks), { maxOutputLength: length });
  if (rows.length !== length) throw new Error('short PNG');
  const scale = Math.min(1, EDGE / Math.max(width, height));
  const w = Math.max(1, Math.round(width * scale)), h = Math.max(1, Math.round(height * scale));
  const data = Buffer.alloc(w * h * 4);
  let dy = 0;
  for (let y = 0; y < height; y++) {
    const start = y * stride + 1;
    const filter = rows[start - 1];
    if (filter > 4) throw new Error('PNG filter');
    for (let i = start; filter && i < start + stride - 1; i++) {
      const a = i >= start + step ? rows[i - step] : 0;
      const b = y ? rows[i - stride] : 0;
      const c = y && i >= start + step ? rows[i - stride - step] : 0;
      rows[i] += filter === 1 ? a : filter === 2 ? b : filter === 3 ? (a + b) >>> 1 : paeth(a, b, c);
    }
    if (y !== Math.floor((dy + 0.5) * height / h)) continue;
    for (let dx = 0; dx < w; dx++) {
      const x = Math.floor((dx + 0.5) * width / w);
      const at = start + Math.floor(x * channels * depth / 8);
      const pixel = (dy * w + dx) * 4;
      const n = depth === 16 ? 2 : 1;
      const value = depth >= 8 ? rows[at] : (rows[at] >> (8 - depth - x * depth % 8)) & ((1 << depth) - 1);
      if (type === 3) {
        if (!palette || value * 3 + 2 >= palette.length) throw new Error('PNG palette');
        data[pixel] = palette[value * 3 + 2];
        data[pixel + 1] = palette[value * 3 + 1];
        data[pixel + 2] = palette[value * 3];
        data[pixel + 3] = alpha?.[value] ?? 255;
      } else {
        const gray = type === 0 || type === 4;
        const red = depth < 8 ? Math.round(value * 255 / ((1 << depth) - 1)) : value;
        data[pixel] = gray ? red : rows[at + 2 * n];
        data[pixel + 1] = gray ? red : rows[at + n];
        data[pixel + 2] = red;
        data[pixel + 3] = type === 6 || type === 4 ? rows[at + (channels - 1) * n] : 255;
        if (alpha && (type === 0 || type === 2)) {
          const sample = (k) => depth === 16 ? rows.readUInt16BE(at + k * 2) : k ? rows[at + k] : value;
          if (sample(0) === alpha.readUInt16BE(0) && (gray || (sample(1) === alpha.readUInt16BE(2) && sample(2) === alpha.readUInt16BE(4)))) data[pixel + 3] = 0;
        }
      }
    }
    dy++;
  }
  return { width: w, height: h, data };
}

// Arch-based desktops ship djpeg with libjpeg-turbo, even when neither
// ImageMagick nor the GTK thumbnailer is installed. Ask it to downsample
// during decoding, then fit the result to the texture.
async function jpegPixels(file, longest, opts) {
  const numerator = Math.max(1, Math.min(8, Math.ceil(EDGE * 8 / longest)));
  const { stdout } = await run('djpeg', ['-rgb', '-scale', numerator + '/8', file], {
    ...opts, encoding: 'buffer', maxBuffer: 16 * 1024 * 1024,
  });
  const { data: rgb, width, height } = parsePPM(stdout);
  if (rgb.length !== width * height * 3) throw new Error('short JPEG');
  const scale = Math.min(1, EDGE / Math.max(width, height));
  const w = Math.max(1, Math.round(width * scale)), h = Math.max(1, Math.round(height * scale));
  const data = Buffer.alloc(w * h * 4, 255);
  for (let y = 0; y < h; y++) {
    const row = Math.floor((y + 0.5) * height / h) * width;
    for (let x = 0; x < w; x++) {
      const i = (row + Math.floor((x + 0.5) * width / w)) * 3, j = (y * w + x) * 4;
      data[j] = rgb[i + 2];
      data[j + 1] = rgb[i + 1];
      data[j + 2] = rgb[i];
    }
  }
  return { width: w, height: h, data };
}

async function pixels(bytes) {
  const { format, width, height } = inspectImage(bytes);
  const longest = Math.max(width, height);
  if (process.platform === 'linux' && format === 'png' && bytes[28] === 0) return decodePNG(bytes);
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), 't3wow-image-'));
  const file = path.join(dir, 'image.' + format), out = path.join(dir, 'small.png');
  const opts = { timeout: 6000, maxBuffer: 65536, windowsHide: true };
  try {
    await fs.writeFile(file, bytes, { mode: 0o600 });
    if (process.platform === 'win32') return await desktop.preview(file, EDGE);
    if (process.platform === 'darwin') {
      const resize = longest > EDGE ? ['-Z', String(EDGE)] : [];
      await run('/usr/bin/sips', ['-s', 'format', 'png', ...resize, file, '--out', out], opts);
    } else {
      // Use an installed raster decoder when available, as for screenshots.
      // Specify the input coder and frame explicitly, never a path from chat.
      const args = [format + ':' + file + '[0]', '-auto-orient', '-thumbnail', EDGE + 'x' + EDGE + '>', '-interlace', 'none', 'png32:' + out];
      const decoders = [['magick', args], ['convert', args]];
      if (format === 'webp') {
        const resize = longest > EDGE ? ['-resize', width >= height ? String(EDGE) : '0', width >= height ? '0' : String(EDGE)] : [];
        decoders.push(['dwebp', [file, ...resize, '-o', out]]);
      }
      decoders.push(['gdk-pixbuf-thumbnailer', ['-s', String(Math.min(EDGE, longest)), file, out]]);
      for (const [cmd, argv] of decoders) {
        try {
          await run(cmd, argv, opts);
          return await decodePNG(await fs.readFile(out));
        } catch (err) {
          if (err.code !== 'ENOENT') throw err;
        }
      }
      if (format === 'jpeg') return await jpegPixels(file, longest, opts);
      throw new Error('no decoder');
    }
    return await decodePNG(await fs.readFile(out));
  } finally {
    await fs.rm(dir, { recursive: true, force: true });
  }
}

// Same top-left origin and eight alpha bits as the addon's own .tga icons.
// Pad instead of stretching. The window crops the transparent margin using
// the original dimensions, so even a very wide screenshot keeps its shape.
export function texture({ width, height, data }) {
  if (!(width > 0 && height > 0 && width <= EDGE && height <= EDGE) || data.length !== width * height * 4) throw new Error('invalid bitmap');
  const tw = Math.max(8, 2 ** Math.ceil(Math.log2(width)));
  const th = Math.max(8, 2 ** Math.ceil(Math.log2(height)));
  const tga = Buffer.alloc(18 + tw * th * 4);
  tga[2] = 2;
  tga.writeUInt16LE(tw, 12);
  tga.writeUInt16LE(th, 14);
  tga[16] = 32;
  tga[17] = 40;
  for (let y = 0; y < height; y++) data.copy(tga, 18 + y * tw * 4, y * width * 4, (y + 1) * width * 4);
  return { tga, w: width, h: height, tw, th };
}

export async function imageTexture(bytes, rendered = false) {
  // The browser always returns a small non-interlaced PNG. Keep those
  // frames in memory and leave the native helper free to read the strip.
  if (rendered) return texture(await decodePNG(bytes));
  return texture(await pixels(bytes));
}
