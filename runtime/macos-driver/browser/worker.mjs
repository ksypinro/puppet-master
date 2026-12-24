import { chmod, lstat, mkdir, open, readFile, rename, unlink } from 'node:fs/promises';
import net, { createConnection } from 'node:net';
import path from 'node:path';
import { createHmac, randomBytes, randomUUID } from 'node:crypto';
import { chromium } from 'playwright-core';
import process from 'node:process';
import {createSurfaces} from './surfaces.mjs';
import {createCore,coreMutations} from './core.mjs';

const MAX_MESSAGE = 1_048_576;
const socketPath = process.argv[process.argv.indexOf('--socket') + 1];
if (!socketPath || !path.isAbsolute(socketPath) || Buffer.byteLength(socketPath) > 103) {
  process.stderr.write('A short absolute --socket path is required.\n'); process.exit(2);
}
const dialogContexts=new WeakSet();
const state = {
  browser: null, endpoint: null, sessionId: null, generation: Date.now(),
  allowed: new Set(), selected: null, pages: new Map(), refs: new Map(),
  dialogs: new Map(), operationResults: new Map(), preflights: new Map(), busy: Promise.resolve()
};
const coded = (code, message) => Object.assign(new Error(message), { code });
const random = () => randomUUID();
const origin = value => {try{return new URL(value).origin}catch{return null}};

function loopbackEndpoint(value) {
  let u; try { u = new URL(value); } catch { throw coded('INVALID_REQUEST', 'endpoint must be an HTTP or WebSocket URL.'); }
  if (!['http:', 'https:', 'ws:', 'wss:'].includes(u.protocol) || !['127.0.0.1', '[::1]'].includes(u.hostname) || u.username || u.password) {
    throw coded('SCOPE_DENIED', 'Only an explicitly authorized loopback CDP endpoint is accepted.');
  }
  return u.toString();
}

async function pageInfo(page) {
  const cdp = await page.context().newCDPSession(page);
  try { return (await cdp.send('Target.getTargetInfo')).targetInfo.targetId; }
  finally { await cdp.detach().catch(() => {}); }
}
function clearRefs(){for(const r of state.refs.values())r.handle?.dispose().catch(()=>{});state.refs.clear();}
function allowedPage(targetId) { const p = state.pages.get(targetId); if (!p || !state.allowed.has(targetId)) throw coded('SCOPE_DENIED', 'The target is outside the explicitly authorized tab scope.'); return p; }
function policyChecked(targetId) { const p=allowedPage(targetId); if(isDeniedHost(p.page.url()))throw coded('POLICY_DENIED','Host policy denies browser interaction with this protected service.'); return p; }
function selectedPage() { if (!state.selected) throw coded('TARGET_REQUIRED', 'Select an authorized tab before observing or acting.'); return policyChecked(state.selected); }

function attachPage(page, targetId) {
  const record = { page, targetId, documentGeneration: 1, frames:new Map(), frameIds:new WeakMap() };
  const invalidate = () => { record.documentGeneration += 1;record.frames.clear();record.frameIds=new WeakMap();clearRefs(); };
  page.on('framenavigated', () => invalidate());
  page.on('framedetached', () => invalidate());
  page.on('crash', invalidate);
  page.on('close', () => { state.pages.delete(targetId); if (state.selected === targetId) state.selected = null; clearRefs(); });
  const context=page;if(!dialogContexts.has(context)){dialogContexts.add(context);context.on('dialog',dialog=>{const source=page;const pageTarget=[...state.pages.entries()].find(([,item])=>item.page===source)?.[0];if(!pageTarget)return true;const id=random();let release;const waiter=new Promise(resolve=>{release=resolve});state.dialogs.set(id,{id,targetId:pageTarget,type:dialog.type(),parentActionID:record.lastActionID,approved:!!record.lastApproved,message:isDeniedHost(page.url())?null:dialog.message().slice(0,2048),dialog,release,waiter});return waiter;});page.on('dialogclosed',({dialog})=>{for(const [id,d] of state.dialogs){if(d.dialog===dialog){state.dialogs.delete(id);d.release();}}});}
  surfaces.watch(page,targetId);
  return record;
}

async function openSession(payload) {
  if (state.browser) throw coded('SESSION_EXISTS', 'A browser session is already open in this worker.');
  let endpoint = loopbackEndpoint(payload.endpoint);
  if(endpoint.startsWith('http')){
    const response=await fetch(new URL('/json/version',endpoint),{redirect:'error',signal:AbortSignal.timeout(5000)});
    if(!response.ok)throw coded('BROWSER_CONNECT_FAILED','Authorized endpoint discovery failed.');
    endpoint=loopbackEndpoint((await response.json()).webSocketDebuggerUrl);
  }
  if (!Array.isArray(payload.target_ids) || payload.target_ids.length < 1 || payload.target_ids.length > 32 || payload.target_ids.some(x => typeof x !== 'string' || !/^[a-f0-9-]{8,128}$/i.test(x))) {
    throw coded('INVALID_REQUEST', 'target_ids must explicitly list between 1 and 32 authorized CDP target IDs.');
  }
  state.allowed = new Set(payload.target_ids);
  const browser = await connect(endpoint, async browser => {
    for (const context of browser.contexts()) for (const page of context.pages()) {
      const targetId = await pageInfo(page);
      if (targetId && state.allowed.has(targetId)) state.pages.set(targetId, attachPage(page, targetId));
    }
    if ([...state.allowed].some(id => !state.pages.has(id))) throw coded('TARGET_NOT_FOUND', 'One or more explicitly authorized page targets were not found.');
  }, payload);
  return { session_id: state.sessionId, connection_generation: state.generation, ownership: 'borrowed', browser_version: browser.version(), adapter: 'playwright-core-cdp', playwright_version: '1.63.0', authorized_target_ids: [...state.allowed] };
}
async function connect(endpoint, bind, downloads) {
  let browser;
  try { browser = await chromium.connectOverCDP(endpoint, { noDefaults: true, timeout: 5000 }); }
  catch (e) { state.allowed.clear(); throw coded('BROWSER_CONNECT_FAILED', 'Could not attach to the explicitly authorized loopback endpoint.'); }
  state.browser = browser; state.endpoint = endpoint; state.sessionId = random(); state.generation += 1; state.selected = null; state.pages.clear(); clearRefs();
  browser.on('disconnected',()=>{if(state.browser===browser){state.browser=null;state.endpoint=null;state.sessionId=null;state.selected=null;state.pages.clear();state.allowed.clear();clearRefs();state.dialogs.clear();state.generation+=1;core.closeOwned().catch(()=>{});}});
  try { await bind(browser); await surfaces.configureDownloads(downloads); } catch (error) { await closeSession(); throw error; }
  return browser;
}
async function closeSession() {
  if(state.dialogs.size&&!core.isOwned())throw coded('DIALOG_PENDING','Resolve pending browser dialogs before closing the borrowed connection.');
  const browser = state.browser;
  await surfaces.close().catch(error=>{if(!core.isOwned())throw error;});
  state.browser = null; state.endpoint = null; state.sessionId = null; state.selected = null; state.pages.clear(); clearRefs(); state.allowed.clear(); state.dialogs.clear(); state.generation += 1;
  if (browser) await browser.close(); // CDP close disconnects this client; it does not end the browser process.
  const owned = await core.closeOwned(); // Ends Chrome only when the driver started it.
  return { closed: true, ownership: owned ? 'owned' : 'borrowed', connection_generation: state.generation };
}

