# MoonGit 接口契约（v2）

## 对象（`@moongit.objects`）

```mbt
pub enum ObjectKind { Blob, Tree, Commit, Tag }
pub struct ObjectId { bytes : Bytes }
pub struct GitObject { kind : ObjectKind, data : Bytes, id : ObjectId }
pub enum HashAlgorithm { Sha1, Sha256 }

pub fn hash_object(kind : ObjectKind, data : Bytes, algo : HashAlgorithm) -> ObjectId
pub fn parse_loose(data : Bytes, algo : HashAlgorithm) -> Result[GitObject, ObjectError] raise
pub fn encode_loose(obj : GitObject, algo : HashAlgorithm) -> Bytes
```

- loose object 解压后格式：`<kind> <size>\0<payload>`。
- `ObjectId` 长度由算法决定；解析时拒绝错误长度和非法 hex。
- `parse_loose` 校验 header、实际大小和 zlib Adler-32，并重新计算对象 id。

## 仓库（`@moongit.repository`）

```mbt
pub struct Repository {
  root : String
  git_dir : String
  algo : HashAlgorithm
  // pack_locations / pack_cache 为内部只读缓存
}
pub struct Commit {
  id : ObjectId
  tree : ObjectId
  parents : Array[ObjectId]
  author : String
  committer : String
  message : String
}

pub fn Repository::open(root : String) -> Repository raise RepoError
pub fn Repository::head(self : Repository) -> String raise RepoError
pub fn Repository::read(self : Repository, id : ObjectId) -> GitObject raise RepoError
pub fn Repository::resolve(self : Repository, rev : String) -> ObjectId raise RepoError
pub fn Repository::read_commit(self : Repository, id : ObjectId) -> Commit raise RepoError
pub fn Repository::rev_walk(self : Repository, from : ObjectId, limit : Int) -> Array[Commit] raise RepoError
```

仓库读取保持只读。`Repository::read` 先查 loose object，再查 `objects/pack/*.idx` 与对应 `.pack`；pack idx 仅支持 v2。pack 内 OFS_DELTA/REF_DELTA 正常解析，跨 pack 的 REF_DELTA base 当前返回 `RepoError::UnsupportedCrossPackDelta`，损坏或缺失的 idx/pack 返回 `RepoError::InvalidPack`。当前浏览器演示通过显式文件列表解析对象，不依赖服务端仓库路径。

## Pack（`@moongit.pack`）

```mbt
pub enum DeltaOperation {
  Copy(Int, Int) // offset, size
  Insert(Bytes)
}

pub struct PackEntryInfo {
  offset : Int
  type_value : Int
  declared_size : Int
  kind : ObjectKind
  base_offset : Int?
  base_id : ObjectId?
  delta_size : Int?
  result_size : Int?
  operations : Array[DeltaOperation]
  object : GitObject
}

pub struct PackParseResult {
  version : Int
  count : Int
  objects : Array[GitObject]
  entries : Array[PackEntryInfo]
  checksum_valid : Bool
}

pub fn parse_pack_detailed(
  data : Bytes,
  algo : HashAlgorithm,
  resolve_ref : (ObjectId) -> GitObject raise PackError,
) -> PackParseResult raise PackError

pub fn parse_pack(
  data : Bytes,
  algo : HashAlgorithm,
  resolve_ref : (ObjectId) -> GitObject raise PackError,
) -> Array[GitObject] raise PackError

pub fn apply_delta(base : Bytes, delta : Bytes) -> Bytes raise PackError
```

### Delta 语义

- copy 指令 bit7 必须为 1；bits 0-3 是 offset 的 4 个小端字节，bits 4-6 是 size 的 3 个小端字节。
- size 字段为 0 时按 Git 规范解释为 `0x10000`。
- insert 指令 bit7 为 0，低 7 位是后续 literal 字节数；0 非法。
- delta header 的 `declared_size` 是 **delta 指令数据长度**；结果对象大小由 delta 第二个 varint 声明。
- 每条指令追加前检查输出边界，禁止超过 `result_size`。
- `parse_pack` 保留旧签名和返回类型，内部委托 `parse_pack_detailed`。

## Index（`@moongit.index`）

```mbt
pub struct IndexEntry { path : String, id : ObjectId, mode : Int, stage : Int }
pub struct PackIndexEntry { id : ObjectId, offset : Int }
pub fn parse_index(data : Bytes, algo : HashAlgorithm) -> Array[IndexEntry] raise IndexError
pub fn parse_pack_index(data : Bytes, algo : HashAlgorithm) -> Array[PackIndexEntry] raise IndexError
pub fn encode_index(entries : Array[IndexEntry], algo : HashAlgorithm) -> Bytes
```

v2/v3；路径按 Git 字节序排序；stage 0/1/2/3。

## CLI

```text
moongit cat-file REPO TYPE OBJECT [--out FILE]
moongit log REPO [--max-count N]
moongit show REPO REV
moongit index REPO
moongit pack FILE
```

成功 stdout JSON；错误退出码 2。所有操作只读，不修改仓库。

## WASM v1（兼容协议）

```text
["moongit-web-v1", "parse", looseHex, "sha1"|"sha256"]
```

返回：

```json
{"kind":"blob","id":"...","size":6}
```

旧调用不需要修改。

## WASM v2（仓库对象探索器）

运行时由 `web/runtime.mjs` 将协议名规范化为 MoonBit argv。所有 Git 语义由 `src/web/protocol.mbt` 与 `@moongit.pack` 核心完成。

### inspect

```text
["moongit-web-v2", "inspect", algo, looseHex]
```

返回：

```json
{
  "protocol":"moongit-web-v2",
  "command":"inspect",
  "algo":"sha1",
  "object":{"kind":"blob","id":"...","size":6,"data_hex":"..."}
}
```

### graph

```text
["moongit-web-v2", "graph", algo, rootId, objectCount, looseHex...]
```

- `rootId` 为空时选择第一个 commit。
- 返回 `nodes / edges / missing / root_id / algo`。
- commit 边：`tree`、`parent`；tree 边：条目名；tag 边：target。
- 缺失引用以 `kind:"missing"` 节点保留，不静默丢弃。

### pack

```text
["moongit-web-v2", "pack", algo, packHex, baseCount, baseLooseHex...]
```

- `baseLooseHex` 用于解析 pack 外部 REF_DELTA base。
- 返回 `version / count / checksum_valid / entries / graph / algo`。
- 每个 entry 包含 `offset / type_value / declared_size / base_offset / base_id / delta_size / result_size / operations / id / size / data_hex`。
- `operations` 中 copy 为 `{op:"copy",offset,size}`，insert 为 `{op:"insert",size,data_hex}`。
- pack graph 根优先级：`tag → commit → tree → 第一个对象`；delta base 关系只出现在 entry 诊断中，不混入 Git 引用边。

### 限制与错误

- 单个 loose / pack / base hex 输入上限 8 MiB。
- zlib 默认解压上限 64 MiB；pack 对象数上限 100,000、单对象 64 MiB、总输出 128 MiB、delta 指令 1,000,000。
- 错误统一返回 `{"error":"..."}`；WASI exit code 保持为空，由浏览器显示。
- REF_DELTA 缺少外部 base 时返回 `pack delta base not found`。
- pack trailer 不匹配返回 `pack checksum mismatch`。
