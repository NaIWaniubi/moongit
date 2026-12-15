# MoonGit 申报书底稿

## 项目名称

MoonGit — 纯 MoonBit Git 客户端库与对象浏览器

## 痛点

MoonBit 生态缺少可嵌入的 Git 对象读写能力。现有工具多依赖外部进程或大型运行时，难以在浏览器、WASM 和 native 工具间复用同一套验证逻辑。

## 方案

实现 SHA-1/SHA-256 对象 ID、zlib/DEFLATE、loose object、packfile 与 delta、index v2/v3、引用解析、commit 与 rev-walk，并提供 native CLI 与 WASM 对象浏览器。

## 生态增量

- 核心格式逻辑纯 MoonBit，可编 WASM。
- 真实 Git 仓库对拍，不依赖自证测试。
- pack delta 与校验和验证提供可审计正确性。
- CLI 支持 raw 导出与 JSON 检查。

## 验证

- 31/31 MoonBit 测试，Node 38/38。
- Git CLI 对拍：SHA-1 blob/log/index、SHA-256 仓库、pack 解析全部通过。
- native/WASM 构建、Node smoke、clean clone 通过。

## 演示

`log`/`show`/`index`/`cat-file` 读取真实 fixture；WASM 页面选择 loose object 并显示计算结果。

## 边界

v1 不做网络协议、working-tree status、文本 diff 或跨 pack 的 REF_DELTA；README 明确列出。

## 开源许可

MoonGit 本体采用 Apache-2.0，仓库根目录提供 `LICENSE` 与 `NOTICE`。`web/main.wasm` 链接并分发 MoonBit core 对象代码；依据 Apache-2.0 第 4(d) 项，根目录 `NOTICE` 保留上游 moonbitlang/core 发行包的署名（含 International Digital Economy Academy / IDEA 全局署名），`web/build.sh` 同时将 `LICENSE`/`NOTICE` 拷入 web 分发目录，页面页脚附许可与署名链接。两套测试仓库均为原创最小 fixture，只保留对象、引用、索引与 pack 数据；已移除全部 Git 上游 sample hooks，不分发第三方 GPL 脚本。CI 运行 `node test/fixture_license_check.mjs`，防止第三方脚本再次进入 fixture；CI 产物打包清单包含 `LICENSE` 与 `NOTICE`。
