# Collection runs

Each run lists the collector commit its binary was built from, the exact command, and where the output is. All runs use the reth archive snapshot at block 26,622,392 (see `infra/provision.sh`) on the AWS i4i.4xlarge described in the README.

## recent: the last 1,000,000 blocks

- Blocks 25,622,393 to 26,622,392, the snapshot's head, in 50,000-block ranges.
- Collector: `9223790`, binary `/data/bin/ecrecover-collector-9223790`. It passes `validation/check_block.sh` on blocks 4,000,000, 10,000,000, 21,000,000 and 26,622,000.
- Output: `/data/out/recent/` on the instance. Its `DONE` files were written empty and backfilled afterwards with the commit, the binary's sha256 and reth's success line from each range's `run.log`, since its binary predates `DONE` metadata. Started 2026-12-14 19:12 UTC as the systemd unit `collect-recent`, logging to `/data/collect-recent.log`.
- Command:

  ```sh
  run_ranges.sh /data/bin/ecrecover-collector-9223790 /data/reth /data/out/recent 25622393 26622392 50000 \
    --num-tasks 48 --blocks-per-chunk 250
  ```

## Superseded runs

Don't use these for reported numbers. Both covered the start of the same range, and their output is kept on the instance.

- `recent-e4dc655`: two finished ranges (blocks 25,622,393 to 25,722,392) from `e4dc655`. `code_address` names an EIP-7702 delegated account instead of its delegate, which affected 3 of 24 calls in block 26,622,000. Top-level frames point at frame 0 as their parent.
- `recent-emptyframeinput`: one finished range (blocks 25,622,393 to 25,672,392) from a build before `e4dc655`. Every `frames.input` is `0x`, on top of the problems above.
