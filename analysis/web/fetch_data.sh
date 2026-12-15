#!/usr/bin/env bash
# Copies the output of analysis/verifiers.sql, analysis/sourcify_names.sql, analysis/method_ids.py and analysis/eth_labels.py from the collection machine into analysis/web/data.
# Usage: fetch_data.sh <ssh-host> <remote-dir>, such as: fetch_data.sh ubuntu@$EC2_HOST /data/out/analysis/verifiers-recent
set -euo pipefail
HERE=$(dirname "$(realpath "$0")")
mkdir -p "$HERE/data"
scp ${SSH_KEY:+-i "$SSH_KEY"} "$1:$2/groups.json" "$1:$2/totals.json" "$1:$2/names.json" "$1:$2/signatures.json" "$1:$2/eth_labels.json" "$HERE/data/"
