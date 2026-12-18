# Ethereum mainnet `ecrecover` calls

Every call to the `ecrecover` precompile (`0x0000000000000000000000000000000000000001`, or `0x01`) on Ethereum mainnet from block 1 through block 26,622,392 (archive snapshot from 2026-12-13 UTC), together with every call frame enclosing a call to `0x01` and every event emitted by those frames. We collected this dataset to find and triage the applications that [EIP-8151](https://eips.ethereum.org/EIPS/eip-8151), which restricts `ecrecover` for accounts that have code, would break.

The published Parquet tables, manifest, and DuckLake catalog are publicly hosted at `https://ecrecover.frangio.lol/v1/` under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). Every number reported in this repository names its run in [RUNS.md](RUNS.md) and the query that produced it.

## Published dataset

All counts below come from the `Published data` release of run `full-pq` (converted from run `full` in [RUNS.md](RUNS.md)). Each table is split into 533 contiguous block-range Parquet files: `1-22392` first, then 532 ranges of 50,000 blocks each through `26572393-26622392`.

| Table | Rows | Size | Files (empty) | First non-empty block | One row per |
|---|---:|---:|---:|---:|---|
| `calls` | 425,381,252 | 51.47 GB (47.93 GiB) | 533 (13) | 146,675 | Call to precompile `0x01` |
| `frames` | 487,561,872 | 98.37 GB (91.62 GiB) | 533 (14) | 594,933 | Call or create frame with a `0x01` call beneath it |
| `logs` | 331,316,287 | 20.99 GB (19.55 GiB) | 533 (19) | 594,933 | Event emitted directly by a frame in `frames` |
| **Total** | **1,244,259,411** | **170.83 GB (159.10 GiB)** | **1,599 (46)** | | |

Reproduce these counts from `manifest.csv` and `ecrecover.ducklake`:

