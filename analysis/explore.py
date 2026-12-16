"""Explore the calls to 0x01 by group, verifier and selector.

Run on the analysis machine, where the data is:
  SUMMARY=/data/out/full-summary PQ=/data/out/full-pq SOURCIFY=/data/sourcify NAMES=/data/out/analysis/verifiers-full ETH_LABELS=/data/out/analysis/eth_labels.csv \
  GROUP_RULES=analysis/groups.csv marimo edit analysis/explore.py
SUMMARY is the output of analysis/summary.sh, PQ the Parquet run it was built from (analysis/to_parquet.sh)
and SOURCIFY Sourcify's export (infra/fetch_sourcify.sh). NAMES holds names.json and signatures.json from
analysis/sourcify_names.sql and analysis/method_ids.py. ETH_LABELS is the output of analysis/eth_labels.py.
The rules in GROUP_RULES are the ones analysis/verifiers.sql applies; editing the file regroups.
Ranges converted after the notebook started are read when it restarts.
"""

import marimo

__generated_with = "0.26.1"
app = marimo.App(width="full")


@app.cell(hide_code=True)
def _():
    import json
    import os
    from pathlib import Path

    import duckdb
    import marimo as mo

    names_dir, pq, sourcify = Path(os.environ["NAMES"]), Path(os.environ["PQ"]), os.environ["SOURCIFY"]
    summary = sorted(str(d / "summary.parquet") for d in Path(os.environ["SUMMARY"]).iterdir() if (d / "DONE").exists())
    rules_path, labels_path = Path(os.environ["GROUP_RULES"]), Path(os.environ["ETH_LABELS"])
    db = duckdb.connect()
    return db, json, labels_path, mo, names_dir, pq, rules_path, sourcify, summary


@app.cell(hide_code=True)
def _(db, summary):
    # One row per block and (verifier, selector) pair with a call to 0x01 in that block, the pair
    # replaced by an integer id. Only ranges with a DONE file are read.
    n_ranges = len(summary)
    db.execute(f"""
    CREATE OR REPLACE TEMP VIEW raw AS
    SELECT DISTINCT block_number, verifier, coalesce(verifier_selector, '') AS selector FROM read_parquet({summary!r});
    CREATE OR REPLACE TABLE pairs AS
    SELECT row_number() OVER (ORDER BY verifier, selector)::UINTEGER AS pid, verifier, selector
    FROM (SELECT DISTINCT verifier, selector FROM raw);
    CREATE OR REPLACE TABLE blocks AS
    SELECT r.block_number::UINTEGER AS block, p.pid
    FROM raw r JOIN pairs p USING (verifier, selector);
    """)
    # Blocks per verifier, for groups that are a single verifier with all its calls.
    db.execute("""
    CREATE OR REPLACE TABLE verifier_blocks AS
    SELECT p.verifier, count(DISTINCT b.block) AS blocks FROM blocks b JOIN pairs p USING (pid) GROUP BY p.verifier
    """)
    first, last, with_calls = db.execute(
        "SELECT min(block), max(block), count(DISTINCT block) FROM blocks").fetchone()
    covered = last - first + 1
    return covered, first, last, n_ranges, with_calls


@app.cell(hide_code=True)
def _(db, json, labels_path, names_dir):
    # Contract names (Sourcify), selector signatures and Etherscan labels, keyed by verifier.
    names = {r["verifier"]: r["name"] for r in json.loads((names_dir / "names.json").read_text())}
    signatures = {(r["verifier"], r["selector"]): r["signatures"]
                  for r in json.loads((names_dir / "signatures.json").read_text())}
    db.execute(f"""
    CREATE OR REPLACE TABLE el AS
    SELECT address, label, name_tag FROM read_csv('{labels_path}', header = true, all_varchar = true,
      delim = ',', quote = '"', escape = '"')""")
    labels = {}
    for _a, _t in db.execute("SELECT DISTINCT address, coalesce(name_tag, label) FROM el ORDER BY 2").fetchall():
        labels.setdefault(_a, []).append(_t)
    return labels, names, signatures


@app.cell(hide_code=True)
def _(mo, rules_path):
    rules_file = mo.watch.file(rules_path)
    return (rules_file,)


