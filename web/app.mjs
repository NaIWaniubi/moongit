import { createRuntime } from "./runtime.mjs";
import {
  bytesToHex,
  formatBytes,
  hexToBytes,
  shortId,
  textFromHex,
  verifyObjectHash,
  verifyPackChecksum,
} from "./browser-utils.mjs";

const $ = (id) => document.getElementById(id);
const state = {
  runtime: null,
  v2Ready: false,
  algo: "sha1",
  files: [],
  rootId: "",
  graph: null,
  pack: null,
  packBytes: null,
  selectedId: null,
  deltaIndex: 0,
  objectCache: new Map(),
  zoom: 1,
  baseViewBox: { x: 0, y: 0, width: 900, height: 520 },
  fixture: "repo",
};

const kindColors = {
  commit: "#78a6ff",
  tree: "#ffc46b",
  blob: "#62e7d7",
  tag: "#b391ff",
  missing: "#ff7f8f",
};

function escapeHtml(value) {
  return String(value ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#039;");
}

function toast(message, error = false) {
  const element = $("toast");
  element.textContent = message;
  element.className = `toast show${error ? " error" : ""}`;
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => { element.className = "toast"; }, error ? 7000 : 4200);
}

function setLoading(loading) {
  $("loading").classList.toggle("show", loading);
  $("parseButton").disabled = loading;
}

function setCoreStatus(ready, text) {
  $("coreStatus").classList.toggle("error", !ready);
  $("coreStatusText").textContent = text;
}

function algorithmValue() {
  const selected = $("algorithm").value;
  return selected === "auto" ? state.algo : selected;
}

function protocol(argv) {
  if (!state.runtime) throw new Error("WASM 核心尚未加载");
  const result = state.runtime.run(["moongit-web-v2", ...argv]);
  if (result.exitCode !== null) throw new Error(result.stderr || `WASM exit ${result.exitCode}`);
  let json;
  try {
    json = JSON.parse(result.stdout);
  } catch {
    throw new Error(`WASM 返回的不是 JSON：${result.stdout.slice(0, 180)}`);
  }
  if (json.error) throw new Error(json.error);
  return json;
}

function detectV2() {
  try {
    const probe = state.runtime.run(["moongit-web-v2", "inspect", "sha1"]);
    state.v2Ready = probe.stdout.includes("usage: moongit-web moongit-web-v2 inspect");
    if (state.v2Ready) setCoreStatus(true, "moongit-web-v2 就绪");
    else setCoreStatus(false, "需要重建 WASM");
  } catch {
    state.v2Ready = false;
    setCoreStatus(false, "WASM 加载失败");
  }
}

async function readBytes(path) {
  const response = await fetch(path, { cache: "no-cache" });
  if (!response.ok) throw new Error(`无法读取 ${path}：HTTP ${response.status}`);
  return new Uint8Array(await response.arrayBuffer());
}

function fileKind(bytes) {
  return bytes.length >= 4 && bytesToHex(bytes.subarray(0, 4)) === "5041434b" ? "pack" : "loose";
}

function renderFiles() {
  $("fileList").innerHTML = state.files.map((file) => `
    <div class="file-row">
      <span class="file-kind ${file.kind}"></span>
      <span class="file-name" title="${escapeHtml(file.name)}">${escapeHtml(file.name)}</span>
      <span class="file-size">${formatBytes(file.bytes.length)}</span>
    </div>
  `).join("");
}

function setFixture(name) {
  state.fixture = name;
  $("fixtureRepo").classList.toggle("active", name === "repo");
  $("fixturePack").classList.toggle("active", name === "pack");
}

async function loadRepoFixture() {
  setFixture("repo");
  state.algo = "sha1";
  $("algorithm").value = "sha1";
  state.rootId = "77ea0092dd1ec03aa2d0818ea74073fa331cdbd5";
  const paths = [
    "fixtures/repo-git/objects/77/ea0092dd1ec03aa2d0818ea74073fa331cdbd5",
    "fixtures/repo-git/objects/aa/a96ced2d9a1c8e72c56b253a0e2fe78393feb7",
    "fixtures/repo-git/objects/ce/013625030ba8dba906f756967f9e9ca394464a",
  ];
  state.files = await Promise.all(paths.map(async (path, index) => {
    const bytes = await readBytes(path);
    return { name: ["commit", "tree", "blob"][index], bytes, kind: "loose" };
  }));
  renderFiles();
  await parseAll();
}

