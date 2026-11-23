"""End-to-end test of the OAuth-protected MCP runtime the way Amazon Quick calls it.

Quick's MCP client does: OAuth client-credentials token from Cognito -> streamable-HTTP MCP to the endpoint with
`Authorization: Bearer <token>` -> initialize, tools/list, tools/call. No AWS credentials are involved on the call
path; this script only uses AWS to read the Cognito client secret (the same value you paste into Quick).

    AWS_PROFILE=minfy-rnd .venv/bin/python src/tests/e2e_mcp_oauth.py               # auth checks + list + FP-001 + LK-003
    AWS_PROFILE=minfy-rnd .venv/bin/python src/tests/e2e_mcp_oauth.py --quick-only  # auth checks + tools/list only
"""
import asyncio
import json
import sys
import time
import urllib.parse
from pathlib import Path

import boto3
import httpx
from mcp import ClientSession
from mcp.client.streamable_http import streamablehttp_client

ROOT = Path(__file__).resolve().parents[2]
STATE = ROOT / "agentcore-deploy/pipelineleakagent/agentcore/.cli/deployed-state.json"
ENV = Path.home() / "Documents/minfy-handoffs/quick-mcp-cognito.env"


def load_env() -> dict:
    vals = {}
    for line in ENV.read_text().splitlines():
        if "=" in line and not line.startswith("#"):
            k, v = line.split("=", 1)
            vals[k.strip()] = v.strip()
    return vals


def endpoint_url() -> str:
    state = json.loads(STATE.read_text())
    arn = next(iter(state["targets"].values()))["resources"]["runtimes"]["pipeline_leak_mcp_quick"]["runtimeArn"]
    return ("https://bedrock-agentcore.us-east-1.amazonaws.com/runtimes/"
            f"{urllib.parse.quote(arn, safe='')}/invocations?qualifier=DEFAULT")


def get_token(env: dict) -> tuple[str, int]:
    secret = boto3.client("cognito-idp", region_name="us-east-1").describe_user_pool_client(
        UserPoolId=env["COGNITO_POOL_ID"], ClientId=env["COGNITO_CLIENT_ID"])["UserPoolClient"]["ClientSecret"]
    r = httpx.post(env["TOKEN_URL"], auth=(env["COGNITO_CLIENT_ID"], secret),
                   data={"grant_type": "client_credentials", "scope": env["SCOPE"]}, timeout=20)
    r.raise_for_status()
    body = r.json()
    return body["access_token"], body["expires_in"]


async def call(url: str, token: str, quick_only: bool) -> None:
    headers = {"Authorization": f"Bearer {token}"}
    async with streamablehttp_client(url, headers=headers, timeout=30, sse_read_timeout=300) as (r, w, _):
        async with ClientSession(r, w) as s:
            t = time.time(); init = await s.initialize()
            print(f"initialize      {time.time()-t:5.1f}s  server={init.serverInfo.name}")
            t = time.time(); tools = await s.list_tools()
            print(f"tools/list      {time.time()-t:5.1f}s  {[x.name for x in tools.tools]}")
            if quick_only:
                return
            t = time.time(); res = await s.call_tool("list_alarm_events", {"kind": "leak"})
            print(f"list_alarm_events {time.time()-t:4.1f}s  {res.content[0].text.splitlines()[1][:60]}")
            for ev, st, a, b in [("FP-001", "ST-01", "2025-12-04T13:00:00", "2025-12-04T14:30:00"),
                                 ("LK-003", "ST-03", "2026-01-27T23:40:00", "2026-01-28T00:25:00")]:
                t = time.time()
                res = await s.call_tool("investigate_pipeline_event",
                                        {"station_id": st, "start_time": a, "end_time": b, "event_id": ev})
                txt = res.content[0].text
                print(f"investigate {ev} {time.time()-t:5.1f}s  {' | '.join(txt.splitlines()[:2])}")


def main(argv):
    env, url = load_env(), endpoint_url()
    print("endpoint:", url.split("/runtimes/")[0] + "/runtimes/<arn>/invocations")
    # 1) no token -> must be rejected
    r = httpx.post(url, json={"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
                   headers={"Accept": "application/json, text/event-stream"}, timeout=20)
    print(f"no token        -> HTTP {r.status_code} (expect 401/403)")
    # 2) garbage token -> must be rejected
    r = httpx.post(url, json={"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
                   headers={"Accept": "application/json, text/event-stream", "Authorization": "Bearer abc.def.ghi"},
                   timeout=20)
    print(f"bad token       -> HTTP {r.status_code} (expect 401/403)")
    # 3) real token -> full MCP session
    token, ttl = get_token(env)
    print(f"cognito token   -> ok, expires_in={ttl}s (Quick re-fetches with client credentials when it expires)")
    asyncio.run(call(url, token, "--quick-only" in argv))


if __name__ == "__main__":
    main(sys.argv[1:])
