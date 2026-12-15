#!/usr/bin/env bash
# Converts the finished ranges of a collection run (zstd TSV from collector/run_ranges.sh) to Parquet,
# newest first. Each <in-root>/<start>-<end>/ with a DONE file becomes <out-root>/<start>-<end>/ with
# calls.parquet, frames.parquet, logs.parquet (if the run has logs) and a copy of DONE that also
# records this script's sha256. A range is written to a temporary directory and renamed into place,
# so a range in <out-root> is complete. Ranges already there are skipped: rerun it as more ranges
# finish and it converts only the new ones.
#
# All columns are kept as they are, plus derived columns that let queries skip large columns:
#   frames.selector   the first 4 bytes of input, as '0x' and 8 hex digits (shorter if input is)
#   frames.input_len  the length of input in bytes
#   logs.topic0       the first topic, NULL for LOG0
# analysis/ddb.sh adds the same columns to TSV runs; keep the two in sync.
# Usage: to_parquet.sh <in-root> <out-root>   Needs DuckDB at $DUCKDB (default /data/bin/duckdb).
set -euo pipefail
IN=$1 OUT=$2
DUCKDB=${DUCKDB:-/data/bin/duckdb}
SHA=$(sha256sum "$0" | cut -d' ' -f1)
mkdir -p "$OUT"
for r in $(cd "$IN" && ls -d [0-9]*-[0-9]*/ | tr -d / | sort -t- -k1,1nr); do
  src="$IN/$r" dst="$OUT/$r" tmp="$OUT/.$r.tmp"
  [ -f "$src/DONE" ] && [ ! -f "$dst/DONE" ] || continue
  t0=$(date +%s)
  rm -rf "$tmp"; mkdir -p "$tmp"
  csv() { echo "read_csv('$src/$1-*.tsv.zst', delim='\t', header=true, types={$2})"; }
  sql="-- Leave most cores to the collector while it runs.
SET threads = 4;
COPY (SELECT * FROM $(csv calls "'value': 'VARCHAR'"))
  TO '$tmp/calls.parquet' (FORMAT parquet, COMPRESSION zstd);
COPY (SELECT *, substr(input, 1, 10) AS selector, (length(input) - 2) // 2 AS input_len
      FROM $(csv frames "'value': 'VARCHAR'"))
  TO '$tmp/frames.parquet' (FORMAT parquet, COMPRESSION zstd);"
  if ls "$src"/logs-*.tsv.zst >/dev/null 2>&1; then sql+="
COPY (SELECT *, nullif(split_part(topics, ',', 1), '') AS topic0
      FROM $(csv logs "'topics': 'VARCHAR', 'data': 'VARCHAR'"))
  TO '$tmp/logs.parquet' (FORMAT parquet, COMPRESSION zstd);"
  fi
  "$DUCKDB" -bail -c "$sql" > /dev/null
  { cat "$src/DONE"; echo "parquet_converter_sha256=$SHA"; } > "$tmp/DONE"
  rm -rf "$dst"; mv "$tmp" "$dst"
  echo "$(date -u +%FT%TZ) range $r converted in $(( $(date +%s) - t0 ))s"
done
