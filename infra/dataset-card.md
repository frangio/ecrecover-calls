# Ethereum mainnet ecrecover calls

Every call to the ecrecover precompile (`0x01`) on Ethereum mainnet from block 1 to block 26,622,392, with the call frames above each call and the events those frames emitted. We collected it to find the applications that [EIP-8151](https://eips.ethereum.org/EIPS/eip-8151), which restricts `ecrecover` for accounts that have code, would break.

The data comes from re-executing the chain with stock reth v2.12.1 and an inspector that records the calls, not from RPC traces, which leave out precompile calls. `manifest.csv` names, for every file, the collector commit and the sha256 of the `analysis/to_parquet.sh` that converted it. The [repository](https://ampcode.com/@frangio/eip8151-breakage) has both, and its `RUNS.md` records the exact commands that produced this data. We checked the output against `callTracer` traces of blocks 4,000,000, 10,000,000, 21,000,000 and 26,622,000.

## Querying it

The easiest way in is DuckDB. `ecrecover.ducklake` is a [DuckLake](https://ducklake.select) catalog that holds each file's column statistics, so a query filtered on block_number opens only the files and row groups it needs. DuckDB installs the DuckLake extension on first use:

```sql
ATTACH 'ducklake:{{BASE}}/ecrecover.ducklake' AS ecrecover (READ_ONLY);
USE ecrecover;
-- Verifiers in the last 100,000 blocks, by the number of blocks they appear in
SELECT code_address AS verifier, count(DISTINCT block_number) AS blocks
FROM calls WHERE block_number > 26522392
GROUP BY verifier ORDER BY blocks DESC LIMIT 20;
```

The bucket can't be listed, so other tools should take file URLs from `{{BASE}}/manifest.csv`. Each table is split into files of 50,000 blocks, named `{{BASE}}/<table>/<first block>-<last block>.parquet`. To download everything, fetch every `url` in the manifest and check it against its `sha256`.

## Tables

The three tables total about 165 GB. Each file covers one block range, and its rows are sorted by block_number, tx_index and frame_seq (log_seq for `logs`), so filter on block_number where you can. Text columns that repeat values, such as addresses, selectors and topic0, also have bloom filters, which let an equality filter on them skip row groups.

Byte strings and addresses are 0x-prefixed lowercase hex.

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
| signer | The recovered signer, the last 20 bytes of output; empty when nothing was recovered. It has a bloom filter, so looking up one signer skips most of the data |
| signer_warm | 1 if the recovered signer was already warm (EIP-2929), 0 if not; empty when nothing was recovered and before Berlin |

`frames` has one row for each call frame with an ecrecover call anywhere beneath it, and no rows for other frames: block_number, tx_index, frame_seq, parent_seq (empty for the top-level frame), depth, caller (`msg.sender` as the frame's code sees it), address (the context the frame ran in), code_address (where its code came from, as in `calls`), code_hash, call_kind, value, gas_limit, gas_left, stop, input (the exact calldata, or initcode for a create), selector (the first 4 bytes of input) and input_len (its length in bytes).

`logs` has one row for each event emitted by a frame in `frames`, by that frame's own code: block_number, tx_index, frame_seq (the frame that emitted it), log_seq (its order among all events emitted in the transaction, by any frame, counting reverted ones), topics (comma-separated, empty for LOG0), topic0 and data. Events of frames that reverted are included; an event is in the receipt only if neither its frame nor any ancestor reverted. Events from frames with no ecrecover call beneath them, such as a token transfer in a sibling call, are not in the data.

A call's parent frame is the `frames` row with the same block_number and tx_index whose frame_seq is the call's parent_seq. Follow parent_seq up `frames` to reach the top-level call.

## License

The data is released under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/).
