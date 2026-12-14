#!/usr/bin/env bash
# Opens DuckDB with `calls`, `frames` and `logs` views over the finished ranges (those with a DONE file).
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
files() { for d in "$ROOT"/*/; do [ -f "$d/DONE" ] && ls "$d"$1-*.tsv.zst 2>/dev/null; done | sed "s/.*/'&'/" | paste -sd,; }
cat > "$INIT" <<SQL
-- Leave most cores to the collector while it runs.
SET threads = 4;
CREATE VIEW calls AS SELECT * FROM read_csv([$(files calls)],
  delim='\t', header=true, types={'value': 'VARCHAR'});
CREATE VIEW frames AS SELECT * FROM read_csv([$(files frames)],
  delim='\t', header=true, types={'value': 'VARCHAR'});
SQL
# Runs from before 9281595 have no logs table.
if [ -n "$(files logs)" ]; then cat >> "$INIT" <<SQL
CREATE VIEW logs AS SELECT * FROM read_csv([$(files logs)],
  delim='\t', header=true, types={'topics': 'VARCHAR', 'data': 'VARCHAR'});
SQL
fi
echo "Finished ranges: $(ls "$ROOT"/*/DONE 2>/dev/null | wc -l), collector commit $commits"
exec /data/bin/duckdb -init "$INIT"
