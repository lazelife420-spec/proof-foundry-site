"use strict";
const fs = require("node:fs"), path = require("node:path");
const htmls = [];
const walk = d => fs.readdirSync(d, { withFileTypes: true }).forEach(e => {
  const p = path.join(d, e.name);
  if (e.isDirectory() && e.name !== "__h14") walk(p);
  else if (e.isFile() && e.name.endsWith(".html")) htmls.push(p);
});
walk("public");
const missing = new Map();
for (const f of htmls) {
  const t = fs.readFileSync(f, "utf8");
  for (const m of t.matchAll(/(?:src|srcset|href)="([^"]+)"/g)) {
    for (const part of m[1].split(",")) {
      const url = part.trim().split(/\s+/)[0];
      if (!url.startsWith("/") || url.startsWith("//")) continue;
      const clean = url.split("?")[0];
      if (!fs.existsSync(path.join("public", clean))) {
        if (!missing.has(clean)) missing.set(clean, new Set());
        missing.get(clean).add(path.relative("public", f));
      }
    }
  }
}
if (!missing.size) console.log("NO MISSING REFS");
for (const [u, files] of missing) console.log("MISSING", u, "<-", [...files].slice(0, 4).join(", "));
