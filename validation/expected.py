"""Prints the rows the collector should produce for a block, from its callTracer trace.

Usage: expected.py calls|parents <trace.json[.zst]>
  calls:   tx_index, caller, gas forwarded, gas used, input, output of each ecrecover call
  parents: tx_index and calldata of the frame that made each ecrecover call
The trace is a debug_traceBlockByNumber response with {"tracer": "callTracer"}.
"""
import json, subprocess, sys

ECRECOVER = "0x0000000000000000000000000000000000000001"
mode, path = sys.argv[1], sys.argv[2]
raw = subprocess.run(["zstdcat", path], capture_output=True, check=True).stdout if path.endswith(".zst") else open(path, "rb").read()

def walk(node, tx):
    for call in node.get("calls", []):
        if call.get("to", "").lower() == ECRECOVER:
            if mode == "calls":
                row = [tx, call["from"], int(call["gas"], 16), int(call["gasUsed"], 16),
                       call["input"], call.get("output", "0x")]
            else:
                row = [tx, node["input"]]
            print("\t".join(str(v).lower() for v in row))
        walk(call, tx)

for tx, trace in enumerate(json.loads(raw)["result"]):
    walk(trace["result"], tx)
