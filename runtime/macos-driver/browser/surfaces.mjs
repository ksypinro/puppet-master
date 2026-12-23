import {constants} from 'node:fs';
import {open,realpath,lstat,mkdtemp,rm} from 'node:fs/promises';
import path from 'node:path';
import {createHash,randomUUID} from 'node:crypto';

export function createSurfaces(api) {
  const {state,coded,selectedPage,policyChecked,attachPage,pageInfo,resolveRef,locatorFor}=api;
  const popups=new Map(),downloads=new Map(),downloadProgress=new Map(),handoffs=new Map(),waits=new Map();
  let downloadSession,downloadRoot;
  const hash=b=>createHash('sha256').update(b).digest('hex');
  async function privateRoot(root){
    if(!path.isAbsolute(root)||await realpath(root)!==path.resolve(root))throw coded('FILE_SCOPE_DENIED','The file root must be an absolute path without symlinks.');
    const info=await lstat(root);if(!info.isDirectory()||info.uid!==process.getuid()||(info.mode&0o077))throw coded('FILE_SCOPE_DENIED','The file root must be a private directory owned by the current user.');
  }
  async function configureDownloads(payload){
    if(!payload.download_dir)return;
    await privateRoot(payload.download_dir);
    if(payload.download_scope!=='default_context'||payload.prior_download_behavior!=='default')throw coded('DOWNLOAD_SCOPE_REQUIRED','Download capture requires explicit default-context scope and a default prior behavior.');
    downloadRoot=payload.download_dir;downloadSession=await state.browser.newBrowserCDPSession();
    downloadSession.on('Browser.downloadWillBegin',async event=>{
      try {
      let targetId;
      for(const [id,rec] of state.pages){
        const session=await rec.page.context().newCDPSession(rec.page);
        try{const {frameTree}=await session.send('Page.getFrameTree');const contains=t=>t.frame.id===event.frameId||(t.childFrames||[]).some(contains);if(contains(frameTree))targetId=id;}finally{await session.detach();}
        if(targetId)break;
      }
      if(targetId)downloads.set(event.guid,{targetId,session:state.sessionId,name:path.basename(event.suggestedFilename),source:path.join(downloadRoot,event.guid),complete:downloadProgress.get(event.guid)==='completed',cancelled:downloadProgress.get(event.guid)==='canceled'});
      }catch{/* Closed or detached pages cannot authorize a download. */}
    });
    downloadSession.on('Browser.downloadProgress',event=>{
      const update=()=>{const d=downloads.get(event.guid);if(d){d.complete=event.state==='completed';d.cancelled=event.state==='canceled';return true}return false};
      downloadProgress.set(event.guid,event.state);update();
    });
    await downloadSession.send('Browser.setDownloadBehavior',{behavior:'allowAndName',downloadPath:downloadRoot,eventsEnabled:true});
  }
  async function close(){if(downloadSession){try{await downloadSession.send('Browser.setDownloadBehavior',{behavior:'default',eventsEnabled:false});}finally{await downloadSession.detach().catch(()=>{});downloadSession=null;downloadRoot=null;}}popups.clear();downloads.clear();downloadProgress.clear();handoffs.clear();}
  function watch(page,targetId){
    page.on('popup',async popup=>{try{const id=await pageInfo(popup);if(state.allowed.has(targetId))popups.set(id,{page:popup,targetId:id,opener:targetId,session:state.sessionId});}catch{}});

  }
  function blocked(){return [...handoffs.values()].some(h=>h.session_id===state.sessionId&&!h.completed);}
  async function dispatch(operation,payload){
    if(operation==='browser.tabs.activate'){
      const rec=policyChecked(payload.target_id);
      if(payload._phase==='prepare'){const token=randomUUID();state.preflights.set(token,{kind:operation,targetId:rec.targetId,created:Date.now()});return {preflight_token:token};}
      const permit=state.preflights.get(payload._preflight_token);state.preflights.delete(payload._preflight_token);
      if(!permit||permit.targetId!==rec.targetId||permit.created+5000<Date.now())throw coded('PREFLIGHT_EXPIRED','Activation permit expired.');
      await rec.page.bringToFront();state.selected=rec.targetId;return {activated_target_id:rec.targetId};
    }
    if(operation==='browser.popups.list')return [...popups.values()].filter(p=>p.session===state.sessionId&&state.allowed.has(p.opener)&&!p.page.isClosed()).map(p=>({target_id:p.targetId,opener_target_id:p.opener,authorized:state.allowed.has(p.targetId)}));
    if(operation==='browser.popups.authorize'){
      const p=popups.get(payload.target_id);if(!p||p.session!==state.sessionId||p.opener!==payload.opener_target_id||p.page.isClosed())throw coded('SCOPE_DENIED','The requested popup is not a live child of the authorized opener.');
      policyChecked(p.opener);if(state.allowed.size>=32)throw coded('SCOPE_LIMIT','The session has reached its target limit.');
      state.allowed.add(p.targetId);if(!state.pages.has(p.targetId))state.pages.set(p.targetId,attachPage(p.page,p.targetId));
      policyChecked(p.targetId);return {authorized_target_id:p.targetId,opener_target_id:p.opener};
    }
    if(operation==='browser.cancel'){const wait=waits.get(payload.request_id);if(wait)wait.cancelled=true;return {cancelled:!!wait,scope:'read_only_wait',input_replay:false};}
    if(operation==='browser.wait'){
      const {rec,saved,frame}=await resolveRef(payload.ref),generation=rec.documentGeneration;
      const locator=locatorFor(frame,saved.path),deadline=Date.now()+payload.timeout_ms;
      const control={cancelled:false};waits.set(payload._request_id,control);
      try { do {
        if(control.cancelled)throw coded('CANCELLED','The read-only wait was cancelled.');
        if(rec.documentGeneration!==generation||frame.isDetached())throw coded('STALE_REF','The document changed while waiting.');
        const matched=payload.predicate==='visible'?await locator.isVisible():payload.predicate==='enabled'?await locator.isEnabled():await locator.inputValue().catch(()=>locator.innerText())===payload.value;
        if(matched)return {matched:true,predicate:payload.predicate,target_id:rec.targetId,document_generation:generation};
        await new Promise(r=>setTimeout(r,50));
      }while(Date.now()<deadline);
      return {matched:false,predicate:payload.predicate,reason:'timeout'};
      }finally{waits.delete(payload._request_id);}
    }
    if(operation==='browser.files.upload'){
      if(payload._phase==='prepare'){
        const {rec,locator}=await resolveRef(payload.ref);
        if(!await locator.evaluate(e=>e.localName==='input'&&e.type==='file'&&!e.disabled))throw coded('NOT_FILE_INPUT','Select an enabled file input.');
        await privateRoot(payload.source_root);
        const source=path.resolve(payload.path);if(!source.startsWith(path.resolve(payload.source_root)+path.sep)||await realpath(source)!==source)throw coded('FILE_SCOPE_DENIED','The file is outside the authorized root or traverses a symlink.');
        const file=await open(source,constants.O_RDONLY|constants.O_NOFOLLOW);let buffer;
        try{const stat=await file.stat();if(!stat.isFile()||stat.size>10_485_760)throw coded('FILE_SCOPE_DENIED','Upload requires a regular file no larger than 10 MiB.');buffer=await file.readFile();}finally{await file.close();}
        if(hash(buffer)!==payload.sha256)throw coded('FILE_HASH_MISMATCH','The selected upload does not match the authorized content hash.');
        const token=randomUUID();state.preflights.set(token,{kind:operation,ref:payload.ref,targetId:rec.targetId,generation:rec.documentGeneration,buffer,name:path.basename(source),digest:payload.sha256,created:Date.now()});return {preflight_token:token};
      }
      const p=state.preflights.get(payload._preflight_token);state.preflights.delete(payload._preflight_token);
      if(!p||p.kind!==operation||p.ref!==payload.ref||p.created+5000<Date.now())throw coded('PREFLIGHT_EXPIRED','The upload permit expired.');
      const {rec,locator}=await resolveRef(payload.ref);if(rec.documentGeneration!==p.generation||rec.targetId!==p.targetId)throw coded('STALE_REF','Upload target changed.');
      await locator.setInputFiles({name:p.name,mimeType:'application/octet-stream',buffer:p.buffer},{timeout:3000});
      return {dispatched:true,method:'file_input',sha256:p.digest,size_bytes:p.buffer.length,target_id:rec.targetId};
    }
    if(operation==='browser.downloads.list')return [...downloads.entries()].filter(([,d])=>d.session===state.sessionId&&state.allowed.has(d.targetId)).map(([id,d])=>({download_id:id,target_id:d.targetId,suggested_name:d.name,complete:d.complete,cancelled:!!d.cancelled}));
    if(operation==='browser.downloads.save'){
      const d=downloads.get(payload.download_id);if(!d||d.session!==state.sessionId)throw coded('DOWNLOAD_NOT_FOUND','Download reference expired.');policyChecked(d.targetId);
      await privateRoot(payload.output_dir);if(path.basename(payload.filename)!==payload.filename||['.','..'].includes(payload.filename))throw coded('FILE_SCOPE_DENIED','A plain destination filename is required.');
      const target=path.join(payload.output_dir,payload.filename);
      if(!d.complete||d.cancelled)throw coded('DOWNLOAD_PENDING','Download has not completed successfully.');
      const tmp=await mkdtemp(path.join(payload.output_dir,'.download-'));
      try{
        const input=await open(d.source,constants.O_RDONLY|constants.O_NOFOLLOW);let bytes;try{const info=await input.stat();if(!info.isFile()||info.size>10_485_760)throw coded('FILE_TOO_LARGE','Download exceeds the regular-file size limit.');bytes=await input.readFile();}finally{await input.close();}
        if(bytes.length>10_485_760)throw coded('FILE_TOO_LARGE','Download exceeds the 10 MiB evidence limit.');
        const file=await open(target,'wx',0o600);try{await file.writeFile(bytes);await file.sync();}finally{await file.close();}
        return {artifact_id:randomUUID(),path:target,sha256:hash(bytes),size_bytes:bytes.length,target_id:d.targetId,session_id:state.sessionId,ownership:'created_output'};
      }finally{await rm(tmp,{recursive:true,force:true});}
    }
    if(operation==='browser.handoff.prepare'){
      const rec=selectedPage();if(blocked())throw coded('HANDOFF_PENDING','Complete the current native handoff first.');
      if(!await rec.page.evaluate(()=>document.visibilityState==='visible'&&document.hasFocus()))throw coded('NATIVE_TAB_NOT_ACTIVE','Activate the authorized tab explicitly before native handoff.');
      const cdp=await state.browser.newBrowserCDPSession();let processInfo,window;
      try{processInfo=await cdp.send('SystemInfo.getProcessInfo');window=await cdp.send('Browser.getWindowForTarget',{targetId:rec.targetId});}finally{await cdp.detach();}
      const processes=processInfo.processInfo.filter(p=>p.type==='browser');if(processes.length!==1)throw coded('NATIVE_IDENTITY_UNAVAILABLE','Browser process identity is ambiguous.');
      const token=randomUUID(),record={handoff_token:token,session_id:state.sessionId,target_id:rec.targetId,document_generation:rec.documentGeneration,browser_pid:processes[0].id,bounds:window.bounds,browser_window_id:window.windowId,title:await rec.page.title(),origin:new URL(rec.page.url()).origin,created:Date.now()};
      handoffs.set(token,record);return record;
    }
    if(operation==='browser.handoff.bind'||operation==='browser.handoff.status'){
      const h=handoffs.get(payload.handoff_token);if(!h||h.session_id!==state.sessionId)throw coded('HANDOFF_EXPIRED','Native handoff reference expired.');
      if(operation.endsWith('bind'))h.native_identity=payload.native_identity;
      return h;
    }
    if(operation==='browser.handoff.complete'||operation==='browser.handoff.cancel'){
      const h=handoffs.get(payload.handoff_token);if(!h||h.session_id!==state.sessionId)throw coded('HANDOFF_EXPIRED','Native handoff reference expired.');
      if(operation.endsWith('cancel')){handoffs.delete(h.handoff_token);return {cancelled:true};}
      const rec=policyChecked(h.target_id);if(rec.documentGeneration!==h.document_generation||new URL(rec.page.url()).origin!==h.origin)throw coded('STALE_REF','Browser document changed during native handoff.');
      if(!await rec.page.evaluate(()=>document.visibilityState==='visible'&&document.hasFocus()))throw coded('NATIVE_TAB_NOT_ACTIVE','The authorized browser tab must regain focus before handback.');
      handoffs.delete(h.handoff_token);state.refs.clear();return {completed:true,target_id:rec.targetId,requires_fresh_observation:true};
    }
    return undefined;
  }
  return {watch,dispatch,blocked,configureDownloads,close};
}