function cssPath(el) {
  const parts=[]; let node=el;
  while (node && node.nodeType===1 && node!==document.documentElement) {
    let part=node.localName;
    if (node.id) { part += `#${CSS.escape(node.id)}`; parts.unshift(part); break; }
    const parent=node.parentElement;
    if (parent) { const same=[...parent.children].filter(x=>x.localName===node.localName); if (same.length>1) part += `:nth-of-type(${same.indexOf(node)+1})`; }
    parts.unshift(part); node=node.parentElement;
  }
  return parts.join(' > ');
}
const inspectScript = `(includeValues=false) => {
 const visible=e=>{const r=e.getBoundingClientRect(),s=getComputedStyle(e);return r.width>0&&r.height>0&&s.visibility!=='hidden'&&s.display!=='none'};
 const name=e=>{const a=e.getAttribute('aria-label');if(a)return a;const l=e.labels?.[0]?.innerText;if(l)return l.trim();return ((e.isContentEditable||['input','textarea','select'].includes(e.localName)?'':e.innerText)||e.getAttribute('placeholder')||e.getAttribute('title')||'').trim().slice(0,200)};
 const selector='button,a,input,textarea,select,output,[role=button],[role=textbox],[contenteditable=true]';const nodes=[];let visited=0;const visit=root=>{for(const e of root.querySelectorAll('*')){if(++visited>10000||nodes.length>=500)return;if(e.matches(selector)&&visible(e))nodes.push(e);if(e.shadowRoot)visit(e.shadowRoot)}};visit(document);
 const path=e=>{let n=e,segments=[];while(n&&n.nodeType===1){const root=n.getRootNode(),stop=root instanceof ShadowRoot?root:document.documentElement,parts=[];while(n&&n.nodeType===1&&n!==stop){let p=n.localName;if(n.id){p+='#'+CSS.escape(n.id);parts.unshift(p);break}const q=n.parentElement;if(q){const a=[...q.children].filter(x=>x.localName===n.localName);if(a.length>1)p+=':nth-of-type('+(a.indexOf(n)+1)+')'}parts.unshift(p);n=n.parentElement}segments.unshift(parts.join(' > '));if(root instanceof ShadowRoot)n=root.host;else break}return segments};
 return nodes.slice(0,500).map((e,i)=>({path:path(e),tag:e.localName,role:e.getAttribute('role')||({button:'button',a:'link',input:e.type==='submit'?'button':(e.type==='button'?'button':'textbox'),textarea:'textbox',select:'combobox'}[e.localName]||'textbox'),name:name(e),...(includeValues&&e.type!=='password'?{value:('value'in e?e.value:(e.innerText||'')).slice(0,1000)}:{}),secure:e.type==='password',disabled:!!e.disabled,contenteditable:e.getAttribute('contenteditable')==='true',sig:(e.outerHTML.slice(0,500))}));
}`;

