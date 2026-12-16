#!/usr/bin/env bash
# Converts the finished ranges of a collection run (zstd TSV from collector/run_ranges.sh) to Parquet,
# newest first. Each <in-root>/<start>-<end>/ with a DONE file becomes <out-root>/<start>-<end>/ with
# calls.parquet, frames.parquet, logs.parquet (if the run has logs) and a copy of DONE that also
# records this script's sha256. A range is written to a temporary directory and renamed into place,
# so a range in <out-root> is complete. Ranges already there are skipped: rerun it as more ranges
# finish and it converts only the new ones.
#
# Every column gets a fixed type, so all ranges share one schema: a range where a column is always
# empty, such as signer_warm before Berlin or every column of a range with no calls, would otherwise
# get VARCHAR. Integers are BIGINT; everything else, including value, is VARCHAR.
# Rows are sorted by block_number, tx_index and then frame_seq (log_seq for logs), so each row
# group covers a narrow block range and queries filtered by block read only the row groups they need.
# All columns are kept as they are, plus derived columns that let queries skip large columns:
#   calls.signer      the recovered signer, the last 20 bytes of a 32-byte output; NULL otherwise.
#                     Its larger dictionary limit gives every row group a bloom filter on it.
#   frames.selector   the first 4 bytes of input, as '0x' and 8 hex digits (shorter if input is)
#   frames.input_len  the length of input in bytes
#   logs.topic0       the first topic, NULL for LOG0
# analysis/ddb.sh adds the same columns to TSV runs; keep the two in sync.
# Usage: to_parquet.sh <in-root> <out-root>   Needs DuckDB at $DUCKDB (default /data/bin/duckdb).
# DuckDB uses $THREADS threads (default 4, to leave most cores to a running collector).
# Set $MEMORY_LIMIT, such as 16GB, when running several at once: each sort otherwise assumes it
# has most of the machine, and DuckDB spills to its working directory beyond the limit.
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
  sql="SET threads = ${THREADS:-4};${MEMORY_LIMIT:+ SET memory_limit = '$MEMORY_LIMIT';}
COPY (SELECT *, CASE WHEN length(output) = 66 THEN '0x' || right(output, 40) END::VARCHAR AS signer
      FROM $(csv calls "'block_number': 'BIGINT', 'tx_index': 'BIGINT', 'frame_seq': 'BIGINT', 'parent_seq': 'BIGINT', 'depth': 'BIGINT', 'gas_forwarded': 'BIGINT', 'gas_used': 'BIGINT', 'signer_warm': 'BIGINT', 'tx_origin': 'VARCHAR', 'tx_to': 'VARCHAR', 'caller': 'VARCHAR', 'code_address': 'VARCHAR', 'call_kind': 'VARCHAR', 'value': 'VARCHAR', 'input': 'VARCHAR', 'stop': 'VARCHAR', 'output': 'VARCHAR'")
      ORDER BY block_number, tx_index, frame_seq)
  TO '$tmp/calls.parquet' (FORMAT parquet, COMPRESSION zstd, DICTIONARY_SIZE_LIMIT 1000000);
COPY (SELECT *, substr(input, 1, 10)::VARCHAR AS selector, ((length(input) - 2) // 2)::BIGINT AS input_len
      FROM $(csv frames "'block_number': 'BIGINT', 'tx_index': 'BIGINT', 'frame_seq': 'BIGINT', 'parent_seq': 'BIGINT', 'depth': 'BIGINT', 'gas_limit': 'BIGINT', 'gas_left': 'BIGINT', 'caller': 'VARCHAR', 'address': 'VARCHAR', 'code_address': 'VARCHAR', 'code_hash': 'VARCHAR', 'call_kind': 'VARCHAR', 'value': 'VARCHAR', 'stop': 'VARCHAR', 'input': 'VARCHAR'")
      ORDER BY block_number, tx_index, frame_seq)
  TO '$tmp/frames.parquet' (FORMAT parquet, COMPRESSION zstd);"
  if ls "$src"/logs-*.tsv.zst >/dev/null 2>&1; then sql+="
COPY (SELECT *, nullif(split_part(topics, ',', 1), '')::VARCHAR AS topic0
      FROM $(csv logs "'block_number': 'BIGINT', 'tx_index': 'BIGINT', 'frame_seq': 'BIGINT', 'log_seq': 'BIGINT', 'topics': 'VARCHAR', 'data': 'VARCHAR'")
      ORDER BY block_number, tx_index, log_seq)
  TO '$tmp/logs.parquet' (FORMAT parquet, COMPRESSION zstd);"
  fi
  "$DUCKDB" -bail -c "$sql" > /dev/null
  { cat "$src/DONE"; echo "parquet_converter_sha256=$SHA"; } > "$tmp/DONE"
  rm -rf "$dst"; mv "$tmp" "$dst"
  echo "$(date -u +%FT%TZ) range $r converted in $(( $(date +%s) - t0 ))s"
done
