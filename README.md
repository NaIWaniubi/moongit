# MoonGit · 仓库对象探索器

**Pure MoonBit Git object, packfile, index, and repository client — native CLI plus an award-focused WASM repository explorer.**

MoonGit 在浏览器内真实解析 loose 与 pack 对象，构建 blob / tree / commit / tag 关系图，并导航 OFS_DELTA / REF_DELTA 的 base、offset、结果大小与指令序列。Git 语义解析由 MoonBit WASM 核心完成；JavaScript 只负责 File API、Web Crypto 独立校验和渲染，不上传文件。

## 快速开始

```bash
moon update
moon check --deny-warn
moon test -j 1
moon build --target native --release cmd/main

bin=_build/native/release/build/cmd/main/main.exe
$bin log testdata/repo-git
$bin show testdata/repo-git HEAD
$bin index testdata/repo-git
$bin cat-file testdata/repo-git blob ce013625030ba8dba906f756967f9e9ca394464a
```

`cat-file` 默认输出包含 `data_hex` 的 JSON；`--out FILE` 写入原始字节。

## 浏览器探索器

```bash
bash web/build.sh
cd web
python -m http.server 8080
```

打开 `http://127.0.0.1:8080`。

- **初始仓库**：真实 Git fixture，展示 `commit → tree → blob`。
- **OFS Delta Pack**：由 `git pack-objects --delta-base-offset` 生成的真实 pack，包含 5 个对象和 1 个 OFS_DELTA。
- **本地上传**：可多选 `.pack` 或 loose object；REF_DELTA 所需的外部 base 对象请一并选择。
- **对象检查器**：展示元数据、原始内容、SHA-1 / SHA-256 实时摘要。
- **Delta 导航**：展示 base id、base offset、delta 大小、结果大小、指令表和输出序列可视化。

所有文件通过 `File.arrayBuffer()` 读入内存，由 `moongit-web-v2` 协议交给 MoonBit WASM；不会发送到服务器。单个 hex 输入上限为 8 MiB。

## 协议

旧协议保持兼容：

```text
["moongit-web-v1", "parse", looseHex, "sha1"|"sha256"]
```

新协议由 MoonBit 核心实现：

```text
["moongit-web-v2", "inspect", algo, looseHex]
["moongit-web-v2", "graph", algo, rootId, objectCount, looseHex...]
["moongit-web-v2", "pack", algo, packHex, baseCount, baseLooseHex...]
```

`graph` 返回 `nodes / edges / missing`；`pack` 返回 `entries / graph / checksum_valid`，每个 delta entry 包含 `base_offset / base_id / delta_size / result_size / operations`。完整契约见 [INTERFACES.md](INTERFACES.md)。

## Node smoke

```bash
node test/web_node_check.mjs
node test/web_v2_node_check.mjs
node test/web_ui_check.mjs
python3 -I test/web_ui_smoke.py
```

该命令依次覆盖：

1. 旧 `moongit-web-v1` loose-object WASM 协议；
2. 新 `inspect` 与 SHA-256 对象哈希；
3. 新 `graph` 对象关系图；
4. 真实 OFS_DELTA pack、delta 指令和 checksum；
5. 合成 REF_DELTA pack 与外部 base 解析；
6. Web Crypto 对对象哈希和 pack trailer 的独立复核。

## 支持范围

- SHA-1 和 SHA-256 对象 id。
- blob / tree / commit / tag 对象头和 loose zlib 流。
- DEFLATE stored / fixed / dynamic Huffman 解码与 stored-block 编码。
- Pack v2/v3、OFS_DELTA、REF_DELTA、copy/insert 指令和 pack checksum。
- Delta 指令诊断：offset、base、结果大小、指令序列。
- Index v2/v3、pack idx v2、HEAD/refs、commit 解析、rev-walk。
- 原生仓库在 loose object 缺失时读取 `objects/pack/*.idx` 与对应 `.pack`，并缓存已解析 pack。
- 原生 CLI 与中文响应式 WASM 对象探索器。

## 验证

```bash
moon check --deny-warn
moon test -j 1
moon build --target native --release cmd/main
bash web/build.sh
node test/web_node_check.mjs
python3 -I scripts/crosscheck.py
```

真实证据与未解决风险见 [submission/EVIDENCE.md](submission/EVIDENCE.md)。

当前最终结果：MoonBit 31/31、Node 38/38、native/WASM 93,229 字节、Git CLI packed/loose/SHA-256 外部对拍全部通过。

## 边界

- 不提供 network transport、clone/fetch/push、working-tree status 或 textual diff。
- 浏览器单次 hex 参数限制 8 MiB；超大仓库应先拆分或使用原生 CLI。
- zlib 默认解压上限 64 MiB；pack 对象数上限 100,000、单对象 64 MiB、总输出 128 MiB、delta 指令 1,000,000，超限返回明确资源错误。
- REF_DELTA 的 pack 外部 base 不在 pack 内时，必须通过上传 loose object 提供。
- 原生 `Repository::read` 支持 pack 内 OFS_DELTA/REF_DELTA；若 REF_DELTA base 位于另一个 pack，返回 `UnsupportedCrossPackDelta`，不会静默退回 loose-only 查找。
- `web/main.wasm` 是构建产物；修改 MoonBit 源码后必须重新执行 `bash web/build.sh`，否则页面会提示需要重建。
- Web Crypto 需要安全上下文；请通过 `localhost` 或 HTTPS 访问，而非直接双击 `file://`。

## License & third-party notices

Moongit itself is licensed under Apache-2.0 (full text in [`LICENSE`](LICENSE)), copyright Chen Yongrun (NaIWaniubi). Declared dependency: `moonbitlang/x` 0.5.6 (Apache-2.0) for crypto/filesystem/process helpers.

The distributed `web/main.wasm` embeds MoonBit `core` object code (the runtime library linked in by `moon build`). Upstream moonbitlang/core is distributed under Apache-2.0 together with a NOTICE file; per Apache-2.0 §4(d) the retained notices ship with this product in [`NOTICE`](NOTICE) — including the global "International Digital Economy Academy (IDEA)" attribution — and `web/build.sh` stages `web/LICENSE` + `web/NOTICE` so the browser bundle carries them as well. The web page footer links to LICENSE/NOTICE and states the core attribution.

The bundled `testdata/repo-git` and `testdata/repo-git-packed` fixtures are original minimal repositories. They intentionally contain no Git upstream sample hooks or other third-party scripts. `node test/fixture_license_check.mjs` fails CI if a `hooks/*.sample` fixture or known Git sample-hook attribution is reintroduced.
