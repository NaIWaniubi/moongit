# Testing and compatibility methodology

Run `moon check --deny-warn`, `moon test -j 1`, native release build, `bash web/build.sh`, Node smoke and `python3 -I scripts/crosscheck.py`.

Correctness is checked against the real Git CLI for loose and packed objects, SHA-1 and SHA-256 repositories, index files and pack checksums. The browser explorer independently rechecks object hashes with Web Crypto. Unsupported cross-pack REF_DELTA and network operations are reported as explicit boundaries.
