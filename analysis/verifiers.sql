-- One row per verifier, for analysis/web. Run with: analysis/ddb.sh <out-root> < analysis/verifiers.sql
-- Writes verifiers.json and totals.json to the directory in $VERIFIERS_OUT.
--
-- verifier: the code address of the frame that called 0x01 (under DELEGATECALL the
-- implementation, for an EIP-7702 account its delegate), '(none)' for a transaction sent straight
-- to 0x01. Later rules will merge addresses into named verifiers; until then it is the address.
-- blocks: the number of distinct blocks with at least one such call, so a verifier called many
-- times in one block counts once. selectors: the same per selector of the calling frame (the
-- first 4 bytes of its calldata). totals.json has the blocks covered, first to last, which
-- includes blocks without any call to 0x01.
SET VARIABLE out = getenv('VERIFIERS_OUT');

CREATE TEMP TABLE c AS
SELECT block_number, tx_index, parent_seq, coalesce(code_address, '(none)') AS verifier
FROM calls;

CREATE TEMP TABLE s AS
SELECT c.verifier, substr(f.input, 1, 10) AS selector, count(DISTINCT c.block_number) AS n
FROM c JOIN (SELECT block_number, tx_index, frame_seq, input FROM frames) f
  ON f.block_number = c.block_number AND f.tx_index = c.tx_index AND f.frame_seq = c.parent_seq
GROUP BY ALL;

COPY (
  SELECT verifier, count(DISTINCT block_number) AS blocks,
         (SELECT list({'selector': selector, 'blocks': n} ORDER BY n DESC) FROM s WHERE s.verifier = c.verifier) AS selectors
  FROM c GROUP BY verifier ORDER BY blocks DESC
) TO (getvariable('out') || '/verifiers.json') (FORMAT json, ARRAY true);
COPY (SELECT max(block_number) - min(block_number) + 1 AS blocks, count(DISTINCT block_number) AS blocks_with_calls,
             min(block_number) AS first_block, max(block_number) AS last_block FROM c)
TO (getvariable('out') || '/totals.json') (FORMAT json, ARRAY true);
