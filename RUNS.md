# Collection runs

Each run lists the collector commit its binary was built from, the exact command, and where the output is. All runs use the reth archive snapshot at block 26,622,392 (see `infra/provision.sh`) on the AWS i4i.4xlarge described in the README.

## full: the whole chain, newest first

- Blocks 1 to 26,622,392 in 50,000-block ranges cut back from the head, run from newest to oldest so recent data arrives first. The oldest range, blocks 1 to 22,392, is shorter.
- Collector: `51b69f8`, the same binary as `recent2`. Its 20 ranges were hard-linked into the output root before the start, so they are reused, not re-executed.
- Output: `/data/out/full/` on the instance. Started 2026-12-15 02:34 UTC as the systemd unit `collect-full`, logging to `/data/collect-full.log`. While it runs, finished ranges form a contiguous span ending at the head.
- Command:

  ```sh
  NEWEST_FIRST=1 run_ranges.sh /data/bin/ecrecover-collector-51b69f8 /data/reth /data/out/full 1 26622392 50000 \
    --num-tasks 48 --blocks-per-chunk 250
  ```

## full-pq: Parquet copy of full

- `/data/out/full-pq/` on the instance, written by `analysis/to_parquet.sh` from `/data/out/full`. Each range's `DONE` is the original plus the converter's sha256, `8ea799d41269637aadc51933f8014a031557b7731c70c510094f4cc640cb206c`, the version committed with this entry: fixed column types, rows sorted by block, and the `signer` column.
- Converted 2026-12-16 from 22:57 UTC as six systemd units, `parquet-sorted-0` to `-5`, logging to `/data/parquet-sorted.log`. Each converted every sixth range, through a directory of symlinks to them, into `/data/out/full-pq.new`, which then replaced `full-pq`. The output is the same as one run of the converter over all of `full`, which is:

  ```sh
  THREADS=4 MEMORY_LIMIT=14GB analysis/to_parquet.sh /data/out/full /data/out/full-pq
  ```

- Earlier conversions, replaced by this one: from 2026-12-15 13:25 UTC alongside the collection, with types inferred per range, so columns that were always empty in a range came out as text; and on 2026-12-16 at 18:48 UTC with fixed types but unsorted rows and no `signer`.

## Published data

- `https://ecrecover.frangio.lol/v1/`, the custom domain of the Cloudflare R2 bucket `ecrecover-data`: `calls`, `frames` and `logs` from `full-pq`, one file per range, with `manifest.csv`, the DuckLake catalog `ecrecover.ducklake`, and `README.md` from `infra/dataset-card.md`.
- Published from the instance as the systemd unit `publish-r2`, logging to `/data/publish.log`, with the R2 token in `/data/publish/r2.env`:

  ```sh
  infra/publish.sh r2:ecrecover-data/v1 https://ecrecover.frangio.lol/v1 \
    calls=/data/out/full-pq frames=/data/out/full-pq logs=/data/out/full-pq
  ```

- Rerun it after reconverting: it uploads only changed files and rebuilds the manifest and catalog.

## Derived data snapshot 2026-12-17

- `https://ecrecover.frangio.lol/analysis/2026-12-17/`, 1,071 files listed in its `SHA256SUMS`; fetch with `infra/fetch_analysis.sh`. Uploaded with rclone from copies of the instance's files whose sha256 matched.
- `full-summary`: all 533 ranges of `full-pq`, built 2026-12-16 22:43 UTC by `analysis/summary.sh` at commit `ef032cc` with `analysis/pass_through.csv` at the same commit (39 rules). Each range's `DONE` records both sha256s.
- `verifiers-full`: built 2026-12-15 17:00 UTC, while the full collection was still running, so it covers only blocks 14,772,393 to 26,622,392. Verifiers seen only in earlier blocks have no entry; the report page falls back to `sourcify-min` for their names.
- `sourcify-min` and the names in `verifiers-full`: Sourcify's export downloaded 2026-12-14 23:11 to 23:26 UTC. `eth_labels.csv`: eth-labels commit `d9b21ae`.

## recent2: the last 1,000,000 blocks, with logs

- Blocks 25,622,393 to 26,622,392, in 50,000-block ranges, like `recent`, with the `logs` table added.
- Collector: `51b69f8`, binary `/data/bin/ecrecover-collector-51b69f8`. It passes `validation/check_block.sh`, calls and logs, on blocks 4,000,000, 10,000,000, 21,000,000 and 26,622,000.
- Output: `/data/out/recent2/` on the instance. Started 2026-12-14 22:06 UTC as the systemd unit `collect-recent2`, logging to `/data/collect-recent2.log`.
- Command:

  ```sh
  run_ranges.sh /data/bin/ecrecover-collector-51b69f8 /data/reth /data/out/recent2 25622393 26622392 50000 \
    --num-tasks 48 --blocks-per-chunk 250
  ```

## recent: the last 1,000,000 blocks, without logs

- Blocks 25,622,393 to 26,622,392, the snapshot's head, in 50,000-block ranges.
- Collector: `9223790`, binary `/data/bin/ecrecover-collector-9223790`. It passes `validation/check_block.sh` on blocks 4,000,000, 10,000,000, 21,000,000 and 26,622,000.
- Output: `/data/out/recent/` on the instance. Its `DONE` files were written empty and backfilled afterwards with the commit, the binary's sha256 and reth's success line from each range's `run.log`, since its binary predates `DONE` metadata. Ran 2026-12-14 19:12 to 21:16 UTC as the systemd unit `collect-recent`, logging to `/data/collect-recent.log`: 20 ranges, 49,254,107 calls. Its frames have a `topic0s` column, the topic0 of each event, filled only for frames that call `0x01` directly, and there is no `logs` table.
- Command:

  ```sh
  run_ranges.sh /data/bin/ecrecover-collector-9223790 /data/reth /data/out/recent 25622393 26622392 50000 \
    --num-tasks 48 --blocks-per-chunk 250
  ```

## Superseded runs

Don't use these for reported numbers. Both covered the start of the same range, and their output is kept on the instance.

- `recent-e4dc655`: two finished ranges (blocks 25,622,393 to 25,722,392) from `e4dc655`. `code_address` names an EIP-7702 delegated account instead of its delegate, which affected 3 of 24 calls in block 26,622,000. Top-level frames point at frame 0 as their parent.
- `recent-emptyframeinput`: one finished range (blocks 25,622,393 to 25,672,392) from a build before `e4dc655`. Every `frames.input` is `0x`, on top of the problems above.