function frameID(rec,frame) {let id=rec.frameIds.get(frame);if(!id){id=random();rec.frameIds.set(frame,id);rec.frames.set(id,{frame,generation:rec.documentGeneration});}return id;}
function locatorFor(frame,path) {let locator=frame.locator(path[0]);for(const segment of path.slice(1))locator=locator.locator(segment);return locator;}
function chooseFrame(rec,requested) {if(!requested){const frame=rec.page.mainFrame();return {id:frameID(rec,frame),frame};}const entry=rec.frames.get(requested);if(!entry||entry.generation!==rec.documentGeneration||entry.frame.isDetached())throw coded('STALE_REF','Frame reference is missing or belongs to an earlier document generation.');return {id:requested,frame:entry.frame};}
async function observe(payload = {}) {
  const rec = selectedPage(), page = rec.page;
  const selectedFrame=chooseFrame(rec,payload.frame_id),frame=selectedFrame.frame;
  if(isDeniedHost(frame.url()))throw coded('POLICY_DENIED','Host policy denies observation of this protected frame.');
  const startGeneration = rec.documentGeneration, url = frame.url();
  const rows = await frame.evaluate(`(${inspectScript})(${payload.include_values===true})`);
  if (startGeneration !== rec.documentGeneration || url !== frame.url()) throw coded('STALE_REF', 'The document changed while observation was collected.');
  const snapshotId = random(); clearRefs();
  const elements=[];
  for(const [index,row] of rows.entries()){
    const ref=`${snapshotId}:${index}`,handle=await locatorFor(frame,row.path).elementHandle();
    if(!handle)throw coded('STALE_REF','An observed control disappeared during collection.');
    state.refs.set(ref,{...row,handle,created:Date.now(),generation:startGeneration,targetId:rec.targetId,frameId:selectedFrame.id});
    elements.push({ref,role:row.role,name:row.name,value:row.value,disabled:row.disabled,tag:row.tag});
  }
  if(startGeneration!==rec.documentGeneration||url!==frame.url()){clearRefs();throw coded('STALE_REF','The document changed while references were being bound.');}

  const pageCoverage=await frame.evaluate(()=>({frame_count:document.querySelectorAll('iframe,frame').length,open_shadow_roots:[...document.querySelectorAll('*')].filter(e=>!!e.shadowRoot).length,canvas_count:document.querySelectorAll('canvas').length}));
  const allFrames=rec.page.frames();for(const child of allFrames)frameID(rec,child);
  const unsupported=['closed_shadow_roots_not_inspectable'];if(frame===page.mainFrame()&&pageCoverage.frame_count)unsupported.push('child_frames_require_explicit_selection');if(pageCoverage.canvas_count)unsupported.push('canvas_controls_not_inspectable');
  return {snapshot_id:snapshotId,session_id:state.sessionId,connection_generation:state.generation,target_id:rec.targetId,document_generation:startGeneration,url_origin:origin(url),frame_id:selectedFrame.id,title:await frame.title().catch(()=>''),coverage:{scope:frame===page.mainFrame()?'main_frame_dom':'selected_frame_dom',truncated:rows.length>=500,...pageCoverage,unsupported},elements};
}
async function resolveRef(ref) {
  const saved=state.refs.get(ref); if(!saved||saved.created+120000<Date.now()) throw coded('STALE_REF','Reference is missing or belongs to an expired observation.');
  if(saved.secure)throw coded('SECURE_FIELD','Password fields cannot be read or filled by this adapter.');
  const rec=policyChecked(saved.targetId); if(rec.documentGeneration!==saved.generation) throw coded('STALE_REF','Reference belongs to an earlier document generation.');
  const frameEntry=rec.frames.get(saved.frameId);if(!frameEntry||frameEntry.generation!==saved.generation||frameEntry.frame.isDetached())throw coded('STALE_REF','Reference belongs to a detached or replaced frame.');
  const locator=locatorFor(frameEntry.frame,saved.path),count=await locator.count();
  if(count!==1) throw coded('STALE_REF','The observed element no longer resolves uniquely.');
  if(saved.handle&&!await locator.evaluate((element,original)=>element===original,saved.handle))throw coded('STALE_REF','The observed node was replaced.');
  if(isDeniedHost(frameEntry.frame.url()))throw coded('POLICY_DENIED','Host policy denies this frame.');
  const actual=await locator.evaluate(e=>({tag:e.localName,name:e.getAttribute('aria-label')||e.labels?.[0]?.innerText?.trim()||((e.isContentEditable||['input','textarea','select'].includes(e.localName)?'':e.innerText)||e.getAttribute('placeholder')||e.getAttribute('title')||'').trim().slice(0,200),disabled:!!e.disabled,sig:e.outerHTML.slice(0,500)}));
  if(actual.tag!==saved.tag||actual.name!==saved.name||actual.sig!==saved.sig) throw coded('STALE_REF','The observed element changed since it was inspected.');
  return {rec,locator,saved,frame:frameEntry.frame};
}
async function clickPoint(rec,locator,frame) {
  const box=await locator.boundingBox();
  if(!box||box.width<=0||box.height<=0)throw coded('NOT_ACTIONABLE','The control has no visible bounds.');
  const point={x:box.x+box.width/2,y:box.y+box.height/2};
  const localHit=await locator.evaluate(e=>{
    const r=e.getBoundingClientRect();let h=document.elementFromPoint(r.left+r.width/2,r.top+r.height/2);
    while(h?.shadowRoot){const deeper=h.shadowRoot.elementFromPoint(r.left+r.width/2,r.top+r.height/2);if(!deeper||deeper===h)break;h=deeper;}
    return h===e||e.contains(h);
  });
  if(!localHit)throw coded('NOT_ACTIONABLE','The control is covered at its center.');
  for(let child=frame;child.parentFrame();child=child.parentFrame()){
    const owner=await child.frameElement();
    try {
      const b=await owner.boundingBox();if(!b)throw coded('NOT_ACTIONABLE','A parent frame is hidden.');
      const hit=await owner.evaluate((e,p)=>{
        const r=e.getBoundingClientRect();
        if(Math.abs(r.width-p.width)>1||Math.abs(r.height-p.height)>1)return false;
        let h=document.elementFromPoint(r.left+p.x-p.bx,r.top+p.y-p.by);
        while(h?.shadowRoot){const n=h.shadowRoot.elementFromPoint(r.left+p.x-p.bx,r.top+p.y-p.by);if(!n||n===h)break;h=n;}
        return h===e;
      },{...point,bx:b.x,by:b.y,width:b.width,height:b.height});
      if(!hit)throw coded('NOT_ACTIONABLE','A parent frame is covered or transformed.');
    }finally{await owner.dispose();}
  }
  return point;
}

/** Run one input event while watching for a dialog, which would otherwise hold it up for ever. */
async function dialogLane(rec, task, timeout = 3000) {
  let done = false, error;
  task.then(() => { done = true; }, e => { done = true; error = e; });
  const deadline = Date.now() + timeout;
  while (!done && Date.now() < deadline) {
    const dialog = [...state.dialogs.values()].find(d => d.targetId === rec.targetId);
    if (dialog) return dialog.id;
    await new Promise(r => setTimeout(r, 10));
  }
  if (error) throw error;
  if (!done) throw coded('DISPATCH_UNKNOWN', 'Pointer acknowledgement timed out; do not retry.');
  return null;
}
/** Each mouse method issues one protocol event, with no locator retry loop. Returns a pending dialog id, or null. */
async function mouseClick(rec, point, options) {
  const mouse = rec.page.mouse;
  await mouse.move(point.x, point.y);
  const early = await dialogLane(rec, mouse.down(options));
  // Keep the release alive until the dialog is resolved.
  if (early) { state.dialogs.get(early)?.waiter.then(() => mouse.up(options)).catch(() => {}); return early; }
  return dialogLane(rec, mouse.up(options));
}
const submitName = saved => /^(send|submit|post)(\b|\s)/i.test(saved.name.trim());
/** A page with a destination contract has a safer way to submit, so it must be used. */
const requiresProfile = async (rec, saved) => submitName(saved) && await rec.page.locator('[data-destination-context]').count() > 0;

