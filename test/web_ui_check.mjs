import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const read = (path) => readFile(new URL(path, import.meta.url), "utf8");
const [html, css, app, utils, protocol] = await Promise.all([
  read("../web/index.html"),
  read("../web/styles.css"),
  read("../web/app.mjs"),
  read("../web/browser-utils.mjs"),
  read("../src/web/protocol.mbt"),
]);

assert.match(html, /<html lang="zh-CN">/);
assert.match(html, /name="viewport"/);
assert.match(html, /id="fixtureRepo"/);
assert.match(html, /id="fixturePack"/);
assert.match(html, /id="fileInput" type="file" multiple/);
assert.match(html, /id="packPanel" hidden/);
assert.match(app, /file\.arrayBuffer\(\)/);
assert.match(app, /protocol\(\[\s*"pack",/s);
assert.match(app, /protocol\(\[\s*"graph",/s);
assert.match(app, /protocol\(\["inspect",/);
assert.doesNotMatch(app, /function\s+(parseLoose|parsePack|applyDelta|inflate)\b/);
assert.doesNotMatch(utils, /function\s+(parseLoose|parsePack|applyDelta|inflate)\b/);
assert.match(protocol, /@pack\.parse_pack_detailed/);
assert.match(protocol, /fn graph_json/);
assert.match(css, /@media \(max-width: 820px\)/);
assert.match(css, /@media \(max-width: 520px\)/);

console.log("web ui contract: 16 passed; Chinese UI, local files, MoonBit v2 dispatch, responsive CSS, no JS Git parser");
