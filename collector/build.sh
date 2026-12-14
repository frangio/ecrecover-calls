#!/usr/bin/env bash
# Builds ecrecover-collector inside a reth v2.12.1 checkout, the version the snapshot was built with.
# The binary records the collector commit it was built from: that of the source's git checkout,
# with -dirty for uncommitted changes, or $COLLECTOR_COMMIT for a copy outside git.
# Usage: build.sh <collector-src-dir> <work-dir>
set -euo pipefail
SRC=$(realpath "$1")
WORK=$2
if git -C "$SRC" rev-parse --git-dir >/dev/null 2>&1; then
  COLLECTOR_COMMIT=$(git -C "$SRC" rev-parse --short HEAD)
  [ -z "$(git -C "$SRC" status --porcelain -- .)" ] || COLLECTOR_COMMIT+=-dirty
fi
export COLLECTOR_COMMIT=${COLLECTOR_COMMIT:?set COLLECTOR_COMMIT when the source is not a git checkout}
RETH_COMMIT=749867fecaafa39bdc1b176976df0cee2c8f8f37  # v2.12.1

mkdir -p "$WORK"
if [ ! -d "$WORK/reth" ]; then
  git clone -q https://github.com/paradigmxyz/reth.git "$WORK/reth"
fi
cd "$WORK/reth"
git checkout -q "$RETH_COMMIT"

rm -rf bin/ecrecover-collector
cp -r "$SRC" bin/ecrecover-collector
rm -f bin/ecrecover-collector/build.sh
grep -q '"bin/ecrecover-collector/"' Cargo.toml || sed -i 's|^members = \[|members = [\n    "bin/ecrecover-collector/",|' Cargo.toml

source "$HOME/.cargo/env"
cargo build --release -p ecrecover-collector
