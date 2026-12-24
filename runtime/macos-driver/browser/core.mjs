// Core browsing: read a page, move between pages, and use the mouse and keyboard.
// Mutations keep the worker's prepare-then-execute permits; the Swift side journals them.
import { createHash } from 'node:crypto';
import { mkdir, readdir, realpath, rm, stat, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { launchChrome } from './chrome.mjs';
import { clickReason, describeElement, keyReason, questionReason } from './consent.mjs';
import { createSites, parseSite, startProxy } from './sites.mjs';

export const coreMutations = ['browser.launch', 'browser.sites.allow', 'browser.navigate', 'browser.tabs.create', 'browser.tabs.close', 'browser.pointer', 'browser.keys', 'browser.fill'];

const CONTROL = /^- '?(link|button|textbox|searchbox|checkbox|radio|combobox|tab|menuitem|menuitemcheckbox|menuitemradio|switch|slider|spinbutton|listbox|option|treeitem)\b/;
const VALUE_FIELD = /^\s*- '?(?:textbox|searchbox|combobox|spinbutton)\b.*?\[ref=(\w+)\]/;
const MAX_IMAGE = 8_388_608, KEPT_IMAGES = 50, MAX_TABS = 32, PERMIT_MS = 5000;
const describe = new Function('element', `return (${describeElement})(element)`);
const pause = ms => new Promise(done => setTimeout(done, ms));
const indent = line => line.length - line.trimStart().length;
const digest = value => createHash('sha256').update(value).digest('hex');
/** Page text shown in an approval dialog must not be able to reshape the dialog. */
const plain = (text, limit = 80) => { const clean = String(text).replace(/[\p{C}\s]+/gu, ' ').trim(); return clean.length > limit ? `${clean.slice(0, limit)}…` : clean; };

export function createCore(api) {
  const { state, coded, random, selectedPage, policyChecked, attachPage, pageInfo, isDeniedHost, clickPoint, dialogLane, mouseClick, stateDirectory } = api;
  const newSites = () => createSites({ denied: host => isDeniedHost(`https://${host}/`) });
  let adopted = new WeakMap(), sites = newSites(), owned = null;

  // ---- shared helpers ------------------------------------------------------------------
  function webURL(value) {
    let url; try { url = new URL(value); } catch { throw coded('INVALID_REQUEST', 'url must be a full http or https address.'); }
    if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) throw coded('POLICY_DENIED', 'Only http and https addresses without credentials can be opened.');
    if (isDeniedHost(url.href)) throw coded('POLICY_DENIED', 'Host policy denies this protected service.');
    return url;
  }
  const originOf = value => { try { const origin = new URL(value).origin; return origin === 'null' ? null : origin; } catch { return null; } };
  const where = page => ({ url: isDeniedHost(page.url()) ? null : page.url().slice(0, 1000), url_origin: isDeniedHost(page.url()) ? null : originOf(page.url()), content_trust: 'untrusted_page_content' });
  /** Refuse to read a page that shows a protected service, even inside a frame. */
  function readable() {
    const rec = selectedPage();
    if (rec.page.frames().some(frame => isDeniedHost(frame.url()))) throw coded('POLICY_DENIED', 'The page embeds a service that host policy protects.');
    if (pendingDialog(rec)) throw coded('DIALOG_PENDING', 'Resolve the pending dialog before inspecting or acting.');
    return rec;
  }
  const pendingDialog = rec => [...state.dialogs.values()].find(dialog => dialog.targetId === rec.targetId)?.id;

  /** Let a tab that is not in front handle keys and clicks normally. Native handoff turns this off. */
  async function focusOn(rec) {
    if (rec.focusSession) return;
    rec.focusSession = await rec.page.context().newCDPSession(rec.page);
    await rec.focusSession.send('Emulation.setFocusEmulationEnabled', { enabled: true });
  }
  async function focusOff(rec) {
    const session = rec?.focusSession; if (!session) return;
    rec.focusSession = null;
    await session.send('Emulation.setFocusEmulationEnabled', { enabled: false }).catch(() => {});
    await session.detach().catch(() => {});
  }

  /** Wait until the page has been still for about 100 ms, or a new document has loaded. */
  async function settle(rec) {
    const page = rec.page, stopNow = () => page.isClosed() || pendingDialog(rec);
    const quiet = () => page.evaluate(() => new Promise(done => {
      let last = '', still = 0;
      const finish = () => { clearInterval(timer); clearTimeout(stop); done(); };
      const timer = setInterval(() => {
        const now = [location.href, scrollX, scrollY, document.body?.innerText.length].join();
        still = now === last ? still + 1 : 0; last = now; if (still > 1) finish();
      }, 50);
      const stop = setTimeout(finish, 700);
    }));
    const limited = async work => {
      let done = false, good = false;
      work.then(() => { done = good = true; }, () => { done = true; });
      for (let i = 0; i < 150 && !done && !stopNow(); i++) await pause(20);
      return good;
    };
    if (stopNow() || await limited(quiet()) || stopNow()) return;
    await limited(page.waitForLoadState('domcontentloaded'));
    if (!stopNow()) await limited(quiet());
  }

  /** In a Chrome the driver started, every tab belongs to the session as soon as it appears. */
  function adopt(page) {
    if (!adopted.has(page)) adopted.set(page, (async () => {
      const id = await pageInfo(page), rec = state.pages.get(id) || attachPage(page, id);
      rec.blocked = new Set();
      page.on('request', request => {
        try {
          if (request.isNavigationRequest() && request.frame() === page.mainFrame()) rec.blocked.clear();
          if (/^https?:/.test(request.url()) && !sites.allowsURL(request.url())) rec.blocked.add(new URL(request.url()).host);
        } catch { /* The page closed while the request was being reported. */ }
      });
      state.allowed.add(id); state.pages.set(id, rec);
      return rec;
    })());
    return adopted.get(page);
  }
  const blockedHosts = rec => rec.blocked?.size ? { blocked_hosts: [...rec.blocked].slice(0, 12) } : {};

  async function byRef(ref) {
    const rec = readable(), snapshot = state.snapshot;
    const stale = () => coded('STALE_REF', 'This ref is not on the page any more. Take a new snapshot.');
    if (!snapshot || snapshot.targetId !== rec.targetId || !snapshot.refs.has(ref)) throw stale();
    const locator = rec.page.locator(`aria-ref=${ref}`);
    const handle = await locator.count().then(count => count === 1 ? locator.elementHandle({ timeout: 1000 }) : null).catch(() => null);
    const frame = handle && await handle.ownerFrame();
    if (!frame) throw stale();
    const control = await handle.evaluate(describe).catch(() => { throw stale(); });
    return { rec, handle, frame, control };
  }
  /** Follow a point or the focus down through nested frames to the real element. */
  async function descend(rec, pick, point) {
    let frame = rec.page.mainFrame();
    for (let depth = 0; depth < 10; depth++) {
      const element = (await frame.evaluateHandle(pick, point)).asElement();
      if (!element) return null;
      const child = await element.contentFrame();
      if (!child) return { rec, handle: element, frame, control: await element.evaluate(describe) };
      if (point) { const box = await element.evaluate(e => { const r = e.getBoundingClientRect(); return [r.left + e.clientLeft, r.top + e.clientTop]; }); point = [point[0] - box[0], point[1] - box[1]]; }
      frame = child;
    }
    return null;
  }
  const atPoint = (rec, x, y) => descend(rec, ([x, y]) => { let hit = document.elementFromPoint(x, y); while (hit?.shadowRoot) { const inner = hit.shadowRoot.elementFromPoint(x, y); if (!inner || inner === hit) break; hit = inner; } return hit; }, [x, y]);
  const focused = rec => descend(rec, () => { let active = document.activeElement; while (active?.shadowRoot?.activeElement) active = active.shadowRoot.activeElement; return !active || active === document.documentElement || (active === document.body && !active.isContentEditable) ? null : active; });

  /** Bring an element into view and return the point where a click reaches it. */
  async function place({ rec, handle, frame, control }) {
    if (control.disabled) throw coded('NOT_ACTIONABLE', 'The control is disabled.');
    const moved = await handle.evaluate(e => { const r = e.getBoundingClientRect(); if (r.top >= 0 && r.bottom <= innerHeight && r.left >= 0 && r.right <= innerWidth && window === top) return false; e.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' }); return true; });
    if (moved) await pause(80);
    try { return await clickPoint(rec, handle, frame); } catch (error) {
      // Styled checkboxes often hide the input and show only its label.
      const label = error.code === 'NOT_ACTIONABLE' && (await handle.evaluateHandle(e => e.labels?.[0] || null)).asElement();
      if (!label) throw error;
      return clickPoint(rec, label, frame);
    }
  }
  const inView = async (rec, x, y) => {
    const size = await rec.page.evaluate(() => [innerWidth, innerHeight]);
    if (!(x >= 0 && y >= 0 && x < size[0] && y < size[1])) throw coded('NOT_ACTIONABLE', `The point is outside the visible page (${size[0]} by ${size[1]}).`);
    return { x, y };
  };

  // ---- reading ------------------------------------------------------------------------
  /** Playwright includes the contents of password and card fields, so take them out. */
  async function hideSecrets(page, lines) {
    const secret = new Set();
    await Promise.all(lines.map(async (line, index) => {
      const ref = VALUE_FIELD.exec(line)?.[1];
      if (!ref || (!/\]:/.test(line) && !(lines[index + 1] && indent(lines[index + 1]) > indent(line)))) return;
      // If the field cannot be checked, treat it as secret.
      const secure = await page.locator(`aria-ref=${ref}`).elementHandle({ timeout: 1000 }).then(handle => handle.evaluate(describe)).then(control => control.secure, () => true);
      if (secure) secret.add(index);
    }));
    const kept = [];
    for (let i = 0; i < lines.length; i++) {
      if (!secret.has(i)) { kept.push(lines[i]); continue; }
      kept.push(`${lines[i].slice(0, lines[i].lastIndexOf('[ref='))}${/\[ref=\w+\]/.exec(lines[i])[0]}${/ \[box=[^\]]*\]/.exec(lines[i])?.[0] || ''}: (value hidden)`);
      const depth = indent(lines[i]);
      while (i + 1 < lines.length && indent(lines[i + 1]) > depth) i++;
    }
    return kept;
  }
  /** Mark each line of the outline as on screen or not. Boxes inside a frame are relative to it. */
  function onScreen(lines, size) {
    const stack = [];
    return lines.map((line, index) => {
      const depth = indent(line);
      while (stack.length && stack.at(-1).depth >= depth) stack.pop();
      const parent = stack.at(-1), offset = parent ? parent.inner : [0, 0], found = /\[box=(-?[\d.]+),(-?[\d.]+),([\d.]+),([\d.]+)\]/.exec(line);
      if (!found) return parent ? parent.visible : true;
      const [x, y, width, height] = found.slice(1).map(Number), left = x + offset[0], top = y + offset[1];
      const visible = width > 0 && height > 0 && top < size[1] && top + height > 0 && left < size[0] && left + width > 0;
      const container = height >= size[1] && index + 1 < lines.length && indent(lines[index + 1]) > depth;
      stack.push({ depth, visible, inner: /^\s*- iframe\b/.test(line) ? [left, top] : offset });
      return visible && !container;
    });
  }
  async function snapshot({ view = 'screen', query, max_chars = 40000 }) {
    const rec = readable(), page = rec.page;
    const [outline, size, title] = await Promise.all([page.ariaSnapshot({ mode: 'ai', boxes: true, timeout: 8000 }), page.evaluate(() => [innerWidth, innerHeight, scrollY, document.documentElement.scrollHeight]), page.title()]);
    let lines = await hideSecrets(page, outline.split('\n').filter(Boolean));
    if (view === 'screen') { const shown = onScreen(lines, size); lines = lines.filter((line, i) => shown[i] && !/^\s*- \/url:/.test(line)); }
    if (view === 'controls') lines = lines.filter(line => CONTROL.test(line.trimStart())).map(line => line.trimStart());
    if (query) { const needle = query.toLowerCase(); lines = lines.filter(line => line.toLowerCase().includes(needle)); }
    const base = lines.length ? Math.min(...lines.map(indent)) : 0;
    const text = lines.map(line => line.slice(base).replace(/ \[box=[^\]]*\]/, '')).join('\n');
    const shown = text.length > max_chars ? text.slice(0, Math.max(0, text.lastIndexOf('\n', max_chars))) : text;
    state.snapshot = { targetId: rec.targetId, refs: new Set([...outline.matchAll(/\[ref=(\w+)\]/g)].map(match => match[1])) };
    return { ...where(page), title, view, truncated: shown.length < text.length, scroll: { y: Math.round(size[2]), page_height: size[3], view_height: size[1] }, ...blockedHosts(rec), snapshot: shown };
  }
  async function readText({ offset = 0, max_chars = 20000 }) {
    const rec = readable(), parts = [];
    for (const frame of rec.page.frames().slice(0, 20)) {
      const text = await frame.evaluate(() => document.body?.innerText || '').catch(() => '');
      if (text.trim()) parts.push(frame === rec.page.mainFrame() ? text : `[Frame from ${originOf(frame.url()) || 'the page'}]\n${text}`);
    }
    const all = parts.join('\n\n');
    return { ...where(rec.page), title: await rec.page.title(), total_chars: all.length, offset, ...blockedHosts(rec), text: all.slice(offset, offset + max_chars) };
  }
  async function screenshot({ full_page = false }) {
    const rec = readable(), page = rec.page;
    const size = await page.evaluate(() => [innerWidth, innerHeight, document.documentElement.scrollWidth, document.documentElement.scrollHeight]);
    const [width, height] = full_page ? [size[2], size[3]] : size;
    if (height > 12000) throw coded('LIMIT', 'The page is too long for one image. Take the visible part and scroll.');
    // One image pixel equals one page point, so positions in the image can be clicked directly.
    const bytes = await page.screenshot({ type: 'jpeg', quality: 70, fullPage: full_page, scale: 'css', timeout: 10000 });
    if (bytes.length > MAX_IMAGE) throw coded('LIMIT', 'The image is too large. Take only the visible part.');
    const folder = path.join(stateDirectory, 'browser-images');
    await mkdir(folder, { recursive: true, mode: 0o700 });
    const file = path.join(folder, `${random()}.jpg`);
    await writeFile(file, bytes, { mode: 0o600, flag: 'wx' });
    const images = await Promise.all((await readdir(folder)).filter(name => name.endsWith('.jpg')).map(async name => [name, (await stat(path.join(folder, name))).mtimeMs]));
    for (const [name] of images.sort((a, b) => b[1] - a[1]).slice(KEPT_IMAGES)) await rm(path.join(folder, name), { force: true });
    return { ...where(page), path: file, media_type: 'image/jpeg', width, height, size_bytes: bytes.length, sha256: digest(bytes), clickable_positions: !full_page };
  }

  // ---- acting -------------------------------------------------------------------------
  const ask = (reason, message) => reason ? { reason, message: `${message} This ${reason}.` } : null;
  const onSite = rec => originOf(rec.page.url()) || 'this page';
  async function report(rec, before) {
    await settle(rec);
    const opened = [...state.pages.keys()].filter(id => !before.has(id)), dialog = pendingDialog(rec);
    return { dispatched: true, verification: 'not_verified', target_id: rec.targetId, ...(rec.page.isClosed() ? { tab_closed: true } : where(rec.page)), ...(opened.length ? { opened_tabs: opened } : {}), ...(dialog ? { pending_dialog: dialog } : {}), ...blockedHosts(rec) };
  }
  const siteList = entries => entries.map(entry => { const rule = parseSite(entry); if (!rule) throw coded('INVALID_REQUEST', `"${plain(entry)}" is not a usable site. Use a name such as example.com, or * for any public website.`); return rule; });
  const pointerTarget = async payload => payload.ref ? byRef(payload.ref) : (async () => { const rec = readable(); await inView(rec, payload.x, payload.y); return await atPoint(rec, payload.x, payload.y) || { rec, control: null }; })();
  const spot = (target, payload) => payload.ref ? place(target) : inView(target.rec, payload.x, payload.y);
  const pressing = kind => ['click', 'double'].includes(kind);

  const operations = {
    'browser.launch': {
      async check(payload) {
        if (state.browser) throw coded('SESSION_EXISTS', 'A browser session is already open. Close it first.');
        const rules = siteList(payload.sites), limit = newSites(); limit.add(rules);
        if (payload.url && !limit.allowsURL(webURL(payload.url).href)) throw coded('SITE_NOT_ALLOWED', 'url is not on the list of sites.');
        return { reason: 'gives an assistant a browser', message: `An assistant wants to use a separate Chrome with: ${rules.map(rule => rule.label).join(', ')}.` };
      },
      async run(payload, mark) {
        sites = newSites(); sites.add(siteList(payload.sites)); adopted = new WeakMap(); mark();
        const profile = payload.profile || 'default', proxy = await startProxy(sites);
        let chrome;
        try {
          chrome = await launchChrome({ stateDirectory, profile, headless: !!payload.headless, proxyPort: proxy.port, coded });
          const downloads = path.join(stateDirectory, 'browser-downloads'); await mkdir(downloads, { recursive: true, mode: 0o700 });
          await api.connect(chrome.endpoint, async browser => {
            owned = { chrome, proxy, profile };
            const context = browser.contexts()[0];
            context.on('page', page => { adopt(page).catch(() => {}); });
            for (const page of context.pages()) await adopt(page);
            if (!context.pages().length) await adopt(await context.newPage());
            state.selected = [...state.pages.keys()][0];
          }, { download_dir: await realpath(downloads), download_scope: 'default_context', prior_download_behavior: 'default' });
        } catch (error) { owned = null; await chrome?.stop(); proxy.close(); throw error; }
        const opened = payload.url ? await operations['browser.navigate'].run({ url: payload.url }, mark) : {};
        return { ...opened, session_id: state.sessionId, ownership: 'owned', profile, sites: sites.labels(), selected_target_id: state.selected };
      },
    },
    'browser.sites.allow': {
      async check(payload) {
        const fresh = siteList(payload.sites).filter(rule => !sites.labels().includes(rule.label));
        return fresh.length ? { reason: 'widens what the assistant can reach', message: `An assistant wants to add these sites to its browser: ${fresh.map(rule => rule.label).join(', ')}.` } : null;
      },
      async run(payload, mark) { mark(); sites.add(siteList(payload.sites)); return { sites: sites.labels() }; },
    },
    'browser.navigate': {
      async check(payload) { selectedPage(); return payload.url ? openable(payload.url) : null; },
      async run(payload, mark) {
        const rec = selectedPage(), page = rec.page;
        if (payload.url) { const url = webURL(payload.url); if (owned && !sites.allowsURL(url.href)) throw notAllowed(url); }
        mark();
        const wait = { waitUntil: 'commit', timeout: 9000 };
        const work = payload.url ? page.goto(webURL(payload.url).href, wait) : payload.go === 'back' ? page.goBack(wait) : payload.go === 'forward' ? page.goForward(wait) : page.reload(wait);
        let status = null, reason;
        const dialog = await dialogLane(rec, work.then(reply => { status = reply?.status() ?? null; }), 9500).catch(error => { reason = /net::\w+/.exec(error.message)?.[0] || (/imeout|timed out/.test(error.message) ? 'timeout' : 'interrupted'); return null; });
        if (!dialog && !reason) await settle(rec);
        return { loaded: !reason && !dialog, ...(reason ? { reason } : {}), status, target_id: rec.targetId, ...where(page), title: dialog ? null : await page.title().catch(() => null), ...(dialog ? { pending_dialog: dialog } : {}), ...blockedHosts(rec) };
      },
    },
    'browser.tabs.create': {
      async check(payload) { if (state.pages.size >= MAX_TABS) throw coded('LIMIT', 'Close a tab first.'); selectedPage(); return openable(payload.url); },
      async run(payload, mark) {
        const context = selectedPage().page.context(); mark();
        const page = await context.newPage(), rec = owned ? await adopt(page) : attachPage(page, await pageInfo(page));
        rec.opened = true; state.allowed.add(rec.targetId); state.pages.set(rec.targetId, rec); state.selected = rec.targetId;
        return operations['browser.navigate'].run({ url: payload.url }, mark);
      },
    },
    'browser.tabs.close': {
      async check(payload) {
        const rec = policyChecked(payload.target_id);
        if (!owned && !rec.opened) throw coded('SCOPE_DENIED', 'In a borrowed browser, only tabs opened through the driver can be closed.');
        if (owned && state.pages.size < 2) throw coded('NOT_ACTIONABLE', 'This is the last tab. Close the session instead.');
        return null;
      },
      async run(payload, mark) {
        const rec = policyChecked(payload.target_id); mark(); await rec.page.close();
        if (!state.selected) state.selected = [...state.pages.keys()].at(-1) || null;
        return { closed_target_id: payload.target_id, selected_target_id: state.selected };
      },
    },
    'browser.pointer': {
      async check(payload) {
        const target = await pointerTarget(payload);
        if (payload.kind === 'drag') { const to = payload.to_ref ? await byRef(payload.to_ref) : null; if (!to) await inView(target.rec, payload.to_x, payload.to_y); }
        if (payload.ref && payload.kind !== 'wheel' && target.control.disabled) throw coded('NOT_ACTIONABLE', 'The control is disabled.');
        if (!pressing(payload.kind) || !target.control) return null;
        const reason = clickReason(target.control);
        return ask(reason, `An assistant wants to press “${plain(target.control.name) || 'an unnamed button'}” on ${onSite(target.rec)}.`);
      },
      async run(payload, mark, approved) {
        const target = await pointerTarget(payload), { rec } = target, mouse = rec.page.mouse, before = new Set(state.pages.keys());
        await focusOn(rec);
        if (payload.kind === 'wheel') {
          const point = payload.ref ? await place({ ...target, control: {} }) : { x: payload.x, y: payload.y };
          mark(); await mouse.move(point.x, point.y); await mouse.wheel(payload.dx || 0, payload.dy || 0);
          return report(rec, before);
        }
        let from = await spot(target, payload);
        if (pressing(payload.kind)) {
          // What is really under the pointer decides, in case the page changed or moved.
          const hit = await atPoint(rec, from.x, from.y), reason = hit && clickReason(hit.control);
          if (reason && !approved) throw coded('CONFIRMATION_REQUIRED', `Pressing “${plain(hit.control.name)}” needs the user's approval.`);
        }
        mark();
        if (payload.kind === 'hover') await mouse.move(from.x, from.y);
        else if (payload.kind === 'drag') {
          // Leaving an open menu can move the page, so go to the start first and measure again.
          await mouse.move(from.x, from.y); await settle(rec);
          const to = payload.to_ref ? await byRef(payload.to_ref) : null, end = to ? await place(to) : { x: payload.to_x, y: payload.to_y };
          from = payload.ref ? await clickPoint(rec, target.handle, target.frame) : from;
          await inView(rec, from.x, from.y);
          await mouse.move(from.x, from.y); await mouse.down();
          try { await mouse.move(end.x, end.y, { steps: 8 }); } finally { await mouse.up(); }
        } else for (let count = 1; count <= (payload.kind === 'double' ? 2 : 1); count++) {
          if (await mouseClick(rec, from, { button: payload.kind === 'right' ? 'right' : 'left', clickCount: count })) break;
        }
        return report(rec, before);
      },
    },
    'browser.keys': {
      async check(payload) {
        const target = payload.ref ? await byRef(payload.ref) : null, rec = target?.rec || readable();
        const control = target ? target.control : (await focused(rec))?.control || null;
        typable(payload, control);
        return payload.press ? ask(keyReason(payload.press, control), `An assistant wants to press ${plain(payload.press)} in “${plain(control?.name || '') || 'the current field'}” on ${onSite(rec)}.`) : null;
      },
      async run(payload, mark, approved) {
        const target = payload.ref ? await byRef(payload.ref) : null, rec = target?.rec || readable(), before = new Set(state.pages.keys()), keyboard = rec.page.keyboard;
        await focusOn(rec);
        if (target) { const point = await place(target); mark(); if (await mouseClick(rec, point, { button: 'left', clickCount: 1 })) return report(rec, before); }
        let now = (await focused(rec))?.control || null;
        typable(payload, now);
        if (payload.text) {
          mark();
          // Shift+Enter adds a line without sending a chat message.
          for (const [index, line] of payload.text.split('\n').entries()) { if (index) await keyboard.press('Shift+Enter'); if (line) await keyboard.type(line); }
          now = (await focused(rec))?.control || null;
        }
        if (payload.press) {
          if (now?.secure) throw coded('SECURE_FIELD', 'The user must fill in passwords, codes and card details.');
          if (keyReason(payload.press, now) && !approved) throw coded('CONFIRMATION_REQUIRED', `Pressing ${payload.press} here needs the user's approval. Text that was typed is still there.`);
          mark();
          await dialogLane(rec, keyboard.press(payload.press).catch(error => { throw /Unknown key/.test(error.message) ? coded('INVALID_REQUEST', 'press is not a known key or shortcut.') : error; }));
        }
        return report(rec, before);
      },
    },
    'browser.fill': {
      async check(payload) { fillable((await byRef(payload.ref)).control); return null; },
      async run(payload, mark) {
        const { rec, handle, control } = await byRef(payload.ref), before = new Set(state.pages.keys());
        fillable(control); await focusOn(rec); mark();
        if (control.tag === 'select') {
          const chosen = await handle.selectOption(payload.value, { timeout: 3000 }).catch(() => []);
          if (!chosen.length) throw coded('NOT_ACTIONABLE', 'The list has no such option.');
        } else await handle.fill(payload.value, { timeout: 3000 });
        return report(rec, before);
      },
    },
  };
  function notAllowed(url) { return coded('SITE_NOT_ALLOWED', `${url.host} is not on the list of allowed sites. Use browser.sites.allow to ask the user for it.`); }
  function openable(value) {
    const url = webURL(value);
    if (sites.allowsURL(url.href)) return null;
    if (owned) throw notAllowed(url);
    // A borrowed browser has no enforced list, so ask before going somewhere new.
    if ([...state.pages.values()].some(rec => originOf(rec.page.url()) === url.origin)) return null;
    return { reason: 'opens a new site in your browser', message: `An assistant wants to open ${url.host}.` };
  }
  function typable(payload, control) {
    // These would put the user's clipboard into the page, or replace what is on it.
    if (/(^|\+)(Meta|Control|ControlOrMeta)\+(Shift\+)?[vcx]$/i.test(payload.press || '')) throw coded('POLICY_DENIED', 'The clipboard belongs to the user. Give the words as text instead.');
    if (control?.secure) throw coded('SECURE_FIELD', 'The user must fill in passwords, codes and card details.');
    if (payload.ref && !control?.text) throw coded('NOT_ACTIONABLE', 'ref must be a text field.');
    if (!payload.text) return;
    if (control?.interactive && !control.text) throw coded('NOT_ACTIONABLE', 'A button or link has the focus. Give the ref of a text field.');
    if (payload.text.includes('\n') && !control?.multiline) throw coded('NOT_ACTIONABLE', 'This field takes one line. Press Enter as a separate step.');
  }
  function fillable(control) {
    if (control.secure) throw coded('SECURE_FIELD', 'The user must fill in passwords, codes and card details.');
    if (control.disabled || (!control.text && control.tag !== 'select')) throw coded('NOT_ACTIONABLE', 'ref must be an enabled text field or drop-down list.');
  }

  // ---- entry points ---------------------------------------------------------------------
  const reads = { 'browser.snapshot': snapshot, 'browser.text': readText, 'browser.screenshot': screenshot };
  async function dispatch(name, payload) {
    if (reads[name]) return reads[name](payload);
    const operation = operations[name]; if (!operation) return undefined;
    if (payload._phase === 'prepare') {
      const consent = await operation.check(payload), token = random();
      const id = consent && digest(JSON.stringify([name, consent.message]));
      state.preflights.set(token, { kind: name, created: Date.now(), consent: id });
      return { preflight_token: token, expires_in_ms: PERMIT_MS, ...(consent ? { confirmation: { id, message: consent.message } } : {}) };
    }
    const permit = state.preflights.get(payload._preflight_token); state.preflights.delete(payload._preflight_token);
    let sent = false;
    try {
      if (payload._phase !== 'execute' || !permit || permit.kind !== name || permit.created + PERMIT_MS < Date.now()) throw coded('PREFLIGHT_EXPIRED', 'The permit is missing or expired.');
      const approved = !!permit.consent && payload._user_confirmed === permit.consent;
      if (permit.consent && !approved) throw coded('CONFIRMATION_REQUIRED', 'This action needs the user\'s approval.');
      return await operation.run(payload, () => { sent = true; }, approved);
    } catch (error) { error.dispatch = sent ? 'may_have_dispatched' : 'not_dispatched'; throw error; }
  }
  /** Close a Chrome the driver started. Returns false for a borrowed one. */
  async function closeOwned() {
    state.snapshot = null;
    if (!owned) { sites = newSites(); return false; }
    const { chrome, proxy } = owned; owned = null;
    await chrome.stop(); proxy.close(); sites = newSites();
    return true;
  }
  /** Approval that the older browser.action click needs, using the same rules. */
  async function consentForClick(handle, rec) {
    const control = await handle.evaluate(describe), reason = clickReason(control);
    const consent = ask(reason, `An assistant wants to press “${plain(control.name) || 'an unnamed button'}” on ${onSite(rec)}.`);
    return consent && { id: digest(JSON.stringify(['browser.action', consent.message])), message: consent.message };
  }
  /** A question that follows an approved action was already covered by that approval. */
  function consentForDialog(dialog, rec) {
    const consent = dialog.approved || dialog.type !== 'confirm' ? null : ask(questionReason(dialog.message || ''), `An assistant wants to answer OK to “${plain(dialog.message, 200)}” on ${onSite(rec)}.`);
    return consent && { id: digest(JSON.stringify(['browser.dialog.handle', consent.message])), message: consent.message };
  }
  return { dispatch, closeOwned, focusOff, consentForClick, consentForDialog, isOwned: () => !!owned, siteLabels: () => sites.labels() };
}
