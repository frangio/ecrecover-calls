# Agent notes

- All data lives in the Cloudflare R2 bucket `ecrecover-data`, served at `https://ecrecover.frangio.lol`: the published tables under `v1/` (README.md, "Published data" in RUNS.md) and the derived tables under `analysis/<date>/` (README.md, "Derived data"). The raw TSV output of the runs is gone. Scripts that read a run directory (`analysis/ddb.sh`, `summary.sh`, `verifiers.sql`) also work on downloaded `v1/` ranges with a minimal `DONE` file (README.md, "Exploring the data").
- Query the published tables in place with `duckdb` and `ATTACH 'ducklake:https://ecrecover.frangio.lol/v1/ecrecover.ducklake' AS ecrecover (READ_ONLY)`, filtering on `block_number` (README.md, "Querying and downloading").
- Fetch the derived tables with `infra/fetch_analysis.sh <dir>`, and serve the report page over them with the command in README.md, "Derived data". Don't rebuild them unless the inputs or scripts changed.
- In Amp orbs, the project's pre-setup script installs the `duckdb` CLI and Python package (v2.0.1, the version that built the catalog) and `rclone`, and project variables and secrets configure rclone's `r2:` remote for the bucket. Ask the user before uploading, and never overwrite an existing snapshot.
- Every number reported must name its run in RUNS.md and the query that produced it.