async function loadPackFixture() {
  setFixture("pack");
  state.algo = "sha1";
  $("algorithm").value = "sha1";
  state.rootId = "";
  const bytes = await readBytes("fixtures/pack/delta.pack");
  state.files = [{ name: "delta.pack", bytes, kind: "pack" }];
  renderFiles();
  await parseAll();
}

async function handleFiles(fileList) {
  const files = Array.from(fileList || []);
  if (files.length === 0) return;
  const loaded = [];
  for (const file of files) {
    if (file.size > 8 * 1024 * 1024) {
      toast(`${file.name} 超过 8 MiB 上限，已跳过`, true);
      continue;
    }
    const bytes = new Uint8Array(await file.arrayBuffer());
    loaded.push({ name: file.name, bytes, kind: fileKind(bytes) });
  }
  if (loaded.length === 0) return;
  state.files = loaded;
  state.rootId = "";
  state.packBytes = loaded.find((file) => file.kind === "pack")?.bytes || null;
  setFixture("upload");
  renderFiles();
  await parseAll();
}

function cachePackObjects(pack) {
  state.objectCache.clear();
  for (const entry of pack.entries || []) {
    state.objectCache.set(entry.id, {
      id: entry.id,
      kind: entry.kind,
      size: entry.size,
      data_hex: entry.data_hex,
      algo: pack.algo,
      source: `pack #${entry.index}`,
      entry,
    });
  }
}

async function parsePackProtocol(files) {
  const packFile = files.find((file) => file.kind === "pack");
  if (!packFile) throw new Error("没有找到 pack 文件");
  const bases = files.filter((file) => file.kind === "loose");
  const attempts = $("algorithm").value === "auto" ? ["sha1", "sha256"] : [algorithmValue()];
  let lastError;
  for (const algo of attempts) {
    try {
      const pack = protocol([
        "pack",
        algo,
        bytesToHex(packFile.bytes),
        String(bases.length),
        ...bases.map((file) => bytesToHex(file.bytes)),
      ]);
      state.algo = algo;
      state.pack = pack;
      state.packBytes = packFile.bytes;
      state.graph = pack.graph;
      state.selectedId = pack.graph?.root_id || pack.entries[0]?.id || null;
      cachePackObjects(pack);
      const deltaIndex = pack.entries.findIndex((entry) => entry.type_value === 6 || entry.type_value === 7);
      state.deltaIndex = deltaIndex >= 0 ? deltaIndex : 0;
      renderGraph();
      renderPack();
      selectObject(state.selectedId, false);
      return;
    } catch (error) {
      lastError = error;
    }
  }
  throw lastError || new Error("pack 解析失败");
}

async function parseLooseProtocol(files) {
  if (files.length === 0) throw new Error("请先选择 fixture 或上传文件");
  const attempts = $("algorithm").value === "auto" ? ["sha1", "sha256"] : [algorithmValue()];
  let lastError;
  for (const algo of attempts) {
    try {
      const graph = protocol([
        "graph",
        algo,
        state.rootId || "",
        String(files.length),
        ...files.map((file) => bytesToHex(file.bytes)),
      ]);
      state.algo = algo;
      state.graph = graph;
      state.pack = null;
      state.packBytes = null;
      state.objectCache.clear();
      for (const file of files) {
        const inspected = protocol(["inspect", algo, bytesToHex(file.bytes)]);
        state.objectCache.set(inspected.object.id, { ...inspected.object, source: file.name });
      }
      state.selectedId = graph.root_id;
      $("packPanel").hidden = true;
      renderGraph();
      selectObject(state.selectedId, false);
      return;
    } catch (error) {
      lastError = error;
    }
  }
  throw lastError || new Error("对象解析失败");
}

