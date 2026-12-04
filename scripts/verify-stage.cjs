"use strict";
// Stage verification: fetch every public file at the immutable stage origin,
// sha256-compare against the sealed artifact inventory, and compare runtime
// truth records against the live production deployment. Emits a stage receipt.
const fs = require("node:fs"), crypto = require("node:crypto");
const sha = b => crypto.createHash("sha256").update(b).digest("hex");

const ORIGIN = process.argv[2];                 // https://<hash>.proof-foundry-site.pages.dev
const PRODUCTION = "https://proof-foundry-site.pages.dev";
const receiptFile = process.argv[3];            // qualification receipt
const outFile = process.argv[4];                // stage receipt to write

const shaBuf = b => sha(b);
async function get(u) { const r = await fetch(u); if (!r.ok) throw new Error(u + " -> " + r.status); return Buffer.from(await r.arrayBuffer()); }

async function main() {
  const q = JSON.parse(fs.readFileSync(receiptFile, "utf8"));
  const expected = q.hashes.filter(r => !r.file.startsWith("__h14/") && !["_worker.js", "_routes.json", "_headers", "_redirects"].includes(r.file));
  console.log("served files to verify:", expected.length);
  const served = [];
  const mismatches = [];
  const batch = 12;
  for (let i = 0; i < expected.length; i += batch) {
    await Promise.all(expected.slice(i, i + batch).map(async r => {
      const buf = await get(ORIGIN + "/" + r.file);
      const h = shaBuf(buf);
      if (h !== r.sha256) mismatches.push(r.file);
      served.push({ file: r.file, sha256: h });
    }));
  }
  served.sort((a, b) => expected.findIndex(r => r.file === a.file) - expected.findIndex(r => r.file === b.file));
  if (mismatches.length) { console.log("BYTE MISMATCHES:", mismatches.slice(0, 10)); process.exitCode = 1; return; }
  console.log("served bytes: all", served.length, "files identical");

  // Runtime parity: truth index + 7 product records, stage vs live production.
  const paths = ["truth/index.json", "truth/products/cache-vault.json", "truth/products/cleanroom.json", "truth/products/forgecast.json", "truth/products/ghostlayer.json", "truth/products/lights-out.json", "truth/products/proofshot.json", "truth/products/reality-gate.json"];
  const runtime = [];
  for (const p of paths) {
    try {
      const a = await get(ORIGIN + "/" + p), b = await get(PRODUCTION + "/" + p);
      const ja = JSON.parse(a.toString()), jb = JSON.parse(b.toString());
      // Semantic parity = same release facts. `source` records provenance of
      // the build (commit/tree/committedAt) and must differ on a new candidate;
      // every release fact, channel and artifact must be identical.
      const strip = o => { const c = { ...o }; delete c.generatedAt; delete c.generated_at; delete c.source; return c; };
      const same = JSON.stringify(strip(ja)) === JSON.stringify(strip(jb));
      runtime.push({ path: p, parity: same ? "PASS" : "DIFF" });
      console.log((same ? "PARITY " : "DIFF   ") + p);
    } catch (e) { runtime.push({ path: p, parity: "FAIL", error: e.message }); console.log("FAIL   " + p + " " + e.message); }
  }
  const runtimeParity = runtime.every(r => r.parity === "PASS") ? "PASS" : "FAIL";
  const receipt = {
    schema: "pf.stage-receipt/v1",
    disposition: (mismatches.length === 0 && runtimeParity === "PASS") ? "PASS" : "FAIL",
    candidateCommit: q.candidateCommit,
    outputInventorySha256: q.outputInventorySha256,
    origin: ORIGIN,
    environment: "preview",
    served, runtime, runtimeParity,
    verifiedAt: new Date().toISOString()
  };
  fs.writeFileSync(outFile, JSON.stringify(receipt, null, 1));
  console.log("stage receipt:", outFile, "disposition:", receipt.disposition);
  if (receipt.disposition !== "PASS") process.exitCode = 1;
}
main().catch(e => { console.error(e); process.exit(2); });
