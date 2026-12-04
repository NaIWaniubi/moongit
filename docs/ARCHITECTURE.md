# Architecture

MoonGit keeps format parsing independent from transport and working-tree operations.

- `src/objects` defines blob/tree/commit/tag objects and SHA-1/SHA-256 identities.
- `src/zlib` implements the DEFLATE subset required for loose objects and pack streams.
- `src/pack` parses pack v2/v3, OFS_DELTA/REF_DELTA, copy/insert instructions and checksums.
- `src/index` reads index v2/v3 and pack idx v2; `src/repository` resolves refs, commits and rev-walks.
- `cmd/main` provides native repository access; `src/web` exposes inspect/graph/pack diagnostics to the WASM object explorer.

Resource limits are explicit: object count, output bytes, delta instructions and decompressed size all return typed errors instead of silently truncating.
