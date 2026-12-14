#!/usr/bin/env bash
# Probe chainlist mainnet RPCs for archive state and trace APIs.
# Usage: probe_rpcs.sh rpcs.json > results.tsv
set -u
JSON="$1"
OLD=0x1e8480   # block 2,000,000 (2016)
ADDR=0xde0B295669a9FD93d5F28D9Ec85E40f4cb697BAe  # EF wallet, funded since genesis

call() { # url method params
  curl -s -m 15 -X POST -H 'content-type: application/json' \
    --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$2\",\"params\":$3}" "$1" 2>/dev/null
}
short() { jq -r 'if .result != null then "ok" elif .error then ("err:" + (.error.message|tostring|.[0:60])) else "bad" end' 2>/dev/null || echo "noresp"; }

jq -r '.[] | select(.chainId==1) | .rpc[] | (if type=="object" then .url else . end)' "$JSON" \
  | grep -E '^https://' | grep -v '\${' | sort -u | while read -r url; do
  head=$(call "$url" eth_blockNumber '[]' | jq -r '.result // empty' 2>/dev/null)
  [ -z "$head" ] && { printf '%s\tdown\t-\t-\t-\n' "$url"; continue; }
  bal=$(call "$url" eth_getBalance "[\"$ADDR\",\"$OLD\"]" | short)
  tb=$(call "$url" trace_block "[\"$OLD\"]" | short)
  dt=$(call "$url" debug_traceBlockByNumber "[\"$OLD\",{\"tracer\":\"callTracer\"}]" | short)
  printf '%s\t%s\tstate:%s\ttrace_block:%s\tdebug_trace:%s\n' "$url" "$((head))" "$bal" "$tb" "$dt"
done
