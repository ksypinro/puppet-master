// Site limit for a Chrome that the driver starts. Chrome is given this proxy as its only
// route to the network, so redirects, popups, frames, workers and WebSockets all pass here.
import dns from 'node:dns/promises';
import http from 'node:http';
import net from 'node:net';

const PRIVATE = new net.BlockList();
for (const [address, bits] of [['0.0.0.0', 8], ['10.0.0.0', 8], ['100.64.0.0', 10], ['127.0.0.0', 8], ['169.254.0.0', 16],
  ['172.16.0.0', 12], ['192.0.0.0', 24], ['192.168.0.0', 16], ['198.18.0.0', 15], ['224.0.0.0', 4], ['240.0.0.0', 4]]) PRIVATE.addSubnet(address, bits, 'ipv4');
for (const [address, bits] of [['::', 128], ['::1', 128], ['64:ff9b::', 96], ['fc00::', 7], ['fe80::', 10], ['ff00::', 8]]) PRIVATE.addSubnet(address, bits, 'ipv6');

export function isPrivateAddress(address) {
  const mapped = /^::ffff:(\d+\.\d+\.\d+\.\d+)$/i.exec(address);
  const value = mapped ? mapped[1] : address;
  const family = net.isIP(value);
  // An IPv4-mapped address in hexadecimal form is not one a public site needs.
  if (family === 6 && /^::ffff:/i.test(value)) return true;
  return family === 0 || PRIVATE.check(value, family === 6 ? 'ipv6' : 'ipv4');
}

const bare = host => host.toLowerCase().replace(/^\[|\]$/g, '').replace(/\.$/, '');
const isLocalName = host => host === 'localhost' || /\.(localhost|local|test|internal)$/.test(host);

/** Parse one entry such as "example.com", "localhost:3000", "192.168.1.4" or "*". Returns null when unusable. */
export function parseSite(entry) {
  if (typeof entry !== 'string' || entry.length > 300) return null;
  const text = entry.trim().toLowerCase();
  if (text === '*') return { any: true, label: 'any public website' };
  let url;
  try { url = new URL(/^https?:\/\//.test(text) ? text : `http://${text.replace(/^\*\./, '')}`); } catch { return null; }
  if (url.username || url.password || url.search || url.hash || (url.pathname !== '/' && !/^https?:/.test(text))) return null;
  const host = bare(url.hostname);
  const literal = net.isIP(host) !== 0;
  const local = literal ? isPrivateAddress(host) : isLocalName(host);
  // "com" alone would allow every .com site.
  if (!literal && !local && !/^[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(host)) return null;
  // The URL parser drops a default port, so look at the text to see whether one was given.
  const given = /:(\d+)(?:\/|$)/.exec(text.replace(/^https?:\/\//, '').replace(/^\[[^\]]*\]/, ''));
  const port = given ? Number(given[1]) : /^https?:\/\//.test(text) && local ? Number(url.port || (url.protocol === 'https:' ? 443 : 80)) : null;
  return { host, port, literal, local, label: `${literal && host.includes(':') ? `[${host}]` : host}${port ? `:${port}` : ''}` };
}

export function createSites({ denied = () => false } = {}) {
  const rules = [];
  const match = (hostname, port) => {
    const host = bare(hostname);
    if (denied(host)) return null;
    return rules.find(rule => {
      if (rule.any) return [80, 443].includes(port) && !isLocalName(host) && !(net.isIP(host) && isPrivateAddress(host));
      const sameHost = host === rule.host || (!rule.literal && !rule.local && host.endsWith(`.${rule.host}`));
      return sameHost && (rule.port ? port === rule.port : rule.local || [80, 443].includes(port));
    }) || null;
  };
  const allowsURL = value => {
    try {
      const url = new URL(value);
      const secure = ['https:', 'wss:'].includes(url.protocol);
      if (!secure && !['http:', 'ws:'].includes(url.protocol)) return false;
      return match(url.hostname, Number(url.port || (secure ? 443 : 80))) !== null;
    } catch { return false; }
  };
  /** Look a name up once and connect only to those addresses, so it cannot switch to a private one afterwards. */
  async function resolve(hostname, port) {
    const host = bare(hostname), rule = match(host, port);
    if (!rule) return null;
    const addresses = net.isIP(host) ? [{ address: host, family: net.isIP(host) }] : await dns.lookup(host, { all: true });
    if (!addresses.length || (!rule.local && addresses.some(item => isPrivateAddress(item.address)))) return null;
    return { host, port, lookup: (_name, options, done) => options.all ? done(null, addresses) : done(null, addresses[0].address, addresses[0].family) };
  }
  return {
    add(entries) { for (const rule of entries) if (!rules.some(item => item.label === rule.label)) rules.push(rule); },
    labels: () => rules.map(rule => rule.label),
    allowsURL, match, resolve,
  };
}

export async function startProxy(sites) {
  const open = new Set();
  const track = socket => { open.add(socket); socket.on('close', () => open.delete(socket)); socket.on('error', () => socket.destroy()); };
  const server = http.createServer(async (request, response) => {
    const refuse = (status, text) => { response.writeHead(status, { 'content-type': 'text/plain', 'cache-control': 'no-store' }); response.end(text); };
    let url;
    try { url = new URL(request.url); } catch { return refuse(400, 'A proxied address is required.'); }
    if (url.protocol !== 'http:') return refuse(400, 'Unsupported address.');
    const route = await sites.resolve(url.hostname, Number(url.port || 80)).catch(() => null);
    if (!route) return refuse(403, `Blocked by the macos-driver site limit: ${url.host}`);
    const headers = { ...request.headers }; delete headers['proxy-connection']; delete headers['proxy-authorization'];
    const upstream = http.request({ ...route, method: request.method, path: url.pathname + url.search, headers }, reply => {
      response.writeHead(reply.statusCode, reply.headers); reply.pipe(response);
    });
    upstream.on('error', () => { if (response.headersSent) response.destroy(); else refuse(502, 'The site did not answer.'); });
    response.on('close', () => upstream.destroy());
    request.pipe(upstream);
  });
  server.on('connection', track);
  server.on('connect', async (request, client, head) => {
    let host, port;
    try { const url = new URL(`http://${request.url}`); host = url.hostname; port = Number(url.port || 80); } catch { return client.end('HTTP/1.1 400 Bad Request\r\n\r\n'); }
    const route = await sites.resolve(host, port).catch(() => null);
    if (!route) return client.end('HTTP/1.1 403 Forbidden\r\n\r\n');
    const upstream = net.connect(route, () => { client.write('HTTP/1.1 200 Connection Established\r\n\r\n'); if (head.length) upstream.write(head); upstream.pipe(client); client.pipe(upstream); });
    track(upstream);
    upstream.on('close', () => client.destroy()); client.on('close', () => upstream.destroy());
  });
  await new Promise((done, fail) => { server.once('error', fail); server.listen(0, '127.0.0.1', done); });
  return { port: server.address().port, close() { for (const socket of open) socket.destroy(); server.close(); } };
}
