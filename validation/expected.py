"""Prints the rows the collector should produce for a block, from its callTracer trace.

Usage: expected.py calls|logs <trace.json[.zst]>
  calls: one row per ecrecover call: tx_index, caller, gas forwarded, gas used, input, output,
         and the calldata of the frame that made the call. A transaction sent straight to 0x01
         has no calling frame and isn't covered.
  logs:  one row per log of each frame with an ecrecover call beneath it: tx_index, frame_seq,
         topics, data. callTracer drops the logs of reverted frames, so frames that reverted, or
         sit below one that did, are left out.
The trace is a debug_traceBlockByNumber response with
{"tracer": "callTracer", "tracerConfig": {"withLog": true}}.
"""
import json, subprocess, sys

ECRECOVER = "0x0000000000000000000000000000000000000001"
mode, path = sys.argv[1], sys.argv[2]
raw = subprocess.run(["zstdcat", path], capture_output=True, check=True).stdout if path.endswith(".zst") else open(path, "rb").read()

def out(row):
    print("\t".join(str(v).lower() for v in row))

def walk(node, tx, seq, ok):
    """Visits frames in the order the collector numbers them; returns (next seq, has 0x01 below)."""
    own, below = seq[0], False
    ok = ok and "error" not in node
    for call in node.get("calls", []):
        seq[0] += 1
        if call.get("to", "").lower() == ECRECOVER:
            below = True
            if mode == "calls":
                out([tx, call["from"], int(call["gas"], 16), int(call["gasUsed"], 16),
                     call["input"], call.get("output", "0x"), node["input"]])
        below |= walk(call, tx, seq, ok)
    if mode == "logs" and below and ok:
        for log in node.get("logs", []):
            out([tx, own, ",".join(log.get("topics", [])), log.get("data", "0x")])
    return below

for tx, trace in enumerate(json.loads(raw)["result"]):
    walk(trace["result"], tx, [0], True)
