"""Serves analysis/web over the summary table, regrouping when the group rules change.

Run on the analysis machine, where the data is:
  SUMMARY=/data/out/full-summary SOURCIFY_MIN=/data/out/analysis/sourcify-min NAMES=/data/out/analysis/verifiers-full \
  ETH_LABELS=/data/out/analysis/eth_labels.csv GROUP_RULES=analysis/groups.csv \
  python3 analysis/web/serve.py [port]
SUMMARY is the output of analysis/summary.sh, SOURCIFY_MIN the directory analysis/sourcify_min.sql writes,
NAMES the directory with names.json and signatures.json from analysis/sourcify_names.sql and
analysis/method_ids.py, and ETH_LABELS the output of analysis/eth_labels.py. Set DB to a file path to keep
the tables on disk rather than in memory, and MEMORY_LIMIT (such as 3GB) to cap DuckDB's memory, for a
machine with little RAM. Needs the duckdb Python
package. Listens on 127.0.0.1.

It loads the summary once at start, in two views of each call to 0x01: by
verifier (the code that called 0x01) and by consumer (the summary's app). Each view groups its
calls by the rules in GROUP_RULES, as analysis/verifiers.sql does, applied to the verifier or to the
consumer, and regroups in seconds when the file changes. Blocks count distinct blocks with a call;
last year counts them in the last YEAR blocks of the data, an estimate of a year at 12 seconds a block.
  /api/meta                                 the blocks covered
  /api/groups?view=&q=&sort=&desc=&offset=  a page of ranked groups, filtered by q
  /api/group?view=&group=                   a group's verifiers or consumers, with their selectors
  /api/events                               server-sent events for live reload: hello (the server's
                                            start time) on connect, rules when GROUP_RULES changes,
                                            code when a file of the page changes
"""

import json, os, sys, threading, time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import duckdb

HERE = Path(__file__).resolve().parent
SUMMARY, SOURCIFY_MIN = Path(os.environ["SUMMARY"]), os.environ["SOURCIFY_MIN"]
NAMES, LABELS, RULES = Path(os.environ["NAMES"]), os.environ["ETH_LABELS"], Path(os.environ["GROUP_RULES"])
# (view, key column, selector column) of the summary table.
VIEWS = {"verifier": ("verifier", "verifier_selector"), "consumer": ("app", "app_selector")}
PAGE, MAX_KEYS, MAX_SELECTORS = 200, 500, 100
YEAR = 365 * 24 * 3600 // 12  # blocks in a year after the merge, ignoring missed slots

# DB: a file to keep the tables in instead of memory, for a machine with little RAM; rebuilt at start.
if os.environ.get("DB"):
    for f in (os.environ["DB"], os.environ["DB"] + ".wal"):
        if os.path.exists(f):
            os.remove(f)
db = duckdb.connect(os.environ.get("DB", ":memory:"))
# MEMORY_LIMIT, such as 3GB: how much memory DuckDB may use before it spills to disk.
if os.environ.get("MEMORY_LIMIT"):
    db.execute(f"SET memory_limit = '{os.environ['MEMORY_LIMIT']}'; SET preserve_insertion_order = false")
lock = threading.Lock()
rules_mtime = None
STARTED = str(time.time())


