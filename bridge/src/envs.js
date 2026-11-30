// Other T3 Code machines (environments) the bridge also shows, e.g. ones you reach
// through T3 Connect or Tailscale. The local server doesn't aggregate them (the
// desktop app connects to each machine itself), so neither do we: one connection
// per machine, each with its own session token minted on that machine over SSH.

import { execFile } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { CONFIG_DIR } from './auth.js';

const ENV_DIR = path.join(CONFIG_DIR, 'envs');
const RENEW_BEFORE_MS = 7 * 24 * 3600 * 1000;
const T3_PORT = 3773;

function run(cmd, args, timeout = 60000) {
  return new Promise((resolve, reject) => {
    execFile(cmd, args, { timeout, maxBuffer: 8 * 1024 * 1024 }, (err, stdout, stderr) => {
      if (err) {
        err.message = (stderr || err.message).trim().split('\n').pop();
        reject(err);
      } else resolve(stdout);
    });
  });
}

// GET <url>/.well-known/t3/environment (no auth): who answers at this address.
export async function identify(url, timeoutMs = 6000) {
  const res = await fetch(new URL('/.well-known/t3/environment', url), { signal: AbortSignal.timeout(timeoutMs) });
  if (!res.ok) throw new Error(`${url}: HTTP ${res.status}`);
  return res.json();
}

// Find a machine's HTTPS address through Tailscale (its MagicDNS name).
export async function discoverTailscale(host) {
  let status;
  try {
    // The macOS app keeps its CLI inside the bundle unless you add it to PATH.
    const mac = '/Applications/Tailscale.app/Contents/MacOS/Tailscale';
    const cli = fs.existsSync(mac) ? mac : 'tailscale';
    status = JSON.parse(await run(cli, ['status', '--json'], 10000));
  } catch {
    return [];
  }
  const want = host.toLowerCase();
  const urls = [];
  for (const p of Object.values(status.Peer || {})) {
    const dns = String(p.DNSName || '').replace(/\.$/, '');
    if (!dns) continue;
    if (String(p.HostName || '').toLowerCase() === want || dns.toLowerCase().split('.')[0] === want) {
      // HTTPS when the machine serves T3 Code through `tailscale serve`, else T3 Code's
      // own port, which Tailscale already encrypts.
      urls.push(`https://${dns}/`, `http://${dns}:${T3_PORT}/`);
    }
  }
  return urls;
}

// An argument quoted for the remote shell, so a label or id is never read as shell text.
const shq = (s) => `'${String(s).replaceAll("'", `'\\''`)}'`;

// A shell command for the remote machine that runs its `t3` CLI with `args` (a list): the
// desktop app's, or one on PATH, or else a headless server's (`t3 serve` installed as a
// service keeps it under ~/.t3/runtime/versions/<version>/, the newest one running).
export function remoteT3(args) {
  return [
    'T3=;',
    'for t in "$HOME/.local/bin/t3" "$HOME/.t3/bin/t3" t3; do command -v "$t" >/dev/null 2>&1 && { T3=$t; break; }; done;',
    '[ -n "$T3" ] || T3=$(ls -d "$HOME"/.t3/runtime/versions/*/t3 2>/dev/null | sort -V | tail -n 1);',
    '[ -n "$T3" ] || { echo "t3 not found on this machine" >&2; exit 127; };',
    `exec "$T3" ${args.map(shq).join(' ')}`,
  ].join(' ');
}

// Mint a session token on the remote machine with its own `t3` CLI.
export async function mintRemote(sshHost, label = 'WoW bridge') {
  const remote = remoteT3(['auth', 'session', 'issue', '--scope', 'orchestration:read', '--scope', 'orchestration:operate', '--ttl', '30d', '--label', label, '--json']);
  const out = await run('ssh', ['-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', '--', sshHost, remote], 120000);
  const start = out.indexOf('{');
  const json = JSON.parse(out.slice(start));
  if (!json.token) throw new Error(`no token in reply from ${sshHost}`);
  return json; // { sessionId, token, scopes, expiresAt }
}

export async function revokeRemote(sshHost, sessionId) {
  if (!sessionId) return;
  const remote = remoteT3(['auth', 'session', 'revoke', sessionId]);
  await run('ssh', ['-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', '--', sshHost, remote], 60000);
}

export function tokenFile(envId) {
  return path.join(ENV_DIR, `${envId}.json`);
}

export function saveToken(envId, data) {
  fs.mkdirSync(ENV_DIR, { recursive: true, mode: 0o700 });
  fs.writeFileSync(tokenFile(envId), JSON.stringify(data), { mode: 0o600 });
}

export function readTokenData(envId) {
  try {
    return JSON.parse(fs.readFileSync(tokenFile(envId), 'utf8'));
  } catch {
    return null;
  }
}

// Token provider for a remote machine: renews over SSH a week before expiry.
export function remoteTokenProvider(env, { log = () => {}, label } = {}) {
  let minting = null;
  let force = false;
  const provider = async () => {
    let data = readTokenData(env.id);
    const expires = data?.expiresAt ? Date.parse(data.expiresAt) : 0;
    if (!data?.token || force || (expires && expires - Date.now() < RENEW_BEFORE_MS)) {
      if (!env.ssh) {
        if (data?.token) return data.token;
        throw new Error(`${env.label}: no token; run t3code-wow env add ${env.label}`);
      }
      if (!minting) {
        log(`${env.label}: ${data?.token ? 'renewing' : 'minting'} its T3 session token over SSH`);
        minting = mintRemote(env.ssh, label)
          .then((fresh) => {
            saveToken(env.id, fresh);
            return fresh;
          })
          .finally(() => {
            minting = null;
            force = false;
          });
      }
      try {
        data = await minting;
      } catch (err) {
        if (!data?.token) throw err;
        log(`${env.label}: token renewal failed, using the old one: ${err.message}`);
      }
    }
    return data.token;
  };
  provider.invalidate = () => {
    force = true;
  };
  return provider;
}

// Origin provider: the first configured address that answers as this machine.
export function remoteOriginProvider(env) {
  let last = null;
  return async () => {
    const urls = last ? [last, ...env.urls.filter((u) => u !== last)] : env.urls;
    const errors = [];
    for (const url of urls) {
      try {
        const id = await identify(url);
        if (id.environmentId !== env.id) {
          errors.push(`${url} is ${id.label || id.environmentId}, not ${env.label}`);
          continue;
        }
        if (id.orchestrationProtocolVersion !== 2) {
          errors.push(`${url} speaks protocol ${id.orchestrationProtocolVersion}`);
          continue;
        }
        last = url;
        return new URL(url).origin;
      } catch (err) {
        errors.push(err.message);
      }
    }
    throw new Error(`${env.label} unreachable (${errors.join('; ') || 'no addresses'})`);
  };
}