async function prepareAction(payload) {
  const {rec,locator,saved,frame}=await resolveRef(payload.ref);
  if(!['fill','click','scroll','select'].includes(payload.kind))throw coded('UNSUPPORTED','Supported browser action kinds are fill, click, and scroll.');
  if(saved.secure)throw coded('SECURE_FIELD','Password fields cannot be read or filled by this adapter.');
  if(payload.kind==='fill' && (typeof payload.text!=='string'||payload.text.length>10000||(!['textbox'].includes(saved.role)||saved.tag==='select')))throw coded('NOT_ACTIONABLE','The reference is not a supported editable control or text is invalid.');
  if(payload.kind==='select'&&(saved.tag!=='select'||typeof payload.text!=='string'))throw coded('NOT_ACTIONABLE','Select requires a select element and option value.');
  if(payload.kind==='click') {
    if(await requiresProfile(rec,saved))throw coded('SUBMIT_REQUIRES_PROFILE','Submission controls must use profile.submit with a prepared destination and draft.');
    if(saved.disabled)throw coded('NOT_ACTIONABLE','The observed control is disabled.');
    await clickPoint(rec,locator,frame);
  }
  const consent=payload.kind==='click'?await core.consentForClick(locator,rec):null;
  const token=random();state.preflights.set(token,{kind:payload.kind,ref:payload.ref,targetId:rec.targetId,generation:rec.documentGeneration,consent:consent?.id,created:Date.now()});return {preflight_token:token,expires_in_ms:5000,...(consent?{confirmation:consent}:{})};
}
async function action(payload) {
  if(payload._phase==='prepare')return prepareAction(payload);
  if(payload._phase==='execute') {const pf=state.preflights.get(payload._preflight_token);state.preflights.delete(payload._preflight_token);if(!pf||pf.kind!==payload.kind||pf.ref!==payload.ref||pf.created+5000<Date.now())throw coded('PREFLIGHT_EXPIRED','Action preflight is missing, mismatched, or expired.');const rec=policyChecked(pf.targetId);if(rec.documentGeneration!==pf.generation)throw coded('STALE_REF','Target changed after read-only preflight.');if(pf.consent&&payload._user_confirmed!==pf.consent)throw coded('CONFIRMATION_REQUIRED','This action needs the user\'s approval.');}
  const {rec,locator,saved,frame}=await resolveRef(payload.ref);
  if(payload.kind==='fill') {
    if(typeof payload.text!=='string'||payload.text.length>10000) throw coded('INVALID_REQUEST','fill text must be a string of at most 10000 characters.');
    if(!['textbox','combobox'].includes(saved.role)) throw coded('UNSUPPORTED','The reference is not a supported editable control.');
    await locator.fill(payload.text,{timeout:3000});
    return {dispatched:true,kind:'fill',target_id:rec.targetId,document_generation:rec.documentGeneration};
  }
  if(payload.kind==='select'){if(saved.tag!=='select')throw coded('NOT_ACTIONABLE','The reference is not a select element.');await locator.selectOption(payload.text,{timeout:3000});return {dispatched:true,kind:'select',target_id:rec.targetId};}
  if(payload.kind==='scroll') {
    await locator.evaluate(e=>e.scrollIntoView({block:'center',inline:'nearest',behavior:'instant'}));
    return {dispatched:true,kind:'scroll',target_id:rec.targetId,document_generation:rec.documentGeneration};
  }
  if(payload.kind==='click') {
    if(payload.profileSubmitPermit!==true && await requiresProfile(rec,saved)) throw coded('SUBMIT_REQUIRES_PROFILE','Submission controls must use profile.submit with a prepared destination and draft.');
    if(saved.disabled) throw coded('NOT_ACTIONABLE','The observed control is disabled.');
    const point=await clickPoint(rec,locator,frame);
    const pendingDialog=await mouseClick(rec,point,{button:'left',clickCount:1});
    if(pendingDialog)return {dispatched:true,kind:'click',pending_dialog:pendingDialog,verification:'not_verified'};
    return {dispatched:true,kind:'click',target_id:rec.targetId,document_generation:rec.documentGeneration,verification:'not_verified'};
  }
  throw coded('UNSUPPORTED','Supported browser action kinds are fill, click, and scroll.');
}

