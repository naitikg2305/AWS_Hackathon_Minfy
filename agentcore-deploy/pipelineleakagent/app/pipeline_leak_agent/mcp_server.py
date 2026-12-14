"""MCP server entrypoint: exposes the validated leak-detection agent as MCP tools.

Runs on AgentCore Runtime with protocol MCP (streamable HTTP, stateless, 0.0.0.0:8000/mcp).
Any MCP client with access can call it: Amazon Quick (after the authorizer is switched to CUSTOM_JWT,
see docs/quick-mcp-integration.md), Strands/LangChain agents, Claude Code, or the AWS CLI via
invoke-agent-runtime with a JSON-RPC body.

Design: ONE tool wraps the whole agent (prompt + 6 tools) so the 20/20 validated behavior is what every
client gets, rather than letting the client's model re-derive the leak call from the raw tools.
"""
import json
import logging
import sys
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path

import pandas as pd
from mcp.server.fastmcp import FastMCP
from mcp.types import ToolAnnotations
from strands import Agent
from strands.agent.conversation_manager.null_conversation_manager import NullConversationManager

from model.load import load_model
from prompt import SYSTEM_PROMPT
from tools import (
    query_scada,
    check_operational_context,
    locate_leak,
    get_segment_risk_profile,
    lookup_operating_envelope,
    get_regulatory_guidance,
)

DATA_DIR = Path(__file__).resolve().parent / "data"

# One JSON line per tool call on stdout -> CloudWatch Logs (/aws/bedrock-agentcore/runtimes/<runtime-id>-DEFAULT).
# The same run_id is printed at the bottom of every answer, so a run seen in Amazon Quick can be matched to the log.
_log = logging.getLogger("minfy.mcp")
_handler = logging.StreamHandler(sys.stdout)
_handler.setFormatter(logging.Formatter("%(message)s"))
_log.addHandler(_handler)
_log.setLevel(logging.INFO)
_log.propagate = False


def _audit(event: str, **fields) -> None:
    _log.info(json.dumps({"marker": "MINFY_MCP", "event": event,
                          "ts": datetime.now(timezone.utc).isoformat(timespec="seconds"), **fields}))

# stateless_http=True is required on AgentCore Runtime; the service routes to 0.0.0.0:8000/mcp.
mcp = FastMCP("pipeline-leak-agent", host="0.0.0.0", port=8000, stateless_http=True)

AGENT_TOOLS = [
    query_scada,
    check_operational_context,
    locate_leak,
    get_segment_risk_profile,
    lookup_operating_envelope,
    get_regulatory_guidance,
]


_NARRATION = ("i'll ", "i will ", "let me ", "now i", "now let me", "next, i", "first, i", "i need to ", "i'm going to ")


def _clean_answer(text: str) -> str:
    """Make the joined assistant text read as one answer.

    The agent sometimes writes the verdict, calls more tools, then writes again, so the joined text can repeat the
    plain CLASSIFICATION/SEVERITY lines and carry narration ("I'll analyze..."). Keep the first verdict pair at the
    top, drop narration lines and repeated verdict lines; leave everything else as written.
    """
    lines = text.splitlines()
    verdict = [l.strip() for l in lines if l.strip().upper().startswith("CLASSIFICATION:")][:1]
    severity = [l.strip() for l in lines if l.strip().upper().startswith("SEVERITY:")][:1]
    body = []
    for l in lines:
        low = l.strip().lower()
        if low.startswith(("classification:", "severity:")):
            continue  # the plain verdict pair is re-added once at the top
        if low.startswith(_NARRATION):
            continue
        body.append(l)
    # collapse runs of blank lines left behind
    out = []
    for l in body:
        if not l.strip() and out and not out[-1].strip():
            continue
        out.append(l)
    while out and not out[0].strip():
        out.pop(0)
    return "\n".join(verdict + severity + ([""] if verdict or severity else []) + out).strip()


_READ_ONLY = ToolAnnotations(readOnlyHint=True, destructiveHint=False, idempotentHint=True, openWorldHint=False)


