import { readFile } from "node:fs/promises";
import { createRuntime } from "../web/runtime.mjs";

const module = await WebAssembly.compile(await readFile(new URL("../web/main.wasm", import.meta.url)));
const runtime = createRuntime(module);
const bytes = await readFile(new URL("../testdata/repo-git/objects/ce/013625030ba8dba906f756967f9e9ca394464a", import.meta.url));
const result = JSON.parse(runtime.run(["moongit-web", "parse", bytes.toString("hex"), "sha1"]).stdout);
if (result.kind !== "blob" || result.id !== "ce013625030ba8dba906f756967f9e9ca394464a" || result.size !== 6) {
  throw new Error(`unexpected object: ${JSON.stringify(result)}`);
}
console.log("moongit wasm smoke: 1 passed; real loose blob parsed");
await import("./web_v2_node_check.mjs");
