#!/usr/bin/env bash
# Writes the summary table of each range of a Parquet run (analysis/to_parquet.sh), newest first: the
# distinct (block_number, verifier, verifier_selector, app, app_selector) of the calls to 0x01 in
# that range.
# analysis/explore.py reads it.
#   verifier           the code address of the frame that called 0x01 (calls.code_address),
#                      '(none)' for a transaction sent straight to 0x01
#   verifier_selector  that frame's selector (frames.selector)
#   app                walking up from that frame, the code address of the first frame that is not
#                      pass-through by the rules in <pass-through.csv>; if every frame up to the
#                      top-level call is pass-through, the top-level frame's. A proxy forwarding the
#                      call (its child on the path is a DELEGATECALL with the same selector) is
#                      reported as the code it forwards to, so the app is always an implementation,
#                      like the verifier. '(none)' for a transaction sent straight to 0x01.
#   app_selector       that frame's selector
# README.md (Pass-through frames) gives the test a frame must pass to be pass-through. A rule has a
# match kind and a value:
#   verifier  the frame's code address is value, such as Permit2
#   selector  the frame's selector is value, such as isValidSignature (0x1626ba7e)
# Each finished <parquet-root>/<start>-<end>/ becomes <out-root>/<start>-<end>/ with summary.parquet
# and a copy of DONE that also records this script's and the rules file's sha256. A range is written
# to a temporary directory and renamed into place. A range whose DONE names another script or other
# rules is rebuilt, so rerun it after editing the rules or as more ranges are converted.
# Usage: summary.sh <parquet-root> <pass-through.csv> <out-root>
#   Needs DuckDB at $DUCKDB (default /data/bin/duckdb).
set -euo pipefail
IN=$1 RULES=$2 OUT=$3
DUCKDB=${DUCKDB:-/data/bin/duckdb}
SHA=$(sha256sum "$0" | cut -d' ' -f1) RSHA=$(sha256sum "$RULES" | cut -d' ' -f1)
mkdir -p "$OUT"
for r in $(cd "$IN" && ls -d [0-9]*-[0-9]*/ | tr -d / | sort -t- -k1,1nr); do
  src="$IN/$r" dst="$OUT/$r" tmp="$OUT/.$r.tmp"
  [ -f "$src/DONE" ] || continue
  grep -qx "summary_sha256=$SHA" "$dst/DONE" 2>/dev/null && grep -qx "pass_through_sha256=$RSHA" "$dst/DONE" && continue
  t0=$(date +%s)
  rm -rf "$tmp"; mkdir -p "$tmp"
  "$DUCKDB" -bail -c "
CREATE TEMP TABLE pt AS
SELECT match, lower(value) AS value
FROM read_csv('$RULES', header = true, all_varchar = true, delim = ',', quote = '\"', escape = '\"');
CREATE TEMP TABLE pt_check AS
SELECT error('unknown match kind in $RULES: ' || match) FROM pt WHERE match NOT IN ('verifier', 'selector');
CREATE TEMP TABLE f AS
SELECT block_number AS b, tx_index AS t, frame_seq AS s, parent_seq AS p, code_address AS code, selector AS sel,
  call_kind AS kind,
  coalesce(code_address IN (SELECT value FROM pt WHERE match = 'verifier')
           OR selector IN (SELECT value FROM pt WHERE match = 'selector'), false) AS pass
FROM read_parquet('$src/frames.parquet');
CREATE TEMP TABLE c AS
SELECT DISTINCT block_number AS b, tx_index AS t, parent_seq AS s, coalesce(code_address, '(none)') AS verifier
FROM read_parquet('$src/calls.parquet');
COPY (
  -- res and rsel: the frame's code and selector, or, when its child on the path is a DELEGATECALL
  -- with the same selector (a proxy forwarding the call), the child's.
  WITH RECURSIVE w(b, t, verifier, selector, sel, kind, res, rsel, pass, p) AS (
    SELECT c.b, c.t, c.verifier, f.sel, f.sel, f.kind, f.code, f.sel, f.pass, f.p
    FROM c JOIN f ON f.b = c.b AND f.t = c.t AND f.s = c.s
    UNION ALL
    SELECT w.b, w.t, w.verifier, w.selector, f.sel, f.kind,
      CASE WHEN w.kind = 'DelegateCall' AND w.sel IS NOT DISTINCT FROM f.sel THEN w.res ELSE f.code END,
      CASE WHEN w.kind = 'DelegateCall' AND w.sel IS NOT DISTINCT FROM f.sel THEN w.rsel ELSE f.sel END,
      f.pass, f.p
    FROM w JOIN f ON f.b = w.b AND f.t = w.t AND f.s = w.p
    WHERE w.pass)
  SELECT DISTINCT b AS block_number, verifier, selector AS verifier_selector, res AS app, rsel AS app_selector FROM w WHERE NOT pass OR p IS NULL
  UNION
  SELECT DISTINCT b, verifier, NULL, '(none)', NULL FROM c WHERE s IS NULL
  ORDER BY app, app_selector, verifier, verifier_selector, block_number
) TO '$tmp/summary.parquet' (FORMAT parquet, COMPRESSION zstd);" > /dev/null
  { cat "$src/DONE"; echo "summary_sha256=$SHA"; echo "pass_through_sha256=$RSHA"; } > "$tmp/DONE"
  rm -rf "$dst"; mv "$tmp" "$dst"
  echo "$(date -u +%FT%TZ) range $r summarized in $(( $(date +%s) - t0 ))s"
done
