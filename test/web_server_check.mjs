import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { fileURLToPath } from "node:url";

const server = spawn(process.execPath, [fileURLToPath(new URL("../web/serve.mjs", import.meta.url)), "0"], {
  stdio: ["ignore", "pipe", "pipe"],
});
let stderr = "";
server.stderr.on("data", (chunk) => { stderr += chunk; });
const [line] = await once(server.stdout, "data");
const match = String(line).match(/http:\/\/127\.0\.0\.1:(\d+)/);
assert.ok(match, `server did not report its address: ${stderr}`);
const base = match[0];

try {
  const index = await fetch(`${base}/`);
  assert.equal(index.status, 200);
  assert.match(index.headers.get("content-type"), /text\/html/);
  assert.match(await index.text(), /仓库对象探索器/);

  const module = await fetch(`${base}/app.mjs`);
  assert.equal(module.status, 200);
  assert.match(module.headers.get("content-type"), /text\/javascript/);

  const wasm = await fetch(`${base}/main.wasm`);
  assert.equal(wasm.status, 200);
  assert.equal(wasm.headers.get("content-type"), "application/wasm");

  const traversal = await fetch(`${base}/%2e%2e%2fREADME.md`);
  assert.equal(traversal.status, 403);

  const head = await fetch(`${base}/app.mjs`, { method: "HEAD" });
  assert.equal(head.status, 200);
  assert.equal(await head.text(), "");

  console.log("web server: 6 passed; loopback bind, MIME types, HEAD, traversal protection");
} finally {
  server.kill();
}
