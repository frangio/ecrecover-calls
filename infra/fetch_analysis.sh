#!/usr/bin/env bash
# Downloads a snapshot of the derived analysis data from the public bucket and checks every file
# against the snapshot's SHA256SUMS. No credentials needed. Rerun it to fetch files a failed run is missing;
# delete a file that fails its check to download it again. See README.md, "Derived data".
# Usage: fetch_analysis.sh <dest-dir> [snapshot, default 2026-12-17]
#   <dest-dir>/full-summary/<start>-<end>/{summary.parquet,DONE}  analysis/summary.sh output
#   <dest-dir>/verifiers-full/{names.json,signatures.json}        analysis/sourcify_names.sql and method_ids.py
#   <dest-dir>/sourcify-min/{names,signatures}.parquet            analysis/sourcify_min.sql
#   <dest-dir>/eth_labels.csv                                     analysis/eth_labels.py
set -euo pipefail
DEST=$1 SNAP=${2:-2026-12-17}
BASE=https://ecrecover.frangio.lol/analysis/$SNAP
mkdir -p "$DEST" && cd "$DEST"
# IPv4 only: Amp orbs have no working IPv6, and curl sometimes tries the domain's IPv6 addresses first.
curl -4 -sSf -o SHA256SUMS "$BASE/SHA256SUMS"
cut -c67- SHA256SUMS | xargs -P 4 -I{} sh -c '[ -s "$1" ] || { mkdir -p "$(dirname "$1")" && curl -4 -sSf --retry 5 --retry-all-errors -o "$1" "$2/$1"; }' _ {} "$BASE"
sha256sum --quiet -c SHA256SUMS
echo "$(wc -l < SHA256SUMS) files in $DEST match $BASE/SHA256SUMS"