def load():
    files = sorted(str(d / "summary.parquet") for d in SUMMARY.iterdir() if (d / "DONE").exists())
    db.execute(f"CREATE TEMP VIEW raw AS SELECT * FROM read_parquet({files!r})")
    for v, (k, s) in VIEWS.items():
        # One id per (key, selector) pair, the distinct (block, pair) rows, and blocks per pair and key.
        db.execute(f"""
        CREATE TABLE {v}_pairs AS
        SELECT row_number() OVER (ORDER BY k, sel)::UINTEGER AS pid, k, sel
        FROM (SELECT DISTINCT {k} AS k, coalesce({s}, '') AS sel FROM raw);
        CREATE TABLE {v}_blocks AS
        SELECT DISTINCT r.block_number::UINTEGER AS block, p.pid
        FROM raw r JOIN {v}_pairs p ON p.k = r.{k} AND p.sel = coalesce(r.{s}, '');
        """)
    db.execute(f"""
    CREATE TABLE meta AS
    SELECT min(block) AS first_block, max(block) AS last_block, count(DISTINCT block) AS blocks_with_calls,
      max(block) - {YEAR} + 1 AS recent_from
    FROM verifier_blocks
    """)
    r = db.execute("SELECT recent_from FROM meta").fetchone()[0]
    for v in VIEWS:
        db.execute(f"""
        CREATE TABLE {v}_pair_blocks AS
        SELECT pid, count(*) AS blocks, count(*) FILTER (WHERE block >= {r}) AS recent FROM {v}_blocks GROUP BY pid;
        CREATE TABLE {v}_key_blocks AS
        SELECT p.k, count(DISTINCT b.block) AS blocks, count(DISTINCT b.block) FILTER (WHERE b.block >= {r}) AS recent
        FROM {v}_blocks b JOIN {v}_pairs p USING (pid) GROUP BY p.k;
        """)
    # Contract names: names.json for the verifiers it covers, else Sourcify's (verifiers-full covers
    # only later blocks, see RUNS.md).
    db.execute(f"""
    CREATE TABLE names AS
    SELECT verifier AS addr, name, fully_qualified_name AS fqn FROM read_json('{NAMES}/names.json') WHERE name IS NOT NULL;
    INSERT INTO names
    SELECT address, name, fully_qualified_name FROM read_parquet('{SOURCIFY_MIN}/names.parquet')
    WHERE address IN (SELECT k FROM consumer_pairs UNION SELECT k FROM verifier_pairs) AND address NOT IN (SELECT addr FROM names);
    """)
    # Signatures: from an address's own verified code (signatures.json, verifiers only), else every
    # Sourcify function with the selector, which can be unrelated collisions.
    db.execute(f"""
    CREATE TABLE sigs AS
    SELECT verifier AS addr, selector, signatures, from_abi FROM read_json('{NAMES}/signatures.json');
    CREATE TABLE guesses AS
    SELECT selector, list(signature ORDER BY signature) AS signatures
    FROM read_parquet('{SOURCIFY_MIN}/signatures.parquet')
    WHERE selector IN (SELECT sel FROM consumer_pairs UNION SELECT sel FROM verifier_pairs)
    GROUP BY 1;
    CREATE TABLE el AS
    SELECT DISTINCT address, label, name_tag FROM read_csv('{LABELS}', header = true, all_varchar = true,
      delim = ',', quote = '"', escape = '"');
    """)