@app.cell(hide_code=True)
def _(db, rules_file, rules_path):
    # The group of each (verifier, selector) pair: the first rule in the file that matches, else the
    # verifier address. Rule kinds as in analysis/verifiers.sql.
    rules_file.read_text()  # rerun when the file changes
    db.execute(f"""
    CREATE OR REPLACE TABLE rules AS
    SELECT row_number() OVER () AS ord, "group" AS grp, match, lower(value) AS value
    FROM read_csv('{rules_path}', header = true, all_varchar = true, delim = ',', quote = '"', escape = '"');
    SELECT CASE WHEN count(*) > 0 THEN error('unknown match kind: ' || first(match)) END
    FROM rules WHERE match NOT IN ('verifier', 'etherscan_name_tag_prefix', 'selector');
    CREATE OR REPLACE TABLE pair_group AS
    SELECT p.pid, p.verifier, p.selector, coalesce(m.grp, p.verifier) AS grp
    FROM pairs p LEFT JOIN (
      SELECT pid, grp FROM (
        SELECT p.pid, r.ord, r.grp FROM pairs p JOIN rules r ON r.match = 'verifier' AND r.value = p.verifier
        UNION ALL
        SELECT p.pid, r.ord, r.grp FROM pairs p JOIN rules r ON r.match = 'selector' AND r.value = p.selector
        UNION ALL
        SELECT p.pid, r.ord, r.grp FROM pairs p
        JOIN (SELECT DISTINCT address, lower(name_tag) AS tag FROM el) e ON e.address = p.verifier
        JOIN rules r ON r.match = 'etherscan_name_tag_prefix' AND starts_with(e.tag, r.value))
      QUALIFY row_number() OVER (PARTITION BY pid ORDER BY ord) = 1
    ) m USING (pid);
    """)
    # A verifier none of whose calls a rule moved is its own group, with its blocks counted once at
    # load; only the groups the rules built are counted here.
    group_blocks = db.execute("""
    WITH moved AS (SELECT DISTINCT verifier FROM pair_group WHERE grp <> verifier)
    SELECT grp, blocks FROM (
      SELECT verifier AS grp, blocks FROM verifier_blocks WHERE verifier NOT IN (SELECT verifier FROM moved)
      UNION ALL
      SELECT g.grp, count(DISTINCT b.block) FROM blocks b JOIN pair_group g USING (pid)
      WHERE g.verifier IN (SELECT verifier FROM moved) GROUP BY g.grp)
    ORDER BY blocks DESC, grp
    """).fetchall()
    return (group_blocks,)


@app.cell(hide_code=True)
def _(covered, first, last, mo, n_ranges, with_calls):
    mo.md(f"Blocks {first:,} to {last:,} ({n_ranges} ranges, {covered:,} blocks, {with_calls:,} with a call "
          f"to 0x01). **Blocks**: blocks with at least one call, and their share of the blocks above, of "
          f"the selected group, or of the selected verifier.")
    return


@app.cell(hide_code=True)
def _(covered, group_blocks, mo, names):
    def blocks_cell(n, total):
        return f"{n:,} ({100 * n / total:.0f}%)" if 100 * n / total >= 1 else f"{n:,} (<1%)"

    groups = mo.ui.table(
        [{"Rank": i + 1,
          "Group": f"{g} ({names[g]})" if g in names else g,
          "Blocks": blocks_cell(n, covered)}
         for i, (g, n) in enumerate(group_blocks)],
        selection="single", initial_selection=[0], page_size=25, show_column_summaries=False,
        show_data_types=False, label="Groups")
    groups
    return blocks_cell, groups


@app.cell(hide_code=True)
def _(blocks_cell, db, group_blocks, groups, labels, mo, names):
    grp = group_blocks[groups.value[0]["Rank"] - 1] if groups.value else None
    rows = db.execute("""
    SELECT g.verifier, count(DISTINCT b.block) AS blocks
    FROM blocks b JOIN pair_group g USING (pid) WHERE g.grp = ? GROUP BY g.verifier ORDER BY blocks DESC
    """, [grp[0]]).fetchall() if grp else []
    verifiers = mo.ui.table(
        [{"Verifier": v, "Contract name": names.get(v, ""),
          "Etherscan Labels": "; ".join(labels.get(v, [])), "Blocks": blocks_cell(n, grp[1])}
         for v, n in rows],
        selection="single", initial_selection=[0] if rows else None, page_size=10,
        show_column_summaries=False, show_data_types=False,
        label=f"Verifiers of {grp[0]}" if grp else "Verifiers")
    verifiers
    return grp, rows, verifiers


