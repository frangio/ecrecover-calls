"""Writes the eth-labels (github.com/dawsbot/eth-labels) Ethereum mainnet labels to a CSV.

eth-labels is an MIT-licensed copy of Etherscan's name tags: per address, a label slug (such as
"uniswap") and a name tag (such as "Uniswap Protocol: Permit2"), possibly several. Downloads
data/csv/accounts.csv at the pinned commit below and writes the distinct mainnet (address, label,
name_tag) rows, addresses in lowercase, to <out.csv>. analysis/verifiers.sql reads it ($ETH_LABELS)
for group rules and for the labels it shows per verifier.
Usage: python3 -I analysis/eth_labels.py <out.csv>
"""
import csv, io, sys, urllib.request

COMMIT = "d9b21aefeded56f7fce7208d6fa173d128526c1b"  # branch v1, 2026-12-15
URL = f"https://raw.githubusercontent.com/dawsbot/eth-labels/{COMMIT}/data/csv/accounts.csv"

seen = set()
with open(sys.argv[1], "w", newline="") as f:
    w = csv.writer(f)
    w.writerow(["address", "label", "name_tag"])
    for r in csv.DictReader(io.TextIOWrapper(urllib.request.urlopen(URL), encoding="utf-8")):
        row = (r["address"].lower(), r["label"], r["nameTag"])
        if r["chainId"] == "1" and row not in seen:
            seen.add(row)
            w.writerow(row)
print(f"{len(seen)} mainnet labels", file=sys.stderr)
