#!/bin/sh
# Smoke test for the Fidibo KOReader plugin, off the device.
#
#   ./run.sh              local checks only
#   ./run.sh --network    the live API too (FIDJWT, or FID_PHONE+FID_PASS)
#
# TQ_BACKEND=pure forces the pure-Lua AES; TQ_CRYPTO_LIB points the OpenSSL
# fast path at brew's libcrypto.
set -e
cd "$(dirname "$0")"

export TQ_PLUGIN=../../../koreader/fidibo.koplugin
if [ -z "$TQ_CRYPTO_LIB" ] && command -v brew >/dev/null 2>&1; then
    TQ_CRYPTO_LIB="$(brew --prefix openssl@3 2>/dev/null)/lib/libcrypto.dylib"
    [ -f "$TQ_CRYPTO_LIB" ] || TQ_CRYPTO_LIB=""
    export TQ_CRYPTO_LIB
fi

MODE="${1:---local}"
[ "$MODE" = "--network" ] || MODE="--local"

echo "backend lib: ${TQ_CRYPTO_LIB:-<system>}"
exec luajit test_smoke.lua "$MODE"