"""Pulls Open Labels Initiative labels for verifiers, Ethereum mainnet only, most-called first.

Reads verifiers.json (from analysis/verifiers.sql, ordered by calls) and appends to
oli_labels.jsonl after every batch: one line per address queried, with its labels (tag_id,
tag_value, attester, time). Addresses already in the file are skipped, so rerunning resumes.
The free plan allows 10,000 addresses per calendar month and only community labels, so pass a
limit. Labels are community attestations; keep the attester when using them.
Needs $OLI_API_KEY (https://openlabelsinitiative.org/developer).
Usage: python3 analysis/oli_labels.py <verifiers.json> <oli_labels.jsonl> <max addresses>
"""
import json, os, sys, time, urllib.error, urllib.request

API = "https://api.openlabelsinitiative.org/labels/bulk"
src, dst, limit = sys.argv[1], sys.argv[2], int(sys.argv[3])
done = set()
if os.path.exists(dst):
    done = {json.loads(line)["address"] for line in open(dst)}
todo = [v["verifier"] for v in json.load(open(src))
        if v["verifier"].startswith("0x") and v["verifier"] not in done][:limit]
with open(dst, "a") as f:
    for i in range(0, len(todo), 100):
        batch = todo[i:i + 100]
        body = json.dumps({"addresses": batch, "chain_id": "eip155:1", "limit_per_address": 50}).encode()
        req = urllib.request.Request(API, body, {"X-API-Key": os.environ["OLI_API_KEY"],
                                                 "Content-Type": "application/json"})
        for attempt in range(4):
            try:
                res = json.load(urllib.request.urlopen(req, timeout=60))
                break
            except urllib.error.HTTPError as e:
                # 429 is also the monthly quota running out; stop rather than retry long.
                if e.code != 429 or attempt == 3:
                    sys.exit(f"stopped after {i} addresses: HTTP {e.code} {e.read()[:200]!r}")
                time.sleep(2 ** attempt * 5)
        got = {r["address"].lower(): r["labels"] for r in res["results"]}
        for a in batch:
            labels = [{k: l[k] for k in ("tag_id", "tag_value", "attester", "time")} for l in got.get(a, [])]
            f.write(json.dumps({"address": a, "labels": labels}) + "\n")
        f.flush()
        print(f"{i + len(batch)}/{len(todo)} addresses", file=sys.stderr)
