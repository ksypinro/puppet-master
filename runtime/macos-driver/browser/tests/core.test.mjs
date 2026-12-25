// Core browsing against the real worker and a separate headless Chrome, with local pages only.
// Run: node --test runtime/macos-driver/browser/tests/core.test.mjs
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdir, mkdtemp, readFile, rm, stat } from 'node:fs/promises';
import dgram from 'node:dgram';
import http from 'node:http';
import net from 'node:net';
import path from 'node:path';
import { after, before, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { clickReason, keyReason } from '../consent.mjs';
import { createSites, isPrivateAddress, parseSite } from '../sites.mjs';

const pages = {
  '/': `<title>Home</title><h1>Welcome</h1><p id=words>Plain words on the page.</p>
    <a href=/second>Second page</a> <a href=/second target=_blank>New tab link</a>
    <label>Name <input id=name></label> <label>Secret <input type=password value=hunter22></label>
    <label>Card <input autocomplete=cc-number value=4111></label>
    <label>Colour <select id=colour><option>Red<option>Blue</select></label>
    <button id=count onclick="this.textContent='Count '+(++window.n)">Count 0</button>
    <button id=dbl ondblclick="out.textContent='double'" oncontextmenu="out.textContent='right';return false">Mouse target</button>
    <button onmouseenter="out.textContent='hovered'">Hover target</button>
    <button onclick="out.textContent='deleted'">Delete account</button>
    <button onclick="out.textContent='asked:'+confirm('Delete everything?')">Clean</button>
    <button disabled>Off</button>
    <div onclick="out.textContent='paid'" style="position:fixed;left:600px;top:0;width:120px;height:30px">Pay now</div>
    <form method=post action=/post><label>Comment <input name=comment></label><button>Go</button></form>
    <form action=/second role=search><input name=q aria-label=Search></form>
    <label>Chat <textarea onkeydown="if(event.key=='Enter'&&!event.shiftKey){out.textContent='chat sent';event.preventDefault()}"></textarea></label>
    <div id=a draggable=true ondragstart="event.dataTransfer.setData('text','x')" role=button>Drag me</div>
    <div id=b role=button ondragover=event.preventDefault() ondrop="out.textContent='dropped';event.preventDefault()">Drop here</div>
    <iframe src=/frame width=300 height=80></iframe><output id=out>nothing</output>
    <div style=height:3000px></div><button onclick="out.textContent='far'">Far button</button>
    <script>window.n=0;const out=document.getElementById('out')</script>`,
  '/frames': `<title>Frames</title><p id=seen></p><script>let frames=0,ticks=0;const draw=()=>{frames++;requestAnimationFrame(draw)};draw();
    setInterval(()=>{ticks++;document.getElementById('seen').textContent=frames+' '+ticks},100)</script>`,
  '/second': '<title>Second</title><h1>Second heading</h1><a href=/>Home link</a>',
  '/frame': '<button onclick="this.textContent=\'Frame clicked\'">Frame button</button><p>Frame words</p>',
  '/long': `<title>Long</title><h1>Top line</h1>${'<p>Filler line</p>'.repeat(400)}<p>Bottom line</p>`,
};
const headless = !process.env.MACOS_DRIVER_HEADED;
let site, other, worker, root, home, otherHits = 0, posts = 0, serial = 0;
const listen = handler => new Promise(done => { const server = http.createServer(handler); server.listen(0, '127.0.0.1', () => done(server)); });

function send(operation, payload) {
  return new Promise((done, fail) => {
    const socket = net.connect(path.join(root, 'browser.sock')); let text = '';
    socket.on('connect', () => socket.write(`${JSON.stringify({ request_id: `t${++serial}`, operation, payload })}\n`));
    socket.on('data', chunk => { text += chunk; }); socket.on('error', fail); socket.on('end', () => done(JSON.parse(text)));
  });
}
const read = async (operation, payload = {}) => { const reply = await send(operation, payload); assert.ok(reply.ok, `${operation}: ${JSON.stringify(reply.error)}`); return reply.result; };
/** The same two steps the Swift side takes. `approve` stands for the user's answer. */
async function act(operation, payload = {}, { approve = false } = {}) {
  const prepared = await send(operation, { ...payload, _phase: 'prepare' });
  if (!prepared.ok) return { error: prepared.error, stage: 'prepare' };
  const question = prepared.result.confirmation;
  if (question && !approve) return { question: question.message };
  const reply = await send(operation, { ...payload, _phase: 'execute', _preflight_token: prepared.result.preflight_token, _journal_action_id: `a${serial}`, ...(question ? { _user_confirmed: question.id } : {}) });
  return reply.ok ? { ...reply.result, question: question?.message } : { error: reply.error, stage: 'execute' };
}
const good = async (...args) => { const result = await act(...args); assert.equal(result.error, undefined, JSON.stringify(result.error)); return result; };
async function ref(name, view = 'controls') {
  const { snapshot } = await read('browser.snapshot', { view, query: name });
  const found = new RegExp(`${name}.*?\\[ref=(\\w+)\\]`).exec(snapshot); assert.ok(found, `${name} is not in:\n${snapshot}`); return found[1];
}
const output = async () => (await read('browser.text')).text.match(/nothing|double|right|hovered|deleted|paid|chat sent|dropped|far|asked:\w+/)?.[0];
const open = pathname => good('browser.navigate', { url: home + pathname });

async function startWorker() {
  worker = spawn(process.execPath, [fileURLToPath(new URL('../worker.mjs', import.meta.url)), '--socket', path.join(root, 'browser.sock')], { stdio: ['ignore', 'ignore', 'inherit'] });
  for (let i = 0; i < 100; i++) { if (await send('browser.session.status', {}).then(() => true, () => false)) break; await new Promise(done => setTimeout(done, 50)); }
}
const chromePid = async () => Number(await readFile(path.join(root, 'browser-profiles/default/driver-chrome.pid'), 'utf8'));

before(async () => {
  site = await listen((request, reply) => {
    if (request.method === 'POST') posts++;
    if (request.url === '/leave') { reply.writeHead(302, { location: `http://127.0.0.1:${other.address().port}/` }); return reply.end(); }
    if (request.url === '/slow') return;
    if (request.url === '/file') { reply.writeHead(200, { 'content-type': 'application/octet-stream', 'content-disposition': 'attachment; filename=report.txt' }); return reply.end('file words'); }
    if (request.url === '/mixed') { reply.writeHead(200, { 'content-type': 'text/html' }); return reply.end(`<title>Mixed</title><p>Mixed words</p><img src=http://127.0.0.1:${other.address().port}/x.png>`); }
    reply.writeHead(200, { 'content-type': 'text/html' }); reply.end(`<!doctype html><meta charset=utf-8>${pages[request.url.split('?')[0]] || '<title>Posted</title>Posted'}`);
  });
  other = await listen((request, reply) => { otherHits++; reply.end('other site'); });
  home = `http://localhost:${site.address().port}`;
  root = await mkdtemp('/private/tmp/pm-core-');
  await startWorker();
  const refused = await act('browser.launch', { sites: [`localhost:${site.address().port}`], headless });
  assert.match(refused.question, /separate Chrome with: localhost:\d+/);
  const opened = await good('browser.launch', { sites: [`localhost:${site.address().port}`], headless, url: `${home}/` }, { approve: true });
  assert.equal(opened.ownership, 'owned'); assert.equal(opened.loaded, true);
});
after(async () => {
  worker?.kill('SIGTERM'); await new Promise(done => worker.exitCode === null ? worker.once('exit', done) : done());
  site?.closeAllConnections(); site?.close(); other?.close(); await rm(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
});

test('site rules', () => {
  const labels = value => parseSite(value)?.label ?? null;
  assert.equal(labels('Example.com'), 'example.com'); assert.equal(labels('*.example.com'), 'example.com');
  assert.equal(labels('localhost:3000'), 'localhost:3000'); assert.equal(labels('https://example.com/a/b'), 'example.com');
  for (const bad of ['com', '', 'file:///etc/passwd', 'user:pw@example.com', 'example.com/path', 'chrome://settings']) assert.equal(labels(bad), null, bad);
  const sites = createSites({ denied: host => host === 'denied.example.com' }); sites.add([parseSite('example.com')]);
  for (const url of ['https://example.com/', 'https://a.example.com/', 'wss://example.com/']) assert.ok(sites.allowsURL(url), url);
  for (const url of ['https://badexample.com/', 'https://example.com.evil.net/', 'https://example.com:8443/', 'https://denied.example.com/', 'file:///etc/passwd', 'chrome://version']) assert.ok(!sites.allowsURL(url), url);
  const any = createSites(); any.add([parseSite('*')]);
  assert.ok(any.allowsURL('https://anything.org/'));
  for (const url of ['http://localhost/', 'http://127.0.0.1/', 'http://192.168.1.1/', 'http://[::1]/', 'http://router.local/', 'http://2130706433/']) assert.ok(!any.allowsURL(url), url);
  for (const address of ['10.1.2.3', '169.254.169.254', '::1', 'fd00::1', '::ffff:127.0.0.1', '::ffff:7f00:1']) assert.ok(isPrivateAddress(address), address);
  assert.ok(!isPrivateAddress('93.184.216.34'));
});

test('a public name that points at a private address is refused', async () => {
  const sites = createSites(); sites.add([parseSite('*'), parseSite('localhost:80')]);
  assert.equal(await sites.resolve('127.0.0.1', 80), null); assert.ok(await sites.resolve('localhost', 80));
});

test('which clicks and keys need approval', () => {
  const button = (name, more = {}) => ({ tag: 'button', name, interactive: true, text: false, link: false, submits: false, form: null, ...more });
  for (const name of ['Pay now', 'Place order', 'Transfer funds', 'Delete account', 'Publish', 'Reply', 'Confirm', 'Sign up', 'Send', 'Submit', 'Post']) assert.ok(clickReason(button(name)), name);
  for (const name of ['Next', 'Show order history', 'Open confirm dialog', 'Search', 'Menu', 'Close', 'Play']) assert.equal(clickReason(button(name)), null, name);
  assert.ok(clickReason(button('', { submits: true, form: { method: 'post', action: true, search: false } })), 'unnamed submit button');
  assert.equal(clickReason(button('Order history', { link: true })), null); assert.ok(clickReason(button('Delete', { link: true })));
  const field = more => ({ tag: 'input', name: '', text: true, form: null, ...more });
  assert.ok(keyReason('Enter', field({ multiline: true }))); assert.equal(keyReason('Shift+Enter', field({ multiline: true })), null);
  assert.equal(keyReason('Enter', field({ search: true })), null); assert.equal(keyReason('Tab', field({})), null);
  assert.ok(keyReason('Space', button('Pay now')));
});

test('snapshot, text and screenshot', async () => {
  await open('/');
  const seen = await read('browser.snapshot');
  assert.match(seen.snapshot, /heading "Welcome"/); assert.doesNotMatch(seen.snapshot, /Far button/);
  assert.match(seen.snapshot, /Frame button/); assert.doesNotMatch(seen.snapshot, /hunter22|4111/); assert.match(seen.snapshot, /value hidden/);
  const all = await read('browser.snapshot', { view: 'page' });
  assert.match(all.snapshot, /Far button/); assert.doesNotMatch(all.snapshot, /hunter22|4111/);
  assert.match((await read('browser.snapshot', { view: 'controls' })).snapshot, /link "Second page"/);
  const text = await read('browser.text'); assert.match(text.text, /Plain words on the page/); assert.match(text.text, /Frame words/); assert.doesNotMatch(text.text, /hunter22|4111/);
  const image = await read('browser.screenshot'), bytes = await readFile(image.path);
  assert.equal(bytes.length, image.size_bytes); assert.equal(bytes[0], 0xff); assert.equal((await stat(image.path)).mode & 0o077, 0);
  await open('/long');
  const long = await read('browser.snapshot'); assert.match(long.snapshot, /Top line/); assert.doesNotMatch(long.snapshot, /Bottom line/);
  const cut = await read('browser.snapshot', { view: 'page', max_chars: 1000 }); assert.equal(cut.truncated, true); assert.ok(cut.snapshot.length <= 1000);
});

test('navigation and tabs', async () => {
  await open('/'); await open('/second');
  assert.equal((await good('browser.navigate', { go: 'back' })).title, 'Home');
  assert.equal((await good('browser.navigate', { go: 'forward' })).title, 'Second');
  assert.equal((await good('browser.navigate', { go: 'reload' })).title, 'Second');
  const first = (await read('browser.session.status')).selected_target_id;
  const made = await good('browser.tabs.create', { url: `${home}/` }); assert.notEqual(made.target_id, first);
  // The first tab is now behind the new one and must still work.
  await read('browser.tabs.select', { target_id: first });
  assert.equal((await good('browser.pointer', { kind: 'click', ref: await ref('Home link') })).url, `${home}/`);
  await good('browser.keys', { ref: await ref('Name'), text: 'typed behind' });
  await good('browser.tabs.close', { target_id: made.target_id });
  const popup = await good('browser.pointer', { kind: 'click', ref: await ref('New tab link') });
  assert.equal(popup.opened_tabs.length, 1); await good('browser.tabs.close', { target_id: popup.opened_tabs[0] });
  assert.equal((await act('browser.tabs.close', { target_id: first })).error.code, 'NOT_ACTIONABLE');
});

test('mouse', async () => {
  await open('/');
  await good('browser.pointer', { kind: 'click', ref: await ref('Count') }); assert.ok(await ref('Count 1'));
  await good('browser.pointer', { kind: 'double', ref: await ref('Mouse target') }); assert.equal(await output(), 'double');
  await good('browser.pointer', { kind: 'right', ref: await ref('Mouse target') }); assert.equal(await output(), 'right');
  await good('browser.pointer', { kind: 'hover', ref: await ref('Hover target') }); assert.equal(await output(), 'hovered');
  await good('browser.pointer', { kind: 'drag', ref: await ref('Drag me'), to_ref: await ref('Drop here') }); assert.equal(await output(), 'dropped');
  await good('browser.pointer', { kind: 'click', ref: await ref('Frame button') }); assert.ok(await ref('Frame clicked'));
  await good('browser.pointer', { kind: 'click', ref: await ref('Far button') }); assert.match((await read('browser.text')).text, /far/);
  await good('browser.pointer', { kind: 'wheel', x: 200, y: 200, dy: -9000 }); assert.equal((await read('browser.snapshot')).scroll.y, 0);
  assert.equal((await act('browser.pointer', { kind: 'click', ref: await ref('Off') })).error.code, 'NOT_ACTIONABLE');
  assert.equal((await act('browser.pointer', { kind: 'click', x: 99999, y: 1 })).error.code, 'NOT_ACTIONABLE');
  const old = await ref('Count'); await open('/');
  const stale = await act('browser.pointer', { kind: 'click', ref: old }); assert.equal(stale.error.code, 'STALE_REF'); assert.equal(stale.error.dispatch, 'not_dispatched');
});

test('keyboard and fields', async () => {
  await open('/');
  await good('browser.keys', { ref: await ref('Name'), text: 'Ana' }); assert.match((await read('browser.snapshot', { query: 'Name' })).snapshot, /: Ana/);
  await good('browser.keys', { press: 'ControlOrMeta+a' }); await good('browser.keys', { text: 'Bob' }); assert.match((await read('browser.snapshot', { query: 'Name' })).snapshot, /: Bob/);
  await good('browser.fill', { ref: await ref('Name'), value: 'Cy' }); assert.match((await read('browser.snapshot', { query: 'Name' })).snapshot, /: Cy/);
  await good('browser.fill', { ref: await ref('Colour'), value: 'Blue' }); assert.match((await read('browser.snapshot', { view: 'page', query: 'Blue' })).snapshot, /selected/);
  for (const [operation, payload] of [['browser.keys', { text: 'x' }], ['browser.fill', { value: 'x' }]]) for (const name of ['Secret', 'Card'])
    assert.equal((await act(operation, { ref: await ref(name), ...payload })).error.code, 'SECURE_FIELD', `${operation} ${name}`);
  assert.equal((await act('browser.keys', { press: 'Meta+v' })).error.code, 'POLICY_DENIED');
  const searched = await good('browser.keys', { ref: await ref('Search'), text: 'cats', press: 'Enter' }); assert.equal(searched.url, `${home}/second?q=cats`);
});

test('risky actions wait for the user', async () => {
  await open('/');
  const press = async (name, options) => act('browser.pointer', { kind: 'click', ref: await ref(name) }, options);
  assert.match((await press('Delete account')).question, /press “Delete account” on http:\/\/localhost/); assert.equal(await output(), 'nothing');
  assert.equal((await press('Delete account', { approve: true })).dispatched, true); assert.equal(await output(), 'deleted');
  await open('/');
  assert.match((await press('Go')).question, /submits a form/); assert.equal(posts, 0);
  assert.match((await act('browser.keys', { ref: await ref('Comment'), text: 'hi', press: 'Enter' })).question, /submits a form/); assert.equal(posts, 0);
  assert.match((await act('browser.keys', { ref: await ref('Chat'), text: 'hi', press: 'Enter' })).question, /may send/);
  await good('browser.keys', { ref: await ref('Chat'), text: 'one\ntwo' }); assert.equal(await output(), 'nothing');
  // By position, on an element with no button role.
  assert.match((await act('browser.pointer', { kind: 'click', x: 640, y: 12 })).question, /Pay now/); assert.notEqual(await output(), 'paid');
  // A model cannot approve for the user.
  const prepared = await send('browser.pointer', { kind: 'click', ref: await ref('Delete account'), _phase: 'prepare' });
  const forged = await send('browser.pointer', { kind: 'click', ref: await ref('Delete account'), _phase: 'execute', _preflight_token: prepared.result.preflight_token, _user_confirmed: true });
  assert.equal(forged.error.code, 'CONFIRMATION_REQUIRED'); assert.notEqual(await output(), 'deleted');
});

test('page dialogs', async () => {
  await open('/');
  const clicked = await good('browser.pointer', { kind: 'click', ref: await ref('Clean') }); assert.ok(clicked.pending_dialog);
  assert.equal((await send('browser.snapshot', {})).error.code, 'DIALOG_PENDING');
  assert.match((await act('browser.dialog.handle', { dialog_id: clicked.pending_dialog, decision: 'accept' })).question, /Delete everything/);
  await good('browser.dialog.handle', { dialog_id: clicked.pending_dialog, decision: 'dismiss' }); assert.equal(await output(), 'asked:false');
});

test('site limit', async () => {
  await open('/'); otherHits = 0;
  const elsewhere = `http://127.0.0.1:${other.address().port}`;
  const refused = await act('browser.navigate', { url: `${elsewhere}/` }); assert.equal(refused.error.code, 'SITE_NOT_ALLOWED'); assert.equal(refused.error.dispatch, 'not_dispatched');
  for (const url of ['file:///etc/passwd', 'chrome://version', 'javascript:alert(1)', 'https://chatgpt.com/']) assert.equal((await act('browser.navigate', { url })).error.code, 'POLICY_DENIED', url);
  const redirected = await good('browser.navigate', { url: `${home}/leave` }); assert.ok(redirected.blocked_hosts?.length || redirected.status === 403, JSON.stringify(redirected));
  const mixed = await good('browser.navigate', { url: `${home}/mixed` }); assert.equal(mixed.title, 'Mixed');
  assert.deepEqual((await read('browser.text')).blocked_hosts, [new URL(elsewhere).host]);
  assert.equal(otherHits, 0, 'nothing may reach a site that is not on the list');
  assert.match((await act('browser.sites.allow', { sites: [new URL(elsewhere).host] })).question, /add these sites/);
  await good('browser.sites.allow', { sites: [new URL(elsewhere).host] }, { approve: true });
  await good('browser.navigate', { url: `${elsewhere}/` }); assert.match((await read('browser.text')).text, /other site/); assert.ok(otherHits > 0);
});

test('WebSocket and WebRTC cannot go around the site limit', async () => {
  await read('browser.session.close'); // Start again with only the first site allowed.
  await good('browser.launch', { sites: [`localhost:${site.address().port}`], headless, url: `${home}/` }, { approve: true });
  let packets = 0; otherHits = 0;
  const udp = dgram.createSocket('udp4'); udp.on('message', () => { packets++; });
  await new Promise(done => udp.bind(0, '127.0.0.1', done));
  pages['/leaks'] = `<title>Leaks</title><p id=done>waiting</p><script>
    const ws=new WebSocket('ws://127.0.0.1:${other.address().port}/');ws.onclose=()=>{done.textContent='socket closed'};
    const pc=new RTCPeerConnection({iceServers:[{urls:'stun:127.0.0.1:${udp.address().port}'}]});pc.createDataChannel('x');pc.createOffer().then(o=>pc.setLocalDescription(o));
    fetch('http://127.0.0.1:${other.address().port}/',{mode:'no-cors'}).catch(()=>{});new Worker(URL.createObjectURL(new Blob(['fetch("http://127.0.0.1:${other.address().port}/",{mode:"no-cors"})'])))</script>`;
  await open('/leaks'); await new Promise(done => setTimeout(done, 1500));
  assert.match((await read('browser.text')).text, /socket closed/); udp.close();
  assert.equal(otherHits, 0); assert.equal(packets, 0);
});

test('downloads are kept and can be saved', async () => {
  await open('/'); const opened = await good('browser.navigate', { url: `${home}/file` }); assert.equal(opened.loaded, false);
  let files = []; for (let i = 0; i < 40 && !files[0]?.complete; i++) { files = await read('browser.downloads.list'); await new Promise(done => setTimeout(done, 50)); }
  assert.equal(files[0]?.suggested_name, 'report.txt');
  const folder = path.join(root, 'saved'); await mkdir(folder, { mode: 0o700 });
  const saved = await read('browser.downloads.save', { download_id: files[0].download_id, output_dir: folder, filename: 'copy.txt' });
  assert.equal(await readFile(saved.path, 'utf8'), 'file words');
});

test('a page that never answers does not end the session', async () => {
  const slow = await good('browser.navigate', { url: `${home}/slow` }); assert.equal(slow.loaded, false); assert.equal(slow.reason, 'timeout');
  assert.equal((await open('/')).loaded, true);
});

test('a page keeps drawing while its window is on another space', { skip: headless && 'needs MACOS_DRIVER_HEADED=1; it switches spaces for a few seconds' }, async () => {
  await open('/frames');
  const seen = async () => (await read('browser.text')).text.trim().split(' ').map(Number), wait = ms => new Promise(done => setTimeout(done, ms));
  const cover = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', [`--user-data-dir=${path.join(root, 'cover')}`, '--no-first-run', '--no-default-browser-check', '--start-fullscreen', 'about:blank'], { stdio: 'ignore' });
  try {
    await wait(6000); const [frames, ticks] = await seen(); await wait(3000); const [later, laterTicks] = await seen();
    // Without the start options Chrome draws nothing here and runs timers once a second.
    assert.ok(later - frames > 60, `${later - frames} frames in 3 s`); assert.ok(laterTicks - ticks > 20, `${laterTicks - ticks} timer runs in 3 s`);
  } finally { cover.kill('SIGTERM'); await new Promise(done => cover.once('exit', done)); }
});

test('closing ends the Chrome that the driver started', async () => {
  const pid = await chromePid(); process.kill(pid, 0);
  assert.equal((await read('browser.session.close')).ownership, 'owned');
  assert.throws(() => process.kill(pid, 0)); assert.equal((await read('browser.session.status')).open, false);
});

test('a Chrome left by a killed worker is replaced', async () => {
  const start = () => good('browser.launch', { sites: [`localhost:${site.address().port}`], headless, url: `${home}/` }, { approve: true });
  await start(); const old = await chromePid();
  worker.kill('SIGKILL'); await new Promise(done => worker.once('exit', done)); process.kill(old, 0);
  await startWorker(); assert.equal((await start()).loaded, true);
  assert.throws(() => process.kill(old, 0)); assert.notEqual(await chromePid(), old);
});
