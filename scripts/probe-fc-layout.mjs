import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import http from 'node:http';
import { spawn } from 'node:child_process';
const pub = fs.realpathSync('candidate-public');
const srv = http.createServer((req, res) => {
  let pathname = decodeURIComponent(new URL('http://x' + (req.url.startsWith('/') ? req.url : '/' + req.url)).pathname);
  let f = path.resolve(pub, '.' + pathname);
  if (fs.existsSync(f) && fs.statSync(f).isDirectory()) f = path.join(f, 'index.html');
  if (!fs.existsSync(f)) { res.writeHead(404).end(); return; }
  res.writeHead(200, { 'Content-Type': { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.png': 'image/png', '.webp': 'image/webp', '.svg': 'image/svg+xml' }[path.extname(f)] || 'application/octet-stream' }).end(fs.readFileSync(f));
});
srv.listen(0, '127.0.0.1', async () => {
  const port = srv.address().port;
  const exe = ['C:/Program Files/Google/Chrome/Application/chrome.exe', 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'].find(fs.existsSync);
  const prof = fs.mkdtempSync(path.join(os.tmpdir(), 'probe-'));
  const br = spawn(exe, ['--headless=new', '--disable-gpu', '--remote-debugging-port=0', `--user-data-dir=${prof}`, 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
  br.stderr.on('data', () => { });
  let cdp;
  for (let i = 0; i < 100; i++) { const a = path.join(prof, 'DevToolsActivePort'); if (fs.existsSync(a)) { const p = Number(fs.readFileSync(a, 'utf8').split('\n')[0]); if (p) { cdp = `http://127.0.0.1:${p}`; break; } } await new Promise(r => setTimeout(r, 100)); }
  const targets = await fetch(cdp + '/json/list').then(r => r.json());
  const ws = new WebSocket(targets.find(t => t.type === 'page').webSocketDebuggerUrl);
  let id = 0; const pend = new Map();
  const send = (m, p = {}) => new Promise((res, rej) => { const i = ++id; pend.set(i, { res, rej }); ws.send(JSON.stringify({ id: i, method: m, params: p })); });
  ws.onmessage = e => { const m = JSON.parse(e.data); if (m.id && pend.has(m.id)) pend.get(m.id).res(m.result); };
  await new Promise(r => ws.onopen = r);
  await send('Page.enable'); await send('Runtime.enable');
  await send('Emulation.setDeviceMetricsOverride', { width: 320, height: 780, deviceScaleFactor: 1, mobile: true });
  await send('Page.navigate', { url: `http://127.0.0.1:${port}/forgecast/` });
  await new Promise(r => setTimeout(r, 1800));
  const r = await send('Runtime.evaluate', {
    expression: `(()=>{const fig=document.querySelector('.story-shot');const out=[];let n=fig;for(let i=0;i<6&&n;i++){const cs=getComputedStyle(n);const b=n.getBoundingClientRect();out.push({tag:n.tagName,cls:String(n.className).slice(0,60),display:cs.display,flexDir:cs.flexDirection,alignSelf:cs.alignSelf,alignItems:cs.alignItems,width:cs.width,maxWidth:cs.maxWidth,margin:cs.margin,padL:cs.paddingLeft,padR:cs.paddingRight,left:Math.round(b.left*10)/10,right:Math.round(b.right*10)/10});n=n.parentElement}return out;})()`,
    returnByValue: true
  });
  console.log(JSON.stringify(r.result.value, null, 1));
  br.kill(); srv.close(); process.exit(0);
});