async function parseAll() {
  if (!state.v2Ready) {
    toast("当前 main.wasm 不含 moongit-web-v2。请在 moongit 目录执行 bash web/build.sh 后刷新。", true);
    return;
  }
  setLoading(true);
  try {
    const packFiles = state.files.filter((file) => file.kind === "pack");
    if (packFiles.length > 0) await parsePackProtocol(state.files);
    else await parseLooseProtocol(state.files);
    toast(`解析完成：${state.graph?.nodes?.length || 0} 个节点，${state.graph?.edges?.length || 0} 条关系`);
  } catch (error) {
    toast(`解析失败：${error.message}`, true);
  } finally {
    setLoading(false);
  }
}

function graphLayout(graph) {
  if (!graph?.nodes?.length) return { nodes: [], edges: [], width: 900, height: 520 };
  const levels = new Map();
  const children = new Map();
  for (const edge of graph.edges || []) {
    if (!children.has(edge.from)) children.set(edge.from, []);
    children.get(edge.from).push(edge.to);
  }
  const queue = [{ id: graph.root_id, level: 0 }];
  const seen = new Set();
  while (queue.length > 0) {
    const current = queue.shift();
    if (!current || seen.has(current.id)) continue;
    seen.add(current.id);
    levels.set(current.id, Math.max(levels.get(current.id) || 0, current.level));
    for (const child of children.get(current.id) || []) queue.push({ id: child, level: current.level + 1 });
  }
  let maxLevel = 0;
  for (const [id, level] of levels) maxLevel = Math.max(maxLevel, level);
  for (const node of graph.nodes) if (!levels.has(node.id)) levels.set(node.id, ++maxLevel);
  const groups = new Map();
  for (const node of graph.nodes) {
    const level = levels.get(node.id) || 0;
    if (!groups.has(level)) groups.set(level, []);
    groups.get(level).push(node);
  }
  const positioned = [];
  let maxY = 0;
  for (const [level, nodes] of [...groups.entries()].sort((a, b) => a[0] - b[0])) {
    nodes.forEach((node, index) => {
      const y = 44 + index * 104;
      positioned.push({ ...node, x: 42 + level * 252, y, level });
      maxY = Math.max(maxY, y);
    });
  }
  const width = Math.max(900, 42 + (maxLevel + 1) * 252 + 40);
  const height = Math.max(520, maxY + 118);
  return { nodes: positioned, edges: graph.edges || [], width, height };
}

function nodeCaption(node) {
  if (node.kind === "commit") return (node.metadata?.message || "commit").split("\n")[0].slice(0, 22);
  if (node.kind === "tree") return `${node.metadata?.entries?.length || 0} entries`;
  if (node.kind === "tag") return node.metadata?.tag || "annotated tag";
  if (node.kind === "blob") return formatBytes(node.size);
  return "引用未加载";
}

function applyGraphZoom() {
  const svg = $("graphSvg");
  const base = state.baseViewBox;
  const width = base.width / state.zoom;
  const height = base.height / state.zoom;
  const x = base.x + (base.width - width) / 2;
  const y = base.y + (base.height - height) / 2;
  svg.setAttribute("viewBox", `${x} ${y} ${width} ${height}`);
}

