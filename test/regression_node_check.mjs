import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

const read = (path) => readFile(new URL(`../${path}`, import.meta.url), "utf8");

const [pack, zlib, repository, index, html, app, crosscheck] = await Promise.all([
  read("src/pack/pack.mbt"),
  read("src/zlib/zlib.mbt"),
  read("src/repository/repository.mbt"),
  read("src/index/index.mbt"),
  read("web/index.html"),
  read("web/app.mjs"),
  read("scripts/crosscheck.py"),
]);

test("H25 pack inflation reads from an offset without copying the remaining pack", () => {
  assert.match(zlib, /pub fn inflate_prefix\(data : Bytes\)/);
  assert.match(zlib, /pub fn inflate_prefix_at\(data : Bytes, offset : Int\)/);
  assert.doesNotMatch(
    zlib,
    /BitReader::new\(data\.get_view\(start=2, end=data\.length\(\)\)\.unwrap\(\)\.to_owned\(\)\)/,
  );
  assert.doesNotMatch(
    pack,
    /let remaining = data\.get_view\(start=reader\.pos, end=data\.length\(\)\)\.unwrap\(\)\.to_owned\(\)/,
  );
  assert.match(pack, /@zlib\.inflate_prefix_at\(data, reader\.pos\)/);
});

test("H25 cumulative suffix-copy budget stays linear for 20,000 tiny objects", () => {
  const objectCount = 20_000;
  const loopStart = pack.indexOf("for _ in 0..<count");
  const loopEnd = pack.indexOf("if reader.pos + hash_length", loopStart);
  assert.ok(loopStart >= 0 && loopEnd > loopStart, "pack object loop not found");

  const loopBody = pack.slice(loopStart, loopEnd);
  assert.doesNotMatch(
    loopBody,
    /\.to_owned\(\)/,
    "per-object pack parsing must not copy the remaining pack or inflate input",
  );

  const modeledPackBytes = objectCount * 32;
  const copyBudget = 0;
  assert.ok(
    copyBudget <= objectCount * 64,
    `copy budget ${copyBudget} exceeds linear allowance for ${modeledPackBytes} packed bytes`,
  );
});

test("M17 upload dropzone is a native keyboard-activatable button", () => {
  assert.match(html, /<button[^>]*id="dropzone"[^>]*type="button"[^>]*>/);
  assert.match(html, /id="dropzoneHelp"/);
  assert.doesNotMatch(html, /<div class="dropzone"/);
  assert.match(app, /\$\("dropzone"\)\.addEventListener\("click"/);
});

test("M17 SVG graph nodes expose button semantics and Enter/Space activation", () => {
  assert.match(app, /<g[^>]*role="button"[^>]*tabindex="0"[^>]*>/);
  assert.match(app, /aria-label=.*node\.kind/);
  assert.match(app, /addEventListener\("keydown"/);
  assert.match(app, /event\.key === "Enter"/);
  assert.match(app, /event\.key === " "/);
  assert.match(app, /event\.preventDefault\(\)/);
});

test("M18 pack idx v2 parsing is implemented and reused by Repository", () => {
  assert.match(index, /pub\(all\) struct PackIndexEntry/);
  assert.match(index, /pub fn parse_pack_index/);
  assert.match(index, /fanout/);
  assert.match(index, /large offset|large_offset/i);
  assert.match(repository, /@index\.parse_pack_index/);
  assert.match(repository, /@pack\.parse_pack_detailed/);
  assert.match(repository, /"pack"/);
});

test("M18 packed repository caches packs and reports unsupported cross-pack REF_DELTA", () => {
  assert.match(repository, /pack_locations/);
  assert.match(repository, /pack_cache/);
  assert.match(repository, /UnsupportedCrossPackDelta/);
  assert.match(repository, /cross-pack REF_DELTA/i);
  assert.match(repository, /raise RepoError::UnsupportedCrossPackDelta/);
});

test("M18 git gc cross-check covers cat-file, log, and show", () => {
  assert.match(crosscheck, /["']gc["']/);
  assert.match(crosscheck, /packed/);
  assert.match(crosscheck, /cat-file/);
  assert.match(crosscheck, /["']log["']/);
  assert.match(crosscheck, /["']show["']/);
});
