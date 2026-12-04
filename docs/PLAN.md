# MoonGit 实施计划

## 目标

纯 MoonBit Git 客户端库与 native CLI：blob/tree/commit/tag、loose object、packfile 与 delta、index v2、status/diff/rev-walk、SHA-1/SHA-256、WASM 仓库浏览器。对标 go-git/libgit2，并以 Git CLI 为字节级真值。

## 切片

1. **S0 契约**：对象 ID、object 格式、错误、仓库只读边界。
2. **S1 对象**：zlib 解压/压缩、loose object、SHA-1 黄金向量。
3. **S2 pack**：PACK v2/v3、REF_DELTA/OFS_DELTA、delta apply、idx 读取。
4. **S3 index v2**：DIRC 解析、路径排序、stage、status。
5. **S4 高层**：tree walk、commit/tag、log、diff（Myers）、rev-walk。
6. **S5 CLI**：cat-file/log/show/status/diff/verify。
7. **S6 WASM**：浏览器选择本地目录/文件，展示 commit/tree/blob。
8. **S7 验收**：真实仓库与 `git cat-file`、`git log`、`git fsck` 对拍；100 MB pack；SHA-256 仓库。

## 验收断言

| ID | 断言 |
|---|---|
| GI-A1 | check/test/native/WASM 全绿 |
| GI-A2 | blob/tree/commit/tag 与 Git CLI 字节一致 |
| GI-A3 | pack delta 正确应用，100 MB pack 可读 |
| GI-A4 | index v2 status 与 Git CLI 一致 |
| GI-A5 | rev-walk 拓扑/日期策略有文档并对拍 |
| GI-A6 | 损坏对象返回明确错误，不 panic |
| GI-A7 | clean clone 构建通过 |

## 风险与回滚

- 网络协议（smart HTTP/SSH）不在 v1；只读本地仓库和 pack。
- SHA-256 支持必须显式检测 `extensions.objectFormat`，不能静默回退 SHA-1。
- pack 格式变更保留版本化 fixture；不修改被分析仓库。