function renderGraph() {
  const svg = $("graphSvg");
  const graph = state.graph;
  if (!graph?.nodes?.length) {
    svg.innerHTML = "";
    $("graphEmpty").style.display = "grid";
    $("statObjects").textContent = "0";
    $("statEdges").textContent = "0";
    $("statDeltas").textContent = "0";
    return;
  }
  $("graphEmpty").style.display = "none";
  const layout = graphLayout(graph);
  state.baseViewBox = { x: 0, y: 0, width: layout.width, height: layout.height };
  state.zoom = 1;
  applyGraphZoom();
  const nodeById = new Map(layout.nodes.map((node) => [node.id, node]));
  const edges = layout.edges.map((edge) => {
    const from = nodeById.get(edge.from);
    const to = nodeById.get(edge.to);
    if (!from || !to) return "";
    const x1 = from.x + 194;
    const y1 = from.y + 32;
    const x2 = to.x;
    const y2 = to.y + 32;
    const bend = Math.max(44, Math.abs(x2 - x1) * 0.42);
    const selected = edge.from === state.selectedId || edge.to === state.selectedId ? " selected" : "";
    return `<path class="graph-edge${selected}" d="M ${x1} ${y1} C ${x1 + bend} ${y1}, ${x2 - bend} ${y2}, ${x2} ${y2}" marker-end="url(#arrow)"/>`;
  }).join("");
  const nodes = layout.nodes.map((node) => {
    const color = kindColors[node.kind] || kindColors.missing;
    const isSelected = node.id === state.selectedId;
    const selected = isSelected ? " selected" : "";
    const missing = node.missing ? " missing" : "";
    return `
      <g class="graph-node${selected}${missing}" data-id="${escapeHtml(node.id)}" transform="translate(${node.x} ${node.y})" role="button" tabindex="0" aria-pressed="${isSelected ? "true" : "false"}" aria-label="${escapeHtml(node.kind)} ${escapeHtml(shortId(node.id, 12))}">
        <rect width="194" height="64" />
        <circle cx="16" cy="18" r="4" fill="${color}"/>
        <text class="node-kind" x="28" y="22" fill="${color}">${escapeHtml(node.kind)}</text>
        <text class="node-id" x="14" y="40">${escapeHtml(shortId(node.id, 12))}</text>
        <text class="node-label" x="14" y="55">${escapeHtml(nodeCaption(node))}</text>
      </g>`;
  }).join("");
  svg.innerHTML = `
    <defs>
      <marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
        <path d="M 0 0 L 10 5 L 0 10 z" fill="rgba(145,170,225,.5)"/>
      </marker>
    </defs>
    ${edges}
    ${nodes}
  `;
  svg.querySelectorAll(".graph-node").forEach((element) => {
    element.addEventListener("click", () => selectObject(element.dataset.id, true));
    element.addEventListener("keydown", (event) => {
      if (event.key === "Enter" || event.key === " ") {
        event.preventDefault();
        selectObject(element.dataset.id, true);
        svg.querySelector(`[data-id="${element.dataset.id}"]`)?.focus();
      }
    });
  });
  $("statObjects").textContent = String(graph.nodes.length);
  $("statEdges").textContent = String(graph.edges.length);
  $("statDeltas").textContent = String((state.pack?.entries || []).filter((entry) => entry.type_value === 6 || entry.type_value === 7).length);
  $("graphRootLabel").textContent = `root: ${shortId(graph.root_id, 8)}`;
}

function metadataRows(node) {
  const metadata = node.metadata || {};
  if (node.kind === "commit") {
    return [
      ["tree", metadata.tree],
      ["parents", (metadata.parents || []).join("\n") || "—"],
      ["author", metadata.author],
      ["committer", metadata.committer],
      ["message", metadata.message],
    ];
  }
  if (node.kind === "tree") {
    return [["entries", (metadata.entries || []).map((entry) => `${entry.mode || ""} ${entry.kind} ${shortId(entry.id, 8)} ${entry.name}`).join("\n") || "空 tree"]];
  }
  if (node.kind === "tag") {
    return [["target", metadata.object], ["type", metadata.type], ["tag", metadata.tag], ["tagger", metadata.tagger], ["message", metadata.message]];
  }
  return [];
}