```sql
-- Row counts, sizes, and file counts (run `full-pq` / `Published data` in RUNS.md)
SELECT table_name,
       count(*) AS files,
       count(*) FILTER (rows = 0) AS empty_files,
       sum(rows) AS rows,
       sum(bytes) AS bytes,
       round(sum(bytes) / 1e9, 2) AS gb,
       round(sum(bytes) / (1024.0 ^ 3), 2) AS gib
FROM read_csv('https://ecrecover.frangio.lol/v1/manifest.csv')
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

The Cloudflare R2 bucket has no anonymous directory listing, so `ecrecover.ducklake` and `manifest.csv` are how readers find the data files:

| URL | Description |
|---|---|
| `https://ecrecover.frangio.lol/v1/README.md` | Published dataset card (built from `infra/dataset-card.md` by `infra/publish.sh`) |
| `https://ecrecover.frangio.lol/v1/ecrecover.ducklake` | Read-only [DuckLake](https://ducklake.select) catalog (built with DuckDB v2.0.1) storing per-file column statistics over the public Parquet URLs |
| `https://ecrecover.frangio.lol/v1/manifest.csv` | Index of all 1,599 Parquet files (`table_name,range,url,rows,bytes,collector_commit,converter_sha256,sha256`) |
| `https://ecrecover.frangio.lol/v1/<table>/<first>-<last>.parquet` | Zstd-compressed Parquet file for one block range; empty ranges are valid 0-row Parquet files with the full schema |

## Querying and downloading

DuckDB installs the `ducklake` extension automatically on first use. Attaching `ecrecover.ducklake` lets DuckDB prune files by `block_number` before opening any Parquet file over HTTPS:

```sql
ATTACH 'ducklake:https://ecrecover.frangio.lol/v1/ecrecover.ducklake' AS ecrecover (READ_ONLY);
USE ecrecover;
```

Three habits make remote queries much faster:

1. Filter on `block_number` on every table in a join. Repeating `block_number BETWEEN ...` on both `calls` and `frames` lets DuckLake skip files on both sides instead of scanning all 533 files of `frames`.
2. Avoid `SELECT *` when you do not need raw calldata or log payloads. In the head range `26572393-26622392` (`full-pq` in [RUNS.md](RUNS.md)), `calls.input` is 76.9% of compressed column bytes, `frames.input` is 90.9%, and `logs.topics` plus `logs.data` are 93.4% (query in `infra/dataset-card.md`). Reading `signer`, `selector`, `input_len`, and `topic0` instead skips most bytes.
3. Filter with exact equality on bloom-filtered columns. Dictionary-encoded columns (`code_address`, `caller`, `tx_origin`, `tx_to`, `signer`, `selector`, `topic0`, `code_hash`, and `block_number`) carry per-row-group bloom filters. `frames.input`, `frames.gas_limit`, `frames.gas_left`, `logs.topics`, and `logs.data` have no bloom filters.

Example queries:

```sql
-- Top verifiers in the last 100,000 blocks, ranked by distinct blocks
SELECT code_address AS verifier,
       count(*) AS calls,
       count(DISTINCT block_number) AS blocks
FROM calls
WHERE block_number > 26522392
GROUP BY verifier
ORDER BY blocks DESC
LIMIT 20;

-- Top (verifier, selector) pairs in a block window
SELECT c.code_address AS verifier, f.selector, count(*) AS calls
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

-- Walk a call's full ancestor chain up frames (block 26,622,000, tx 134, frame_seq 27)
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

-- Receipt logs emitted by non-reverted frames enclosing an ecrecover call
WITH RECURSIVE f_blk AS (
  SELECT tx_index, frame_seq, parent_seq, stop
  FROM frames
  WHERE block_number = 26622000
),
ok AS (
  SELECT tx_index, frame_seq, stop IN ('Stop', 'Return', 'SelfDestruct') AS succeeded
  FROM f_blk
  WHERE parent_seq IS NULL
  UNION ALL
  SELECT f.tx_index, f.frame_seq, ok.succeeded AND f.stop IN ('Stop', 'Return', 'SelfDestruct')
  FROM f_blk f
  JOIN ok ON ok.tx_index = f.tx_index AND ok.frame_seq = f.parent_seq
)
SELECT l.tx_index, l.frame_seq, l.log_seq, l.topic0
FROM logs l
JOIN ok ON ok.tx_index = l.tx_index AND ok.frame_seq = l.frame_seq
WHERE l.block_number = 26622000 AND ok.succeeded
ORDER BY l.tx_index, l.log_seq;
```

See [`infra/dataset-card.md`](infra/dataset-card.md) for additional queries (signer lookup, EIP-8151 gas checks, and downloading and verifying Parquet files from `manifest.csv`).

## How the tables relate

During each transaction, the collector numbers every call and create frame `frame_seq = 0, 1, 2, ...` in depth-first entry order (`0` is the top-level transaction frame).

- Each frame targeting `0x01` becomes a row in `calls`, keyed by `(block_number, tx_index, frame_seq)`.
- Each ancestor frame with at least one `0x01` call anywhere beneath it becomes a row in `frames`, keyed by `(block_number, tx_index, frame_seq)`, disjoint from `calls`. Frames without an `ecrecover` call beneath them are omitted, so `frame_seq` has gaps.
- Each event emitted directly by a frame in `frames` becomes a row in `logs`, keyed by `(block_number, tx_index, log_seq)`. `log_seq` counts every event emitted in the transaction (including omitted and reverted frames), so `log_seq` also has gaps.

| Relationship | Join condition | Notes |
|---|---|---|
| `calls` -> calling frame in `frames` | `f.block_number = c.block_number AND f.tx_index = c.tx_index AND f.frame_seq = c.parent_seq` | `c.parent_seq IS NULL` for direct transactions to `0x01` (no row in `frames`; 10,442 rows in `full-pq` via `ducklake_file_column_stats`) |
| `frames` -> parent frame in `frames` | `p.block_number = f.block_number AND p.tx_index = f.tx_index AND p.frame_seq = f.parent_seq` | Repeat until `parent_seq IS NULL` (`depth = 0`, `frame_seq = 0`) |
| `logs` -> emitting frame in `frames` | `f.block_number = l.block_number AND f.tx_index = l.tx_index AND f.frame_seq = l.frame_seq` | Every row in `logs` has a matching row in `frames` |

Both `calls` and `logs` include reverted transactions and reverted subcalls. A frame succeeded if and only if its `stop` is `'Stop'`, `'Return'`, or `'SelfDestruct'`; a call's effects persisted on-chain (and a log appears in the receipt) only when its enclosing frame and every ancestor up to `depth = 0` succeeded.

## Schema

All published Parquet files use fixed types: `BIGINT` (`INT64`) for integer columns and `VARCHAR` for everything else. Byte strings, addresses, hashes, selectors, and topics are `0x`-prefixed lowercase hex (`'0x'` when empty, never `NULL`). `value` is a base-10 decimal integer string in wei (`VARCHAR`). Absent values are SQL `NULL` (only the seven columns marked `yes` under `Nullable` contain `NULL` anywhere in `full-pq`, verified in `ducklake_table_column_stats`).

Raw collector output goes to three zstd-compressed TSV files per range (`calls-*.tsv.zst`, `frames-*.tsv.zst`, `logs-*.tsv.zst`); `analysis/to_parquet.sh` (and `analysis/ddb.sh` for TSV runs) adds the four derived columns noted below (`calls.signer`, `frames.selector`, `frames.input_len`, `logs.topic0`).

### `calls`

One row per call to `0x01`, sorted by `(block_number, tx_index, frame_seq)`.

| Column | Type | Nullable | Meaning |
|---|---|---|---|
| `block_number` | `BIGINT` | no | Mainnet block number (1 to 26,622,392) |
| `tx_index` | `BIGINT` | no | 0-based transaction index within the block |
| `frame_seq` | `BIGINT` | no | 0-based entry order among all call/create frames in the transaction |
| `parent_seq` | `BIGINT` | yes | `frame_seq` of the calling frame in `frames`; `NULL` for a direct transaction to `0x01` |
| `depth` | `BIGINT` | no | EVM call depth (`0` for a direct transaction to `0x01`) |
| `tx_origin` | `VARCHAR` | no | Transaction sender (`ORIGIN`) |
| `tx_to` | `VARCHAR` | no | Transaction target address (for a depth-0 `Create`, the newly deployed contract address) |
| `caller` | `VARCHAR` | no | Address of the execution context that called `0x01` (under `DELEGATECALL`, the proxy; for a direct tx to `0x01`, `tx_origin`) |
| `code_address` | `VARCHAR` | yes | Address whose bytecode called `0x01` (under `DELEGATECALL`, the implementation; for an EIP-7702 delegated account, its delegate); `NULL` when `parent_seq IS NULL` |
| `call_kind` | `VARCHAR` | no | `Call`, `StaticCall`, `DelegateCall`, or `CallCode` |
| `value` | `VARCHAR` | no | Wei value as a base-10 string; under `DELEGATECALL` this is inherited and nothing is transferred |
| `input` | `VARCHAR` | no | Exact raw input bytes passed to `0x01`, unparsed and unpadded (`'0x'` when empty) |
| `gas_forwarded` | `BIGINT` | no | Gas forwarded to the precompile frame |
| `gas_used` | `BIGINT` | no | Gas consumed by the precompile (`3000` on `Return`; `0` on `OutOfFunds`; up to `gas_forwarded` on `PrecompileOOG`) |
| `stop` | `VARCHAR` | no | `evm2` stop reason. Observed across `full-pq`: `Return`, `PrecompileOOG`, `OutOfFunds` |
| `output` | `VARCHAR` | no | Exact raw output bytes: 32-byte left-padded address (66 hex chars) when a signer was recovered, `'0x'` otherwise |
| `signer_warm` | `BIGINT` | yes | `1` if the recovered signer was already warm under EIP-2929, `0` if cold; `NULL` before Berlin (blocks `< 12244000`) and when `signer IS NULL` |
| `signer` | `VARCHAR` | yes | Derived column: recovered 20-byte signer (`'0x' \|\| right(output, 40)`) when `length(output) = 66`; `NULL` otherwise |

### `frames`

One row per call or create frame with at least one `0x01` call anywhere beneath it, sorted by `(block_number, tx_index, frame_seq)`.

| Column | Type | Nullable | Meaning |
|---|---|---|---|
| `block_number` | `BIGINT` | no | Mainnet block number |
| `tx_index` | `BIGINT` | no | 0-based transaction index within the block |
| `frame_seq` | `BIGINT` | no | 0-based entry order among all call/create frames in the transaction |
| `parent_seq` | `BIGINT` | yes | `frame_seq` of the parent frame in `frames`; `NULL` for the top-level frame (`depth = 0`) |
| `depth` | `BIGINT` | no | EVM call depth (`0` for the top-level frame) |
| `caller` | `VARCHAR` | no | `msg.sender` as the frame's code sees it (under `DELEGATECALL`, inherited from the parent frame) |
| `address` | `VARCHAR` | no | Account context the frame executed in (under `DELEGATECALL`, the proxy; for `Create`/`Create2`, the deployed address) |
| `code_address` | `VARCHAR` | no | Address whose code ran (under `DELEGATECALL`, the implementation; for EIP-7702, the delegate; for `Create`/`Create2`, the deployed address) |
| `code_hash` | `VARCHAR` | no | Keccak-256 hash of the bytecode executed (or initcode for `Create`/`Create2`); never `NULL` |
| `call_kind` | `VARCHAR` | no | `Call`, `StaticCall`, `DelegateCall`, `CallCode`, `Create`, or `Create2` |
| `value` | `VARCHAR` | no | Wei value as a base-10 string |
| `gas_limit` | `BIGINT` | no | Gas limit given to the frame |
| `gas_left` | `BIGINT` | no | Remaining gas when the frame exited |
| `stop` | `VARCHAR` | no | `evm2` stop reason (`Stop`, `Return`, `SelfDestruct` on success; `Revert`, `OutOfGas`, `InvalidJump`, etc. on failure) |
| `input` | `VARCHAR` | no | Exact calldata, or initcode for `Create`/`Create2` (`'0x'` when empty) |
| `selector` | `VARCHAR` | no | Derived column: `substr(input, 1, 10)` (`'0x'` when empty; first 4 bytes of initcode for `Create`/`Create2`) |
| `input_len` | `BIGINT` | no | Derived column: byte length of `input` (`(length(input) - 2) // 2`) |

### `logs`

One row per event emitted directly by a frame in `frames`, sorted by `(block_number, tx_index, log_seq)`.

| Column | Type | Nullable | Meaning |
|---|---|---|---|
| `block_number` | `BIGINT` | no | Mainnet block number |
| `tx_index` | `BIGINT` | no | 0-based transaction index within the block |
| `frame_seq` | `BIGINT` | no | `frame_seq` of the emitting frame in `frames` |
| `log_seq` | `BIGINT` | no | 0-based order among all logs emitted in the transaction (including omitted and reverted frames) |
| `topics` | `VARCHAR` | yes | Comma-separated `0x`-prefixed 32-byte topics; `NULL` for `LOG0` |
| `data` | `VARCHAR` | no | Exact raw event data bytes (`'0x'` when empty) |
| `topic0` | `VARCHAR` | yes | Derived column: first topic (`nullif(split_part(topics, ',', 1), '')`); `NULL` for `LOG0` |

## Limits and caveats

- Static Ethereum mainnet snapshot covering blocks 1 through 26,622,392 (2026-12-13 UTC) only; no later blocks, reorgs, testnets, or rollups.
- No block timestamps, transaction hashes, gas prices, or full receipts; transactions are keyed by `(block_number, tx_index)`.
- No account-code or EIP-7702 delegation flag on recovered `signer`s; check historical account state separately to see which recovered signers had code.
- Reverted calls and logs are included; check the ancestor frame chain's `stop` values to restrict to on-chain effects and receipt logs.
- Sibling frames and sibling logs (including downstream calls below ERC-2771 forwarders or token transfers in sibling frames) are omitted, leaving gaps in `frame_seq` and `log_seq`.
- Protocol system calls outside transactions are not inspected and do not increment `tx_index`.
- `signer_warm` is `NULL` before Berlin (block 12,244,000) and whenever `ecrecover` returned `'0x'`.
- `calls.input` is unparsed and unpadded, and `v1/` contains raw addresses and selectors without contract names or ABI labels.

## How the data is collected

`collector/` builds a copy of stock `reth` `v2.12.1` whose EVM carries a read-only `evm2` `Inspector` (`collector/src/inspector.rs`), and runs `reth re-execute` over a `reth` archive snapshot. `re-execute` replays historical blocks from stored state and checks the results against the chain. The inspector enables only call, create, and log hooks (`InspectorConfig::without_steps()`) and checks `signer_warm` via `prewarm_set()` and `account_with_skip(..., true)`, so it never loads cold accounts or changes execution.

## Reproducing a run

The runs in [RUNS.md](RUNS.md) used an AWS i4i.4xlarge (16 vCPU, 128 GB RAM, 3.4 TB instance-store NVMe) with Ubuntu 26.04, and the timings below are for that machine type. The snapshot needs ~2.5 TB. Instance-store disks are wiped when the instance stops, so don't stop it until the data is copied off.

1. Copy this repository to the machine and provision it. This formats the data disk, installs the toolchain, reth and DuckDB, and starts the snapshot download (~1.5 TB, ~50 minutes):

   ```sh
   sudo infra/provision.sh /dev/nvme1n1
   ```

2. Build the collector inside a reth v2.12.1 checkout and name the binary after the commit it came from:

   ```sh
   collector/build.sh collector /data/work
   cp /data/work/reth/target/release/ecrecover-collector /data/bin/ecrecover-collector-$(git rev-parse --short HEAD)
   ```

3. Validate the binary against public callTracer traces, once the download has finished. Each ecrecover call, with the calldata of the frame that made it, must match exactly. The committed traces cover blocks from before Byzantium (4,000,000), before Berlin (10,000,000), and two recent ones:

   ```sh
   for b in 4000000 10000000 21000000 26622000; do
     validation/check_block.sh /data/bin/ecrecover-collector-<commit> /data/reth $b validation/ref/$b.calltracer.json.zst
   done
   ```

   To check other blocks, such as ones from earlier forks, fetch their traces with `validation/fetch_trace.sh <rpc-url> <block>`. `validation/probe_rpcs.sh` finds public RPCs that serve them, from [chainlist's list](https://chainlist.org/rpcs.json).

4. Collect a block range as a systemd unit, so it survives the SSH session. `run_ranges.sh` splits the range into directories and marks one `DONE` only when reth reports re-executing exactly that range with no invalid blocks. The `DONE` file records the collector commit the binary was built from (with `-dirty` if the source had uncommitted changes), the binary's sha256, and reth's success line. It skips finished ranges, so running it again resumes:

   ```sh
   sudo systemd-run --unit=collect --uid=$USER --working-directory=$PWD -p LimitNOFILE=1048576 \
     -p StandardOutput=append:/data/collect.log -p StandardError=append:/data/collect.log \
     collector/run_ranges.sh /data/bin/ecrecover-collector-<commit> /data/reth /data/out/<name> <from> <to> 50000 \
     --num-tasks 48 --blocks-per-chunk 250
   ```

   48 tasks suit the i4i.4xlarge, which then runs at ~3.6 Ggas/s on 2024 blocks and ~4.3 Ggas/s near the head. Record the run in [RUNS.md](RUNS.md).

5. Query the finished ranges with DuckDB. `ddb.sh` refuses a directory whose finished ranges name different collector commits:

   ```sh
   analysis/ddb.sh /data/out/<name>
   ```

## Exploring the data

`analysis/to_parquet.sh` copies a run's finished ranges to Parquet, newest first, adding `calls.signer`, `frames.selector`, `frames.input_len` and `logs.topic0` so queries can skip the calldata and topic strings. Rerun it as ranges finish; it converts only new ones. `analysis/ddb.sh` opens either form, and gives TSV runs the same derived columns. Queries are about 20 times faster on Parquet.

`analysis/verifiers.sql` puts each call of a run in a group, set by the first rule in `analysis/groups.csv` that matches (by verifier address, by the calling frame's selector, or by a prefix of the verifier's Etherscan name tag), or else the group named by its verifier, the code address of the frame that called `0x01`. It writes `groups.json`, with each group's verifiers and each verifier's selectors, and `totals.json`; the steps below use `groups.json` for its list of verifiers and their selectors. `analysis/sourcify_names.sql` names each verifier from Sourcify's export (`infra/fetch_sourcify.sh`) and each selector of its calling frames from its verified ABI, writing `names.json` and `signatures.json`. `analysis/method_ids.py` then recompiles the verified Solidity verifiers that have a selector their ABI doesn't name, with their exact solc version and settings, and adds those names: the ABI misses or misnames external library functions. `analysis/eth_labels.py` writes the mainnet [eth-labels](https://github.com/dawsbot/eth-labels) name tags (an MIT-licensed copy of Etherscan's, at a pinned commit) to a CSV, which `verifiers.sql` reads for its name-tag rules. The report page (below) reads the CSV, `names.json` and `signatures.json`.

These scripts read a run directory as `collector/run_ranges.sh` or `analysis/to_parquet.sh` writes it, with a `DONE` file in each range. To run them on published data, download a range's three files from `manifest.csv` into `<root>/<first>-<last>/{calls,frames,logs}.parquet` and write `collector_commit=51b69f8` to its `DONE`. In the commands below, `$RUN` is a run directory, `$A` a directory for the outputs, and `$SOURCIFY` the directory `infra/fetch_sourcify.sh` wrote:

```sh
mkdir -p $A/verifiers
python3 -I analysis/eth_labels.py $A/eth_labels.csv
VERIFIERS_OUT=$A/verifiers GROUP_RULES=analysis/groups.csv ETH_LABELS=$A/eth_labels.csv \
  analysis/ddb.sh $RUN < analysis/verifiers.sql
VERIFIERS_OUT=$A/verifiers SOURCIFY=$SOURCIFY duckdb < analysis/sourcify_names.sql
python3 -I analysis/method_ids.py $A/verifiers
```

### Pass-through frames

The contract that called `0x01`, the verifier, is often not the one that relies on the signature. A token's `permit` checks a signature so that a router can spend the allowance, and a wallet's `isValidSignature` answers for the dapp that asked. `analysis/summary.sh` finds the consumer of each call: it walks up from the verifier's frame past every pass-through frame, and the first frame that is not pass-through is the consumer (the `app` column). If every frame up to the top-level call is pass-through, the top-level frame is the consumer. A proxy's frame that forwards the call to its implementation (by DELEGATECALL, with the same selector) is reported as the implementation, so the consumer, like the verifier, is always the code that ran: a `permit` sent straight to USDC names the USDC implementation, not its proxy. `analysis/pass_through.csv` lists the pass-through frames, by code address (`verifier`) or by function selector (`selector`). Its output has one row per distinct (block_number, verifier, verifier_selector, app, app_selector) in each range.

**A frame is pass-through when the signature it checks is addressed to its caller, and the signer is a user or account rather than a key the frame's contract keeps.**

1. **The signature is addressed to the caller.** One of these holds:
   - The caller computed what was signed and asks the frame only "did this account sign this?". Examples: ERC-1271 `isValidSignature`, account validator modules, ERC-6492 validators, `isValidSignatureNow`.
   - The signed message names the caller as the party being authorized. Examples: `permit` (the spender), Permit2 (the spender must be the caller), EIP-3009 `receiveWithAuthorization` (the recipient must be the caller), Aave `delegationWithSig` (the delegatee), Morpho `setAuthorizationWithSig` (the authorized party).
2. **The signer is a user or account.** A contract that keeps its own set of valid signers, such as guardians, a committee, oracle keys or an operator key, is the consumer.

Anything we can't place by reading its interface or code is a consumer.

The test looks at the signed message, not at what the frame does afterwards: a permit records an allowance and Permit2 moves tokens, and both are pass-through because their message names the caller. It applies per function, not per call, so a permit a relayer submits for some other spender still counts as pass-through. These are consumers:

- Seaport and other exchanges: an order is open to any filler and doesn't name the caller.
- `delegateBySig` and `castVoteBySig`: the delegation or vote takes effect inside the token or governor, and no caller relies on it.
- EIP-3009 `transferWithAuthorization`: anyone can submit it, and the token carries out the signer's own transfer.
- An account's own `validateUserOp` and paymasters' `validatePaymasterUserOp`: they authorize their own execution or deposit.
- ERC-2771 forwarders: the contract that relies on the check is the forwarded call's target, below the forwarder, so walking up would land on the relayer.
- Wormhole, Hyperlane, Axelar, Pyth, Taiko SGX, Seaport's SignedZone and other committee or oracle verifiers: the signers are their own keys.

Build the summary table from a Parquet run, then serve the report page. `summary.sh` rebuilds only ranges whose `DONE` file names another version of the script or of the rules, so rerun it after editing `pass_through.csv` or as ranges are converted (a full rebuild takes about 4 minutes on an i4i.4xlarge):

```sh
analysis/summary.sh $RUN-pq analysis/pass_through.csv $A/summary
```

### The report page

`analysis/web/serve.py` serves `analysis/web/` over the summary table: a ranked, sortable table of groups, with the number of blocks in which they call `0x01` and that number's share of all blocks in the range, and the same count over the last year, estimated as the last 2,628,000 blocks of the data (365 days at 12 seconds a block). A group opens into its verifiers or consumers, with their contract names and Etherscan labels, and each of those into its selectors, with their signatures. A switch chooses between groups of verifiers and groups of consumers; both use the rules in `analysis/groups.csv`, applied to the verifier or to the consumer. The server loads the table into memory at start (about 30 seconds on an i4i.4xlarge; on a small machine, set `DB` and `MEMORY_LIMIT` to keep it on disk, which takes about 4 minutes) and regroups within seconds when `groups.csv` changes, and the page refreshes itself when the rules or its own files change. It reads contract names and signatures from two small tables `analysis/sourcify_min.sql` extracts from Sourcify's export, so it doesn't need the export itself. Its docstring lists the inputs:

```sh
(mkdir -p $A/sourcify-min && cd $A/sourcify-min && SOURCIFY=$SOURCIFY duckdb < $OLDPWD/analysis/sourcify_min.sql)
SUMMARY=$A/summary SOURCIFY_MIN=$A/sourcify-min NAMES=$A/verifiers \
ETH_LABELS=$A/eth_labels.csv GROUP_RULES=analysis/groups.csv \
python3 analysis/web/serve.py 8000
```

### Derived data

The derived tables live in the same bucket as the published data, as dated snapshots under `https://ecrecover.frangio.lol/analysis/<date>/`, outside `v1/` and its catalog. Each snapshot has a `SHA256SUMS` listing every file. `infra/fetch_analysis.sh <dir>` downloads the latest snapshot (2026-12-17, about 850 MB, no credentials needed) and checks every file, giving the inputs of the report page and of further analysis:

| Path | What | Made by |
|---|---|---|
| `full-summary/<start>-<end>/summary.parquet` | The summary table, with each range's `DONE` | `analysis/summary.sh` with `analysis/pass_through.csv` |
| `verifiers-full/names.json`, `signatures.json` | Verifier contract names, and selector signatures including recompiled library functions | `analysis/sourcify_names.sql`, `analysis/method_ids.py` |
| `sourcify-min/names.parquet`, `signatures.parquet` | Every mainnet contract name and every signature in Sourcify's export of 2026-12-14 | `analysis/sourcify_min.sql` |
| `eth_labels.csv` | Etherscan name tags from eth-labels | `analysis/eth_labels.py` |

```sh
infra/fetch_analysis.sh ~/ecrecover-analysis
D=~/ecrecover-analysis
SUMMARY=$D/full-summary SOURCIFY_MIN=$D/sourcify-min NAMES=$D/verifiers-full ETH_LABELS=$D/eth_labels.csv \
GROUP_RULES=analysis/groups.csv DB=/tmp/report.duckdb MEMORY_LIMIT=8GB python3 analysis/web/serve.py 8000
```

Everything here can be rebuilt from a Parquet run and Sourcify's export with the scripts named in the table, in about an hour on an i4i.4xlarge, mostly downloads; the names would then come from a newer Sourcify snapshot. The published `v1/` files are the files of `full-pq`; "Exploring the data" says how to lay them out for the scripts. Upload a new snapshot under a new date rather than replacing one, and record it in [RUNS.md](RUNS.md).

## License

The published dataset is released under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/).
