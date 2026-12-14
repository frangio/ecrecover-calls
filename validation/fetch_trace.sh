#!/usr/bin/env bash
# Saves a block's callTracer trace from an RPC that serves debug_traceBlockByNumber, such as one
# found with probe_rpcs.sh. Usage: fetch_trace.sh <rpc-url> <block> > <block>.calltracer.json.zst
set -euo pipefail
curl -sSf -m 300 -X POST -H 'content-type: application/json' --data \
  "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"debug_traceBlockByNumber\",\"params\":[\"$(printf '0x%x' "$2")\",{\"tracer\":\"callTracer\"}]}" \
  "$1" | zstd -19 -q
