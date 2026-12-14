#!/usr/bin/env bash
# Runs the collector on one block and compares its output with a callTracer trace of that block.
# Each ecrecover call must match as a whole: tx index, caller, gas forwarded, gas used, input,
# output, and the calldata of the frame that made it. Every row must belong to the block, frame
# keys must be unique, and every call's parent frame must be present. Each log of a frame with an
# ecrecover call beneath it must match too (tx index, frame, topics, data), except for frames
# that reverted or sit below one that did, whose logs callTracer drops.
# Usage: check_block.sh <collector-binary> <datadir> <block> <trace.json[.zst]>
set -euo pipefail
BIN=$1 DATADIR=$2 BLOCK=$3 TRACE=$(realpath "$4")
HERE=$(dirname "$(realpath "$0")")
ulimit -n 1048576 2>/dev/null || sudo prlimit --pid $$ --nofile=1048576:1048576
OUT=$(mktemp -d)
ECRECOVER_OUT=$OUT "$BIN" re-execute --datadir "$DATADIR" --from "$BLOCK" --to "$BLOCK" > "$OUT/run.log" 2>&1
zstdcat "$OUT"/calls-*.tsv.zst > "$OUT/calls.tsv"
zstdcat "$OUT"/frames-*.tsv.zst > "$OUT/frames.tsv"
zstdcat "$OUT"/logs-*.tsv.zst > "$OUT/logs.tsv"

python3 -I "$HERE/expected.py" calls "$TRACE" | sort > "$OUT/want"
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

python3 -I "$HERE/expected.py" logs "$TRACE" | sort > "$OUT/want_logs"
# Frames sorted so parents (lower frame_seq) come first; a frame's logs count if it and every
# ancestor succeeded.
{ tail -n +2 "$OUT/frames.tsv" | sort -t$'\t' -k2,2n -k3,3n; echo '#logs'; tail -n +2 "$OUT/logs.tsv"; } |
awk -F'\t' -v OFS='\t' '
  $0 == "#logs" {inlogs = 1; next}
  !inlogs {ok[$2 SUBSEP $3] = ($14 ~ /^(Stop|Return|SelfDestruct)$/) && ($4 == "" || ok[$2 SUBSEP $4]); next}
  ok[$2 SUBSEP $3] {print $2, $3, $5, $6}' | tr 'A-F' 'a-f' | sort > "$OUT/got_logs"

status=0
for what in "" _logs; do
  if cmp -s "$OUT/want$what" "$OUT/got$what"; then
    echo "block $BLOCK: $(wc -l < "$OUT/want$what") ${what:-_calls} rows match" | sed 's/ _/ /'
  else
    echo "block $BLOCK: ${what:-_calls} MISMATCH (want$what vs got$what in $OUT)" | sed 's/ _/ /'
    diff "$OUT/want$what" "$OUT/got$what" | cut -c1-200 | head
    status=1
  fi
done
[ $status -eq 0 ] && rm -rf "$OUT"
exit $status