const operationsPath=path.join(path.dirname(socketPath),'browser-operations.json');
const keyPath=path.join(path.dirname(socketPath),'browser.key');let draftKey;
async function loadDraftKey(){try{const info=await lstat(keyPath);if(!info.isFile()||info.uid!==process.getuid()||(info.mode&0o077)!==0||info.size!==32)throw new Error('browser fingerprint key must be a private 32-byte regular file');draftKey=await readFile(keyPath)}catch(e){if(e.code!=='ENOENT')throw e;try{await lstat(operationsPath);throw new Error('browser recovery state exists but its fingerprint key is missing; refusing to replace the key')}catch(stateError){if(stateError.code!=='ENOENT')throw stateError}draftKey=randomBytes(32);const f=await open(keyPath,'wx',0o600);try{await f.writeFile(draftKey);await f.sync()}finally{await f.close()}}}
const digestDraft=value=>createHmac('sha256',draftKey).update(value).digest('hex');
async function persistOperations() {
  const serial=[...state.operationResults.entries()].map(([token,o])=>({token,targetId:o.targetId,destination:o.destination,digest:o.digest,profile:o.profile,baselineIDs:o.baselineIDs,submitMode:o.submitMode,expires:o.expires,state:o.state,journalActionID:o.journalActionID,origin:o.origin}));
  const bytes=Buffer.from(JSON.stringify({schema:'macos.driver.browser_operations',version:1,operations:serial}));
  if(bytes.length>262144)throw coded('BROWSER_STATE_LIMIT','Browser recovery state exceeds its size limit.');
  const temp=operationsPath+'.'+random()+'.tmp';const file=await open(temp,'wx',0o600);
  try{await file.writeFile(bytes);await file.sync()}finally{await file.close()}
  await rename(temp,operationsPath);
  const directory=await open(path.dirname(operationsPath),'r');try{await directory.sync()}finally{await directory.close()}
}
async function loadOperations() {
  try {
    const info=await lstat(operationsPath);if(!info.isFile()||info.uid!==process.getuid()||(info.mode&0o077)!==0||info.size>262144)throw new Error('browser recovery state must be a bounded private regular file');
    const data=JSON.parse(await readFile(operationsPath,'utf8'));if(data.schema!=='macos.driver.browser_operations'||data.version!==1||!Array.isArray(data.operations))throw new Error('browser recovery state schema is invalid');
    for(const o of data.operations){if(typeof o.token==='string'&&typeof o.targetId==='string'&&typeof o.destination==='string'&&typeof o.digest==='string')state.operationResults.set(o.token,o)}
  } catch(e) {if(e.code!=='ENOENT')throw e;}
}

