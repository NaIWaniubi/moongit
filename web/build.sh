#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
moon build --target wasm --release src/web
cp _build/wasm/release/build/src/web/web.wasm web/main.wasm
# Ship the license and retained third-party notices inside the web bundle
# (Apache-2.0 §4(d): the NOTICE text must accompany distributed object code).
cp LICENSE web/LICENSE
cp NOTICE web/NOTICE
printf 'staged web/main.wasm (%s bytes)\n' "$(wc -c < web/main.wasm)"
