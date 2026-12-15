-- One row per verifier, for analysis/web. Run with: analysis/ddb.sh <out-root> < analysis/verifiers.sql
-- Writes verifiers.json and totals.json to the directory in $VERIFIERS_OUT.
--
-- verifier: the code address of the frame that called 0x01 (under DELEGATECALL the
-- implementation, for an EIP-7702 account its delegate), '(none)' for a transaction sent straight
-- to 0x01. Later rules will merge addresses into named verifiers; until then it is the address.
-- A recovery is a call whose output is 32 bytes; the signer is its last 20 bytes.
SET VARIABLE out = getenv('VERIFIERS_OUT');

CREATE TEMP TABLE c AS
SELECT block_number, tx_index, parent_seq, tx_origin, tx_to, caller,
       coalesce(code_address, '(none)') AS verifier, gas_forwarded, signer_warm,
       length(output) = 66 AS recovered,
       CASE WHEN length(output) = 66 THEN '0x' || substr(output, 27, 40) END AS signer
FROM calls;

CREATE TEMP TABLE v AS
SELECT verifier,
       count(*) AS calls,
       count(DISTINCT (block_number, tx_index)) AS txs,
       count(*) FILTER (recovered) AS recoveries,
       count(DISTINCT signer) AS signers,
       count(DISTINCT caller) AS contexts,
       count(*) FILTER (signer = tx_origin) AS signer_is_origin,
       count(*) FILTER (signer = caller) AS signer_is_context,
       count(*) FILTER (recovered AND signer_warm = 0) AS cold,
       min(gas_forwarded) AS min_gas,
       max(gas_forwarded) AS max_gas,
       count(DISTINCT gas_forwarded) AS distinct_gas,
       -- Under 8151 a recovery needs 3,000 + 200 (warm signer) or + 3,100 (cold signer).
       count(*) FILTER (recovered AND gas_forwarded < 3200) AS below_warm_cost,
       count(*) FILTER (recovered AND signer_warm = 0 AND gas_forwarded < 6100) AS cold_below_cost,
       -- Either of the two: recoveries that would run out of gas under 8151.
       count(*) FILTER (recovered AND gas_forwarded < CASE WHEN signer_warm = 0 THEN 6100 ELSE 3200 END) AS below_cost,
       min(block_number) AS first_block,
       max(block_number) AS last_block
FROM c GROUP BY verifier;

-- Calls per verifier in 20 equal block buckets across the run, for a trend line.
CREATE TEMP TABLE b AS
WITH r AS (SELECT min(block_number) AS lo, max(block_number) - min(block_number) + 1 AS span FROM c)
SELECT verifier, least(19, ((block_number - lo) * 20) // span) AS bucket, count(*) AS n
FROM c, r GROUP BY ALL;

-- Selectors of the calling frame (all of them), and top transaction targets.
CREATE TEMP TABLE s AS
SELECT c.verifier, substr(f.input, 1, 10) AS selector, count(*) AS n
FROM c JOIN (SELECT block_number, tx_index, frame_seq, input FROM frames) f
  ON f.block_number = c.block_number AND f.tx_index = c.tx_index AND f.frame_seq = c.parent_seq
GROUP BY ALL;
CREATE TEMP TABLE t AS SELECT verifier, tx_to, count(*) AS n FROM c GROUP BY ALL;

CREATE TEMP TABLE out AS
SELECT v.*,
       (SELECT list(coalesce(n, 0) ORDER BY k.bucket) FROM (SELECT range AS bucket FROM range(20)) k
          LEFT JOIN b ON b.verifier = v.verifier AND b.bucket = k.bucket) AS trend,
       (SELECT list({'selector': selector, 'calls': n} ORDER BY n DESC) FROM s WHERE s.verifier = v.verifier) AS selectors,
       (SELECT list({'tx_to': tx_to, 'calls': n} ORDER BY n DESC)[1:3] FROM t WHERE t.verifier = v.verifier) AS top_tx_to
FROM v;

COPY (SELECT * FROM out ORDER BY calls DESC) TO (getvariable('out') || '/verifiers.json') (FORMAT json, ARRAY true);
COPY (SELECT count(*) AS calls, count(DISTINCT (block_number, tx_index)) AS txs,
             count(*) FILTER (recovered) AS recoveries, count(DISTINCT signer) AS signers,
             count(DISTINCT verifier) AS verifiers, min(block_number) AS first_block, max(block_number) AS last_block
      FROM c) TO (getvariable('out') || '/totals.json') (FORMAT json, ARRAY true);