async function selectObject(id, scrollInspector = false) {
  state.selectedId = id;
  renderGraph();
  const node = state.graph?.nodes?.find((item) => item.id === id);
  const inspector = $("inspector");
  if (!node) {
    inspector.innerHTML = `<div class="muted small">未找到对象 ${escapeHtml(shortId(id))}。</div>`;
    return;
  }
  const object = state.objectCache.get(id);
  const source = object?.source || (node.missing ? "missing" : "graph");
  $("objectSource").textContent = source;
  const rows = metadataRows(node);
  inspector.innerHTML = `
    <div>
      <div class="object-heading">
        <span class="kind-badge kind-${escapeHtml(node.kind)}">${escapeHtml(node.kind)}</span>
        <span class="faint small">${node.missing ? "缺失引用" : "已解析"}</span>
      </div>
      <div class="object-id">${escapeHtml(node.id)}</div>
      <div class="meta-grid">
        <div class="meta-cell"><div class="meta-label">大小</div><div class="meta-value">${formatBytes(node.size)}</div></div>
        <div class="meta-cell"><div class="meta-label">来源</div><div class="meta-value">${escapeHtml(source)}</div></div>
      </div>
      <div class="section-title">实时哈希校验</div>
      <div class="hash-list" id="hashList">
        <div class="hash-row" data-hash="sha1"><span class="hash-algo">SHA-1</span><span class="hash-value">计算中…</span><span class="hash-state">…</span></div>
        <div class="hash-row" data-hash="sha256"><span class="hash-algo">SHA-256</span><span class="hash-value">计算中…</span><span class="hash-state">…</span></div>
      </div>
    </div>
    <div>
      ${rows.length ? `<div class="section-title">对象元数据</div><div class="kv-list">${rows.map(([key, value]) => `<div class="kv-row"><div class="kv-key">${escapeHtml(key)}</div><div class="kv-value">${escapeHtml(value || "—")}</div></div>`).join("")}</div>` : ""}
      <div class="section-title">原始内容</div>
      <pre class="code-preview" id="rawPreview">${escapeHtml(object?.data_hex ? textFromHex(object.data_hex).slice(0, 8000) : node.preview || "该节点没有可展示的原始数据。")}</pre>
    </div>
  `;
  if (object?.data_hex) {
    const hashList = $("hashList");
    for (const algo of ["sha1", "sha256"]) {
      const row = hashList.querySelector(`[data-hash="${algo}"]`);
      try {
        const check = await verifyObjectHash(object, algo);
        row.innerHTML = `<span class="hash-algo">${algo === "sha1" ? "SHA-1" : "SHA-256"}</span><span class="hash-value" title="${escapeHtml(check.actual)}">${escapeHtml(check.actual)}</span><span class="hash-state${check.valid ? "" : " miss"}">${check.valid ? "匹配" : "差异"}</span>`;
      } catch (error) {
        row.innerHTML = `<span class="hash-algo">${algo === "sha1" ? "SHA-1" : "SHA-256"}</span><span class="hash-value">计算失败</span><span class="hash-state miss">错误</span>`;
        toast(`哈希计算失败：${error.message}`, true);
      }
    }
  } else {
    $("hashList").innerHTML = `<div class="hash-row"><span class="hash-algo">—</span><span class="hash-value">缺失对象无法计算哈希</span><span class="hash-state miss">N/A</span></div>`;
  }
  if (scrollInspector && window.innerWidth < 1240) {
    inspector.scrollIntoView({ behavior: "smooth", block: "start" });
  }
}

