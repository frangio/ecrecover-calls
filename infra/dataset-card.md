# Ethereum mainnet `ecrecover` calls

Every call to the `ecrecover` precompile (`0x0000000000000000000000000000000000000001`, or `0x01`) on Ethereum mainnet from block 1 through block 26,622,392 (archive snapshot from 2026-12-13 UTC), together with every call frame enclosing a call to `0x01` and every event emitted by those frames. We collected this dataset to study which contracts, wallets, and call patterns [EIP-8151](https://eips.ethereum.org/EIPS/eip-8151), which restricts `ecrecover` for accounts that have code, would break.

The collector, Parquet converter, validation scripts, and exact run logs live in the [repository](https://github.com/frangio/ecrecover-calls) (`RUNS.md` documents every run). The data is released under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/).

## Dataset at a glance

All numbers below come from the `Published data` release of run `full-pq` (converted from run `full` in `RUNS.md`). Each table is split into 533 contiguous block-range Parquet files: `1-22392` first, then 532 ranges of 50,000 blocks each through `26572393-26622392`.

| Table | Rows | Size | Files (empty) | First non-empty block | One row per |
|---|---:|---:|---:|---:|---|
| `calls` | 425,381,252 | 51.47 GB (47.93 GiB) | 533 (13) | 146,675 | Call to precompile `0x01` |
| `frames` | 487,561,872 | 98.37 GB (91.62 GiB) | 533 (14) | 594,933 | Call or create frame with a `0x01` call beneath it |
| `logs` | 331,316,287 | 20.99 GB (19.55 GiB) | 533 (19) | 594,933 | Event emitted directly by a frame in `frames` |
| **Total** | **1,244,259,411** | **170.83 GB (159.10 GiB)** | **1,599 (46)** | | |

Reproduce these counts from `{{BASE}}/manifest.csv` and the DuckLake catalog `{{BASE}}/ecrecover.ducklake`:

```sql
-- Row counts, sizes, and file counts (run `full-pq` / `Published data` in RUNS.md)
SELECT table_name,
       count(*) AS files,
       count(*) FILTER (rows = 0) AS empty_files,
       sum(rows) AS rows,
       sum(bytes) AS bytes,
       round(sum(bytes) / 1e9, 2) AS gb,
       round(sum(bytes) / (1024.0 ^ 3), 2) AS gib
FROM read_csv('{{BASE}}/manifest.csv')
GROUP BY ROLLUP (table_name)
ORDER BY table_name NULLS LAST;

-- First non-empty block per table (run `full-pq` / `Published data` in RUNS.md; run against downloaded ecrecover.ducklake)
SELECT t.table_name, s.min_value AS first_block, s.max_value AS last_block
FROM ducklake_table_column_stats s
JOIN ducklake_table t USING (table_id)
JOIN ducklake_column c USING (table_id, column_id)
WHERE c.column_name = 'block_number'
ORDER BY t.table_name;
```

### Files in this bucket

The Cloudflare R2 bucket has no anonymous directory listing, so `ecrecover.ducklake` and `manifest.csv` are how readers find the data files.

| Path | Description |
|---|---|
| `{{BASE}}/README.md` | This dataset card |
| `{{BASE}}/ecrecover.ducklake` | Read-only [DuckLake](https://ducklake.select) catalog (built with DuckDB v2.0.1) pointing at the public Parquet URLs and storing per-file column statistics |
| `{{BASE}}/manifest.csv` | Index of all 1,599 Parquet files with columns `table_name,range,url,rows,bytes,collector_commit,converter_sha256,sha256` |
| `{{BASE}}/<table>/<first>-<last>.parquet` | Zstd-compressed Parquet file for one block range; ranges with zero matching rows are valid 0-row Parquet files with the full schema |

## How the data was collected

We re-executed Ethereum mainnet rather than pulling RPC traces. Standard RPC tracing APIs vary by client, often omit precompile calls, and do not report whether the recovered signer was already warm under EIP-2929 without mutating state.

1. Chain re-execution (run `full` in `RUNS.md`): `collector/` builds stock `reth` `v2.12.1` (commit `749867fecaafa39bdc1b176976df0cee2c8f8f37`) with a custom `evm2` `Inspector` (`collector/src/inspector.rs`, commit `51b69f8`), and runs `reth re-execute` over a mainnet archive snapshot through block 26,622,392. `re-execute` replays historical blocks from stored state and checks execution results against the chain. `collector/run_ranges.sh` refuses `--skip-invalid-blocks` and marks a range `DONE` only when `reth` reports re-executing every block in that range with zero invalid blocks.
2. Read-only inspection: the inspector enables only call, create, and log hooks (`InspectorConfig::without_steps()`). When a call to `0x01` returns a 32-byte address after Berlin (EIP-2929), it checks `signer_warm` using `prewarm_set()` and `account_with_skip(..., true)`, so cold accounts are never loaded and execution and gas remain untouched.
3. Validation: the collector binary (`51b69f8`) was checked with `validation/check_block.sh` against `debug_traceBlockByNumber` (`callTracer` with `withLog: true`) on four blocks spanning major forks: 4,000,000 (pre-Byzantium), 10,000,000 (pre-Berlin), 21,000,000, and 26,622,000 (post-Pectra/EIP-7702). Every `ecrecover` call (transaction index, caller, gas forwarded, gas used, input, output, and calling frame calldata) and every non-reverted log of frames enclosing a `0x01` call matched exactly.
4. Parquet conversion (run `full-pq` in `RUNS.md`): `analysis/to_parquet.sh` (sha256 `8ea799d41269637aadc51933f8014a031557b7731c70c510094f4cc640cb206c`) converts each range's zstd TSV output to Parquet with fixed column types across all 533 ranges, sorts rows by `(block_number, tx_index, frame_seq)` (`log_seq` for `logs`), compresses with zstd, raises the dictionary limit on `calls` to 1 MB so `signer` gets per-row-group bloom filters, and adds four derived columns (`calls.signer`, `frames.selector`, `frames.input_len`, `logs.topic0`). `infra/publish.sh` verifies that every file comes from one collector commit, one converter sha256, and one schema before writing `manifest.csv` and `ecrecover.ducklake`.

## How the tables relate

During each transaction, the collector numbers every call and create frame `frame_seq = 0, 1, 2, ...` in depth-first entry order (`0` is the top-level transaction frame).

- Each frame whose target is `0x01` is written to `calls`, keyed by `(block_number, tx_index, frame_seq)`.
- Each ancestor frame with at least one `0x01` call anywhere beneath it is written to `frames`, keyed by `(block_number, tx_index, frame_seq)`. Its `frame_seq` values are disjoint from `calls` within a transaction. Frames with no `0x01` call beneath them are omitted, so `frame_seq` has gaps.
- Each event emitted directly by a frame in `frames` is written to `logs`, keyed by `(block_number, tx_index, log_seq)`. `log_seq` counts every event emitted in the transaction (including from omitted and reverted frames), so `log_seq` also has gaps.

| Relationship | Join condition | Notes |
|---|---|---|
| `calls` -> calling frame in `frames` | `f.block_number = c.block_number AND f.tx_index = c.tx_index AND f.frame_seq = c.parent_seq` | `c.parent_seq IS NULL` for transactions sent directly to `0x01` (no row in `frames`; 10,442 rows in `full-pq`, query below) |
| `frames` -> parent frame in `frames` | `p.block_number = f.block_number AND p.tx_index = f.tx_index AND p.frame_seq = f.parent_seq` | Repeat until `parent_seq IS NULL` (`depth = 0`, `frame_seq = 0`) to reach the top-level frame |
| `logs` -> emitting frame in `frames` | `f.block_number = l.block_number AND f.tx_index = l.tx_index AND f.frame_seq = l.frame_seq` | Every row in `logs` has a matching row in `frames` |

Both `calls` and `logs` record execution as it happened, including reverted transactions and reverted subcalls. A frame succeeded if and only if its `stop` is `'Stop'`, `'Return'`, or `'SelfDestruct'`. A call's effects persisted on-chain (and a log appears in the transaction receipt) only when its enclosing frame and every ancestor up to `depth = 0` succeeded.

The direct-to-`0x01` count (`10,442`) comes from `full-pq` (`Published data` in `RUNS.md`) via `ecrecover.ducklake`:

```sql
SELECT sum(s.null_count) AS direct_txs_to_ecrecover
FROM ducklake_file_column_stats s
JOIN ducklake_table t USING (table_id)
JOIN ducklake_column c USING (table_id, column_id)
WHERE t.table_name = 'calls' AND c.column_name = 'parent_seq';
```

## Schema

All 1,599 Parquet files use fixed types across every range:

- Integer columns are `BIGINT` (`INT64`).
- Addresses, hashes, selectors, topics, and byte strings are `0x`-prefixed lowercase hex `VARCHAR`. Empty byte strings (`input`, `output`, `data`) and 0-byte `selector` are `'0x'`, never `NULL`.
- `value` is a base-10 decimal integer string in wei (`VARCHAR`, such as `'0'` or `'1000000000000000000'`) so 256-bit wei values do not overflow 64-bit integers.
- Absent values are SQL `NULL`. Across the entire `full-pq` dataset, only the seven columns marked `yes` under `Nullable` below ever contain `NULL` (verified in `ducklake_table_column_stats`).

### `calls`

One row per call to `0x01`, sorted by `(block_number, tx_index, frame_seq)`.

| Column | Type | Nullable | Meaning |
|---|---|---|---|
| `block_number` | `BIGINT` | no | Mainnet block number (1 to 26,622,392) |
| `tx_index` | `BIGINT` | no | 0-based transaction index within the block |
| `frame_seq` | `BIGINT` | no | This call's 0-based entry order among all call/create frames in the transaction |
| `parent_seq` | `BIGINT` | yes | `frame_seq` of the calling frame in `frames`; `NULL` for a top-level transaction sent directly to `0x01` |
| `depth` | `BIGINT` | no | EVM call depth (`0` for a direct transaction to `0x01`) |
| `tx_origin` | `VARCHAR` | no | Transaction sender (`ORIGIN`) |
| `tx_to` | `VARCHAR` | no | Transaction target address; for a contract-creation transaction (`Create` at depth 0), this is the newly created contract's address |
| `caller` | `VARCHAR` | no | Address of the execution context that called `0x01` (the calling frame's `address`; under `DELEGATECALL`, the proxy, not the implementation; for a direct tx to `0x01`, `tx_origin`) |
| `code_address` | `VARCHAR` | yes | Address whose bytecode called `0x01` (the calling frame's `code_address`: under `DELEGATECALL`, the implementation; for an EIP-7702 delegated account, its delegate). `NULL` when `parent_seq IS NULL` |
| `call_kind` | `VARCHAR` | no | EVM call opcode kind: `Call`, `StaticCall`, `DelegateCall`, or `CallCode` |
| `value` | `VARCHAR` | no | Wei value as a base-10 string; under `DELEGATECALL` this is the inherited value and no ETH is transferred |
| `input` | `VARCHAR` | no | Exact raw input bytes passed to `0x01`, unparsed and unpadded (`'0x'` when empty) |
| `gas_forwarded` | `BIGINT` | no | Gas forwarded to the precompile frame |
| `gas_used` | `BIGINT` | no | Gas consumed by the precompile (`3000` on a normal `Return`; `0` on `OutOfFunds`; up to `gas_forwarded` on `PrecompileOOG`) |
| `stop` | `VARCHAR` | no | `evm2` stop reason. Observed values across `full-pq`: `Return`, `PrecompileOOG` (insufficient gas), and `OutOfFunds` (failed before executing `0x01`) |
| `output` | `VARCHAR` | no | Exact raw output bytes: a 32-byte left-padded address (66 hex chars) when a signer was recovered, `'0x'` otherwise |
| `signer_warm` | `BIGINT` | yes | `1` if the recovered signer was already warm under EIP-2929, `0` if cold; `NULL` before Berlin (blocks `< 12244000`) and whenever `signer IS NULL` |
| `signer` | `VARCHAR` | yes | Derived column: recovered 20-byte signer address (`'0x' \|\| right(output, 40)`) when `length(output) = 66`; `NULL` otherwise. Has per-row-group bloom filters |

### `frames`

One row per call or create frame with at least one `0x01` call anywhere beneath it, sorted by `(block_number, tx_index, frame_seq)`.

| Column | Type | Nullable | Meaning |
|---|---|---|---|
| `block_number` | `BIGINT` | no | Mainnet block number |
| `tx_index` | `BIGINT` | no | 0-based transaction index within the block |
| `frame_seq` | `BIGINT` | no | This frame's 0-based entry order among all call/create frames in the transaction |
| `parent_seq` | `BIGINT` | yes | `frame_seq` of the parent frame in `frames`; `NULL` for the top-level frame (`depth = 0`, `frame_seq = 0`) |
| `depth` | `BIGINT` | no | EVM call depth (`0` for the top-level frame) |
| `caller` | `VARCHAR` | no | `msg.sender` as this frame's code sees it (under `DELEGATECALL`, inherited from the parent frame) |
| `address` | `VARCHAR` | no | Account context the frame executed in (under `DELEGATECALL`, the proxy; for `Create`/`Create2`, the deployed address) |
| `code_address` | `VARCHAR` | no | Address whose code executed (under `DELEGATECALL`, the implementation; for an EIP-7702 delegated account, its delegate; for `Create`/`Create2`, the deployed address) |
| `code_hash` | `VARCHAR` | no | Keccak-256 hash of the bytecode executed by the frame (or of the initcode for `Create`/`Create2`). Never `NULL` because every recorded frame made at least one subcall |
| `call_kind` | `VARCHAR` | no | `Call`, `StaticCall`, `DelegateCall`, `CallCode`, `Create`, or `Create2` |
| `value` | `VARCHAR` | no | Wei value as a base-10 string |
| `gas_limit` | `BIGINT` | no | Gas limit given to the frame |
| `gas_left` | `BIGINT` | no | Remaining gas when the frame exited |
| `stop` | `VARCHAR` | no | `evm2` stop reason. Success: `Stop`, `Return`, `SelfDestruct`. Failure examples: `Revert`, `OutOfGas`, `InvalidJump`, `InvalidFEOpcode`, `MemoryOOG`, `ReentrancySentryOOG`, `CreateContractSizeLimit` |
| `input` | `VARCHAR` | no | Exact calldata, or initcode for `Create`/`Create2` (`'0x'` when empty) |
| `selector` | `VARCHAR` | no | Derived column: `substr(input, 1, 10)` (first 4 bytes of `input`, or shorter when `input_len < 4`; `'0x'` when empty; first 4 bytes of initcode for `Create`/`Create2`) |
| `input_len` | `BIGINT` | no | Derived column: byte length of `input` (`(length(input) - 2) // 2`) |

### `logs`

One row per event emitted directly by a frame in `frames`, sorted by `(block_number, tx_index, log_seq)`.

| Column | Type | Nullable | Meaning |
|---|---|---|---|
| `block_number` | `BIGINT` | no | Mainnet block number |
| `tx_index` | `BIGINT` | no | 0-based transaction index within the block |
| `frame_seq` | `BIGINT` | no | `frame_seq` of the frame in `frames` that emitted the event |
| `log_seq` | `BIGINT` | no | 0-based order of the event among all logs emitted in the transaction (including omitted and reverted frames) |
| `topics` | `VARCHAR` | yes | Comma-separated `0x`-prefixed 32-byte topics; `NULL` for `LOG0` |
| `data` | `VARCHAR` | no | Exact raw event data bytes (`'0x'` when empty) |
| `topic0` | `VARCHAR` | yes | Derived column: first topic (`nullif(split_part(topics, ',', 1), '')`); `NULL` for `LOG0` |

## Querying and downloading

### DuckDB with DuckLake (recommended)

DuckDB installs the `ducklake` extension automatically on first use. Attaching `ecrecover.ducklake` lets DuckDB prune files by `block_number` using the catalog's column statistics before opening any Parquet file over HTTPS:

```sql
ATTACH 'ducklake:{{BASE}}/ecrecover.ducklake' AS ecrecover (READ_ONLY);
USE ecrecover;
```

Three habits make remote queries much faster:

1. Filter on `block_number` on every table in a join. Repeating `block_number BETWEEN ...` on both `calls` and `frames` lets DuckLake skip files on both sides instead of scanning all 533 files of `frames`.
2. Avoid `SELECT *` when you do not need raw calldata or log payloads. In the head range `26572393-26622392` (`full-pq` in `RUNS.md`), `calls.input` is 76.9% of compressed column bytes, `frames.input` is 90.9%, and `logs.topics` plus `logs.data` are 93.4% (query below). Reading `signer`, `selector`, `input_len`, and `topic0` instead skips most bytes.
3. Filter with exact equality on bloom-filtered columns. Dictionary-encoded columns (`code_address`, `caller`, `tx_origin`, `tx_to`, `signer`, `selector`, `topic0`, `code_hash`, and `block_number`) carry per-row-group bloom filters, so looking up a specific contract or signer skips non-matching row groups. `frames.input`, `frames.gas_limit`, `frames.gas_left`, `logs.topics`, and `logs.data` have no bloom filters.

Query producing the payload shares above on `full-pq` (`Published data` in `RUNS.md`):

```sql
SELECT 'calls' AS tbl,
       round(100.0 * sum(total_compressed_size) FILTER (path_in_schema = 'input') / sum(total_compressed_size), 1) AS pct_payload
FROM parquet_metadata('{{BASE}}/calls/26572393-26622392.parquet')
UNION ALL
SELECT 'frames',
       round(100.0 * sum(total_compressed_size) FILTER (path_in_schema = 'input') / sum(total_compressed_size), 1)
FROM parquet_metadata('{{BASE}}/frames/26572393-26622392.parquet')
UNION ALL
SELECT 'logs',
       round(100.0 * sum(total_compressed_size) FILTER (path_in_schema IN ('topics', 'data')) / sum(total_compressed_size), 1)
FROM parquet_metadata('{{BASE}}/logs/26572393-26622392.parquet');
```

#### Example queries

Top verifiers in the last 100,000 blocks, ranked by distinct blocks:

```sql
SELECT code_address AS verifier,
       count(*) AS calls,
       count(DISTINCT block_number) AS blocks
FROM calls
WHERE block_number > 26522392
GROUP BY verifier
ORDER BY blocks DESC
LIMIT 20;
```

Top `(verifier, selector)` pairs in a block window (joining `calls` and `frames`):

```sql
SELECT c.code_address AS verifier,
       f.selector,
       count(*) AS calls
FROM calls c
JOIN frames f
  ON f.block_number = c.block_number
 AND f.tx_index = c.tx_index
 AND f.frame_seq = c.parent_seq
WHERE c.block_number BETWEEN 26572393 AND 26622392
  AND f.block_number BETWEEN 26572393 AND 26622392
GROUP BY ALL
ORDER BY calls DESC
LIMIT 20;
```

Walk a call's full ancestor chain up `frames` (example: block 26,622,000, tx 134, `frame_seq` 27):

```sql
WITH RECURSIVE f_blk AS (
  SELECT block_number, tx_index, frame_seq, parent_seq, depth,
         call_kind, address, code_address, selector, stop
  FROM frames
  WHERE block_number = 26622000 AND tx_index = 134
),
chain AS (
  SELECT f.*
  FROM calls c
  JOIN f_blk f ON f.frame_seq = c.parent_seq
  WHERE c.block_number = 26622000 AND c.tx_index = 134 AND c.frame_seq = 27
  UNION ALL
  SELECT p.*
  FROM chain
  JOIN f_blk p ON p.frame_seq = chain.parent_seq
)
SELECT depth, frame_seq, parent_seq, call_kind, address, code_address, selector, stop
FROM chain
ORDER BY depth;
```

Filter to receipt logs whose enclosing frame chain did not revert:

```sql
WITH RECURSIVE f_blk AS (
  SELECT tx_index, frame_seq, parent_seq, stop
  FROM frames
  WHERE block_number = 26622000
),
ok AS (
  SELECT tx_index, frame_seq,
         stop IN ('Stop', 'Return', 'SelfDestruct') AS succeeded
  FROM f_blk
  WHERE parent_seq IS NULL
  UNION ALL
  SELECT f.tx_index, f.frame_seq,
         ok.succeeded AND f.stop IN ('Stop', 'Return', 'SelfDestruct')
  FROM f_blk f
  JOIN ok ON ok.tx_index = f.tx_index AND ok.frame_seq = f.parent_seq
)
SELECT l.tx_index, l.frame_seq, l.log_seq, l.topic0
FROM logs l
JOIN ok ON ok.tx_index = l.tx_index AND ok.frame_seq = l.frame_seq
WHERE l.block_number = 26622000 AND ok.succeeded
ORDER BY l.tx_index, l.log_seq;
```

Find calls that recovered a specific signer (uses `signer` bloom filters):

```sql
SELECT block_number, tx_index, frame_seq, code_address AS verifier,
       gas_forwarded, signer_warm
FROM calls
WHERE block_number > 26522392
  AND signer = '0x71ee594280e058006a33e9b25b31ce3abf91a7d0'
ORDER BY block_number, tx_index, frame_seq;
```

Check low-gas recoveries relevant to EIP-8151 gas increases (post-Berlin):

```sql
-- EIP-8151 adds 200 gas (warm signer) or 3,100 gas (cold signer) on top of the 3,000 base cost;
-- see analysis/overview.sql in the repository.
SELECT code_address AS verifier,
       count(*) FILTER (signer_warm = 1 AND gas_forwarded < 3200) AS warm_below_3200,
       count(*) FILTER (signer_warm = 0 AND gas_forwarded < 6100) AS cold_below_6100,
       min(gas_forwarded) AS min_gas
FROM calls
WHERE block_number BETWEEN 26572393 AND 26622392
  AND signer IS NOT NULL
  AND gas_forwarded < 6100
GROUP BY verifier
ORDER BY (warm_below_3200 + cold_below_6100) DESC
LIMIT 20;
```

### Querying without DuckLake and downloading files

Any tool that reads Parquet over HTTP (Python `duckdb`, `polars`, `pyarrow`, Spark, and others) can read file URLs from `{{BASE}}/manifest.csv` or open individual range files directly:

```sql
SELECT count(*) FROM read_parquet('{{BASE}}/calls/26572393-26622392.parquet');
```

To download all files for one table (or the entire 170.83 GB dataset) and verify every file's SHA-256 against `manifest.csv`:

```sh
curl -sSf "{{BASE}}/manifest.csv" -o manifest.csv
# Replace `$1 == "calls"` with `NR > 1` to download all three tables.
awk -F, '$1 == "calls" { print $1 "/" $2 ".parquet", $3, $8 }' manifest.csv |
while read -r path url sha; do
  mkdir -p "$(dirname "$path")"
  [ -s "$path" ] || curl -sSf --retry 5 --retry-all-errors "$url" -o "$path"
  printf '%s  %s\n' "$sha" "$path"
done | sha256sum --quiet -c -
```

### Derived analysis snapshots

Derived triage tables built on top of `v1/` (the pass-through consumer summary table, Sourcify contract names and ABI/library signatures, and Etherscan name tags) live outside `v1/` as dated snapshots under `analysis/<date>/` in the same bucket. See `README.md` ("Derived data") and `infra/fetch_analysis.sh` in the [repository](https://github.com/frangio/ecrecover-calls) for their layout and checksums.

## Limits and caveats

- The dataset is a static mainnet snapshot covering blocks 1 through 26,622,392 (2026-12-13 UTC). Later blocks, non-canonical reorged blocks, testnets, and rollups are excluded.
- Block timestamps, transaction hashes, gas prices, and full receipts are not included. Transactions are keyed by `(block_number, tx_index)` and must be joined against an external block/transaction dataset or RPC for those fields.
- Recovered signers have no account-code or EIP-7702 delegation flag. The dataset records `signer` and its EIP-2929 warm/cold status (`signer_warm`), so determining which signers actually had code at that block requires checking historical account state separately.
- Reverted execution is included in all three tables. Both `calls` and `logs` contain reverted transactions, reverted subcalls, and failed calls to `0x01` (`PrecompileOOG`, `OutOfFunds`); filter through the enclosing frame chain's `stop` values when you only want calls or logs that took effect on-chain.
- Sibling frames and sibling logs are omitted. `frames` stores only frames with a `0x01` call beneath them, and `logs` stores only events emitted directly by those frames. Sibling subcalls (such as an ERC-20 `Transfer` in a separate call frame) and downstream calls below a forwarder (such as ERC-2771) are absent, leaving gaps in `frame_seq` and `log_seq`.
- Protocol system calls executed outside transactions do not enter the transaction inspector and do not increment `tx_index`.
- `signer_warm` is `NULL` for every call before block 12,244,000 (Berlin / EIP-2929 activation) and whenever `ecrecover` returned empty output (`'0x'`).
- `calls.input` is recorded raw as passed (neither padded to 128 bytes nor decoded into `hash, v, r, s`), and addresses and selectors in `v1/` carry no contract names or ABI labels.
- Direct top-level transactions to `0x01` have `parent_seq IS NULL`, `code_address IS NULL`, and no row in `frames`. Contract-creation transactions (`Create` at depth 0) populate `calls.tx_to` with the deployed contract address, and `frames.selector` for `Create`/`Create2` frames is the first 4 bytes of initcode rather than a function selector.
- Cross-checking against `callTracer` covered four blocks (4,000,000; 10,000,000; 21,000,000; 26,622,000). Because `callTracer` drops logs from reverted frames and `validation/expected.py` skips top-level transactions sent directly to `0x01`, those two cases rely on `reth`'s execution checks and inspector review rather than `callTracer` parity.

## License

The data is released under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/).