@mcp.tool(annotations=_READ_ONLY)
def investigate_pipeline_event(
    station_id: str,
    start_time: str,
    end_time: str,
    event_id: str = "",
) -> str:
    """Investigate a natural-gas pipeline pressure/flow anomaly and decide whether it is a real LEAK or a
    FALSE POSITIVE (compressor start, valve change, or cold-weather line-pack shrink).

    Use this when someone asks "was that pressure drop at station X a leak?", "is there a leak on the
    pipeline right now?", or "what should we do about the alarm at ST-03?". It pulls SCADA readings, weather,
    valve and compressor logs, inspection and cathodic-protection history, and PHMSA/49 CFR rules, then
    returns a cited verdict: CLASSIFICATION, SEVERITY, evidence chain, isolation valves to close, whether
    NRC/PHMSA reporting is required, and a draft NRC notification when reporting is required. Takes about 10-40 seconds.

    Args:
        station_id: SCADA station, ST-01 through ST-08 (e.g. "ST-03").
        start_time: ISO-8601 start of the window to analyze, e.g. "2026-01-27T23:40:00".
        end_time: ISO-8601 end of the window, e.g. "2026-01-28T00:25:00".
        event_id: Optional alarm/event label such as "LK-003" or "FP-001" for the report header.
    """
    run_id = uuid.uuid4().hex[:8]
    started = time.time()
    _audit("tool_start", run_id=run_id, tool="investigate_pipeline_event", station_id=station_id,
           start_time=start_time, end_time=end_time, event_id=event_id)
    agent = Agent(
        model=load_model(),
        system_prompt=SYSTEM_PROMPT,
        tools=AGENT_TOOLS,
        conversation_manager=NullConversationManager(),
        callback_handler=None,
    )
    prompt = (
        f"Analyze event {event_id or 'UNLABELED'}: pressure anomaly detected at station {station_id} "
        f"between {start_time} and {end_time}. Is this a real leak or a false positive? "
        f"Follow the full 3-phase workflow."
    )
    result = agent(prompt)
    # The agent often writes the verdict, then calls more tools, then writes the rest. str(result) is only the
    # LAST assistant turn, which drops the CLASSIFICATION/SEVERITY lines. Return every assistant text block.
    parts = [
        block["text"].strip()
        for msg in agent.messages
        if msg.get("role") == "assistant"
        for block in msg.get("content", [])
        if isinstance(block, dict) and block.get("text", "").strip()
    ]
    text = "\n\n".join(parts) or str(result)
    text = _clean_answer(text)
    secs = time.time() - started
    first = text.splitlines()[0] if text else ""
    verdict = first.split(":", 1)[1].strip() if first.upper().startswith("CLASSIFICATION:") else "UNKNOWN"
    _audit("tool_end", run_id=run_id, tool="investigate_pipeline_event", event_id=event_id,
           verdict=verdict, seconds=round(secs, 1))
    return (f"{text}\n\n---\nInvestigated live by the Minfy pipeline agent on Amazon Bedrock AgentCore · "
            f"run `{run_id}` · {secs:.1f} s · {datetime.now(timezone.utc).strftime('%Y-%m-%d %H:%M:%S')} UTC")


@mcp.tool(annotations=_READ_ONLY)
def list_alarm_events(kind: str = "all") -> str:
    """List the pipeline alarm events available to investigate, with station and time window.

    Use this first when the user does not know a station ID or time, e.g. "what alarms happened in
    January?" or "show me the leak events". Returns one line per event: event_id, station, start, end, and
    whether the event is in the leak or false-positive set (no cause or severity: investigate to get those). Pass kind="leak" or kind="false_positive" to
    filter, or "all" for everything.
    """
    rows = []
    if kind in ("all", "leak"):
        leaks = pd.read_csv(DATA_DIR / "labeled_leak_events.csv")
        meta = pd.read_csv(DATA_DIR / "pipeline_segment_metadata.csv").set_index("segment_id")
        for _, r in leaks.iterrows():
            ts = pd.Timestamp(r["onset_timestamp"])
            station = meta.loc[r["affected_segment"], "from_station"] if r["affected_segment"] in meta.index else "ST-01"
            rows.append(
                f"{r['event_id']} | {station} | {(ts - pd.Timedelta(minutes=15)).isoformat()} | "
                f"{(ts + pd.Timedelta(minutes=30)).isoformat()} | leak alarm"
            )
    if kind in ("all", "false_positive"):
        fps = pd.read_csv(DATA_DIR / "labeled_false_positive_events.csv")
        for _, r in fps.iterrows():
            ts = pd.Timestamp(r["timestamp"])
            rows.append(
                f"{r['event_id']} | {r['station_id']} | {(ts - pd.Timedelta(hours=1)).isoformat()} | "
                f"{(ts + pd.Timedelta(minutes=30)).isoformat()} | false-positive alarm"
            )
    _audit("tool_call", tool="list_alarm_events", kind=kind, rows=len(rows))
    header = "event_id | station | window_start | window_end | alarm_set"
    return "\n".join([header] + rows) if rows else "No events found. kind must be all, leak, or false_positive."


if __name__ == "__main__":
    mcp.run(transport="streamable-http")
