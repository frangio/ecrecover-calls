"""Names the selectors that a verifier's verified ABI can't, by recompiling it.

Reads recompile.jsonl (written by analysis/sourcify_names.sql): one verified Solidity verifier per
line with its compiler version and standard JSON input from Sourcify. Compiles each with that exact
solc, asking only for evm.methodIdentifiers (no code generation, so it takes seconds), and puts the
verifier's own selectors into signatures.json as from_abi, replacing guesses. This is what names
external library functions, whose selectors the ABI gets wrong or leaves out.
Downloads solc builds from binaries.soliditylang.org into ~/.cache/solc.
Usage: python3 -I analysis/method_ids.py <dir with recompile.jsonl and signatures.json>
"""
import json, os, subprocess, sys, urllib.request

d = sys.argv[1]
cache = os.path.expanduser("~/.cache/solc")
os.makedirs(cache, exist_ok=True)
BASE = "https://binaries.soliditylang.org/linux-amd64/"
get = lambda name: urllib.request.urlopen(urllib.request.Request(BASE + name, headers={"User-Agent": "curl/8"}))
builds = json.load(get("list.json"))
paths = {b["longVersion"]: b["path"] for b in builds["builds"]}

def solc(version):
    exe = os.path.join(cache, version)
    if not os.path.exists(exe):
        with open(exe + ".tmp", "wb") as f:
            f.write(get(paths[version]).read())
        os.chmod(exe + ".tmp", 0o755)
        os.rename(exe + ".tmp", exe)
    return exe

found = {}  # (verifier, selector) -> signature
for line in open(os.path.join(d, "recompile.jsonl")):
    job = json.loads(line)
    v, version = job["verifier"], job["version"]
    path, _, name = job["fully_qualified_name"].rpartition(":")
    inp = job["input"]
    inp["settings"].pop("compilationTarget", None)
    inp["settings"]["outputSelection"] = {"*": {"*": ["evm.methodIdentifiers"]}}
    if version not in paths:
        print(f"{v}: no linux build of solc {version}, skipped", file=sys.stderr)
        continue
    out = json.loads(subprocess.run([solc(version), "--standard-json"], input=json.dumps(inp),
                                    capture_output=True, text=True, timeout=600).stdout)
    ids = out.get("contracts", {}).get(path, {}).get(name, {}).get("evm", {}).get("methodIdentifiers")
    if ids is None:
        errs = [e["message"] for e in out.get("errors", []) if e["severity"] == "error"]
        print(f"{v}: solc {version} gave no method identifiers: {errs[:1]}", file=sys.stderr)
        continue
    for sig, sel in ids.items():
        found[(v, "0x" + sel)] = sig
    print(f"{v}: {len(ids)} functions", file=sys.stderr)

sigs_path = os.path.join(d, "signatures.json")
rows = {(r["verifier"], r["selector"]): r for r in json.load(open(sigs_path))}
wanted = {(v["verifier"], s["selector"]) for g in json.load(open(os.path.join(d, "groups.json")))
          for v in g["verifiers"] for s in v["selectors"] or []}
named = 0
for key in wanted & found.keys():
    if not rows.get(key, {}).get("from_abi"):
        rows[key] = {"verifier": key[0], "selector": key[1], "signatures": [found[key]], "from_abi": True}
        named += 1
json.dump(list(rows.values()), open(sigs_path, "w"))
print(f"named {named} more (verifier, selector) pairs", file=sys.stderr)
