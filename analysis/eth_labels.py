"""Keeps the eth-labels (github.com/dawsbot/eth-labels) mainnet labels of the report's verifiers.

eth-labels is an MIT-licensed copy of Etherscan's name tags: per address, a label slug (such as
"uniswap") and a name tag (such as "Uniswap Protocol: Permit2"), possibly several. Downloads
data/csv/accounts.csv at the pinned commit below, reads groups.json from analysis/verifiers.sql, and
writes eth_labels.json: one row per labeled verifier with its distinct (label, name_tag) pairs.
Usage: python3 -I analysis/eth_labels.py <dir with groups.json>
"""
import csv, io, json, os, sys, urllib.request

COMMIT = "d9b21aefeded56f7fce7208d6fa173d128526c1b"  # branch v1, 2026-12-15
URL = f"https://raw.githubusercontent.com/dawsbot/eth-labels/{COMMIT}/data/csv/accounts.csv"

d = sys.argv[1]
want = {v["verifier"] for g in json.load(open(os.path.join(d, "groups.json"))) for v in g["verifiers"]}
labels = {}
for r in csv.DictReader(io.TextIOWrapper(urllib.request.urlopen(URL), encoding="utf-8")):
    a = r["address"].lower()
    if r["chainId"] == "1" and a in want:
        pair = {"label": r["label"], "name_tag": r["nameTag"]}
        if pair not in labels.setdefault(a, []):
            labels[a].append(pair)
json.dump([{"verifier": a, "labels": l} for a, l in labels.items()], open(os.path.join(d, "eth_labels.json"), "w"))
print(f"{len(labels)} of {len(want)} verifiers labeled", file=sys.stderr)
