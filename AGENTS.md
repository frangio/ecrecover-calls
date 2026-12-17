# Agent notes

- The EC2 collection instance is gone. All data lives in the Cloudflare R2 bucket `ecrecover-data`, served at `https://ecrecover.frangio.lol`: the published tables under `v1/` (README.md, "Published data" in RUNS.md) and the derived tables under `analysis/<date>/` (README.md, "Derived data"). Fetch the derived tables with `infra/fetch_analysis.sh <dir>`; don't rebuild them unless the inputs or scripts changed.
- Uploading to the bucket needs the R2 secrets `R2_ACCOUNT_ID`, `R2_ACCESS_KEY_ID` and `R2_SECRET_ACCESS_KEY`, with rclone configured through `RCLONE_CONFIG_R2_*` environment variables (type s3, provider Cloudflare, endpoint `https://$R2_ACCOUNT_ID.r2.cloudflarestorage.com`). Ask the user before uploading, and never overwrite an existing snapshot.
- Every number reported must name its run in RUNS.md and the query that produced it.
