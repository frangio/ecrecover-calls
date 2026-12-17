# EIP-8151 downstream breakage

EIP-8151 restricts `ecrecover` for accounts that have code. This repository collects every call to the ecrecover precompile on Ethereum mainnet, so we can find the applications that would break and triage them. Every number we report should name the run in [RUNS.md](RUNS.md) and the query that produced it.

The write-ups are Amp artifacts: the [breakage summary](https://ampcode.com/artifacts/eip-8151-breakage-summary-6b78a6a3-19c0-49be-a743-10edea35e591), the [triage plan](https://ampcode.com/artifacts/eip-8151-triage-plan-cf46c105-4371-42c9-8795-18fba959f404), and the [collector design](https://ampcode.com/artifacts/ecrecover-collector-design-f132b729-86a3-428b-9f10-f1144c72d26b).

## How the data is collected

`collector/` builds a copy of the stock reth v2.12.1 CLI whose EVM carries an inspector, and runs its `reth re-execute` command over a reth archive snapshot. `re-execute` executes historical blocks again from the stored state and checks the results against the chain. The inspector only observes: it records each ecrecover call and the frames above it, and does not change execution.

Output goes to three zstd-compressed TSV files per run, `calls-*.tsv.zst`, `frames-*.tsv.zst` and `logs-*.tsv.zst`, with a header row. Byte strings and addresses are 0x-prefixed lowercase hex.

`calls` has one row per call to `0x01`:

| Column | Meaning |
|---|---|
| block_number, tx_index | The transaction's position in the chain |
| frame_seq | This call's position among the transaction's call frames, counting the top-level call as 0 |
| parent_seq | frame_seq of the frame that made the call, a row in `frames`; empty for a transaction sent straight to `0x01` |
| depth | Call depth, 0 for the top-level call |
| tx_origin, tx_to | The transaction's sender and its `to` |
| caller | The address whose context made the call; under DELEGATECALL, the proxy |
| code_address | The address whose code made the call: under DELEGATECALL, the implementation, and for an EIP-7702 delegated account, its delegate. Empty without a calling frame |
| call_kind | Call, StaticCall, DelegateCall or CallCode |
| value | The call's value; for DELEGATECALL it is the inherited value, and nothing is transferred |
| input | The exact input, unparsed |
| gas_forwarded, gas_used | Gas given to the precompile and gas it used |
| stop | How the call ended, such as Return or OutOfGas. Calls that failed before reaching the precompile, such as CALL with too little balance, also get a row |
| output | The exact output; a recovered signer is its last 20 bytes |
| signer_warm | 1 if the recovered signer was already warm (EIP-2929), 0 if not; empty when nothing was recovered and before Berlin |

`frames` has one row for each call frame with an ecrecover call anywhere beneath it, and no rows for other frames. Its columns are block_number, tx_index, frame_seq, parent_seq (empty for the top-level frame), depth, caller (`msg.sender` as the frame's code sees it), address (the context the frame ran in), code_address (where its code came from, resolved as in `calls`), code_hash (the hash of the code the frame ran), call_kind, value, gas_limit, gas_left, stop, and input (the exact calldata, or initcode for a create).

`logs` has one row for each event emitted by a frame in `frames`, by that frame's own code: block_number, tx_index, frame_seq (the frame that emitted it), log_seq (its order among all events emitted in the transaction, by any frame, counting reverted ones), topics (comma-separated, empty for LOG0) and data. Events of subcalls belong to the subcall's frame, and under DELEGATECALL to the implementation's frame. Events of frames that reverted are included; an event is in the receipt only if neither its frame nor any ancestor reverted.

A call row's parent frame is `frames.(block_number, tx_index, frame_seq) = calls.(block_number, tx_index, parent_seq)`.

## Reproducing a run

We used an AWS i4i.4xlarge (16 vCPU, 128 GB RAM, 3.4 TB instance-store NVMe) with Ubuntu 26.04. The snapshot needs ~2.5 TB. Instance-store disks are wiped when the instance stops, so don't stop it until the data is copied off.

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

`analysis/to_parquet.sh` copies a run's finished ranges to Parquet, newest first, adding `frames.selector`, `frames.input_len` and `logs.topic0` so queries can skip the calldata and topic strings. Rerun it as ranges finish; it converts only new ones. `analysis/ddb.sh` opens either form, and gives TSV runs the same derived columns. Queries are about 20 times faster on Parquet.

`analysis/verifiers.sql` puts each call of a run in a group, set by the first rule in `analysis/groups.csv` that matches (by verifier address, by the calling frame's selector, or by a prefix of the verifier's Etherscan name tag), or else the group named by its verifier, the code address of the frame that called `0x01`. It writes `groups.json`, with each group's verifiers and each verifier's selectors, and `totals.json`; the steps below use `groups.json` for its list of verifiers and their selectors. `analysis/sourcify_names.sql` names each verifier from Sourcify's export (`infra/fetch_sourcify.sh`) and each selector of its calling frames from its verified ABI, writing `names.json` and `signatures.json`. `analysis/method_ids.py` then recompiles the verified Solidity verifiers that have a selector their ABI doesn't name, with their exact solc version and settings, and adds those names: the ABI misses or misnames external library functions. `analysis/eth_labels.py` writes the mainnet [eth-labels](https://github.com/dawsbot/eth-labels) name tags (an MIT-licensed copy of Etherscan's, at a pinned commit) to a CSV, which `verifiers.sql` reads for its name-tag rules. The report page (below) reads the CSV, `names.json` and `signatures.json`.

```sh
# on the collection machine
mkdir -p /data/out/analysis/verifiers-recent
python3 -I analysis/eth_labels.py /data/out/analysis/eth_labels.csv
VERIFIERS_OUT=/data/out/analysis/verifiers-recent GROUP_RULES=analysis/groups.csv ETH_LABELS=/data/out/analysis/eth_labels.csv \
  analysis/ddb.sh /data/out/recent < analysis/verifiers.sql
VERIFIERS_OUT=/data/out/analysis/verifiers-recent SOURCIFY=/data/sourcify duckdb < analysis/sourcify_names.sql
python3 -I analysis/method_ids.py /data/out/analysis/verifiers-recent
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

Build the summary table from a Parquet run, then serve the report page. `summary.sh` rebuilds only ranges whose `DONE` file names another version of the script or of the rules, so rerun it after editing `pass_through.csv` or as ranges are converted (a full rebuild takes about 4 minutes on the i4i.4xlarge):

```sh
analysis/summary.sh /data/out/<name>-pq analysis/pass_through.csv /data/out/<name>-summary
```

### The report page

`analysis/web/serve.py` serves `analysis/web/` over the summary table: a ranked, sortable table of groups, with the number of blocks in which they call `0x01` and that number's share of all blocks in the range, and the same count over the last year, estimated as the last 2,628,000 blocks of the data (365 days at 12 seconds a block). A group opens into its verifiers or consumers, with their contract names and Etherscan labels, and each of those into its selectors, with their signatures. A switch chooses between groups of verifiers and groups of consumers; both use the rules in `analysis/groups.csv`, applied to the verifier or to the consumer. The server loads the table into memory at start (about 30 seconds on the i4i.4xlarge; on a small machine, set `DB` and `MEMORY_LIMIT` to keep it on disk, which takes about 4 minutes) and regroups within seconds when `groups.csv` changes, and the page refreshes itself when the rules or its own files change. It reads contract names and signatures from two small tables `analysis/sourcify_min.sql` extracts from Sourcify's export, so it doesn't need the export itself. Its docstring lists the inputs:

```sh
(mkdir -p /data/out/analysis/sourcify-min && cd /data/out/analysis/sourcify-min && SOURCIFY=/data/sourcify duckdb < $OLDPWD/analysis/sourcify_min.sql)
SUMMARY=/data/out/<name>-summary SOURCIFY_MIN=/data/out/analysis/sourcify-min NAMES=/data/out/analysis/verifiers-full \
ETH_LABELS=/data/out/analysis/eth_labels.csv GROUP_RULES=analysis/groups.csv \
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

Everything here can be rebuilt from the published Parquet tables and Sourcify's export with the scripts named in the table, in about an hour on the i4i.4xlarge, mostly downloads; the names would then come from a newer Sourcify snapshot. Upload a new snapshot under a new date rather than replacing one, and record it in RUNS.md.