def regroup():
    """Applies the rules in GROUP_RULES to both views if the file changed since the last call."""
    global rules_mtime
    m = RULES.stat().st_mtime
    if m == rules_mtime:
        return
    db.execute(f"""
    CREATE OR REPLACE TABLE rules AS
    SELECT row_number() OVER () AS ord, "group" AS grp, match, lower(value) AS value
    FROM read_csv('{RULES}', header = true, all_varchar = true, delim = ',', quote = '"', escape = '"');
    SELECT CASE WHEN count(*) > 0 THEN error('unknown match kind: ' || first(match)) END
    FROM rules WHERE match NOT IN ('verifier', 'etherscan_name_tag_prefix', 'selector');
    """)
    r = db.execute("SELECT recent_from FROM meta").fetchone()[0]
    for v in VIEWS:
        # The group of each pair: the first rule that matches, else the key's address.
        db.execute(f"""
        CREATE OR REPLACE TABLE {v}_group AS
        SELECT p.pid, p.k, p.sel, coalesce(m.grp, p.k) AS grp FROM {v}_pairs p LEFT JOIN (
          SELECT pid, grp FROM (
            SELECT p.pid, r.ord, r.grp FROM {v}_pairs p JOIN rules r ON r.match = 'verifier' AND r.value = p.k
            UNION ALL
            SELECT p.pid, r.ord, r.grp FROM {v}_pairs p JOIN rules r ON r.match = 'selector' AND r.value = p.sel
            UNION ALL
            SELECT p.pid, r.ord, r.grp FROM {v}_pairs p
            JOIN (SELECT DISTINCT address, lower(name_tag) AS tag FROM el) e ON e.address = p.k
            JOIN rules r ON r.match = 'etherscan_name_tag_prefix' AND starts_with(e.tag, r.value))
          QUALIFY row_number() OVER (PARTITION BY pid ORDER BY ord) = 1
        ) m USING (pid);
        """)
        # Blocks of each (group, key) and of each group. A key whose pairs are all in one group has its
        # blocks counted once at load; only keys the rules split are counted here.
        db.execute(f"""
        CREATE OR REPLACE TABLE {v}_split AS
        SELECT k FROM {v}_group GROUP BY k HAVING count(DISTINCT grp) > 1;
        CREATE OR REPLACE TABLE {v}_key_group AS
        SELECT g.grp, g.k, kb.blocks, kb.recent FROM (SELECT DISTINCT grp, k FROM {v}_group WHERE k NOT IN (SELECT k FROM {v}_split)) g
        JOIN {v}_key_blocks kb USING (k)
        UNION ALL
        SELECT g.grp, g.k, count(DISTINCT b.block), count(DISTINCT b.block) FILTER (WHERE b.block >= {r})
        FROM {v}_blocks b JOIN {v}_group g USING (pid)
        WHERE g.k IN (SELECT k FROM {v}_split) GROUP BY ALL;
        CREATE OR REPLACE TABLE {v}_groups AS
        WITH gb AS (
          SELECT grp, blocks, recent FROM {v}_key_group WHERE grp = k AND k NOT IN (SELECT k FROM {v}_split)
          UNION ALL
          SELECT g.grp, count(DISTINCT b.block), count(DISTINCT b.block) FILTER (WHERE b.block >= {r})
          FROM {v}_blocks b JOIN {v}_group g USING (pid)
          WHERE g.grp <> g.k OR g.k IN (SELECT k FROM {v}_split) GROUP BY g.grp)
        SELECT row_number() OVER (ORDER BY blocks DESC, grp) AS rank, grp, blocks, recent FROM gb;
        """)
    rules_mtime = m


def groups(view, q, sort, desc, offset):
    order = {"rank": "rank", "group": "grp", "blocks": "blocks", "recent": "recent"}[sort] + (" DESC" if desc else "")
    where, args = "", []
    if q:
        # A group matches by its name, or by a key, key name or selector in it.
        where = f"""WHERE grp ILIKE ? OR grp IN (
          SELECT grp FROM {view}_group g LEFT JOIN names n ON n.addr = g.k
          WHERE g.k ILIKE ? OR n.name ILIKE ? OR g.sel = lower(?))"""
        args = [f"%{q}%"] * 3 + [q]
    c = db.cursor()
    total = c.execute(f"SELECT count(*) FROM {view}_groups {where}", args).fetchone()[0]
    rows = c.execute(f"SELECT rank, grp, blocks, recent FROM {view}_groups {where} ORDER BY {order}, rank LIMIT {PAGE} OFFSET ?",
                     args + [offset]).fetchall()
    names = dict(c.execute("SELECT addr, name FROM names WHERE addr IN (SELECT unnest(?))", [[g for _, g, _, _ in rows]]).fetchall())
    return {"total": total, "rows": [{"rank": r, "group": g, "blocks": b, "recent": n, "name": names.get(g)}
                                     for r, g, b, n in rows]}


