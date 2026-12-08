import { readdir, readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

const root = fileURLToPath(new URL("../", import.meta.url));
const fixtureRoots = ["testdata", "web/fixtures"];
const violations = [];

async function walk(dir) {
  for (const entry of await readdir(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    const relative = path.relative(root, full).replaceAll("\\", "/");
    if (entry.isDirectory()) {
      await walk(full);
      continue;
    }
    if (!entry.isFile()) continue;
    if (/(^|\/)hooks\/[^/]+\.sample$/i.test(relative)) {
      violations.push(`${relative}: Git sample hooks must not be distributed in fixtures`);
      continue;
    }
    if (!/\.(?:sample|sh|txt|md)$/i.test(entry.name)) continue;
    const text = await readFile(full, "utf8");
    if (text.includes("Copyright (c) 2006, 2008 Junio C Hamano") || text.includes("The \"pre-rebase\" hook is run just before")) {
      violations.push(`${relative}: contains Git upstream sample-hook attribution`);
    }
  }
}

for (const fixtureRoot of fixtureRoots) {
  try {
    await walk(path.join(root, fixtureRoot));
  } catch (error) {
    if (error?.code !== "ENOENT") throw error;
  }
}
if (violations.length > 0) {
  console.error(violations.join("\n"));
  process.exit(1);
}
console.log("moongit fixture license check: passed; no third-party Git hooks distributed");
