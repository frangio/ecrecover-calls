-- Extracts from Sourcify's export (infra/fetch_sourcify.sh) the two tables analysis/web/serve.py
-- needs, about 400 MB instead of the export's 140 GB. Run in the output directory with:
--   SOURCIFY=<infra/fetch_sourcify.sh dir> duckdb < analysis/sourcify_min.sql
--   names.parquet       every mainnet address Sourcify has verified, with its contract name: the full
--                       match (runtime bytecode and metadata) over a partial one, then the latest
--                       verification, as analysis/sourcify_names.sql does. Addresses are 0x-prefixed
--                       lowercase hex.
--   signatures.parquet  every signature Sourcify knows, by its 4-byte selector. A selector can have
--                       several, which can be unrelated collisions.
.bail on
SET VARIABLE src = getenv('SOURCIFY') || '/v2/';
COPY (
  WITH d AS (SELECT id, '0x' || lower(hex(address)) AS address
             FROM read_parquet(getvariable('src') || 'contract_deployments/*.parquet') WHERE chain_id = 1),
  v AS (SELECT d.address, v.compilation_id
        FROM read_parquet(getvariable('src') || 'verified_contracts/*.parquet') v JOIN d ON v.deployment_id = d.id
        QUALIFY row_number() OVER (PARTITION BY d.address
          ORDER BY coalesce(v.runtime_metadata_match, false) DESC, v.created_at DESC) = 1)
  SELECT v.address, c.name, c.fully_qualified_name
  FROM v JOIN (SELECT id, name, fully_qualified_name
               FROM read_parquet(getvariable('src') || 'compiled_contracts/*.parquet')) c ON c.id = v.compilation_id
  ORDER BY v.address
) TO 'names.parquet' (FORMAT parquet, COMPRESSION zstd);
COPY (
  SELECT DISTINCT '0x' || lower(hex(signature_hash_4)) AS selector, signature
  FROM read_parquet(getvariable('src') || 'signatures/*.parquet') ORDER BY 1, 2
) TO 'signatures.parquet' (FORMAT parquet, COMPRESSION zstd);
