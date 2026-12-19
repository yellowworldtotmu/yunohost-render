// Make one Worker module file from src/. No dependencies.
// Run: node build.mjs   -> writes dist/worker.js
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const order = ["ui.js", "auth.js", "wikitext.js", "wiki.js", "adminer.js", "worker.js"];

const parts = [];
for (const name of order) {
  let src = readFileSync(join(here, "src", name), "utf8");
  src = src.replace(/^import[\s\S]*?from\s+"\.\/[^"]+";\s*$/gm, "");
  src = src.replace(/^export default \{/m, "const worker_default = {");
  src = src.replace(/^export (async function|function|const|let)/gm, "$1");
  parts.push(`// ---- src/${name} ----\n${src.trim()}\n`);
}
let code = parts.join("\n") + "\nexport default worker_default;\n";

// Copy the top-level names together and stop on a duplicate: two modules
// must not declare the same helper name.
const names = new Map();
for (const name of order) {
  const src = readFileSync(join(here, "src", name), "utf8");
  const re = /^(?:export\s+)?(?:async\s+function|function|const|let|class)\s+([A-Za-z_$][\w$]*)/gm;
  let m;
  while ((m = re.exec(src))) {
    const top = m[1];
    if (names.has(top)) {
      console.error(`Duplicate top-level name "${top}" in src/${name} and src/${names.get(top)}`);
      process.exit(1);
    }
    names.set(top, name);
  }
}

mkdirSync(join(here, "dist"), { recursive: true });
writeFileSync(join(here, "dist", "worker.js"), code);
console.log(`wrote dist/worker.js (${Buffer.byteLength(code)} bytes)`);
