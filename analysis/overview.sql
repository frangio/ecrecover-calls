-- First look at a collection run. Run with analysis/ddb.sh <out-root> < analysis/overview.sql.
-- A recovery is a call whose output is 32 bytes; the signer is its last 20 bytes.
CREATE TEMP TABLE c AS
SELECT block_number, tx_index, parent_seq, tx_origin, tx_to, caller, code_address, call_kind,
       gas_forwarded, stop, signer_warm,
       length(output) = 66 AS recovered,
       CASE WHEN length(output) = 66 THEN '0x' || substr(output, 27, 40) END AS signer
FROM calls;

SELECT 'totals' AS q, min(block_number) AS first_block, max(block_number) AS last_block,
       count(*) AS calls, count(DISTINCT (block_number, tx_index)) AS txs,
       count(*) FILTER (recovered) AS recoveries,
       count(DISTINCT code_address) AS code_addresses, count(DISTINCT caller) AS callers,
       count(DISTINCT signer) AS signers
FROM c;

-- Under 8151 a recovery needs 3,000 + 200 (warm signer) or + 3,100 (cold signer) forwarded gas.
SELECT 'gas' AS q,
       count(*) FILTER (recovered AND gas_forwarded < 3200) AS recoveries_below_3200,
       count(*) FILTER (recovered AND signer_warm = 0 AND gas_forwarded < 6100) AS cold_below_6100,
       count(*) FILTER (recovered AND signer_warm = 1) AS warm,
       count(*) FILTER (recovered AND signer_warm = 0) AS cold
FROM c;

SELECT 'signer' AS q,
       count(*) FILTER (signer = tx_origin) AS signer_is_origin,
       count(*) FILTER (signer = caller) AS signer_is_caller_context,
       count(*) FILTER (recovered) AS recoveries
FROM c;

SELECT 'top code' AS q, code_address, count(*) AS calls,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS pct,
       count(DISTINCT signer) AS signers, round(100.0 * avg((signer = tx_origin)::int), 1) AS pct_signer_is_origin,
       min(gas_forwarded) AS min_gas
FROM c GROUP BY ALL ORDER BY calls DESC LIMIT 15;

SELECT 'low gas code' AS q, code_address, count(*) AS recoveries, min(gas_forwarded) AS min_gas, max(gas_forwarded) AS max_gas
FROM c WHERE recovered AND gas_forwarded < 6100
GROUP BY ALL ORDER BY recoveries DESC LIMIT 10;

SELECT 'top parent selector' AS q, substr(f.input, 1, 10) AS selector, count(*) AS calls,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS pct, count(DISTINCT c.code_address) AS code_addresses
FROM c JOIN frames f
  ON f.block_number = c.block_number AND f.tx_index = c.tx_index AND f.frame_seq = c.parent_seq
GROUP BY ALL ORDER BY calls DESC LIMIT 15;
