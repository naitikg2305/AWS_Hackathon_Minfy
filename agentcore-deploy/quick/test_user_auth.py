#!/usr/bin/env python3
"""Per-user (authorization code + PKCE) login test for the Quick MCP runtime, the way AWS Quick does it.

Usage: AWS_PROFILE=minfy-rnd .venv/bin/python agentcore-deploy/quick/test_user_auth.py <pipeline_leak_mcp_quick runtime ARN>
Reads client id/secret + URLs from Secrets Manager `pipeline-leak-mcp/quick-user-auth` (never prints them),
prints an authorize URL, waits on http://localhost:8889/callback, swaps the code for a token, then runs
MCP initialize, tools/list and list_alarm_events. Sends RFC 8707 `resource` like Quick
(AUTH_RESOURCE=0 / TOKEN_RESOURCE=0 to leave it out).
"""
# Local test of the per-user OAuth flow: PKCE + resource, callback on localhost:8889, then MCP calls.
import os, base64, hashlib, json, secrets, sys, time, urllib.parse, urllib.request, http.server, boto3
sm = boto3.client("secretsmanager", region_name="us-east-1")
cfg = json.loads(sm.get_secret_value(SecretId="pipeline-leak-mcp/quick-user-auth")["SecretString"])
arn = sys.argv[1]
mcp = "https://bedrock-agentcore.us-east-1.amazonaws.com/runtimes/" + urllib.parse.quote(arn, safe="") + "/invocations?qualifier=DEFAULT"
ver = secrets.token_urlsafe(48); chal = base64.urlsafe_b64encode(hashlib.sha256(ver.encode()).digest()).rstrip(b"=").decode()
state = secrets.token_urlsafe(16); redirect = "http://localhost:8889/callback"
q = dict(response_type="code", client_id=cfg["client_id"], redirect_uri=redirect, scope="openid email profile",
         code_challenge=chal, code_challenge_method="S256", state=state, **({} if os.environ.get("AUTH_RESOURCE")=="0" else {"resource": mcp}))
print("Open this URL in a browser and sign in as the test user:\n" + cfg["authorization_url"] + "?" + urllib.parse.urlencode(q), flush=True)
got = {}
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        p = urllib.parse.urlparse(self.path); qs = dict(urllib.parse.parse_qsl(p.query)); got.update(qs)
        self.send_response(200); self.end_headers(); self.wfile.write(b"Signed in. You can close this tab.")
    def log_message(self,*a): pass
srv = http.server.HTTPServer(("127.0.0.1", 8889), H); srv.timeout = 900
print("waiting for callback", flush=True)
while "code" not in got and "error" not in got: srv.handle_request()
if "error" in got: print("AUTH ERROR:", got); sys.exit(1)
assert got.get("state") == state, "state mismatch"
body = urllib.parse.urlencode(dict(grant_type="authorization_code", code=got["code"], redirect_uri=redirect, code_verifier=ver, client_id=cfg["client_id"], **({} if os.environ.get("TOKEN_RESOURCE")=="0" else {"resource": mcp}))).encode()
basic = base64.b64encode(f'{cfg["client_id"]}:{cfg["client_secret"]}'.encode()).decode()
req = urllib.request.Request(cfg["token_url"], data=body, headers={"Authorization":"Basic "+basic,"Content-Type":"application/x-www-form-urlencoded"})
try: tok = json.load(urllib.request.urlopen(req))
except urllib.error.HTTPError as e: print("TOKEN ERROR", e.code, e.read()[:300]); sys.exit(1)
at = tok["access_token"]; claims = json.loads(base64.urlsafe_b64decode(at.split(".")[1] + "=="))
print("token ok; claims:", {k: claims.get(k) for k in ("client_id","aud","scope","token_use","username")})
def rpc(method, params, i, sid=None):
    h = {"Authorization":"Bearer "+at, "Content-Type":"application/json", "Accept":"application/json, text/event-stream"}
    if sid: h["Mcp-Session-Id"] = sid
    r = urllib.request.urlopen(urllib.request.Request(mcp, data=json.dumps({"jsonrpc":"2.0","id":i,"method":method,"params":params}).encode(), headers=h), timeout=300)
    txt = r.read().decode(); sid = r.headers.get("Mcp-Session-Id") or sid
    for line in txt.splitlines():
        if line.startswith("data:"): txt = line[5:]
    return json.loads(txt), sid
t=time.time(); r, sid = rpc("initialize", {"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"oauth-test","version":"0"}}, 1); print("initialize ok", round(time.time()-t,1), "s")
r, _ = rpc("tools/list", {}, 2, sid); print("tools:", [x["name"] for x in r["result"]["tools"]])
r, _ = rpc("tools/call", {"name":"list_alarm_events","arguments":{"kind":"leak"}}, 3, sid); print("list_alarm_events:", r["result"]["content"][0]["text"][:300])
