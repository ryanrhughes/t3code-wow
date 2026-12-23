// Only the bridge sees image locations. T3 attachments travel through the
// owning connection. Workspace files stay under that thread's own root.
// A website is contacted only for an explicit, authenticated player click.
import dns from 'node:dns';
import fs from 'node:fs/promises';
import https from 'node:https';
import net from 'node:net';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { mediaKind } from './document.js';
import { MAX_IMAGE_BYTES } from './image-codec.js';

const EXTENSION = /\.(?:png|jpe?g|gif|webp)$/i;

function inside(root, file) {
  const relative = path.relative(root, file);
  return relative && !path.isAbsolute(relative) && relative !== '..' && !relative.startsWith('..' + path.sep);
}

async function localImage(root, name, media) {
  if (!root || !path.isAbsolute(root) || /^[\\/]{2}/.test(root) || path.parse(root).root === root) throw new Error('no workspace');
  const file = path.resolve(root, name);
  if (!inside(root, file)) throw new Error('outside workspace');
  const [base, real] = await Promise.all([fs.realpath(root), fs.realpath(file)]);
  if (!inside(base, real) || !(media ? mediaKind(real) === media : EXTENSION.test(real))) throw new Error('outside workspace');
  // A pipe with an image extension would block an open waiting for a writer.
  if (!(await fs.stat(real)).isFile()) throw new Error('not a regular file');
  const input = await fs.open(real, 'r');
  try {
    const stat = await input.stat();
    if (!stat.isFile() || !stat.size || stat.size > MAX_IMAGE_BYTES) throw new Error('image size');
    const bytes = Buffer.alloc(stat.size);
    const { bytesRead } = await input.read(bytes);
    if (bytesRead !== bytes.length) throw new Error('incomplete image');
    return bytes;
  } finally {
    await input.close();
  }
}

async function readBody(stream, length) {
  const chunks = [];
  let total = 0;
  if (Number(length) > MAX_IMAGE_BYTES) {
    stream.destroy?.();
    await stream.cancel?.();
    throw new Error('image size');
  }
  for await (const chunk of stream) {
    total += chunk.length;
    if (total > MAX_IMAGE_BYTES) throw new Error('image size');
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

export function website(src) {
  if (!src || src.length > 4096 || !/^https:\/\//i.test(src)) return;
  let url;
  try { url = new URL(src); } catch { return; }
  if (url.port || url.username || url.password || !/^[a-z0-9.-]+\.[a-z]{2,}$/i.test(url.hostname)) return;
  if (/(^|\.)(localhost|local|internal|home|lan|onion|invalid|test)$/i.test(url.hostname)) return;
  return url;
}

// Resolve once and pin the public address for the socket. No HTTP downgrade,
// redirects, connection reuse, cookies or authorization headers.
const blocked = new net.BlockList();
for (const [base, prefix] of [
  ['0.0.0.0', 8], ['10.0.0.0', 8], ['100.64.0.0', 10], ['127.0.0.0', 8], ['169.254.0.0', 16],
  ['172.16.0.0', 12], ['192.0.0.0', 24], ['192.0.2.0', 24], ['192.88.99.0', 24], ['192.168.0.0', 16],
  ['198.18.0.0', 15], ['198.51.100.0', 24], ['203.0.113.0', 24], ['224.0.0.0', 3],
]) blocked.addSubnet(base, prefix);

export function publicAddress(address) {
  return net.isIPv4(address) && !blocked.check(address);
}

function download(url) {
  return new Promise((resolve, reject) => {
    const options = {
      agent: false, family: 4, signal: AbortSignal.timeout(8000),
      lookup(host, opts, cb) {
        dns.lookup(host, { family: 4 }, (err, address) => {
          if (err || !publicAddress(address)) return cb(new Error('not a public website'));
          cb(null, address, 4);
        });
      },
    };
    https.get(url, options, (res) => {
      if (res.statusCode !== 200) {
        res.destroy();
        reject(new Error('image unavailable'));
      } else resolve(readBody(res, res.headers['content-length']));
    }).on('error', reject);
  });
}

export async function readImage(fleet, threadId, { attachmentId, src, itemId, index, html, media }, allowWeb = false) {
  if (html && (!attachmentId || src || itemId)) throw new Error('expected a published attachment');
  let file;
  if (!attachmentId && !itemId) {
    const websiteUrl = website(src);
    if (allowWeb && websiteUrl) return download(websiteUrl);
    if (/^data:image\/(?:png|jpe?g|gif|webp);base64,/i.test(src)) {
      if (src.length > MAX_IMAGE_BYTES * 4 / 3 + 64) throw new Error('image size');
      return Buffer.from(src.slice(src.indexOf(',') + 1), 'base64');
    }
    if (!src || src.length > 4096) throw new Error('invalid location');
    if (/^file:/i.test(src)) {
      const url = new URL(src);
      if (url.hostname) throw new Error('non-local file');
      file = fileURLToPath(url);
    } else file = decodeURIComponent(src.split(/[?#]/, 1)[0]);
    // T3 file links on Windows can be written as /C:/path/to/image.png.
    file = file.replace(/^\/(?=[a-z]:[\\/])/i, '');
    if (!(media ? mediaKind(file) === media : EXTENSION.test(file)) || /^[\\/]{2}|[\x00-\x1f]|:/.test(file.replace(/^[a-z]:[\\/]/i, ''))) throw new Error('invalid location');
    if (fleet.split(threadId).env.local) {
      const thread = fleet.threads.get(threadId);
      const root = thread?.worktreePath || fleet.projects.get(thread?.projectId)?.workspaceRoot;
      return localImage(root, file, media);
    }
  }
  const res = await fleet.imageAsset(threadId, { attachmentId, file, itemId, index, html });
  if (!res.ok || !res.body || (html && !/^text\/html(?:;|$)/i.test(res.headers.get('content-type')))) {
    await res.body?.cancel();
    throw new Error('image unavailable');
  }
  return readBody(res.body, res.headers.get('content-length'));
}
