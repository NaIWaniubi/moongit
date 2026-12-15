# MoonGit evidence

Date: 2026-11-30. Toolchain: MoonBit 0.1.20261023, Git 2.55.0.windows.3, Node 24.22.1, Windows 10.0.22631 x64.

## 奖项级仓库对象探索器验收

| Gate | Command / Method | Result |
|---|---|---|
| Check | `moon check --deny-warn` | passed（主线程复检） |
| MoonBit tests | `moon test -j 1` | 21/21 passed（主线程复检，含 copy、资源限制与 zlib 输出上限回归） |
| Native | `moon build --target native --release cmd/main` | passed（主线程复检） |
| WASM | `bash web/build.sh` | passed（主线程复检） |
| Node smoke | `node test/web_node_check.mjs` | passed，真实输出见下 |
| UI contract | `node test/web_ui_check.mjs` | 16 passed |
| Browser UI | managed Chrome / CDP | repo 3 节点/2 边；pack 5 节点/4 边/1 delta；checksum 有效；console 0 错误 |
| Browser smoke | `python -I test/web_ui_smoke.py` | repo/pack/mobile 三场景通过，截图见下 |
| Mobile UI | 390 px iframe viewport | body/document 宽度均为 390 px，无横向溢出 |
| Git CLI | `python3 -I scripts/crosscheck.py` | SHA-1/SHA-256/index/log/pack passed |
| Clean clone | update/check/test/native/wasm/smoke/crosscheck | passed, 21/21 tests |

Node smoke 原始输出（`evidence/web-v2-smoke.log`）：

```text
moongit wasm smoke: 1 passed; real loose blob parsed
moongit wasm v2 smoke: 8 passed; graph 3 nodes/2 edges; OFS pack 5 objects/3 delta ops; REF_DELTA 2 objects; SHA-1/SHA-256 verified
```

浏览器验收原始指标（`evidence/web-ui-check.json`）：

```text
core status: moongit-web-v2 就绪
repo fixture: 3 objects / 2 edges / SHA-1 match
pack fixture: 5 objects / 4 edges / 1 delta / 5 entries / 3 delta ops
delta: 14 B -> 9666 B, base offset 12, checksum valid
mobile: viewport 390, body 390, document 390, no horizontal overflow
console errors: 0
```

浏览器截图与原始结果：

- `evidence/object-explorer-browser.json`
- `evidence/object-explorer-repo.png`
- `evidence/object-explorer-pack.png`
- `evidence/object-explorer-mobile.png`

## 本轮实现

- 保留 `moongit-web-v1` loose-object 协议，旧 Node smoke 继续通过。
- 新增 MoonBit `moongit-web-v2`：`inspect`、`graph`、`pack`。
- 新增 `parse_pack_detailed`，输出 offset、base、delta/result size、指令序列和 checksum 状态；旧 `parse_pack` 签名不变。
- 浏览器仅使用 File API、Web Crypto 和渲染逻辑；Git/pack 语义全部由 MoonBit WASM 核心解析。
- 新增真实 `testdata/pack-fixture/delta.pack`，由 `git pack-objects --window=50 --depth=50 --delta-base-offset` 生成，`git verify-pack` 通过。
- 中文响应式 UI 支持真实 fixture、本地 pack/loose 上传、关系图、对象检查器和 delta 导航。

## 独立审查整改

### 1. Delta copy 位字段反转

Git copy 指令 bits 0-3 是 offset，bits 4-6 是 size；旧实现写反。真实 fixture 首条 `0xb0` 被错误解释为 offset=4874、size=65536，导致越界。

修复：按规范解析，并保留 `size == 0 => 0x10000`。

回归：MoonBit 新增 4874 字节 base 与 `0xb0 0x0a 0x13` 用例；旧 copy/insert 用例改为 `0x90 0x05`；越界用例改为真正进入输出边界检查的 `0x90 0x00`。

### 2. Delta header 大小语义错误

pack 对象头中的 delta `declared_size` 是 delta 指令数据长度，不是结果对象长度。真实 fixture 为 14 字节 delta、9666 字节结果。

修复：先校验 `payload.length() == declared_size`，再按 delta 第二个 varint 校验结果大小。

回归：Node smoke 断言真实 OFS_DELTA 的 `delta_size=14`、`result_size=9666`、`base_offset=12`、3 条指令和目标 id。

### 3. Pack graph 根选择不完整

旧逻辑按 pack 顺序选择第一个结构化对象，真实 fixture 先遇到 tree，导致 tag 不可达。

修复：根优先级改为 `tag → commit → tree → 第一个对象`。delta base 关系只保留在 entries 诊断中，不混入 Git 引用边。

回归：真实 pack graph 断言 5 节点/4 边；浏览器实测同样为 5/4。

### 4. 架构纠偏

初稿曾在 JS 中实现 Git/pack 语义解析，已移除。最终 `web/browser-utils.mjs` 只提供 hex、格式化与 Web Crypto 校验；`web/app.mjs` 只负责协议调用和渲染。对象遍历、base 解析、delta 指令解释和错误模型均位于 MoonBit 核心。

## 联合审查加固

