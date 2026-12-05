"use strict";
// Stage verification: fetch every public file at the immutable stage origin,
// sha256-compare against the sealed artifact inventory, and compare runtime
// truth records against the live production deployment. Emits a stage receipt.
//
// A record may differ from production only if the qualification receipt
// declares it in `intendedRuntimeChanges` (a release-fact publication, such as
// a product's new public version). Declared records are reported as
// INTENDED_CHANGE with both semantic digests; they must actually differ, and
// their served bytes are already checked against the sealed artifact above.
// Every undeclared record must keep production semantics.
const fs = require("node:fs"), crypto = require("node:crypto");
const { RUNTIME_PATHS, declaredRuntimeChanges } = require("./authority-deployment.cjs");
const sha = b => crypto.createHash("sha256").update(b).digest("hex");

const PRODUCTION = "https://proof-foundry-site.pages.dev";

async function get(u) { const r = await fetch(u); if (!r.ok) throw new Error(u + " -> " + r.status); return Buffer.from(await r.arrayBuffer()); }

// Semantic parity = same release facts. `source` records provenance of
// the build (commit/tree/committedAt) and must differ on a new candidate;
// every release fact, channel and artifact must be identical.
const strip = o => { const c = { ...o }; delete c.generatedAt; delete c.generated_at; delete c.source; return c; };

function classifyRuntime(path, stageRecord, productionRecord, declared) {
  const stageSemantic = JSON.stringify(strip(stageRecord)), productionSemantic = JSON.stringify(strip(productionRecord));
  if (stageSemantic === productionSemantic) return { path, parity: declared.includes(path) ? "DECLARED_BUT_UNCHANGED" : "PASS" };
  if (!declared.includes(path)) return { path, parity: "DIFF" };
  return { path, parity: "INTENDED_CHANGE", productionSemanticSha256: sha(productionSemantic), stageSemanticSha256: sha(stageSemantic),
    ...(stageRecord.version !== productionRecord.version ? { version: { production: productionRecord.version ?? null, stage: stageRecord.version ?? null } } : {}) };
}

function runtimeVerdict(runtime, declared) {
  const allowed = runtime.every(r => r.parity === "PASS" || (r.parity === "INTENDED_CHANGE" && declared.includes(r.path)));
  const observed = runtime.filter(r => r.parity === "INTENDED_CHANGE").map(r => r.path).sort();
  return runtime.length === RUNTIME_PATHS.length && allowed && JSON.stringify(observed) === JSON.stringify(declared) ? "PASS" : "FAIL";
}

async function main(ORIGIN, receiptFile, outFile) {
  const q = JSON.parse(fs.readFileSync(receiptFile, "utf8"));
  const declared = declaredRuntimeChanges(q);
  const expected = q.hashes.filter(r => !r.file.startsWith("__h14/") && !["_worker.js", "_routes.json", "_headers", "_redirects"].includes(r.file));
  console.log("served files to verify:", expected.length);
  const served = [];
  const mismatches = [];
  const batch = 12;
  for (let i = 0; i < expected.length; i += batch) {
    await Promise.all(expected.slice(i, i + batch).map(async r => {
      const buf = await get(ORIGIN + "/" + r.file);
      const h = sha(buf);
      if (h !== r.sha256) mismatches.push(r.file);
      served.push({ file: r.file, sha256: h });
    }));
  }
  served.sort((a, b) => expected.findIndex(r => r.file === a.file) - expected.findIndex(r => r.file === b.file));
  if (mismatches.length) { console.log("BYTE MISMATCHES:", mismatches.slice(0, 10)); process.exitCode = 1; return; }
  console.log("served bytes: all", served.length, "files identical");
  console.log("declared runtime changes:", declared.length ? declared.join(", ") : "none");

  // Runtime parity: truth index + 7 product records, stage vs live production.
  const runtime = [];
  for (const p of RUNTIME_PATHS) {
    try {
      const a = await get(ORIGIN + "/" + p), b = await get(PRODUCTION + "/" + p);
      const result = classifyRuntime(p, JSON.parse(a.toString()), JSON.parse(b.toString()), declared);
      runtime.push(result);
      console.log(result.parity.padEnd(22) + p + (result.version ? `  (${result.version.production} -> ${result.version.stage})` : ""));
    } catch (e) { runtime.push({ path: p, parity: "FAIL", error: e.message }); console.log("FAIL".padEnd(22) + p + " " + e.message); }
  }
  const runtimeParity = runtimeVerdict(runtime, declared);
  const receipt = {
    schema: "pf.stage-receipt/v1",
    disposition: (mismatches.length === 0 && runtimeParity === "PASS") ? "PASS" : "FAIL",
    candidateCommit: q.candidateCommit,
    outputInventorySha256: q.outputInventorySha256,
    origin: ORIGIN,
    environment: "preview",
    intendedRuntimeChanges: declared,
    served, runtime, runtimeParity,
    verifiedAt: new Date().toISOString()
  };
  fs.writeFileSync(outFile, JSON.stringify(receipt, null, 1));
  console.log("stage receipt:", outFile, "disposition:", receipt.disposition);
  if (receipt.disposition !== "PASS") process.exitCode = 1;
}

if (require.main === module) {
  // node scripts/verify-stage.cjs https://<hash>.proof-foundry-site.pages.dev <qualification receipt> <stage receipt to write>
  main(process.argv[2], process.argv[3], process.argv[4]).catch(e => { console.error(e); process.exit(2); });
}
module.exports = { classifyRuntime, runtimeVerdict, strip };