function renderPack() {
  const pack = state.pack;
  $("packPanel").hidden = !pack;
  if (!pack) return;
  const entries = pack.entries || [];
  $("entryList").innerHTML = entries.map((entry, index) => `
    <button class="entry-row${index === state.deltaIndex ? " active" : ""}" type="button" data-entry="${index}">
      <span class="entry-index">${String(index).padStart(2, "0")}</span>
      <span class="entry-name"><span class="entry-id">${escapeHtml(shortId(entry.id, 10))}</span><span class="entry-type">${escapeHtml(entry.kind)} · type ${entry.type_value}${entry.type_value === 6 || entry.type_value === 7 ? " · delta" : ""}</span></span>
      <span class="entry-size">${formatBytes(entry.size)}</span>
    </button>
  `).join("");
  $("entryList").querySelectorAll("[data-entry]").forEach((button) => {
    button.addEventListener("click", () => {
      state.deltaIndex = Number(button.dataset.entry);
      renderPack();
      selectObject(entries[state.deltaIndex].id, false);
    });
  });
  const entry = entries[state.deltaIndex];
  if (!entry) return;
  const isDelta = entry.type_value === 6 || entry.type_value === 7;
  $("deltaBase").textContent = isDelta ? shortId(entry.base_id, 10) : "—";
  $("deltaBaseOffset").textContent = isDelta ? (entry.base_offset ?? "REF") : "—";
  $("deltaSizes").textContent = isDelta ? `${formatBytes(entry.delta_size)} → ${formatBytes(entry.result_size)}` : "—";
  $("deltaOps").textContent = isDelta ? String(entry.operations?.length || 0) : "0";
  const operations = isDelta ? entry.operations || [] : [];
  const total = entry.result_size || operations.reduce((sum, operation) => sum + operation.size, 0) || 1;
  $("deltaVisual").innerHTML = operations.map((operation) => {
    const width = Math.max(0.4, (operation.size / total) * 100);
    return `<span class="delta-segment ${operation.op}" style="width:${width}%" title="${escapeHtml(operation.op)} ${operation.size} bytes"></span>`;
  }).join("");
  $("deltaCursorEnd").textContent = isDelta ? `输出终点 ${entry.result_size} bytes` : "非 delta 对象";
  let cursor = 0;
  $("deltaTable").innerHTML = operations.map((operation) => {
    const start = cursor;
    cursor += operation.size;
    return `<tr>
      <td>${operation.index}</td>
      <td class="op-${operation.op}">${operation.op === "copy" ? "COPY" : "INSERT"}</td>
      <td>${operation.op === "copy" ? operation.offset : "—"}</td>
      <td>${operation.size}</td>
      <td>${operation.op === "insert" ? escapeHtml((operation.data_hex || "").slice(0, 48)) + ((operation.data_hex || "").length > 48 ? "…" : "") : `base[${operation.offset}..${operation.offset + operation.size})`}</td>
    </tr>`;
  }).join("") || `<tr><td colspan="5" class="faint">该对象不包含 delta 指令。</td></tr>`;
  const note = $("packNote");
  note.classList.toggle("warn", !isDelta);
  note.querySelector("span").textContent = isDelta
    ? "所有 offset、size 与指令均由 MoonBit pack 核心解释；浏览器只负责渲染。"
    : "当前选择的是普通 pack 对象。请选择标记为 delta 的条目查看指令导航。";
  if (state.packBytes) {
    verifyPackChecksum(state.packBytes, pack.algo).then((check) => {
      $("packChecksum").textContent = `checksum: ${check.valid ? "有效" : "失败"} · ${pack.algo}`;
    }).catch(() => {
      $("packChecksum").textContent = "checksum: 无法计算";
    });
  }
}

function resetWorkspace() {
  state.graph = null;
  state.pack = null;
  state.packBytes = null;
  state.selectedId = null;
  state.objectCache.clear();
  $("packPanel").hidden = true;
  renderGraph();
  $("inspector").innerHTML = `<div class="muted small">点击关系图中的节点，查看对象元数据、原始内容与实时哈希校验。</div>`;
  $("objectSource").textContent = "等待选择";
}

async function boot() {
  try {
    const module = await WebAssembly.compile(await (await fetch("./main.wasm", { cache: "no-cache" })).arrayBuffer());
    state.runtime = createRuntime(module);
    detectV2();
  } catch (error) {
    setCoreStatus(false, "WASM 加载失败");
    toast(`无法加载 WASM：${error.message}`, true);
    return;
  }

  $("fixtureRepo").addEventListener("click", () => loadRepoFixture().catch((error) => toast(error.message, true)));
  $("fixturePack").addEventListener("click", () => loadPackFixture().catch((error) => toast(error.message, true)));
  $("parseButton").addEventListener("click", parseAll);
  $("algorithm").addEventListener("change", () => {
    if (state.files.length > 0) parseAll();
  });
  $("dropzone").addEventListener("click", () => $("fileInput").click());
  $("fileInput").addEventListener("change", (event) => handleFiles(event.target.files));
  for (const eventName of ["dragenter", "dragover"]) {
    $("dropzone").addEventListener(eventName, (event) => {
      event.preventDefault();
      $("dropzone").classList.add("drag");
    });
  }
  for (const eventName of ["dragleave", "drop"]) {
    $("dropzone").addEventListener(eventName, (event) => {
      event.preventDefault();
      $("dropzone").classList.remove("drag");
    });
  }
  $("dropzone").addEventListener("drop", (event) => handleFiles(event.dataTransfer.files));
  $("zoomIn").addEventListener("click", () => { state.zoom = Math.min(2.5, state.zoom * 1.2); applyGraphZoom(); });
  $("zoomOut").addEventListener("click", () => { state.zoom = Math.max(0.5, state.zoom / 1.2); applyGraphZoom(); });
  $("zoomReset").addEventListener("click", () => { state.zoom = 1; applyGraphZoom(); });

  await loadRepoFixture();
}

boot();
