#!/usr/bin/env bash
# Downloads Sourcify's full Parquet export (https://docs.sourcify.dev/docs/repository/download-dataset/,
# about 140 GB) into <dir>, keeping the bucket's v2/<table>/<file>.parquet layout. Files already
# present with the listed size are skipped, so rerunning resumes and picks up new or changed files.
# Writes the listing it used to <dir>/listing.tsv (key, size, last modified, etag) as the snapshot record.
# Usage: fetch_sourcify.sh <dir> [parallel downloads, default 8]
set -euo pipefail
DIR=$1 JOBS=${2:-8}
BASE=https://export.sourcify.dev
mkdir -p "$DIR"

# List every object, following the bucket listing's pagination.
: > "$DIR/listing.tsv.tmp"
marker=
while :; do
  page=$(curl -sSf "$BASE/?prefix=v2/&max-keys=1000${marker:+&marker=$marker}")
  grep -oP '<Contents>.*?</Contents>' <<< "$page" |
    sed -E 's|.*<Key>([^<]+)</Key>.*<LastModified>([^<]+)</LastModified>.*<ETag>"?([^<"]+)"?</ETag>.*<Size>([0-9]+)</Size>.*|\1\t\4\t\2\t\3|' \
    >> "$DIR/listing.tsv.tmp"
  grep -q '<IsTruncated>true</IsTruncated>' <<< "$page" || break
  marker=$(grep -oP '(?<=<NextMarker>)[^<]+' <<< "$page")
done
mv "$DIR/listing.tsv.tmp" "$DIR/listing.tsv"
echo "$(wc -l < "$DIR/listing.tsv") files, $(awk -F'\t' '{s += $2} END {printf "%.1f GB", s / 1e9}' "$DIR/listing.tsv")"

# Download what is missing or has a different size, writing to a temporary name first.
awk -F'\t' '$1 ~ /\.parquet$/ {print $1 "\t" $2}' "$DIR/listing.tsv" |
  while IFS=$'\t' read -r key size; do
    f="$DIR/$key"
    [ -f "$f" ] && [ "$(stat -c %s "$f")" = "$size" ] && continue
    printf '%s\n' "$key"
  done |
  xargs -r -P "$JOBS" -I{} sh -c 'mkdir -p "$(dirname "$1/$2")" && curl -sSfL --retry 5 -o "$1/$2.part" "$3/$2" && mv "$1/$2.part" "$1/$2" || { echo "failed: $2" >&2; exit 255; }' _ "$DIR" {} "$BASE"

# Check every file against the listing.
bad=$(awk -F'\t' '$1 ~ /\.parquet$/' "$DIR/listing.tsv" | while IFS=$'\t' read -r key size _; do
  [ -f "$DIR/$key" ] && [ "$(stat -c %s "$DIR/$key")" = "$size" ] || echo "$key"; done | wc -l)
[ "$bad" -eq 0 ] || { echo "$bad files missing or with the wrong size" >&2; exit 1; }
echo "complete"
