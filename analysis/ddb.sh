#!/usr/bin/env bash
# Opens DuckDB with `calls` and `frames` views over the finished ranges (those with a DONE file).
# Usage: ddb.sh [out-root]   (default /data/out/recent). Needs DuckDB at /data/bin/duckdb.
set -euo pipefail
ROOT=${1:-/data/out/recent}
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
echo "Finished ranges: $(ls "$ROOT"/*/DONE 2>/dev/null | wc -l)"
exec /data/bin/duckdb -init "$INIT"
