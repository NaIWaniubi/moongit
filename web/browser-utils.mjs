const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: false });

export function bytesToHex(bytes) {
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

export function hexToBytes(text) {
  if (typeof text !== "string" || text.length % 2 !== 0 || !/^[0-9a-f]*$/i.test(text)) {
    throw new Error("对象 id 必须是偶数长度十六进制字符串");
  }
  const bytes = new Uint8Array(text.length / 2);
  for (let i = 0; i < bytes.length; i++) bytes[i] = Number.parseInt(text.slice(i * 2, i * 2 + 2), 16);
  return bytes;
}

export function textFromHex(hex) {
  return decoder.decode(hexToBytes(hex));
}

export function shortId(id, size = 10) {
  if (!id) return "—";
  return id.length > size * 2 + 1 ? `${id.slice(0, size)}…${id.slice(-size)}` : id;
}

export function formatBytes(value) {
  const bytes = Number(value || 0);
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KiB`;
  if (bytes < 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MiB`;
  return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GiB`;
}

export async function verifyObjectHash(object, algo = object.algo || "sha1") {
  const data = hexToBytes(object.data_hex || "");
  const header = encoder.encode(`${object.kind} ${data.length}\0`);
  const input = new Uint8Array(header.length + data.length);
  input.set(header, 0);
  input.set(data, header.length);
  const digest = await crypto.subtle.digest(algo === "sha256" ? "SHA-256" : "SHA-1", input);
  const actual = bytesToHex(new Uint8Array(digest));
  return { algo, expected: object.id, actual, valid: actual === object.id };
}

export async function verifyPackChecksum(packBytes, algo = "sha1") {
  const hashLength = algo === "sha256" ? 32 : 20;
  if (packBytes.length <= hashLength) return { valid: false, expected: "", actual: "" };
  const body = packBytes.subarray(0, packBytes.length - hashLength);
  const trailer = packBytes.subarray(packBytes.length - hashLength);
  const digest = await crypto.subtle.digest(algo === "sha256" ? "SHA-256" : "SHA-1", body);
  const actual = bytesToHex(new Uint8Array(digest));
  const expected = bytesToHex(trailer);
  return { algo, expected, actual, valid: actual === expected };
}

export function readArgv(argv) {
  return argv[0] === "moongit-web-v2" ? ["moongit-web", ...argv] : argv;
}
