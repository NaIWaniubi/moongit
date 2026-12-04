import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { createHash } from "node:crypto";
import { deflateSync } from "node:zlib";
import { createRuntime } from "../web/runtime.mjs";
import { verifyObjectHash, verifyPackChecksum } from "../web/browser-utils.mjs";

const module = await WebAssembly.compile(await readFile(new URL("../web/main.wasm", import.meta.url)));
const runtime = createRuntime(module);
const fixture = new URL("../testdata/repo-git/objects/", import.meta.url);
const [commitHex, treeHex, blobHex] = await Promise.all([
  readFile(new URL("77/ea0092dd1ec03aa2d0818ea74073fa331cdbd5", fixture)).then((bytes) => bytes.toString("hex")),
  readFile(new URL("aa/a96ced2d9a1c8e72c56b253a0e2fe78393feb7", fixture)).then((bytes) => bytes.toString("hex")),
  readFile(new URL("ce/013625030ba8dba906f756967f9e9ca394464a", fixture)).then((bytes) => bytes.toString("hex")),
]);

function runJson(argv) {
  const result = runtime.run(argv);
  assert.equal(result.exitCode, null, result.stderr);
  return JSON.parse(result.stdout);
}

const graph = runJson([
  "moongit-web-v2",
  "graph",
  "sha1",
  "77ea0092dd1ec03aa2d0818ea74073fa331cdbd5",
  "3",
  commitHex,
  treeHex,
  blobHex,
]);
assert.equal(graph.protocol, "moongit-web-v2");
assert.equal(graph.command, "graph");
assert.equal(graph.nodes.length, 3);
assert.equal(graph.edges.length, 2);
assert.equal(graph.missing.length, 0);
assert.equal(graph.nodes.find((node) => node.kind === "commit").metadata.message, "initial fixture\n");

const missingInspectArgs = JSON.parse(runtime.run(["moongit-web-v2", "inspect", "sha1"]).stdout);
assert.match(missingInspectArgs.error, /usage: moongit-web moongit-web-v2 inspect/);

const inspected = runJson(["moongit-web-v2", "inspect", "sha1", blobHex]);
assert.equal(inspected.object.id, "ce013625030ba8dba906f756967f9e9ca394464a");
const hashCheck = await verifyObjectHash(inspected.object, "sha1");
assert.equal(hashCheck.valid, true);

const sha256Loose = deflateSync(Buffer.from("blob 6\0hello\n", "binary"));
const sha256Object = runJson(["moongit-web-v2", "inspect", "sha256", sha256Loose.toString("hex")]);
const expectedSha256 = createHash("sha256").update("blob 6\0hello\n").digest("hex");
assert.equal(sha256Object.object.id, expectedSha256);
assert.equal((await verifyObjectHash(sha256Object.object, "sha256")).valid, true);

const packBytes = await readFile(new URL("../testdata/pack-fixture/delta.pack", import.meta.url));
const pack = runJson([
  "moongit-web-v2",
  "pack",
  "sha1",
  packBytes.toString("hex"),
  "0",
]);
assert.equal(pack.protocol, "moongit-web-v2");
assert.equal(pack.command, "pack");
assert.equal(pack.version, 2);
assert.equal(pack.count, 5);
assert.equal(pack.checksum_valid, true);
assert.equal(pack.entries.length, 5);
assert.equal(pack.graph.nodes.length, 5);
assert.equal(pack.graph.edges.length, 4);
assert.equal(pack.graph.missing.length, 0);
const delta = pack.entries.find((entry) => entry.type_value === 6);
assert.ok(delta, "real fixture must contain an OFS_DELTA entry");
assert.ok(Number.isInteger(delta.base_offset));
assert.ok(delta.base_id);
assert.ok(delta.delta_size > 0);
assert.ok(delta.result_size > 0);
assert.ok(delta.operations.length > 0);
assert.ok(delta.operations.some((operation) => operation.op === "copy"));
assert.match(delta.id, /^[0-9a-f]{40}$/);

