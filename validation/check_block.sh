#!/usr/bin/env bash
# Runs the collector on one block and compares its output with a callTracer trace of that block:
# every ecrecover call (tx index, caller, gas forwarded, gas used, input, output) and the calldata
# of the frame that made it must match exactly.
# Usage: check_block.sh <collector-binary> <datadir> <block> <trace.json[.zst]>
set -euo pipefail
BIN=$1 DATADIR=$2 BLOCK=$3 TRACE=$(realpath "$4")
HERE=$(dirname "$(realpath "$0")")
ulimit -n 1048576 2>/dev/null || sudo prlimit --pid $$ --nofile=1048576:1048576
OUT=$(mktemp -d)
ECRECOVER_OUT=$OUT "$BIN" re-execute --datadir "$DATADIR" --from "$BLOCK" --to "$BLOCK" > "$OUT/run.log" 2>&1
zstdcat "$OUT"/calls-*.tsv.zst > "$OUT/calls.tsv"
zstdcat "$OUT"/frames-*.tsv.zst > "$OUT/frames.tsv"

python3 -I "$HERE/expected.py" calls "$TRACE" | sort > "$OUT/want_calls"
awk -F'\t' -v OFS='\t' 'NR > 1 {print $2, $8, $13, $14, $12, $16}' "$OUT/calls.tsv" | sort > "$OUT/got_calls"
python3 -I "$HERE/expected.py" parents "$TRACE" | sort > "$OUT/want_parents"
awk -F'\t' -v OFS='\t' 'FNR == 1 {next} FILENAME ~ /frames/ {input[$2 SUBSEP $3] = $15; next}
  {print $2, input[$2 SUBSEP $4]}' "$OUT/frames.tsv" "$OUT/calls.tsv" | sort > "$OUT/got_parents"

status=0
for what in calls parents; do
  if cmp -s "$OUT/want_$what" "$OUT/got_$what"; then
    echo "block $BLOCK $what: $(wc -l < "$OUT/want_$what") rows match"
  else
    echo "block $BLOCK $what: MISMATCH (want vs got in $OUT)"; diff "$OUT/want_$what" "$OUT/got_$what" | cut -c1-200 | head
    status=1
  fi
done
[ $status -eq 0 ] && rm -rf "$OUT"
exit $status