const surfaces=createSurfaces({state,coded,selectedPage,policyChecked,attachPage,pageInfo,resolveRef,locatorFor});
const core=createCore({state,coded,random,selectedPage,policyChecked,attachPage,pageInfo,isDeniedHost,clickPoint,dialogLane,mouseClick,connect,stateDirectory:path.dirname(socketPath)});
async function dispatchOperation(request) {
  const {operation,payload={}}=request;
  if(operation==='browser.session.open') return openSession(payload);
  if(operation==='browser.session.status') return {open:!!state.browser,session_id:state.sessionId,connection_generation:state.generation,ownership:state.browser?core.isOwned()?'owned':'borrowed':'none',...(core.isOwned()?{sites:core.siteLabels()}:{}),authorized_target_ids:[...state.allowed],selected_target_id:state.selected,worker_pid:process.pid};
  if(operation==='browser.session.close') return closeSession();
  if(operation==='browser.launch') return core.dispatch(operation,payload);
  if(!state.browser) throw coded('BROWSER_SESSION_CLOSED','Start Chrome with browser.launch, or open an explicitly scoped session, first.');
  if(surfaces.blocked()&&['browser.tabs.activate','browser.action','profile.prepare','profile.submit','browser.files.upload',...coreMutations].includes(operation))throw coded('HANDOFF_PENDING','Complete or cancel the native handoff before browser mutation.');
  if(operation==='browser.handoff.prepare') await core.focusOff(state.pages.get(state.selected)); // The handoff checks the real focus.
  const extension=await surfaces.dispatch(operation,{...payload,_request_id:request.request_id});if(extension!==undefined)return extension;
  if(operation==='browser.frames.list'){const rec=selectedPage();return rec.page.frames().map(frame=>({frame_id:frameID(rec,frame),parent_frame_id:frame.parentFrame()?frameID(rec,frame.parentFrame()):null,url_origin:isDeniedHost(frame.url())?null:origin(frame.url()),policy:isDeniedHost(frame.url())?'denied':'unknown',main:frame===rec.page.mainFrame()}));}
  if(operation==='browser.tabs.list') return Promise.all([...state.pages.entries()].map(async ([targetId,p])=>{
    const url=p.page.url();
    return isDeniedHost(url)?{target_id:targetId,selected:targetId===state.selected,policy:'denied'}:{target_id:targetId,url_origin:origin(url),title:await p.page.title().catch(()=>''),selected:targetId===state.selected,policy:'unknown'};
  }));
  if(operation==='browser.tabs.select') { if(typeof payload.target_id!=='string')throw coded('INVALID_REQUEST','target_id is required.'); const p=allowedPage(payload.target_id); if(isDeniedHost(p.page.url()))throw coded('POLICY_DENIED','Host policy denies browser interaction with this protected service.'); state.selected=payload.target_id; return {selected_target_id:payload.target_id,url_origin:new URL(p.page.url()).origin}; }
  if([...state.dialogs.values()].some(d=>d.targetId===state.selected)&&['browser.observe','browser.action','browser.navigate','profile.prepare','profile.submit'].includes(operation))throw coded('DIALOG_PENDING','Resolve the pending dialog before inspecting or acting.');
  const answer=await core.dispatch(operation,payload);if(answer!==undefined)return answer;
  if(operation==='browser.observe') return observe(payload);
  if(operation==='browser.action') return action(payload);
  if(operation==='browser.dialog.list') return [...state.dialogs.values()].map(d=>({dialog_id:d.id,target_id:d.targetId,type:d.type,message:d.message}));
  if(operation==='browser.dialog.handle') {const d=state.dialogs.get(payload.dialog_id);if(!d)throw coded('DIALOG_NOT_FOUND','Pending dialog was not found.');policyChecked(d.targetId);if(!['accept','dismiss'].includes(payload.decision))throw coded('INVALID_REQUEST','decision must be accept or dismiss.');if(payload._phase==='prepare'){const consent=payload.decision==='accept'?core.consentForDialog(d,policyChecked(d.targetId)):null,token=random();state.preflights.set(token,{kind:'dialog',dialog:d.id,consent:consent?.id,created:Date.now()});return {preflight_token:token,parent_action_id:d.parentActionID,...(consent?{confirmation:consent}:{})};}const pf=state.preflights.get(payload._preflight_token);state.preflights.delete(payload._preflight_token);if(!pf||pf.dialog!==d.id||pf.created+5000<Date.now())throw coded('PREFLIGHT_EXPIRED','Dialog permit expired.');if(pf.consent&&payload._user_confirmed!==pf.consent)throw coded('CONFIRMATION_REQUIRED','This answer needs the user\'s approval.');if(payload.decision==='accept')await d.dialog.accept(payload.prompt_text);else await d.dialog.dismiss();state.dialogs.delete(d.id);d.release();return {handled:true,dialog_id:d.id,decision:payload.decision};}
  if(operation.startsWith('profile.')) return profileOperation(operation,payload);
  throw coded('UNSUPPORTED','Browser operation is not implemented.');
}
function isDeniedHost(value) {
  try { const host=new URL(value).hostname.toLowerCase(); return host==='chatgpt.com'||host.endsWith('.chatgpt.com')||host==='chat.openai.com'||host.endsWith('.chat.openai.com')||host==='codex.com'||host.endsWith('.codex.com'); }
  catch { return false; }
}
async function stableReceiptIDs(page) {const read=()=>page.locator('[data-acceptance-id]').evaluateAll(nodes=>nodes.map(e=>e.getAttribute('data-acceptance-id')).filter(Boolean));const first=await read();await new Promise(r=>setTimeout(r,300));const second=await read();if(JSON.stringify(first)!==JSON.stringify(second))throw coded('ACCEPTANCE_VIEW_UNSTABLE','Public acceptance evidence changed during preflight; observe again before preparing.');return second;}
async function faultCut(point){
  if(process.env.MACOS_DRIVER_BROWSER_FAULT!==point)return;
  try{const f=await open(path.join(path.dirname(socketPath),'browser-fault-fired'),'wx',0o600);await f.sync();await f.close();process.kill(process.pid,'SIGKILL');await new Promise(()=>{});}catch(e){if(e.code!=='EEXIST')throw e;}
}
async function profileOperation(operation,payload) {
  if(operation==='profile.bindJournal') {const op=state.operationResults.get(payload.prepare_token);if(!op||op.state!=='prepared')throw coded('PREPARE_EXPIRED','Prepare token is missing or used.');op.journalActionID=payload.action_id;op.state='bound';await persistOperations();return {bound:true};}
  if(operation==='profile.inspect') return observe();
  if(operation==='profile.prepare') {
    if(typeof payload.ref!=='string'||typeof payload.text!=='string'||payload.text.length>10000||typeof payload.destination!=='string'||!payload.destination||!['button'].includes(payload.submit_mode)||!['native-form@1','rich-composer@1'].includes(payload.profile)) throw coded('INVALID_REQUEST','prepare requires ref, bounded text, destination, and submit_mode=button.');
    if(payload._phase==='prepare') {
      const {rec,locator,saved}=await resolveRef(payload.ref);if([...state.operationResults.values()].some(o=>o.targetId===rec.targetId&&o.destination===payload.destination&&['bound','dispatch_possible','submitted_unknown'].includes(o.state)))throw coded('OPERATION_PENDING','Reconcile the pending destination operation before preparing another draft.');if(!['textbox'].includes(saved.role)||saved.frameId!==frameID(rec,rec.page.mainFrame()))throw coded('UNSUPPORTED','Form profiles currently require a main-frame text control.');
      const actualProfile=saved.contenteditable?'rich-composer@1':'native-form@1';if(payload.profile!==actualProfile)throw coded('PROFILE_MISMATCH','Requested profile does not match the observed editor type.');
      const destinations=rec.page.locator('[data-destination-context]');if(await destinations.count()!==1)throw coded('PROFILE_UNQUALIFIED','The page has no unique qualified destination context.');
      if(await destinations.inputValue()!==payload.destination)throw coded('DESTINATION_MISMATCH','The selected destination differs from the requested destination.');
      const current=await locator.inputValue().catch(()=>locator.innerText());if(current&&!payload.allow_replace)throw coded('DRAFT_EXISTS','An existing draft is present; explicit allow_replace is required.');const baselineIDs=await stableReceiptIDs(rec.page);
      const token=random();state.preflights.set(token,{kind:'profile.prepare',ref:payload.ref,targetId:rec.targetId,generation:rec.documentGeneration,text:payload.text,destination:payload.destination,profile:payload.profile,baselineIDs,allowReplace:!!payload.allow_replace,currentDigest:digestDraft(current),created:Date.now()});return {preflight_token:token,expires_in_ms:5000};
    }
    const pf=state.preflights.get(payload._preflight_token);state.preflights.delete(payload._preflight_token);if(payload._phase!=='execute'||!pf||pf.kind!=='profile.prepare'||pf.created+5000<Date.now())throw coded('PREFLIGHT_EXPIRED','Profile preparation preflight is missing or expired.');
    const {rec,locator,saved}=await resolveRef(payload.ref);if(rec.targetId!==pf.targetId||rec.documentGeneration!==pf.generation||payload.text!==pf.text||payload.destination!==pf.destination||payload.profile!==pf.profile)throw coded('STALE_REF','Profile preparation inputs changed after preflight.');
    if(!['textbox'].includes(saved.role)||saved.frameId!==frameID(rec,rec.page.mainFrame())||((saved.contenteditable?'rich-composer@1':'native-form@1')!==payload.profile))throw coded('PROFILE_MISMATCH','Requested profile does not match the observed editor type.');
    if(JSON.stringify(await stableReceiptIDs(rec.page))!==JSON.stringify(pf.baselineIDs))throw coded('ACCEPTANCE_VIEW_CHANGED','Public acceptance evidence changed after prepare preflight.');
    const destinations=rec.page.locator('[data-destination-context]');
    if(await destinations.count()!==1)throw coded('PROFILE_UNQUALIFIED','The page has no unique qualified destination context.');
    const currentDestination=await destinations.inputValue();
    if(currentDestination!==payload.destination)throw coded('DESTINATION_MISMATCH','The selected destination differs from the requested destination.');
    const current=await locator.inputValue().catch(()=>locator.innerText());
    if(digestDraft(current)!==pf.currentDigest)throw coded('DRAFT_CONFLICT','The draft changed after preparation preflight.');
    if(current && !payload.allow_replace) throw coded('DRAFT_EXISTS','An existing draft is present; explicit allow_replace is required.');
    const digest=digestDraft(payload.text);
    const token=random(); state.operationResults.set(token,{targetId:rec.targetId,generation:rec.documentGeneration,ref:payload.ref,digest,destination:payload.destination,profile:payload.profile,baselineIDs:pf.baselineIDs,submitMode:payload.submit_mode,expires:Date.now()+60_000,state:'prepared',origin:new URL(rec.page.url()).origin});
    await action({kind:'fill',ref:payload.ref,text:payload.text});
    const filled=await locator.inputValue().catch(()=>locator.innerText());if(digestDraft(filled)!==digest)throw coded('DRAFT_CONFLICT','The editor did not retain the requested draft.');
    await persistOperations();
    return {prepare_token:token,profile:payload.profile,draft_digest:digest,destination:payload.destination,submit_mode:'button',document_generation:rec.documentGeneration,expires_in_ms:60_000,filled:true};
  }
  if(operation==='profile.submit') {
    if(payload._phase==='prepare') {
      await faultCut('before_intent');
      const op=state.operationResults.get(payload.prepare_token);if(!op||!['prepared','bound'].includes(op.state)||op.expires<Date.now())throw coded('PREPARE_EXPIRED','Prepare token is missing, used, or expired.');
      const rec=policyChecked(op.targetId);if(rec.documentGeneration!==op.generation)throw coded('STALE_REF','Target generation changed after prepare.');
      const destinations=rec.page.locator('[data-destination-context]');if(await destinations.count()!==1||await destinations.inputValue()!==op.destination)throw coded('DESTINATION_MISMATCH','The destination changed after prepare.');
      const draft=state.refs.get(op.ref);if(!draft)throw coded('STALE_REF','Draft reference is unavailable.');const frame=rec.frames.get(draft.frameId)?.frame;if(!frame)throw coded('STALE_REF','Draft frame is unavailable.');const field=locatorFor(frame,draft.path);const current=await field.inputValue().catch(()=>field.innerText());if(digestDraft(current)!==op.digest)throw coded('DRAFT_CONFLICT','Draft changed after prepare.');
      if(JSON.stringify(await stableReceiptIDs(rec.page))!==JSON.stringify(op.baselineIDs))throw coded('ACCEPTANCE_CHANGED','Acceptance evidence changed after draft preparation; reconcile before sending.');const buttons=rec.page.getByRole('button',{name:op.profile==='native-form@1'?/submit native form/i:/submit fixture message|send/i});if(await buttons.count()!==1||!(await buttons.isEnabled()))throw coded('DESTINATION_OR_CONTROL_AMBIGUOUS','Exactly one enabled submit button is required.');
      const token=random();state.preflights.set(token,{kind:'profile.submit',prepareToken:payload.prepare_token,targetId:rec.targetId,generation:rec.documentGeneration,created:Date.now()});return {preflight_token:token,expires_in_ms:5000};
    }
    const pf=state.preflights.get(payload._preflight_token);state.preflights.delete(payload._preflight_token);if(payload._phase!=='execute'||!pf||pf.kind!=='profile.submit'||pf.prepareToken!==payload.prepare_token||pf.created+5000<Date.now())throw coded('PREFLIGHT_EXPIRED','Submission preflight is missing, mismatched, or expired.');
    const op=state.operationResults.get(payload.prepare_token); if(!op||!['prepared','bound'].includes(op.state)||op.expires<Date.now())throw coded('PREPARE_EXPIRED','Prepare token is missing, used, or expired.');
    op.journalActionID=payload._journal_action_id||op.journalActionID;op.state='dispatch_possible';await persistOperations();
    const rec=policyChecked(op.targetId); if(rec.documentGeneration!==op.generation)throw coded('STALE_REF','Target generation changed after prepare.');
    const destinations=rec.page.locator('[data-destination-context]');
    if(await destinations.count()!==1||await destinations.inputValue()!==op.destination)throw coded('DESTINATION_MISMATCH','The destination changed after prepare.');
    const draft=state.refs.get(op.ref),frame=draft&&rec.frames.get(draft.frameId)?.frame;if(!draft||!frame)throw coded('STALE_REF','Draft reference is unavailable.');const locator=locatorFor(frame,draft.path);
    const value=await locator.inputValue().catch(()=>locator.innerText());
    if(digestDraft(value)!==op.digest)throw coded('DRAFT_CONFLICT','Draft changed after prepare.');
    if(JSON.stringify(await stableReceiptIDs(rec.page))!==JSON.stringify(op.baselineIDs))throw coded('ACCEPTANCE_CHANGED','Acceptance evidence changed before dispatch.');const buttons=rec.page.getByRole('button',{name:op.profile==='native-form@1'?/submit native form/i:/submit fixture message|send/i});
    if(await buttons.count()!==1||!(await buttons.isEnabled()))throw coded('DESTINATION_OR_CONTROL_AMBIGUOUS','Exactly one enabled submit button is required.');
    const bRef=`${random()}:submit`;const domInfo=await buttons.evaluate(e=>({path:[(()=>{const parts=[];let n=e;while(n&&n.nodeType===1&&n!==document.documentElement){let p=n.localName;if(n.id){p+='#'+CSS.escape(n.id);parts.unshift(p);break}const q=n.parentElement;if(q){const a=[...q.children].filter(x=>x.localName===n.localName);if(a.length>1)p+=':nth-of-type('+(a.indexOf(n)+1)+')'}parts.unshift(p);n=n.parentElement}return parts.join(' > ')})()],tag:e.localName,name:e.getAttribute('aria-label')||e.innerText.trim(),sig:e.outerHTML.slice(0,500),role:'button'}));state.refs.set(bRef,{...domInfo,generation:rec.documentGeneration,targetId:rec.targetId,frameId:frameID(rec,rec.page.mainFrame()),handle:await buttons.elementHandle(),created:Date.now()});
    op.state='dispatch_possible';
    await faultCut('before_input');
    const result=await action({kind:'click',ref:bRef,profileSubmitPermit:true}); await faultCut('after_input');op.state='submitted_unknown';await persistOperations();await faultCut('before_response');
    return {state:'dispatch_possible',...result,profile:op.profile,acceptance:'not_verified',destination:op.destination};
  }
  if(operation==='profile.reconcile') {
    const op=state.operationResults.get(payload.prepare_token); if(!op)throw coded('UNKNOWN_OPERATION','Prepare token is not known in this session.');
    const rec=policyChecked(op.targetId);if(new URL(rec.page.url()).origin!==op.origin)return {state:'unknown',reason:'app_origin_changed'};const destination=rec.page.locator('[data-destination-context]');if(await destination.count()!==1||await destination.inputValue()!==op.destination)return {state:'unknown',reason:'destination_changed'};
    const evidence=await rec.page.locator('[data-acceptance-id]').evaluateAll(nodes=>nodes.map(e=>({id:e.getAttribute('data-acceptance-id'),destination:e.getAttribute('data-destination'),text:e.innerText}))).catch(()=>[]);
    const matches=evidence.filter(x=>!op.baselineIDs.includes(x.id)&&x.destination===op.destination&&digestDraft(x.text)===op.digest);
    if(matches.length===1){const matched=matches[0];op.state='accepted';await persistOperations();return {state:'accepted',acceptance_id:matched.id,destination:matched.destination,journal_action_id:op.journalActionID};}
    return {state:op.state==='prepared'?'prepared':'unknown',reason:matches.length?'ambiguous_new_acceptance_receipts':'no_new_public_acceptance_receipt'};
  }
  throw coded('UNSUPPORTED','Supported profile operations are inspect, prepare, submit, and reconcile.');
}

