-- Names each verifier from Sourcify's export (infra/fetch_sourcify.sh): the contract name of its
-- verified mainnet deployment. An address verified more than once takes its full match (runtime
-- bytecode and metadata) over a partial one, then the latest verification.
-- Also looks up the text signature of every calling-frame selector in Sourcify's signature table,
-- which holds the functions of all verified contracts. A selector can match more than one
-- signature; all of them are kept.
-- Reads $VERIFIERS_OUT/groups.json and $SOURCIFY/v2, writes $VERIFIERS_OUT/names.json,
-- $VERIFIERS_OUT/signatures.json and $VERIFIERS_OUT/recompile.jsonl (see the end of this file).
-- Run with: VERIFIERS_OUT=... SOURCIFY=<infra/fetch_sourcify.sh dir> duckdb < analysis/sourcify_names.sql
-- Leave most cores to a running collection.
.bail on
SET threads = 4;
SET VARIABLE dir = getenv('VERIFIERS_OUT');
SET VARIABLE src = getenv('SOURCIFY') || '/v2/';

-- The verifiers of every group, with their selectors.
CREATE TEMP TABLE gv AS
SELECT v.verifier AS verifier, v.selectors AS selectors
FROM (SELECT unnest(verifiers) AS v FROM read_json(getvariable('dir') || '/groups.json'));

CREATE TEMP TABLE want AS
SELECT DISTINCT verifier, unhex(substr(verifier, 3)) AS address
FROM gv WHERE verifier LIKE '0x%';

CREATE TEMP TABLE d AS
SELECT w.verifier, d.id AS deployment_id
FROM read_parquet(getvariable('src') || 'contract_deployments/*.parquet') d
JOIN want w ON d.address = w.address
WHERE d.chain_id = 1;

CREATE TEMP TABLE v AS
SELECT d.verifier, v.compilation_id, v.runtime_match, v.runtime_metadata_match, v.created_at
FROM read_parquet(getvariable('src') || 'verified_contracts/*.parquet') v
JOIN d ON v.deployment_id = d.deployment_id;

-- The verification each verifier is named from.
CREATE TEMP TABLE best AS
SELECT v.verifier, v.compilation_id, c.name, c.fully_qualified_name, v.runtime_metadata_match AS full_match
FROM v JOIN read_parquet(getvariable('src') || 'compiled_contracts/*.parquet') c ON c.id = v.compilation_id
QUALIFY row_number() OVER (PARTITION BY v.verifier
  ORDER BY coalesce(v.runtime_metadata_match, false) DESC, v.created_at DESC) = 1;

COPY (SELECT verifier, name, fully_qualified_name, full_match FROM best)
TO (getvariable('dir') || '/names.json') (FORMAT json, ARRAY true);

-- Selectors of each verifier's calling frames. The frame runs the verifier's code, so the
-- verifier's own verified ABI names its selectors (from_abi). A selector outside that ABI, or of
-- an unverified verifier, gets every function signature in Sourcify with that selector instead;
-- these can be unrelated collisions.
CREATE TEMP TABLE vs AS
SELECT DISTINCT verifier, s.selector AS selector, unhex(substr(s.selector, 3)) AS hash
FROM (SELECT verifier, unnest(selectors) AS s FROM gv)
WHERE length(s.selector) = 10;

CREATE TEMP TABLE sig AS
SELECT signature_hash_32, signature_hash_4, signature
FROM read_parquet(getvariable('src') || 'signatures/*.parquet')
WHERE signature_hash_4 IN (SELECT hash FROM vs);

CREATE TEMP TABLE fn AS
SELECT DISTINCT compilation_id, signature_hash_32
FROM read_parquet(getvariable('src') || 'compiled_contracts_signatures/*.parquet')
WHERE signature_type = 'function'
  AND (compilation_id IN (SELECT compilation_id FROM best)
       OR signature_hash_32 IN (SELECT signature_hash_32 FROM sig));

CREATE TEMP TABLE own AS
SELECT vs.verifier, vs.selector, g.signature
FROM vs JOIN best b USING (verifier)
JOIN fn ON fn.compilation_id = b.compilation_id
JOIN sig g ON g.signature_hash_32 = fn.signature_hash_32 AND g.signature_hash_4 = vs.hash;

CREATE TEMP TABLE anyfn AS
SELECT vs.verifier, vs.selector, g.signature
FROM vs JOIN sig g ON g.signature_hash_4 = vs.hash
WHERE g.signature_hash_32 IN (SELECT signature_hash_32 FROM fn)
  AND NOT EXISTS (SELECT 1 FROM own o WHERE o.verifier = vs.verifier AND o.selector = vs.selector);

COPY (
  SELECT verifier, selector, list(DISTINCT signature ORDER BY signature) AS signatures, from_abi
  FROM (SELECT *, true AS from_abi FROM own UNION ALL SELECT *, false FROM anyfn)
  GROUP BY verifier, selector, from_abi
) TO (getvariable('dir') || '/signatures.json') (FORMAT json, ARRAY true);

-- Solidity verifiers with a selector their ABI doesn't name, for analysis/method_ids.py to
-- recompile. The ABI omits library functions that take non-ABI types such as storage references,
-- and a library selector hashes struct names rather than ABI tuples, so the ABI can't name those.
COPY (
  SELECT b.verifier, b.fully_qualified_name, c.version,
         to_json({'language': 'Solidity', 'settings': c.compiler_settings::json,
                  'sources': (SELECT json_group_object(cs.path, json_object('content', src.content))
                              FROM read_parquet(getvariable('src') || 'compiled_contracts_sources/*.parquet') cs
                              JOIN read_parquet(getvariable('src') || 'sources/*.parquet') src ON src.source_hash = cs.source_hash
                              WHERE cs.compilation_id = c.id)}) AS input
  FROM best b JOIN read_parquet(getvariable('src') || 'compiled_contracts/*.parquet') c ON c.id = b.compilation_id
  WHERE lower(c.language) = 'solidity'
    AND EXISTS (SELECT 1 FROM vs WHERE vs.verifier = b.verifier
                  AND NOT EXISTS (SELECT 1 FROM own o WHERE o.verifier = vs.verifier AND o.selector = vs.selector))
) TO (getvariable('dir') || '/recompile.jsonl') (FORMAT json);
