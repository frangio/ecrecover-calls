#!/usr/bin/env bash
# Publishes the Parquet tables of a run to an rclone destination, such as a public Cloudflare R2
# bucket, for people to download or query over HTTPS. Each <table>=<root> names a table and the run
# whose <root>/<start>-<end>/<table>.parquet holds it, as written by analysis/to_parquet.sh. Only
# ranges with a DONE file are published, all from one collector commit and one to_parquet.sh, and
# every column must have the same type in every file of its table. The destination gets:
#   <table>/<start>-<end>.parquet  the data, uploaded first. rclone uploads only files that changed
#                                  and deletes nothing, so rerun it after reconverting.
#   manifest.csv        one row per file: table_name, range, url, rows, bytes, collector_commit,
#                       converter_sha256, sha256
#   ecrecover.ducklake  a read-only DuckLake catalog with one table per table name over the files'
#                       URLs. It holds each file's column statistics, so a query filtered by block
#                       skips files without opening them. Building it reads every file's footer
#                       through <public-url>, which also checks that the files are served.
#   README.md           infra/dataset-card.md, with {{BASE}} replaced by <public-url>
# R2 has no anonymous listing, so the manifest and the catalog are how readers find the files.
#
# For R2, set R2_ACCOUNT_ID, R2_ACCESS_KEY_ID and R2_SECRET_ACCESS_KEY and use the remote `r2:`:
#   infra/publish.sh r2:<bucket>/v1 https://<public-domain>/v1 \
#     calls=/data/out/full-pq frames=/data/out/full-pq logs=/data/out/full-pq
# Needs rclone, and DuckDB at $DUCKDB (default /data/bin/duckdb). Staging goes in $STAGE (default
# /data/publish-stage), which keeps each file's sha256 so reruns only hash changed files.
set -euo pipefail
DEST=$1 BASE=${2%/}; shift 2
DUCKDB=${DUCKDB:-/data/bin/duckdb}
STAGE=${STAGE:-/data/publish-stage}
CARD=$(cd "$(dirname "$0")" && pwd)/dataset-card.md
if [ -n "${R2_ACCOUNT_ID:-}" ]; then
  export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true \
    RCLONE_CONFIG_R2_ENDPOINT="https://$R2_ACCOUNT_ID.r2.cloudflarestorage.com" \
    RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
fi
die() { echo "$*" >&2; exit 1; }
ddb() { "$DUCKDB" -no-agent -bail "$@"; }

# Stage the files under their published paths as symlinks, and list them with their hashes.
rm -rf "$STAGE/files" "$STAGE/meta"; mkdir -p "$STAGE/files" "$STAGE/meta" "$STAGE/sums"
LIST=$STAGE/meta/list.csv
echo "table_name,range,bytes,collector_commit,converter_sha256,sha256" > "$LIST"
TABLES=()
for spec in "$@"; do
  t=${spec%%=*} root=${spec#*=}
  TABLES+=("$t"); mkdir -p "$STAGE/files/$t"
  for d in "$root"/[0-9]*-[0-9]*; do
    r=$(basename "$d") f=$d/$t.parquet s=$STAGE/sums/$t-$r
    [ -f "$d/DONE" ] && [ -f "$f" ] || continue
    ln -s "$f" "$STAGE/files/$t/$r.parquet"
    [ "$s" -nt "$f" ] || sha256sum "$f" | cut -d' ' -f1 > "$s"
    echo "$t,$r,$(stat -L -c %s "$f"),$(sed -n 's/^collector_commit=//p' "$d/DONE"),$(sed -n 's/^parquet_converter_sha256=//p' "$d/DONE"),$(cat "$s")" >> "$LIST"
  done
done
for col in 4:collector 5:to_parquet.sh; do
  v=$(tail -n +2 "$LIST" | cut -d, -f"${col%%:*}" | sort -u)
  [ "$(echo "$v" | wc -l)" = 1 ] && [ -n "$v" ] || die "expected files from one ${col#*:} version, found: ${v:-none}"
done
# Queries over a table's files fail when a column's type differs between them.
mixed=$(ddb -noheader -list -c "
  SELECT split_part(file_name, '/', -2) || '.' || name || ': ' || string_agg(DISTINCT type, ', ')
  FROM parquet_schema('$STAGE/files/*/*.parquet') WHERE num_children IS NULL
  GROUP BY split_part(file_name, '/', -2), name HAVING count(DISTINCT type) > 1")
[ -z "$mixed" ] || die "columns with more than one type across files:
$mixed"

echo "$(date -u +%FT%TZ) uploading $(( $(wc -l < "$LIST") - 1 )) files to $DEST"
rclone copy --copy-links --transfers 16 --s3-chunk-size 64M --s3-upload-concurrency 8 --stats 5m \
  "$STAGE/files" "$DEST"

ddb -c "
COPY (
  SELECT l.table_name, l.range, '$BASE/' || l.table_name || '/' || l.range || '.parquet' AS url,
         m.num_rows AS rows, l.bytes, l.collector_commit, l.converter_sha256, l.sha256
  FROM read_csv('$LIST', all_varchar = true) l
  JOIN parquet_file_metadata('$STAGE/files/*/*.parquet') m
    ON m.file_name = '$STAGE/files/' || l.table_name || '/' || l.range || '.parquet'
  ORDER BY l.table_name, split_part(l.range, '-', 1)::BIGINT
) TO '$STAGE/meta/manifest.csv' (HEADER);" > /dev/null

# The catalog registers each file by its public URL, after the upload. DuckLake can't create a
# catalog whose data path is a URL, so it is created with a local one and pointed at <public-url>
# afterwards. The SQL goes in on stdin: with every file's URL in it, it is too long for an argument.
CAT=$STAGE/meta/ecrecover.ducklake
{ echo "ATTACH 'ducklake:$CAT' AS lake (DATA_PATH '$STAGE/ducklake-data/');"
  for t in "${TABLES[@]}"; do
    echo "CREATE TABLE lake.$t AS FROM read_parquet('$STAGE/files/$t/$(awk -F, -v t="$t" '$1 == t { print $2; exit }' "$LIST").parquet') LIMIT 0;"
    awk -F, -v t="$t" -v b="$BASE" -v q="'" \
      '$1 == t { print "CALL ducklake_add_data_files(" q "lake" q ", " q t q ", " q b "/" t "/" $2 ".parquet" q ");" }' "$LIST"
  done
  echo "DETACH lake; ATTACH '$CAT' AS meta;"
  echo "UPDATE meta.ducklake_metadata SET value = '$BASE/' WHERE key = 'data_path';"
} | ddb > /dev/null
rm "$LIST"; sed "s|{{BASE}}|$BASE|g" "$CARD" > "$STAGE/meta/README.md"
rclone copy "$STAGE/meta" "$DEST"
echo "$(date -u +%FT%TZ) published $BASE/ecrecover.ducklake"
