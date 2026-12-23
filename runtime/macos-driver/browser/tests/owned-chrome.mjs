import readline from 'node:readline';
import { chromium } from 'playwright-core';
const [executablePath, profile, url, portText] = process.argv.slice(2);
let context;
try {
  const port=Number(portText);
  context=await chromium.launchPersistentContext(profile,{executablePath,headless:process.env.MACOS_DRIVER_HEADED!=='1',timeout:15000,args:[`--remote-debugging-port=${port}`,'--remote-debugging-address=127.0.0.1','--site-per-process',...(process.env.MACOS_DRIVER_NATIVE_HANDOFF==='1'?['--force-renderer-accessibility']:[]),'--no-first-run','--no-default-browser-check']});
  context.on('dialog',()=>{}); // The harness must not auto-dismiss the driver's pending dialogs.
  const page=await context.newPage();await page.goto(url,{waitUntil:'load'});const duplicate=await context.newPage();await duplicate.goto(url,{waitUntil:'load'});
  const cdp=await context.browser().newBrowserCDPSession();const {targetInfos}=await cdp.send('Target.getTargets');await cdp.detach();
  const targetIds=targetInfos.filter(x=>x.type==='page'&&x.url.startsWith(url.split('?')[0])).map(x=>x.targetId);
  process.stdout.write(JSON.stringify({endpoint:`http://127.0.0.1:${port}`,target_ids:targetIds})+'\n');
  const input=readline.createInterface({input:process.stdin});for await(const line of input){if(line==='close')break;}
} catch(e) { process.stdout.write(JSON.stringify({error:String(e.message||e)})+'\n');process.exitCode=1; }
finally { if(context)await context.close().catch(()=>{}); }
