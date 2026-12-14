"""Prints the rows the collector should produce for a block, from its callTracer trace.

Usage: expected.py <trace.json[.zst]>
One row per ecrecover call: tx_index, caller, gas forwarded, gas used, input, output, and the
calldata of the frame that made the call. A transaction sent straight to 0x01 has no calling
frame and isn't covered. The trace is a debug_traceBlockByNumber response with {"tracer": "callTracer"}.
"""
import json, subprocess, sys

ECRECOVER = "0x0000000000000000000000000000000000000001"
path = sys.argv[1]
raw = subprocess.run(["zstdcat", path], capture_output=True, check=True).stdout if path.endswith(".zst") else open(path, "rb").read()

def walk(node, tx):
    for call in node.get("calls", []):
        if call.get("to", "").lower() == ECRECOVER:
            row = [tx, call["from"], int(call["gas"], 16), int(call["gasUsed"], 16),
                   call["input"], call.get("output", "0x"), node["input"]]
            print("\t".join(str(v).lower() for v in row))
        walk(call, tx)

for tx, trace in enumerate(json.loads(raw)["result"]):
    walk(trace["result"], tx)
