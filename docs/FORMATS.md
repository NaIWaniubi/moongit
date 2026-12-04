# MoonGit format notes

## Objects

Loose objects are zlib streams containing `<kind> <size>\0<payload>`. Object ids hash the same header and payload with SHA-1 or SHA-256.

## Packfiles

Pack headers and sizes are big-endian. Object payloads are zlib streams. OFS_DELTA uses Git's variable-width negative offset encoding; REF_DELTA names the base object id.

Delta copy instructions keep bit 7 set. Bits 0–3 select up to four little-endian offset bytes; bits 4–6 select up to three little-endian size bytes. A decoded size of zero means `0x10000`. Insert instructions have bit 7 clear and store the literal length in the low seven bits. The pack object header size for a delta is the uncompressed delta instruction length; the delta header's second varint is the result object size.

## Index

Index v2/v3 entries contain ten big-endian 32-bit stat fields, the object id, flags, path bytes, NUL termination, and 8-byte padding. The file ends with the repository algorithm's checksum.

## Validation

The test suite includes Git's empty-blob SHA-1 golden id, a real one-blob pack, delta copy/insert (including opcode `0xb0`), output-boundary rejection, index round-trip, and a real repository fixture. Node smoke additionally parses a real `git pack-objects --delta-base-offset` fixture and a synthetic REF_DELTA pack. The Python cross-check compares against Git CLI output.