@app.cell(hide_code=True)
def _(blocks_cell, db, grp, mo, rows, signatures, verifiers):
    v = verifiers.value[0]["Verifier"] if verifiers.value else None
    v_blocks = dict(rows).get(v)
    sel = db.execute("""
    SELECT g.selector, count(DISTINCT b.block) AS blocks
    FROM blocks b JOIN pair_group g USING (pid) WHERE g.grp = ? AND g.verifier = ?
    GROUP BY g.selector ORDER BY blocks DESC
    """, [grp[0], v]).fetchall() if v else []
    mo.ui.table(
        [{"Selector": s, "Signature": "; ".join(signatures.get((v, s)) or []), "Blocks": blocks_cell(n, v_blocks)}
         for s, n in sel],
        selection=None, page_size=10, show_column_summaries=False, show_data_types=False,
        label=f"Selectors of {v}" if v else "Selectors")
    return


@app.cell(hide_code=True)
def _(db, mo, pq):
    # Self-submitted vs relayed signatures, from every 5th finished range (an indication, not a full
    # count). Self-submitted: the address 0x01 recovered is the transaction's sender (tx.origin).
    # Relayed: any other recovered address. Failed recoveries (empty output) are left out.
    _ranges = sorted((d for d in pq.iterdir() if (d / "DONE").exists()),
                     key=lambda d: int(d.name.split("-")[0]), reverse=True)[::5]
    _rows = db.execute(f"""
    SELECT block_number // 1000000 AS m,
      count(*) FILTER (WHERE '0x' || substr(output, 27) = tx_origin) AS self,
      count(*) FILTER (WHERE '0x' || substr(output, 27) <> tx_origin) AS relayed
    FROM read_parquet({[str(d / "calls.parquet") for d in _ranges]!r})
    WHERE length(output) = 66 GROUP BY m ORDER BY m DESC
    """).fetchall()
    mo.ui.table(
        [{"Blocks": f"{m * 1_000_000:,} to {m * 1_000_000 + 999_999:,}",
          "Self-submitted": f"{s:,}", "Relayed": f"{r:,}", "Self-submitted share": f"{100 * s / (s + r):.1f}%"}
         for m, s, r in _rows],
        selection=None, pagination=False, show_column_summaries=False, show_data_types=False,
        label=f"Calls to 0x01 by who submitted the signature, sampled from {len(_ranges)} ranges (every 5th)")
    return


@app.cell(hide_code=True)
def _(db, sourcify, summary):
    # App verifiers (analysis/summary.sh): for each call to 0x01, the first frame above the one that
    # called 0x01 that is not pass-through (Permit2, ERC-1271 isValidSignature, token permit and
    # EIP-3009, Safe checkSignatures as a frame; see analysis/pass_through.csv). One row per block and
    # (app, app selector, verifier), the triple replaced by an integer id.
    n_app_ranges = len(summary)
    db.execute(f"""
    CREATE OR REPLACE TEMP VIEW app_raw AS
    SELECT DISTINCT block_number, app, coalesce(app_selector, '') AS app_selector, verifier
    FROM read_parquet({summary!r});
    CREATE OR REPLACE TABLE app_keys AS
    SELECT row_number() OVER (ORDER BY app, app_selector, verifier)::UINTEGER AS aid, app, app_selector, verifier
    FROM (SELECT DISTINCT app, app_selector, verifier FROM app_raw);
    CREATE OR REPLACE TABLE app_rows AS
    SELECT r.block_number::UINTEGER AS block, k.aid FROM app_raw r JOIN app_keys k USING (app, app_selector, verifier);
    """)
    # Contract names of the apps and signatures of their selectors, from Sourcify. Names are only
    # known for the verifiers otherwise, and most apps are not verifiers.
    db.execute(f"""
    CREATE OR REPLACE TABLE app_names AS
    WITH want AS (SELECT DISTINCT app, unhex(substr(app, 3)) AS addr FROM app_keys WHERE app LIKE '0x%'),
    d AS (SELECT w.app, d.id FROM read_parquet('{sourcify}/v2/contract_deployments/*.parquet') d
          JOIN want w ON d.address = w.addr WHERE d.chain_id = 1),
    v AS (SELECT d.app, v.compilation_id, v.runtime_metadata_match, v.created_at
          FROM read_parquet('{sourcify}/v2/verified_contracts/*.parquet') v JOIN d ON v.deployment_id = d.id)
    SELECT v.app, c.name FROM v JOIN read_parquet('{sourcify}/v2/compiled_contracts/*.parquet') c ON c.id = v.compilation_id
    QUALIFY row_number() OVER (PARTITION BY v.app
      ORDER BY coalesce(v.runtime_metadata_match, false) DESC, v.created_at DESC) = 1;
    CREATE OR REPLACE TABLE app_sigs AS
    SELECT '0x' || lower(hex(signature_hash_4)) AS selector, list(DISTINCT signature ORDER BY signature) AS sigs
    FROM read_parquet('{sourcify}/v2/signatures/*.parquet')
    WHERE signature_hash_4 IN (SELECT DISTINCT unhex(substr(app_selector, 3)) FROM app_keys WHERE length(app_selector) = 10)
    GROUP BY 1;
    """)
    app_first, app_last = db.execute("SELECT min(block), max(block) FROM app_rows").fetchone()
    app_covered = app_last - app_first + 1
    app_name = dict(db.execute("SELECT app, name FROM app_names").fetchall())
    app_sig = {s: sigs for s, sigs in db.execute("SELECT selector, sigs FROM app_sigs").fetchall()}
    return app_covered, app_first, app_last, app_name, app_sig, n_app_ranges


