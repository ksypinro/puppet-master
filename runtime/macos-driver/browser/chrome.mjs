// Starts Google Chrome on a profile that belongs to the driver, never the user's own profile.
import { execFile, spawn } from 'node:child_process';
import { access, lstat, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { promisify } from 'node:util';

const run = promisify(execFile);
const pause = ms => new Promise(done => setTimeout(done, ms));
const alive = pid => { try { process.kill(pid, 0); return true; } catch { return false; } };

/** Stop a Chrome left behind by a worker that was killed. Its proxy is gone, so it has no network. */
async function stopLeftover(directory) {
  let pid;
  try { pid = Number(await readFile(path.join(directory, 'driver-chrome.pid'), 'utf8')); } catch { return; }
  if (!Number.isInteger(pid) || pid < 2 || !alive(pid)) return;
  const command = await run('/bin/ps', ['-ww', '-o', 'command=', '-p', String(pid)]).then(result => result.stdout, () => '');
  if (!command.includes(`--user-data-dir=${directory}`)) return;
  process.kill(pid, 'SIGTERM');
  for (let i = 0; i < 40 && alive(pid); i++) await pause(50);
  if (alive(pid)) process.kill(pid, 'SIGKILL');
}

export async function launchChrome({ stateDirectory, profile, headless, proxyPort, coded }) {
  const executable = process.env.MACOS_DRIVER_CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
  if (!path.isAbsolute(executable) || !await access(executable).then(() => true, () => false)) throw coded('CHROME_NOT_FOUND', 'Google Chrome is not installed in Applications.');
  const root = path.join(stateDirectory, 'browser-profiles'), directory = path.join(root, profile);
  await mkdir(directory, { recursive: true, mode: 0o700 });
  for (const item of [root, directory]) {
    const info = await lstat(item);
    if (!info.isDirectory() || info.uid !== process.getuid() || info.mode & 0o077) throw coded('PROFILE_NOT_PRIVATE', 'The driver profile folder must be private to the current user.');
  }
  await stopLeftover(directory);
  const portFile = path.join(directory, 'DevToolsActivePort'), pidFile = path.join(directory, 'driver-chrome.pid');
  await rm(portFile, { force: true });
  const child = spawn(executable, [
    `--user-data-dir=${directory}`, '--remote-debugging-port=0', '--no-first-run', '--no-default-browser-check',
    `--proxy-server=http://127.0.0.1:${proxyPort}`, '--proxy-bypass-list=<-loopback>',
    // WebRTC would otherwise send data around the proxy.
    '--force-webrtc-ip-handling-policy=disable_non_proxied_udp', '--webrtc-ip-handling-policy=disable_non_proxied_udp',
    // Chrome stops drawing a page, and slows its timers, when its window is covered or on another space.
    '--disable-backgrounding-occluded-windows', '--disable-renderer-backgrounding', '--disable-background-timer-throttling',
    ...(headless ? ['--headless=new', '--window-size=1280,900'] : []), 'about:blank',
  ], { stdio: 'ignore' });
  let exited = false;
  child.once('exit', () => { exited = true; }); child.once('error', () => { exited = true; });
  const stop = async () => {
    if (!exited) child.kill('SIGTERM');
    for (let i = 0; i < 80 && !exited; i++) await pause(50);
    if (!exited) child.kill('SIGKILL');
    await rm(pidFile, { force: true });
  };
  for (let i = 0; i < 160 && !exited; i++) {
    const text = await readFile(portFile, 'utf8').catch(() => '');
    const found = /^(\d+)\n(\/devtools\/browser\/\S+)/.exec(text);
    if (found) {
      await writeFile(pidFile, String(child.pid), { mode: 0o600 });
      return { endpoint: `ws://127.0.0.1:${found[1]}${found[2]}`, pid: child.pid, stop };
    }
    await pause(50);
  }
  await stop();
  throw coded('CHROME_START_FAILED', 'Chrome did not start. Another Chrome may be using this driver profile.');
}
