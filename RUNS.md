# Collection runs

Each run lists the collector commit its binary was built from, the exact command, and where the output is. All runs use the reth archive snapshot at block 26,622,392 (see `infra/provision.sh`) on the AWS i4i.4xlarge described in the README.

## recent: the last 1,000,000 blocks

- Blocks 25,622,393 to 26,622,392, the snapshot's head, in 50,000-block ranges.
- Collector: `e4dc655`, binary `/data/bin/ecrecover-collector-e4dc655`. It passes `validation/check_block.sh` on blocks 21,000,000 and 26,622,000.
- Output: `/data/out/recent/` on the instance. Started 2026-12-14 18:58 UTC as the systemd unit `collect-recent`, logging to `/data/collect-recent.log`.
- Command:

  ```sh
  run_ranges.sh /data/bin/ecrecover-collector-e4dc655 /data/reth /data/out/recent 25622393 26622392 50000 \
    --num-tasks 48 --blocks-per-chunk 250
  ```

## recent-emptyframeinput: superseded

The first attempt at the same range, stopped after one finished range (blocks 25,622,393 to 25,672,392). A build from before e4dc655 read frame calldata with an evm2 call meant for precompiles, so every `frames.input` is `0x`; the `calls` table is correct. Output kept at `/data/out/recent-emptyframeinput/`. Don't use it for reported numbers.