@app.cell(hide_code=True)
def _(db, group_blocks):
    # The group of each app key (app, app selector, verifier), by the rules in GROUP_RULES applied to
    # the app: a verifier rule matches the app's address, a selector rule the app's selector and an
    # etherscan_name_tag_prefix rule the app's name tag. The first rule that matches wins, else the
    # app's address. Reruns with the groups when the rules change.
    group_blocks  # the rules table is rebuilt with the groups
    db.execute("""
    CREATE OR REPLACE TABLE app_group AS
    SELECT k.aid, k.app <> k.verifier AS pt, coalesce(m.grp, k.app) AS grp FROM app_keys k LEFT JOIN (
      SELECT aid, grp FROM (
        SELECT k.aid, r.ord, r.grp FROM app_keys k JOIN rules r ON r.match = 'verifier' AND r.value = k.app
        UNION ALL
        SELECT k.aid, r.ord, r.grp FROM app_keys k JOIN rules r ON r.match = 'selector' AND r.value = k.app_selector
        UNION ALL
        SELECT k.aid, r.ord, r.grp FROM app_keys k
        JOIN (SELECT DISTINCT address, lower(name_tag) AS tag FROM el) e ON e.address = k.app
        JOIN rules r ON r.match = 'etherscan_name_tag_prefix' AND starts_with(e.tag, r.value))
      QUALIFY row_number() OVER (PARTITION BY aid ORDER BY ord) = 1
    ) m USING (aid)
    """)
    app_totals = db.execute("""
    WITH gb AS (
      SELECT g.grp, r.block, bool_or(g.pt) AS pt FROM app_rows r JOIN app_group g USING (aid) GROUP BY ALL)
    SELECT grp, count(*) AS blocks, count(*) FILTER (WHERE pt) AS via_pass_through
    FROM gb GROUP BY grp ORDER BY blocks DESC, grp
    """).fetchall()
    return (app_totals,)


@app.cell(hide_code=True)
def _(app_covered, app_first, app_last, app_name, app_totals, blocks_cell, mo, n_app_ranges):
    apps = mo.ui.table(
        [{"Rank": i + 1, "Group": f"{g} ({app_name[g]})" if g in app_name else g,
          "Blocks": blocks_cell(n, app_covered),
          "Via pass-through": blocks_cell(pt, n) if pt else "0"}
         for i, (g, n, pt) in enumerate(app_totals)],
        selection="single", initial_selection=[0], page_size=25, show_column_summaries=False,
        show_data_types=False,
        label=f"App groups, blocks {app_first:,} to {app_last:,} ({n_app_ranges} ranges). Via pass-through: "
              f"blocks where the call to 0x01 ran in a pass-through frame below the app, and their share of the group's")
    apps
    return (apps,)


@app.cell(hide_code=True)
def _(app_name, app_sig, app_totals, apps, blocks_cell, db, mo, names):
    _g = app_totals[apps.value[0]["Rank"] - 1] if apps.value else None
    _rows = db.execute("""
    SELECT k.app, k.app_selector, k.verifier, count(DISTINCT r.block) AS blocks
    FROM app_rows r JOIN app_group g USING (aid) JOIN app_keys k USING (aid) WHERE g.grp = ?
    GROUP BY ALL ORDER BY blocks DESC
    """, [_g[0]]).fetchall() if _g else []
    mo.ui.table(
        [{"App": f"{a} ({app_name[a]})" if a in app_name else a,
          "App selector": s, "Signature": "; ".join(app_sig.get(s) or []),
          "Verifier": "(the app itself)" if v == a else v,
          "Verifier name": names.get(v, ""), "Blocks": blocks_cell(n, _g[1])}
         for a, s, v, n in _rows],
        selection=None, page_size=15, show_column_summaries=False, show_data_types=False,
        label=f"Apps, selectors and verifiers of {_g[0]}" if _g else "Apps, selectors and verifiers")
    return


if __name__ == "__main__":
    app.run()