def group(view, grp):
    c = db.cursor()
    g = c.execute(f"SELECT blocks, recent FROM {view}_groups WHERE grp = ?", [grp]).fetchone()
    keys = c.execute(f"""
    SELECT kg.k, kg.blocks, kg.recent, n.name, n.fqn,
      (SELECT list({{'label': label, 'name_tag': name_tag}} ORDER BY name_tag, label) FROM el WHERE el.address = kg.k)
    FROM {view}_key_group kg LEFT JOIN names n ON n.addr = kg.k
    WHERE kg.grp = ? ORDER BY kg.blocks DESC, kg.k LIMIT {MAX_KEYS}""", [grp]).fetchall()
    sels = c.execute(f"""
    SELECT g.k, g.sel, pb.blocks, pb.recent, coalesce(s.signatures, gs.signatures), coalesce(s.from_abi, false),
      count(*) OVER (PARTITION BY g.k)
    FROM {view}_group g JOIN {view}_pair_blocks pb USING (pid)
    LEFT JOIN sigs s ON s.addr = g.k AND s.selector = g.sel
    LEFT JOIN guesses gs ON gs.selector = g.sel
    WHERE g.grp = ? AND g.k IN (SELECT unnest(?))
    QUALIFY row_number() OVER (PARTITION BY g.k ORDER BY pb.blocks DESC, g.sel) <= {MAX_SELECTORS}""",
                     [grp, [k for k, *_ in keys]]).fetchall()
    by_key = {}
    for k, s, b, rb, sig, abi, n in sels:
        e = by_key.setdefault(k, {"selectors": [], "selector_count": n})
        e["selectors"].append({"selector": s, "blocks": b, "recent": rb, "signatures": sig or [], "from_abi": abi})
    for e in by_key.values():
        e["selectors"].sort(key=lambda x: -x["blocks"])
    key_count = c.execute(f"SELECT count(*) FROM {view}_key_group WHERE grp = ?", [grp]).fetchone()[0]
    return {"group": grp, "blocks": g[0] if g else 0, "recent": g[1] if g else 0, "key_count": key_count,
            "keys": [{"key": k, "blocks": b, "recent": rb, "name": n, "fqn": f, "labels": l or [],
                      **by_key.get(k, {"selectors": [], "selector_count": 0})}
                     for k, b, rb, n, f, l in keys]}


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *a, **k):
        super().__init__(*a, directory=str(HERE), **k)

    def do_GET(self):
        u = urlparse(self.path)
        if not u.path.startswith("/api/"):
            return super().do_GET()
        if u.path == "/api/events":
            return self.events()
        p = {k: v[0] for k, v in parse_qs(u.query).items()}
        try:
            view = p.get("view", "verifier")
            assert view in VIEWS
            with lock:
                regroup()
                if u.path == "/api/meta":
                    f, l, w, r = db.execute("SELECT * FROM meta").fetchone()
                    body = {"first_block": f, "last_block": l, "blocks": l - f + 1, "blocks_with_calls": w,
                            "recent_from": r, "recent_blocks": l - r + 1}
                elif u.path == "/api/groups":
                    body = groups(view, p.get("q", "").strip(), p.get("sort", "blocks"), p.get("desc", "1") == "1",
                                  int(p.get("offset", 0)))
                elif u.path == "/api/group":
                    body = group(view, p["group"])
                else:
                    return self.send_error(404)
            data, code = json.dumps(body).encode(), 200
        except Exception as e:
            data, code = json.dumps({"error": str(e)}).encode(), 500
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def events(self):
        def mtimes():
            return RULES.stat().st_mtime, max(f.stat().st_mtime for f in HERE.iterdir() if f.suffix in (".html", ".js"))
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        last = mtimes()
        try:
            self.wfile.write(f"event: hello\ndata: {STARTED}\n\n".encode())
            self.wfile.flush()
            while True:
                time.sleep(1)
                now = mtimes()
                for name, a, b in (("rules", last[0], now[0]), ("code", last[1], now[1])):
                    if a != b:
                        self.wfile.write(f"event: {name}\ndata: \n\n".encode())
                # A comment keeps proxies from closing an idle stream.
                self.wfile.write(b": ping\n\n")
                self.wfile.flush()
                last = now
        except (BrokenPipeError, ConnectionResetError):
            pass

    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()


if __name__ == "__main__":
    load()
    regroup()
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8000
    print(f"listening on 127.0.0.1:{port}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
