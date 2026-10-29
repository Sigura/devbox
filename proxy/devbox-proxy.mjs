// devbox egress proxy (FIREWALL=proxy): one per machine, in the devbox-proxy container on the
// devbox-net network. Containers reach the internet only through it (firewall.sh), with
// HTTPS_PROXY=http://<container>:<token>@devbox-proxy:3128. For each request it checks the
// container's token and the hostname against that container's allowlist, then tunnels (CONNECT,
// for HTTPS, nothing decrypted) or forwards (plain HTTP), and logs one line.
//
// $DEVBOX_PROXY_DIR/clients/<container>: first line the token, then the extra domains (written by
// devbox at container start, re-read on every request so `devbox net allow` applies at once).
// Defaults: $DEVBOX_ALLOWLIST (/etc/devbox/allowlist.txt). A leading dot allows subdomains.
import net from 'node:net';
import fs from 'node:fs';
import dns from 'node:dns/promises';
import path from 'node:path';

const DIR = process.env.DEVBOX_PROXY_DIR;
const PORT = Number(process.env.DEVBOX_PROXY_PORT || 3128);
const PORTS = new Set((process.env.DEVBOX_PROXY_PORTS || '443 80').split(/\s+/).filter(Boolean).map(Number));
const ALLOW_LOOPBACK = process.env.DEVBOX_PROXY_ALLOW_LOOPBACK === '1';   // tests only
const LOG = path.join(DIR, 'proxy.log');
const LOG_MAX = 10 * 1024 * 1024;

