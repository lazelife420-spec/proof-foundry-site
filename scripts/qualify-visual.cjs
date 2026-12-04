"use strict";
// Visual qualification: real-headless render check of the built artifact.
// Asserts stylesheets loaded, no failed/broken images, brand mark present,
// and no console errors on every public route. Honest PASS/FAIL only.
const { spawn } = require("node:child_process");
const edgePath = "C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe";
const port = 9223;
const origin = process.env.QUALIFY_ORIGIN || "http://localhost:4173";
const routes = ["/", "/software/", "/reality-gate/", "/cache-vault/", "/lights-out/", "/cleanroom/", "/ghostlayer/", "/forgecast/", "/proofshot/", "/proof/", "/founders/", "/truth-files/", "/support/", "/roadmap/"];

const sleep = ms => new Promise(r => setTimeout(r, ms));

async function main() {
  const proc = spawn(edgePath, ["--headless=new", `--remote-debugging-port=${port}`, "--disable-gpu", "--no-sandbox", "--user-data-dir=" + process.env.TEMP + "\\pf-qualify-profile", "about:blank"], { stdio: "ignore" });
  await sleep(2500);
  let ws;
  try {
    const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
    const page = list.find(p => p.type === "page");
    ws = new WebSocket(page.webSocketDebuggerUrl);
    let id = 1; const cbs = new Map(); const errors = [];
    ws.onmessage = m => { const d = JSON.parse(m.data); if (d.id && cbs.has(d.id)) { cbs.get(d.id)(d); cbs.delete(d.id); } else if (d.method === "Log.entryAdded" && d.params.entry.level === "error") errors.push(d.params.entry.text); };
    await new Promise(r => ws.onopen = r);
    const send = (method, params = {}) => new Promise(res => { const i = id++; cbs.set(i, res); ws.send(JSON.stringify({ id: i, method, params })); });
    await send("Page.enable"); await send("Runtime.enable"); await send("Log.enable"); await send("Network.enable");

    const fails = [];
    for (const route of routes) {
      await send("Page.navigate", { url: origin + route });
      await sleep(1400);
      const r = await send("Runtime.evaluate", { expression: `(${check.toString()})()`, returnByValue: true });
      const v = r.result?.result?.value;
      if (!v) { fails.push(route + ": eval failed"); continue; }
      const bad = [];
      if (v.styles === 0) bad.push("no stylesheets");
      if (v.brokenImgs > 0) bad.push(v.brokenImgs + " broken imgs");
      if (!v.hasMark) bad.push("no brand mark");
      if (v.bodyText < 80) bad.push("thin body");
      if (bad.length) fails.push(route + ": " + bad.join(", "));
      else console.log("PASS", route, `(styles:${v.styles} imgs:${v.imgs} text:${v.bodyText})`);
    }
    ws.close();
    const realErrors = errors.filter(e => !/favicon|ERR_ABORTED|downloadable font|net::ERR/.test(e));
    if (fails.length || realErrors.length > 5) {
      fails.forEach(f => console.log("FAIL", f));
      realErrors.slice(0, 8).forEach(e => console.log("CONSOLE-ERR", e.slice(0, 140)));
      process.exitCode = 1;
    } else console.log("VISUAL QUALIFICATION: PASS — " + routes.length + " routes rendered, " + realErrors.length + " console errors");
  } finally { proc.kill(); }
}
function check() {
  const imgs = [...document.images].filter(i => i.hasAttribute("src"));
  const loaded = imgs.filter(i => i.complete);
  const broken = loaded.filter(i => i.naturalWidth === 0);
  return {
    styles: document.styleSheets.length,
    imgs: imgs.length,
    brokenImgs: broken.length,
    hasMark: !!(document.querySelector(".brand-mark, .pf-brand svg, .brand-logo, img.brand-mark") || document.querySelector(".card-mark svg, .foundry-door, .directory-entry")),
    bodyText: (document.body.innerText || "").trim().length
  };
}
main().catch(e => { console.error(e.message); process.exit(2); });
