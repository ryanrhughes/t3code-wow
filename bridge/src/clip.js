// A preview is a handful of texture sheets, not a stream of live slots.
// At most 48 frames at eight per second. Keep each texture <= 1024 square.
import { decodePNG, texture } from './image-codec.js';

export function wav(pcm) {
  if (!pcm.length || pcm.length > 30 * 24000 * 2 || pcm.length % 2) throw new Error('invalid preview audio');
  const header = Buffer.alloc(44);
  header.write('RIFF');
  header.writeUInt32LE(36 + pcm.length, 4);
  header.write('WAVEfmt ', 8);
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(1, 22);
  header.writeUInt32LE(24000, 24);
  header.writeUInt32LE(48000, 28);
  header.writeUInt16LE(2, 32);
  header.writeUInt16LE(16, 34);
  header.write('data', 36);
  header.writeUInt32LE(pcm.length, 40);
  return Buffer.concat([header, pcm]);
}

export async function sheets(frames, seconds, store) {
  if (!frames?.length || frames.length > 48 || !(seconds > 0 && seconds <= 30)) throw new Error('invalid clip');
  const clip = { count: frames.length, seconds, sheets: [] };
  for (let i = 0; i < frames.length; i += 16) {
    let bitmap;
    for (let j = 0; j < 16 && i + j < frames.length; j++) {
      const { width, height, data } = await decodePNG(frames[i + j]);
      if (!clip.w) { clip.w = width; clip.h = height; }
      if (width !== clip.w || height !== clip.h || width > 256 || height > 256) throw new Error('invalid frame size');
      bitmap ??= { width: width * 4, height: height * 4, data: Buffer.alloc(width * height * 64) };
      const x = (j % 4) * width, y = Math.floor(j / 4) * height;
      for (let line = 0; line < height; line++) {
        data.copy(bitmap.data, ((y + line) * bitmap.width + x) * 4, line * width * 4, (line + 1) * width * 4);
      }
    }
    const sheet = await store(texture(bitmap));
    if (!sheet?.n) return;
    clip.tw = sheet.tw;
    clip.th = sheet.th;
    clip.sheets.push(sheet.n);
  }
  return clip;
}

// Runs in the generated offline media viewer only. No autoplay and no
// speakers on the desktop. Extract audio for WoW with an offline audio graph.
export async function loadClip(kind, bytes) {
  const main = document.querySelector('main');
  const video = kind === 'video';
  const player = document.createElement(kind);
  player.preload = 'auto';
  player.muted = true;
  player.style.cssText = 'display:block;max-width:728px;max-height:740px;margin:auto';
  main.style.padding = '0';
  main.append(player);
  await new Promise((resolve, reject) => {
    player.onloadeddata = resolve;
    player.onerror = reject;
    player.src = URL.createObjectURL(new Blob([bytes]));
  });
  if (!Number.isFinite(player.duration) || player.duration <= 0) throw Error('invalid clip');
  const seconds = Math.min(player.duration, video ? 6 : 30);
  const state = document.documentElement.dataset;
  state.seconds = seconds;
  const n = Math.max(1, Math.floor(seconds * 24000));
  try {
    if (player.duration > 180) throw Error('audio too long');
    const audio = new OfflineAudioContext(1, n, 24000);
    const track = audio.createBufferSource();
    track.buffer = await audio.decodeAudioData(bytes.slice().buffer);
    track.connect(audio.destination);
    track.start();
    const samples = (await audio.startRendering()).getChannelData(0);
    const data = new DataView(new ArrayBuffer(n * 2));
    for (let i = 0; i < n; i++) data.setInt16(2 * i, Math.max(-32767, Math.min(32767, samples[i] * 32767)), true);
    let chars = '';
    const u8 = new Uint8Array(data.buffer);
    for (let i = 0; i < u8.length; i += 8192) chars += String.fromCharCode(...u8.subarray(i, i + 8192));
    state.pcm = btoa(chars);
    if (!video) {
      const canvas = document.createElement('canvas');
      canvas.width = 728; canvas.height = 114;
      main.append(canvas);
      const ctx = canvas.getContext('2d');
      ctx.fillStyle = '#131c2a';
      ctx.fillRect(0, 0, 728, 114);
      ctx.fillStyle = '#7bd6db';
      for (let x = 0; x < 170; x++) {
        let peak = 0;
        for (let at = Math.floor(n * x / 170); at < n * (x + 1) / 170; at++) peak = Math.max(peak, Math.abs(samples[at]));
        const h = Math.max(2, 76 * Math.sqrt(peak));
        ctx.fillRect(24 + x * 4, 50 - h / 2, 2, h);
      }
      ctx.font = '14px system-ui';
      ctx.fillText(seconds.toFixed(1) + ' s preview', 24, 104);
    }
  } catch (err) {
    if (!video) throw err;
  }
  state.ready = 'yes';
}

// Decode only small video frames. Seek in the offline target and discard
// the element and its object URL when the preview job finishes.
export async function sampleVideo(start) {
  const player = document.querySelector('video');
  if (!player.videoWidth || player.videoWidth * player.videoHeight > 16000000) throw Error('invalid dimensions');
  const canvas = document.createElement('canvas');
  const scale = Math.min(1, 256 / Math.max(player.videoWidth, player.videoHeight));
  canvas.width = Math.max(1, Math.round(player.videoWidth * scale));
  canvas.height = Math.max(1, Math.round(player.videoHeight * scale));
  const ctx = canvas.getContext('2d');
  const frames = [];
  const seconds = Number(document.documentElement.dataset.seconds);
  const count = Math.ceil(seconds * 8);
  for (let i = start; i < Math.min(start + 12, count); i++) {
    if (i) await new Promise((resolve) => {
      player.onseeked = resolve;
      player.currentTime = i * seconds / count;
    });
    ctx.drawImage(player, 0, 0, canvas.width, canvas.height);
    frames.push(canvas.toDataURL('image/png').split(',')[1]);
  }
  if (start + 12 >= count) player.currentTime = 0;
  return frames;
}