const mutationOperations=new Set(['browser.tabs.activate','browser.action','browser.dialog.handle','browser.files.upload','profile.prepare','profile.submit',...coreMutations]);
function payloadFingerprint(payload){const clean=Object.fromEntries(Object.entries(payload).filter(([k])=>!k.startsWith('_')).sort(([a],[b])=>a.localeCompare(b)));return digestDraft(JSON.stringify(clean));}
async function dispatch(request){
  if(!mutationOperations.has(request.operation))return dispatchOperation(request);
  const payload=request.payload;
  if(payload._phase==='prepare'){
    const result=await dispatchOperation(request),permit=state.preflights.get(result.preflight_token);
    if(!permit)throw coded('PREFLIGHT_FAILED','Mutation did not prepare a permit.');
    permit.fingerprint=payloadFingerprint(payload);permit.operation=request.operation;permit.session=state.sessionId;
    return result;
  }
  const permit=state.preflights.get(payload._preflight_token);
  if(payload._phase!=='execute'||!permit||permit.session!==state.sessionId||permit.operation!==request.operation||permit.fingerprint!==payloadFingerprint(payload))throw coded('PREFLIGHT_EXPIRED','Mutation permit does not bind these inputs and this connection.');
  const target=state.refs.get(payload.ref)?.targetId||state.operationResults.get(payload.prepare_token)?.targetId||payload.target_id||state.selected;
  const rec=state.pages.get(target);if(rec&&payload._journal_action_id){rec.lastActionID=payload._journal_action_id;rec.lastApproved=request.operation==='profile.submit'||!!payload._user_confirmed;}
  return dispatchOperation(request);
}

