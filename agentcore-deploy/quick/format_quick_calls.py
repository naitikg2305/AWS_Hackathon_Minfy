"""Formats MINFY_MCP audit lines (from CloudWatch) into a table. Used by show-quick-calls.sh."""
import json
import sys

print(f"{'time (UTC)':10} {'event':10} {'tool':27} {'run':9} {'alarm':7} result", flush=True)
for line in sys.stdin:
    i = line.find('{"marker": "MINFY_MCP"')
    if i < 0:
        continue
    d = json.loads(line[i:])
    res = d.get("verdict", "")
    if "seconds" in d:
        res = f"{res} ({d['seconds']} s)".strip()
    print(f"{d['ts'][11:19]:10} {d['event']:10} {d.get('tool', ''):27} {d.get('run_id', '-'):9} "
          f"{d.get('event_id', d.get('kind', '')):7} {res}", flush=True)
