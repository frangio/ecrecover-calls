#!/usr/bin/env bash
# Prepares a fresh Ubuntu machine (such as an AWS i4i.4xlarge with Ubuntu 26.04) to run the
# collector: mounts the data disk at /data, installs the build toolchain, the reth v2.12.1
# release binary, and DuckDB, then starts the archive snapshot download as the systemd unit
# `reth-download`, logging to /data/download.log. The download is about 1.5 TB and takes ~50 min
# on an i4i.4xlarge; the unpacked snapshot is ~2.5 TB. DuckDB goes in /usr/local/bin, on PATH.
#
# Usage: sudo infra/provision.sh <data-disk-device>, such as /dev/nvme1n1. FORMATS THAT DEVICE.
# Set SNAPSHOT_MANIFEST= (empty) to download the latest snapshot instead of the pinned one.
set -euo pipefail
DEV=${1:?usage: provision.sh <data-disk-device>}
USER_NAME=${SUDO_USER:-ubuntu}
RETH_VERSION=v2.12.1
DUCKDB_VERSION=v2.0.1
# The snapshot our runs used: mainnet archive at block 26,622,392. snapshots.reth.rs keeps only
# recent ones; any later archive snapshot also contains every block before it.
SNAPSHOT_MANIFEST=${SNAPSHOT_MANIFEST-https://snapshots-r2.reth.rs/reth-1-archive-stable-26622392-1797181959/manifest.json}

# Instance-store NVMe is wiped when the instance stops, hence nofail.
if ! mountpoint -q /data; then
  mkfs.xfs -f "$DEV"
  mkdir -p /data
  echo "UUID=$(blkid -s UUID -o value "$DEV") /data xfs noatime,nofail,x-systemd.device-timeout=10 0 2" >> /etc/fstab
  mount /data
fi
chown "$USER_NAME:$USER_NAME" /data
mkdir -p /data/bin && chown "$USER_NAME:$USER_NAME" /data/bin

apt-get update -q
DEBIAN_FRONTEND=noninteractive apt-get install -yq build-essential clang libclang-dev pkg-config \
  libssl-dev git cmake zstd python3 curl
sudo -u "$USER_NAME" bash -c 'command -v cargo || [ -x ~/.cargo/bin/cargo ] || curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal'

cd /tmp
curl -sSfL "https://github.com/paradigmxyz/reth/releases/download/$RETH_VERSION/reth-$RETH_VERSION-x86_64-unknown-linux-gnu.tar.gz" | tar xz -C /data/bin reth
curl -sSfL "https://github.com/duckdb/duckdb/releases/download/$DUCKDB_VERSION/duckdb-cli-linux-amd64.tar.gz" | tar xz -C /usr/local/bin duckdb
chown "$USER_NAME:$USER_NAME" /data/bin/reth

systemd-run --unit=reth-download --uid="$USER_NAME" --gid="$USER_NAME" --working-directory=/data \
  -p StandardOutput=append:/data/download.log -p StandardError=append:/data/download.log \
  /data/bin/reth download -y --datadir /data/reth ${SNAPSHOT_MANIFEST:+--manifest-url "$SNAPSHOT_MANIFEST"} \
  --with-txs --with-senders --with-state-history --with-rocksdb --download-concurrency 16
echo "Snapshot download started; follow it with: tail -f /data/download.log"