async function requestLine(line) {
  let id,operation;
  try { const req=JSON.parse(line); id=req.request_id; operation=req.operation; if(!id||typeof req.operation!=='string'||!req.payload||typeof req.payload!=='object')throw coded('INVALID_REQUEST','Request requires request_id, operation, and payload.'); const result=await dispatch(req); return JSON.stringify({request_id:id,ok:true,result}); }
  catch(e) { return JSON.stringify({request_id:id??null,ok:false,error:{code:e.code||'BROWSER_WORKER_ERROR',message:String(e.message||e).slice(0,2048),...(coreMutations.includes(operation)?{dispatch:e.dispatch||'not_dispatched'}:{})}}); }
}

await mkdir(path.dirname(socketPath),{recursive:true,mode:0o700});
const parent=await lstat(path.dirname(socketPath)); if(!parent.isDirectory()||parent.uid!==process.getuid()||(parent.mode&0o077)!==0)throw new Error('socket parent directory must be private (0700)');
try { const prior=await lstat(socketPath); if(!prior.isSocket()||prior.uid!==process.getuid())throw new Error('refusing to replace a non-owned socket path'); const active=await new Promise(resolve=>{const probe=createConnection(socketPath);let settled=false;const finish=value=>{if(!settled){settled=true;probe.destroy();resolve(value)}};probe.once('connect',()=>finish(true));probe.once('error',()=>finish(false));setTimeout(()=>finish(false),250)});if(active)throw new Error('browser worker already owns the requested socket');await unlink(socketPath); } catch(e) { if(e.code!=='ENOENT')throw e; }
await loadDraftKey();await loadOperations();
const server=net.createServer(socket=>{let buffer='',handled=false;socket.setTimeout(45000,()=>socket.destroy());socket.setEncoding('utf8');socket.on('data',chunk=>{if(handled)return;buffer+=chunk;if(Buffer.byteLength(buffer)>MAX_MESSAGE){socket.end(JSON.stringify({ok:false,error:{code:'REQUEST_TOO_LARGE',message:'request exceeds 1 MiB'}})+'\n');return;}const i=buffer.indexOf('\n');if(i<0)return;const line=buffer.slice(0,i);buffer='';handled=true;requestLine(line).then(reply=>socket.end(reply+'\n'));});});
server.listen(socketPath,()=>chmod(socketPath,0o600));
async function shutdown(){server.close();await closeSession().catch(()=>{});try{await unlink(socketPath)}catch{}process.exit(0)}
process.on('SIGTERM',shutdown);process.on('SIGINT',shutdown);
