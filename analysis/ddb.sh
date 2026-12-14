#!/usr/bin/env bash
# Opens DuckDB with `calls` and `frames` views over the finished ranges (those with a DONE file).
# Refuses ranges whose DONE files name different collector commits, or none.
# Usage: ddb.sh [out-root]   (default /data/out/recent). Needs DuckDB at /data/bin/duckdb.
set -euo pipefail
ROOT=${1:-/data/out/recent}
commits=$(for d in "$ROOT"/*/DONE; do [ -f "$d" ] || continue
  grep -oP '^collector_commit=\K\S+' "$d" || echo "none($d)"; done | sort -u)
if [ "$(wc -l <<< "$commits")" -ne 1 ] || [[ -z $commits || $commits == none* ]]; then
  echo "finished ranges must all name one collector commit; found:" >&2; echo "$commits" >&2; exit 1
fi
INIT=$(mktemp --suffix=.sql)
files() { for d in "$ROOT"/*/; do [ -f "$d/DONE" ] && ls "$d"$1-*.tsv.zst; done | sed "s/.*/'&'/" | paste -sd,; }
cat > "$INIT" <<SQL
-- Leave most cores to the collector while it runs.
SET threads = 4;
CREATE VIEW calls AS SELECT * FROM read_csv([$(files calls)],
  delim='\t', header=true, types={'value': 'VARCHAR'});
CREATE VIEW frames AS SELECT * FROM read_csv([$(files frames)],
  delim='\t', header=true, types={'value': 'VARCHAR'});
SQL
echo "Finished ranges: $(ls "$ROOT"/*/DONE 2>/dev/null | wc -l), collector commit $commits"
exec /data/bin/duckdb -init "$INIT"
