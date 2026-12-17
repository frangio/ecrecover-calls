-- Groups the calls to 0x01; analysis/sourcify_names.sql and analysis/method_ids.py read its groups.json. Run with:
--   VERIFIERS_OUT=<dir> GROUP_RULES=analysis/groups.csv ETH_LABELS=<eth_labels.py output> analysis/ddb.sh <out-root> < analysis/verifiers.sql
-- Writes groups.json, totals.json and eth_labels.json to $VERIFIERS_OUT.
--
-- verifier: the code address of the frame that called 0x01 (under DELEGATECALL the
-- implementation, for an EIP-7702 account its delegate), '(none)' for a transaction sent straight
-- to 0x01. group: computed per call from the rules in $GROUP_RULES, tried in file order, the first
-- that matches winning. A rule has a group name, a match kind and a value:
--   verifier                   the verifier is the address in value
--   etherscan_name_tag_prefix  one of the verifier's Etherscan name tags ($ETH_LABELS, from
--                              analysis/eth_labels.py) starts with value, ignoring case
--   selector                   the calling frame's selector is value, such as 0x6a761202
-- A call no rule matches is in the group named by its verifier address.
-- groups.json has one row per group with its blocks and its verifiers, each with its blocks and its
-- selectors (of the calling frame) with theirs. blocks: the number of distinct blocks with at least
-- one such call, so many calls in one block count once. totals.json has the blocks covered, first
-- to last, which includes blocks without any call to 0x01. eth_labels.json has the Etherscan labels
-- of every verifier that has some.
.bail on
SET VARIABLE out = getenv('VERIFIERS_OUT');
-- Spill to disk rather than compete with a running collection for memory.
SET memory_limit = '40GB';

CREATE TEMP TABLE rules AS
SELECT row_number() OVER () AS ord, "group" AS grp, match, lower(value) AS value
FROM read_csv(getenv('GROUP_RULES'), header = true, all_varchar = true, delim = ',', quote = '"', escape = '"');
CREATE TEMP TABLE rules_check AS
SELECT error('unknown match kind in ' || getenv('GROUP_RULES') || ': ' || match) FROM rules
WHERE match NOT IN ('verifier', 'etherscan_name_tag_prefix', 'selector');
CREATE TEMP TABLE el AS
SELECT address, label, name_tag FROM read_csv(getenv('ETH_LABELS'), header = true, all_varchar = true, delim = ',', quote = '"', escape = '"');

CREATE TEMP TABLE c AS
SELECT c.block_number, coalesce(c.code_address, '(none)') AS verifier, f.selector
FROM calls c
LEFT JOIN (SELECT block_number, tx_index, frame_seq, selector FROM frames) f
  ON f.block_number = c.block_number AND f.tx_index = c.tx_index AND f.frame_seq = c.parent_seq;

-- Rules only look at the verifier and the selector, so they are matched once per distinct pair.
CREATE TEMP TABLE vg AS
SELECT p.verifier, p.selector, r.grp
FROM (SELECT DISTINCT verifier, selector FROM c) p
JOIN rules r ON (r.match = 'verifier' AND r.value = p.verifier)
  OR (r.match = 'selector' AND r.value = p.selector)
  OR (r.match = 'etherscan_name_tag_prefix'
      AND EXISTS (SELECT 1 FROM el WHERE el.address = p.verifier AND starts_with(lower(el.name_tag), r.value)))
QUALIFY row_number() OVER (PARTITION BY p.verifier, p.selector ORDER BY r.ord) = 1;

CREATE TEMP TABLE x AS
SELECT c.block_number, coalesce(vg.grp, c.verifier) AS grp, c.verifier, c.selector
FROM c
LEFT JOIN vg ON vg.verifier = c.verifier AND vg.selector IS NOT DISTINCT FROM c.selector;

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
COPY (
  SELECT address AS verifier, list({'label': label, 'name_tag': name_tag} ORDER BY name_tag, label) AS labels
  FROM el WHERE address IN (SELECT DISTINCT verifier FROM c)
  GROUP BY address
) TO (getvariable('out') || '/eth_labels.json') (FORMAT json, ARRAY true);
