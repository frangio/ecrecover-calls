#!/usr/bin/env bash
# Runs ecrecover-collector over [FROM, TO] in fixed-size ranges, one output directory per range.
# A range gets a DONE file only when reth reports re-executing exactly that range without invalid
# blocks, and all three output files exist. Ranges with DONE are skipped, so rerunning resumes. DONE
# records the collector commit, the binary's sha256, and reth's success line.
# With NEWEST_FIRST=1, ranges are cut back from <to> and run from newest to oldest; the oldest one
# is shorter if needed. Otherwise they are cut forward from <from> and run oldest first.
# Usage: [NEWEST_FIRST=1] run_ranges.sh <binary> <datadir> <out-root> <from> <to> <range-size> [extra re-execute args...]
set -euo pipefail
BIN=$1 DATADIR=$2 OUT=$3 FROM=$4 TO=$5 SIZE=$6
shift 6
EXTRA=("$@")  # extra re-execute args
for arg in "${EXTRA[@]}"; do
  # reth exits 0 after skipping invalid blocks, which would leave their calls out silently.
  [[ $arg == --skip-invalid-blocks* ]] && { echo "refusing --skip-invalid-blocks" >&2; exit 2; }
done
ulimit -n 1048576 2>/dev/null || sudo prlimit --pid $$ --nofile=1048576:1048576
BIN_SHA256=$(sha256sum "$BIN" | cut -d' ' -f1)

run_range() {
  local start=$1 end=$2
  local dir="$OUT/$start-$end"
  [ -f "$dir/DONE" ] && return
  rm -rf "$dir"; mkdir -p "$dir"
  local t0=$(date +%s) code=0 want log commit
  ECRECOVER_OUT="$dir" "$BIN" re-execute --datadir "$DATADIR" --from "$start" --to "$end" "${EXTRA[@]}" \
    > "$dir/run.log" 2>&1 || code=$?
  # reth also exits 0 when interrupted or when it clamps --to to its head, so check what it did.
  want="Re-executed successfully start_block=$start end_block=$end total_executed_blocks=$((end - start + 1)) "
  log=$(sed 's/\x1b\[[0-9;]*m//g' "$dir/run.log")
  commit=$(grep -oP '^ecrecover-collector commit=\K\S+' <<< "$log" || true)
  if [ $code -ne 0 ] || [ -z "$commit" ] || ! grep -qF "$want" <<< "$log" \
    || [ "$(ls "$dir"/calls-*.tsv.zst "$dir"/frames-*.tsv.zst "$dir"/logs-*.tsv.zst | wc -l)" -ne 3 ]; then
    echo "$(date -u +%FT%TZ) range $start-$end FAILED exit=$code; see $dir/run.log" >&2
    exit 1
  fi
  echo "$(date -u +%FT%TZ) range $start-$end done in $(( $(date +%s) - t0 ))s"
  printf 'collector_commit=%s\nbinary_sha256=%s\nreth=%s\n' "$commit" "$BIN_SHA256" \
    "$(grep -F "$want" <<< "$log" | sed 's/.*INFO //')" > "$dir/DONE.tmp"
  mv "$dir/DONE.tmp" "$dir/DONE"
}

if [ "${NEWEST_FIRST:-}" = 1 ]; then
  for ((end = TO; end >= FROM; end -= SIZE)); do
    start=$((end - SIZE + 1)); ((start < FROM)) && start=$FROM
    run_range "$start" "$end"
  done
else
  for ((start = FROM; start <= TO; start += SIZE)); do
    end=$((start + SIZE - 1)); ((end > TO)) && end=$TO
    run_range "$start" "$end"
  done
fi
echo "$(date -u +%FT%TZ) all ranges done"
