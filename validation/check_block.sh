#!/usr/bin/env bash
# Runs the collector on one block and compares its output with a callTracer trace of that block.
# Each ecrecover call must match as a whole: tx index, caller, gas forwarded, gas used, input,
# output, and the calldata of the frame that made it. Every row must belong to the block, frame
# keys must be unique, and every call's parent frame must be present.
# Usage: check_block.sh <collector-binary> <datadir> <block> <trace.json[.zst]>
set -euo pipefail
BIN=$1 DATADIR=$2 BLOCK=$3 TRACE=$(realpath "$4")
HERE=$(dirname "$(realpath "$0")")
ulimit -n 1048576 2>/dev/null || sudo prlimit --pid $$ --nofile=1048576:1048576
OUT=$(mktemp -d)
ECRECOVER_OUT=$OUT "$BIN" re-execute --datadir "$DATADIR" --from "$BLOCK" --to "$BLOCK" > "$OUT/run.log" 2>&1
zstdcat "$OUT"/calls-*.tsv.zst > "$OUT/calls.tsv"
zstdcat "$OUT"/frames-*.tsv.zst > "$OUT/frames.tsv"

python3 -I "$HERE/expected.py" "$TRACE" | sort > "$OUT/want"
awk -F'\t' -v OFS='\t' -v block="$BLOCK" '
  FNR == 1 {next}
  $1 != block {print "row from block " $1 > "/dev/stderr"; bad = 1}
  {key = $2 SUBSEP $3}
  FILENAME ~ /frames/ {if (key in input) {print "duplicate frame " $2 "/" $3 > "/dev/stderr"; bad = 1}
                       input[key] = $15; next}
  key in seen {print "duplicate call " $2 "/" $3 > "/dev/stderr"; bad = 1}
  {seen[key] = 1; parent = $2 SUBSEP $4}
  !(parent in input) {print "call " $2 "/" $3 " has no parent frame" > "/dev/stderr"; bad = 1}
  {print $2, $8, $13, $14, $12, $16, input[parent]}
  END {exit bad}' "$OUT/frames.tsv" "$OUT/calls.tsv" | tr 'A-F' 'a-f' | sort > "$OUT/got"

if cmp -s "$OUT/want" "$OUT/got"; then
  echo "block $BLOCK: $(wc -l < "$OUT/want") calls match"
  rm -rf "$OUT"
else
  echo "block $BLOCK: MISMATCH (want vs got in $OUT)"; diff "$OUT/want" "$OUT/got" | cut -c1-200 | head
  exit 1
fi