const checksum = await verifyPackChecksum(packBytes, "sha1");
assert.equal(checksum.valid, true);
const corrupted = Uint8Array.from(packBytes);
corrupted[corrupted.length - 1] ^= 0x01;
const rejected = JSON.parse(runtime.run(["moongit-web-v2", "pack", "sha1", Buffer.from(corrupted).toString("hex"), "0"]).stdout);
assert.match(rejected.error, /checksum|校验/i);

function packObjectHeader(type, size) {
  const bytes = [];
  let first = (type << 4) | (size & 0x0f);
  size >>>= 4;
  if (size > 0) first |= 0x80;
  bytes.push(first);
  while (size > 0) {
    let byte = size & 0x7f;
    size >>>= 7;
    if (size > 0) byte |= 0x80;
    bytes.push(byte);
  }
  return Buffer.from(bytes);
}

const basePayload = Buffer.from("hello", "binary");
const baseId = createHash("sha1").update(`blob ${basePayload.length}\0`).update(basePayload).digest();
const deltaPayload = Buffer.from([0x05, 0x0b, 0x90, 0x05, 0x06, ...Buffer.from(" world", "binary")]);
const refBody = Buffer.concat([
  Buffer.from("PACK"),
  Buffer.from([0, 0, 0, 2, 0, 0, 0, 2]),
  packObjectHeader(3, basePayload.length),
  deflateSync(basePayload),
  packObjectHeader(7, deltaPayload.length),
  baseId,
  deflateSync(deltaPayload),
]);
const refPack = Buffer.concat([refBody, createHash("sha1").update(refBody).digest()]);
const refBaseLoose = deflateSync(Buffer.concat([Buffer.from("blob 5\0", "binary"), basePayload]));
const refResult = runJson(["moongit-web-v2", "pack", "sha1", refPack.toString("hex"), "1", refBaseLoose.toString("hex")]);
assert.equal(refResult.count, 2);
assert.equal(refResult.entries[1].type_value, 7);
assert.equal(refResult.entries[1].base_id, baseId.toString("hex"));
assert.equal(refResult.entries[1].result_size, 11);
assert.deepEqual(refResult.entries[1].operations.map((operation) => operation.op), ["copy", "insert"]);
assert.equal(Buffer.from(refResult.entries[1].data_hex, "hex").toString(), "hello world");

const internalRef = runJson(["moongit-web-v2", "pack", "sha1", refPack.toString("hex"), "0"]);
assert.equal(internalRef.count, 2);
assert.equal(internalRef.entries[1].type_value, 7);
assert.equal(Buffer.from(internalRef.entries[1].data_hex, "hex").toString(), "hello world");

const refOnlyBody = Buffer.concat([
  Buffer.from("PACK"),
  Buffer.from([0, 0, 0, 2, 0, 0, 0, 1]),
  packObjectHeader(7, deltaPayload.length),
  baseId,
  deflateSync(deltaPayload),
]);
const refOnlyPack = Buffer.concat([refOnlyBody, createHash("sha1").update(refOnlyBody).digest()]);
const externalRef = runJson(["moongit-web-v2", "pack", "sha1", refOnlyPack.toString("hex"), "1", refBaseLoose.toString("hex")]);
assert.equal(externalRef.count, 1);
assert.equal(Buffer.from(externalRef.entries[0].data_hex, "hex").toString(), "hello world");

const oversizedCount = Buffer.from("5041434b00000002000186a1", "hex");
const limited = JSON.parse(runtime.run(["moongit-web-v2", "pack", "sha1", oversizedCount.toString("hex"), "0"]).stdout);
assert.match(limited.error, /limit|资源/i);

console.log(`moongit wasm v2 smoke: 8 passed; graph ${graph.nodes.length} nodes/${graph.edges.length} edges; OFS pack ${pack.count} objects/${delta.operations.length} delta ops; REF_DELTA ${refResult.count} objects; SHA-1/SHA-256 verified`);
