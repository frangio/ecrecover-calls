-- Groups the calls to 0x01, for analysis/web. Run with:
--   VERIFIERS_OUT=<dir> GROUP_RULES=analysis/groups.csv analysis/ddb.sh <out-root> < analysis/verifiers.sql
-- Writes groups.json and totals.json to $VERIFIERS_OUT.
--
-- verifier: the code address of the frame that called 0x01 (under DELEGATECALL the
-- implementation, for an EIP-7702 account its delegate), '(none)' for a transaction sent straight
-- to 0x01. group: computed per call from the rules in $GROUP_RULES, one row per rule with a group name
-- and the verifier address it applies to; a call no rule matches is in the group named by its
-- verifier address.
-- groups.json has one row per group with its blocks and its verifiers, each with its blocks and its
-- selectors (of the calling frame) with theirs. blocks: the number of distinct blocks with at least
-- one such call, so many calls in one block count once. totals.json has the blocks covered, first
-- to last, which includes blocks without any call to 0x01.
.bail on
SET VARIABLE out = getenv('VERIFIERS_OUT');
-- Spill to disk rather than compete with a running collection for memory.
SET memory_limit = '40GB';

CREATE TEMP TABLE rules AS
SELECT "group" AS grp, lower(verifier) AS verifier
FROM read_csv(getenv('GROUP_RULES'), header = true, all_varchar = true);
CREATE TEMP TABLE rules_check AS SELECT CASE WHEN count(*) <> count(DISTINCT verifier) THEN error('a verifier has more than one rule in ' || getenv('GROUP_RULES')) END FROM rules;

CREATE TEMP TABLE x AS
SELECT c.block_number, coalesce(r.grp, c.verifier) AS grp, c.verifier, f.selector
FROM (SELECT block_number, tx_index, parent_seq, coalesce(code_address, '(none)') AS verifier FROM calls) c
LEFT JOIN rules r USING (verifier)
LEFT JOIN (SELECT block_number, tx_index, frame_seq, selector FROM frames) f
  ON f.block_number = c.block_number AND f.tx_index = c.tx_index AND f.frame_seq = c.parent_seq;

CREATE TEMP TABLE s AS
SELECT grp, verifier, list({'selector': selector, 'blocks': n} ORDER BY n DESC) AS selectors
FROM (SELECT grp, verifier, selector, count(DISTINCT block_number) AS n FROM x GROUP BY ALL)
GROUP BY ALL;
CREATE TEMP TABLE v AS
SELECT v.grp, list({'verifier': v.verifier, 'blocks': v.n, 'selectors': s.selectors} ORDER BY v.n DESC) AS verifiers
FROM (SELECT grp, verifier, count(DISTINCT block_number) AS n FROM x GROUP BY ALL) v
JOIN s USING (grp, verifier)
GROUP BY v.grp;

COPY (
  SELECT g.grp AS "group", g.n AS blocks, v.verifiers
  FROM (SELECT grp, count(DISTINCT block_number) AS n FROM x GROUP BY grp) g JOIN v USING (grp)
  ORDER BY blocks DESC
) TO (getvariable('out') || '/groups.json') (FORMAT json, ARRAY true);
COPY (SELECT max(block_number) - min(block_number) + 1 AS blocks, count(DISTINCT block_number) AS blocks_with_calls,
             min(block_number) AS first_block, max(block_number) AS last_block FROM x)
TO (getvariable('out') || '/totals.json') (FORMAT json, ARRAY true);
