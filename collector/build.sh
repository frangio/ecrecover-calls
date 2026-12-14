#!/usr/bin/env bash
# Builds ecrecover-collector inside a reth v2.12.1 checkout, the version the snapshot was built with.
# Usage: build.sh <collector-src-dir> <work-dir>
set -euo pipefail
SRC=$(realpath "$1")
WORK=$2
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
