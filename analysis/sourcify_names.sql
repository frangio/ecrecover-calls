-- Names each verifier from Sourcify's export (infra/fetch_sourcify.sh): the contract name of its
-- verified mainnet deployment. An address verified more than once takes its full match (runtime
-- bytecode and metadata) over a partial one, then the latest verification.
-- Reads $VERIFIERS_OUT/verifiers.json and $SOURCIFY/v2, writes $VERIFIERS_OUT/names.json.
-- Run with: VERIFIERS_OUT=... SOURCIFY=/data/sourcify duckdb < analysis/sourcify_names.sql
-- Leave most cores to a running collection.
SET threads = 4;
SET VARIABLE dir = getenv('VERIFIERS_OUT');
SET VARIABLE src = getenv('SOURCIFY') || '/v2/';

CREATE TEMP TABLE want AS
SELECT verifier, unhex(substr(verifier, 3)) AS address
FROM read_json(getvariable('dir') || '/verifiers.json')
WHERE verifier LIKE '0x%';

CREATE TEMP TABLE d AS
SELECT w.verifier, d.id AS deployment_id
FROM read_parquet(getvariable('src') || 'contract_deployments/*.parquet') d
JOIN want w ON d.address = w.address
WHERE d.chain_id = 1;

CREATE TEMP TABLE v AS
SELECT d.verifier, v.compilation_id, v.runtime_match, v.runtime_metadata_match, v.created_at
FROM read_parquet(getvariable('src') || 'verified_contracts/*.parquet') v
JOIN d ON v.deployment_id = d.deployment_id;

COPY (
  SELECT v.verifier, c.name, c.fully_qualified_name, v.runtime_metadata_match AS full_match
  FROM v JOIN read_parquet(getvariable('src') || 'compiled_contracts/*.parquet') c ON c.id = v.compilation_id
  QUALIFY row_number() OVER (PARTITION BY v.verifier
    ORDER BY coalesce(v.runtime_metadata_match, false) DESC, v.created_at DESC) = 1
) TO (getvariable('dir') || '/names.json') (FORMAT json, ARRAY true);