const words = (text) => text.replace(/#.*/g, '').split(/\s+/).filter(Boolean).map((w) => w.toLowerCase());
const defaults = words(fs.readFileSync(process.env.DEVBOX_ALLOWLIST || '/etc/devbox/allowlist.txt', 'utf8'));

function log(verdict, who, what) {
  const line = `${new Date().toISOString()} ${verdict} ${who} ${what}\n`;
  process.stdout.write(line);
  try {
    if (fs.statSync(LOG, { throwIfNoEntry: false })?.size > LOG_MAX) fs.renameSync(LOG, LOG + '.1');
    fs.appendFileSync(LOG, line);
  } catch { /* logging never breaks a request */ }
}

// Proxy-Authorization: Basic base64(container:token) → the container's allowlist, or null.
function client(headers) {
  const m = /^basic\s+(\S+)/i.exec(headers['proxy-authorization'] || '');
  if (!m) return null;
  const [name, token] = Buffer.from(m[1], 'base64').toString().split(':');
  if (!/^[A-Za-z0-9][A-Za-z0-9_.-]*$/.test(name || '')) return null;
  let text;
  try { text = fs.readFileSync(path.join(DIR, 'clients', name), 'utf8'); } catch { return null; }
  const [first, ...rest] = text.split('\n');
  if (!token || first.trim() !== token) return null;
  return { name, allow: defaults.concat(words(rest.join('\n'))) };
}

const allowed = (host, list) => list.some((d) => (d.startsWith('.') ? host === d.slice(1) || host.endsWith(d) : host === d));

// Loopback, link-local (cloud metadata) and unspecified targets are refused even if a name maps there.
function internal(ip) {
  return !ALLOW_LOOPBACK && (/^(127\.|169\.254\.|0\.)/.test(ip) || ip === '::1' || /^fe80:/i.test(ip) || ip === '::');
}

function reply(sock, status, text, extra = '') {
  sock.end(`HTTP/1.1 ${status}\r\nContent-Type: text/plain\r\nConnection: close\r\n${extra}\r\n${text}\n`);
}

async function handle(sock, head, rest) {
  const [requestLine, ...lines] = head.split('\r\n');
  const [method, target] = requestLine.split(' ');
  const headers = {};
  for (const l of lines) { const i = l.indexOf(':'); if (i > 0) headers[l.slice(0, i).trim().toLowerCase()] = l.slice(i + 1).trim(); }

  let host, port;
  if (method === 'CONNECT') {
    const m = /^\[?([^\]]+?)\]?:(\d+)$/.exec(target || '');
    if (!m) return reply(sock, '400 Bad Request', 'devbox proxy: bad CONNECT target');
    host = m[1]; port = Number(m[2]);
  } else {
    let u;
    try { u = new URL(target); } catch { return reply(sock, '400 Bad Request', 'devbox proxy: only proxy requests'); }
    if (u.protocol !== 'http:') return reply(sock, '400 Bad Request', 'devbox proxy: use CONNECT for ' + u.protocol);
    host = u.hostname; port = Number(u.port || 80);
  }
  host = host.toLowerCase().replace(/\.$/, '');
  const what = `${method} ${host}:${port}`;

  const c = client(headers);
  if (!c) {
    log('AUTH', '-', what);
    return reply(sock, '407 Proxy Authentication Required', 'devbox proxy: unknown container or token',
      'Proxy-Authenticate: Basic realm="devbox"\r\n');
  }
  if (!PORTS.has(port) || !allowed(host, c.allow)) {
    log('DENY', c.name, what);
    return reply(sock, '403 Forbidden',
      `devbox: ${host}:${port} is not on the allowlist of ${c.name}. To allow it: devbox net allow ${host}`);
  }
  // Every address, IPv4 first: Docker networks usually have no IPv6, and dual-stack names often list it first.
  let ips;
  try { ips = (await dns.lookup(host, { all: true })).sort((x, y) => x.family - y.family).map((x) => x.address); }
  catch { log('FAIL', c.name, what + ' (dns)'); return reply(sock, '502 Bad Gateway', `devbox proxy: can't resolve ${host}`); }
  const bad = ips.find(internal);
  if (bad) { log('DENY', c.name, `${what} (${bad})`); return reply(sock, '403 Forbidden', `devbox proxy: ${host} resolves to ${bad}`); }

  let up;
  try { up = await connectAny(ips, port); }
  catch (e) { log('FAIL', c.name, `${what} (${e.code})`); return reply(sock, '502 Bad Gateway', `devbox proxy: ${e.code}`); }
  log('ALLOW', c.name, what);
  if (method === 'CONNECT') {
    sock.write('HTTP/1.1 200 Connection Established\r\n\r\n');
  } else {
    // origin-form request line; proxy headers stay here; one request per connection
    const u = new URL(target);
    const keep = lines.filter((l) => l && !/^(proxy-authorization|proxy-connection|connection|keep-alive):/i.test(l));
    up.write([`${method} ${u.pathname}${u.search} ${requestLine.split(' ')[2] || 'HTTP/1.1'}`, ...keep, 'Connection: close', '', ''].join('\r\n'));
  }
  if (rest.length) up.write(rest);
  sock.pipe(up).pipe(sock);
  up.on('error', () => sock.destroy());
  sock.on('error', () => up.destroy());
  up.on('close', () => sock.destroy());
}

// Connects to the first address that answers; rejects with the last error.
function connectAny(ips, port) {
  return new Promise((resolve, reject) => {
    const next = (i, err) => {
      if (i >= ips.length) return reject(err);
      const up = net.connect(port, ips[i]);
      up.once('connect', () => { up.removeAllListeners('error'); resolve(up); });
      up.once('error', (e) => next(i + 1, e));
    };
    next(0, Object.assign(new Error('no address'), { code: 'ENOADDR' }));
  });
}

const server = net.createServer((sock) => {
  let buf = Buffer.alloc(0);
  const onData = (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    const end = buf.indexOf('\r\n\r\n');
    if (end < 0) { if (buf.length > 65536) sock.destroy(); return; }
    sock.off('data', onData); sock.pause();
    handle(sock, buf.subarray(0, end).toString('latin1'), buf.subarray(end + 4))
      .catch((e) => { log('FAIL', '-', String(e)); sock.destroy(); })
      .finally(() => sock.resume());
  };
  sock.on('data', onData);
  sock.on('error', () => {});
});
server.listen(PORT, () => process.stdout.write(`devbox proxy on :${PORT}, ${defaults.length} default hosts\n`));