- REF_DELTA 优先解析 pack 内已解析对象，只有缺失时才调用外部 base resolver；Node 覆盖 pack 内 base 与纯外部 base 两条路径。
- zlib 解压新增默认 64 MiB 输出上限与 `inflate_with_limit` / `inflate_prefix_with_limit`，stored/fixed/dynamic 块在追加前检查预算。
- pack 解析限制对象数 100,000、单对象 64 MiB、总输出 128 MiB、delta 指令 1,000,000，超限返回 `PackError::ResourceLimit`。
- 回归：MoonBit 21/21；Node v2 的 OFS/REF_DELTA、内部 base、资源限制与 checksum 拒绝全部通过。

## 未解决风险

- 单个 loose/pack/base hex 参数上限 8 MiB；更大仓库应使用原生 CLI 或拆分输入。
- REF_DELTA 的外部 base 若不在 pack 内，用户必须同时上传对应 loose object。
- Web Crypto 需要安全上下文；应通过 localhost 或 HTTPS 访问。
- 关系图使用 SVG 布局，超大对象图没有虚拟化；当前奖项演示规模流畅。
- 本代理按任务要求未运行 moon 构建/测试；MoonBit/native/WASM 通过结果来自主线程复检，Node 与浏览器结果由本代理实际执行。

## 最终 critic 整改（2026-11-30）

- 新增 `inflate_prefix_at(data, offset)`，BitReader 直接携带基础偏移；pack 解析不再每对象复制剩余数据，解压输入不再复制 `data[2:]`。
- 上传区改为原生 button；SVG 节点增加 button role、tabindex 与 Enter/Space 激活。
- 新增 pack idx v2 解析；`Repository::read` 支持 packed-refs 与 `objects/pack/*.idx/.pack`，惰性缓存 pack；跨 pack REF_DELTA 明确返回 `UnsupportedCrossPackDelta`。
- 最终复核补修：`resolve("master")` / `resolve("refs/heads/master")` 在 loose ref 被 git gc 删除后同样回退 packed-refs；MoonBit 27/27。
- 主线程串行复验：check 通过；MoonBit 27/27；native/WASM 93,189 字节；Node 38/38；Git CLI loose/packed/SHA-256 对拍全部通过。
- 原始日志：`evidence/review-fix-gates.log`、`evidence/git-crosscheck.json`。

## 2026-12-05 optimization

- Hardened delta varint overflow handling and pack reader bounds.
- Rejected unsafe index paths and ref paths that can escape the repository.
- Added regressions for overflowing delta varints, unsafe index paths, and ref traversal.
- `moon check --deny-warn`: passed; `moon test -j 1`: 30/30 passed.
- Native/WASM/Node smoke: passed; staged `web/main.wasm` 93,229 bytes.
- Git CLI loose/packed/SHA-256 cross-check: passed.

## 2026-12-05 critic remediation

- Added a pack-wide delta operation budget so retained `entries` cannot bypass memory limits.
- Exposed `apply_delta_with_limit` and added a regression; MoonBit tests are now 31/31.

## 2026-12-08 许可整改

- 删除 `testdata/repo-git/hooks/` 与 `testdata/repo-git-packed/hooks/` 共 28 个 Git 上游 sample hooks；仓库实现、MoonBit 测试、Node smoke 与 Git CLI 对拍均不读取这些文件。
- 新增 `test/fixture_license_check.mjs`：递归检查 `testdata` 与 `web/fixtures`，不存在 `hooks/*.sample`、Junio C Hamano 版权头或 Git `pre-rebase` 样例文本才通过。
- CI 在 Node smoke 前运行许可门禁，并将根目录 `LICENSE` 纳入上传产物。
- 测试仓库继续保持原创最小 fixture 定位，不分发 Git 模板脚本或 GPL 许可文本。
- 本轮复验：`moon check --deny-warn` 通过；MoonBit 31/31；native/WASM 构建通过；fixture 许可门禁通过；Node smoke 与 UI 16/16 通过；Git CLI loose/packed/SHA-256 对拍通过。

## 2026-12-15 NOTICE 署名保留整改（Apache-2.0 §4(d)）

- 评审否决点：`web/main.wasm` 分发的 MoonBit core 对象代码随附上游 NOTICE（含 International Digital Economy Academy / IDEA 全局署名），而报名树仅含 Apache 通用正文 `LICENSE`，页面、二进制与 CI 产物均无该保留声明。
- 新增根目录 `NOTICE`：声明 Moongit 自身 Apache-2.0 版权（Chen Yongrun / NaIWaniubi），并逐字保留上游 moonbitlang/core NOTICE 的 IDEA 全局署名；其余上游逐文件署名以引用方式指向上游 NOTICE，不额外推定未确认链接的第三方数学/随机数实现为本产物组成。
- `web/index.html` 页脚新增许可与署名行，链接 `./LICENSE`、`./NOTICE` 并声明 "Includes software from moonbitlang/core (Apache-2.0), see NOTICE."。
- `web/build.sh` 构建时将根目录 `LICENSE`/`NOTICE` 拷入 `web/` 分发目录；`web/LICENSE`、`web/NOTICE` 随页面一同分发。
- CI `upload-artifact` 打包清单由仅列 `LICENSE` 扩展为 `LICENSE`、`NOTICE`、`web/LICENSE`、`web/NOTICE`（及 `web/index.html`）。
- `README.md` 与 `PROPOSAL.md` 许可章节同步更新。
