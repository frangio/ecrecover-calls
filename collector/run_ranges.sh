#!/usr/bin/env bash
# Runs ecrecover-collector over [FROM, TO] in fixed-size ranges, one output directory per range.
# A range whose directory has a DONE file is skipped, so rerunning resumes after a failure.
# Usage: run_ranges.sh <binary> <datadir> <out-root> <from> <to> <range-size> [extra re-execute args...]
set -uo pipefail
BIN=$1 DATADIR=$2 OUT=$3 FROM=$4 TO=$5 SIZE=$6
shift 6
ulimit -n 1048576 2>/dev/null || sudo prlimit --pid $$ --nofile=1048576:1048576

for ((start = FROM; start <= TO; start += SIZE)); do
  end=$((start + SIZE - 1)); ((end > TO)) && end=$TO
  dir="$OUT/$start-$end"
  [ -f "$dir/DONE" ] && continue
  rm -rf "$dir"; mkdir -p "$dir"
  t0=$(date +%s)
  ECRECOVER_OUT="$dir" "$BIN" re-execute --datadir "$DATADIR" --from "$start" --to "$end" "$@" \
    > "$dir/run.log" 2>&1
  code=$?
  if [ $code -ne 0 ]; then
    echo "$(date -u +%FT%TZ) range $start-$end FAILED exit=$code" >&2
    exit $code
  fi
  echo "$(date -u +%FT%TZ) range $start-$end done in $(( $(date +%s) - t0 ))s"
  touch "$dir/DONE"
done
echo "$(date -u +%FT%TZ) all ranges done"
