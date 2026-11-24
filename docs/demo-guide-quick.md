# Demo guide: Amazon Quick → Minfy pipeline agent (for Jaideep, Dec 8)

Verified working end to end on 2026-11-24 (Naitik). A question typed into Amazon Quick calls Minfy's MCP server on
Amazon Bedrock AgentCore, which runs the leak-detection agent and returns the cited verdict into the Quick chat.

## 1. Sign in

- Link: **https://d-90663028a1.awsapps.com/start** → **Applications** tab → **Amazon Quick** tile.
- Username: `jaideep@minfytech.com` (Identity Center user in the Minfy R&D account).
- **MFA is required.** If sign-in says "You are required to provide MFA that you do not have", Naitik registers an
  authenticator app for you as admin (IAM Identity Center → Users → jaideep@minfytech.com → MFA devices →
  Register → you scan the QR with your phone). If you don't know your password, Naitik generates a one-time
  password (same user page → Reset password → one-time password). Do this **before** the dry run.

## 2. Open the agent

- In Quick: **Chat** (left menu) → the agent picker above the input box says "Quick" → choose **Pipeline Ops**.
- The first time a tool runs, Quick may ask you to approve "Minfy pipeline intelligence". Choose **Always allow**
  during the dry run so the prompt never appears in front of AWS.

## 3. Demo script (in this order)

| # | Type this | What happens | Time |
|---|---|---|---|
| 1 | `List the leak alarms` | Lists LK-001…LK-005 with station and time window | ~5 s |
| 2 | `Was the alarm at ST-03 around midnight on Jan 27 a leak?` | Finds LK-003, investigates: **LEAK, significant**, isolate SEG-03 (valves at mile 60 and 70), crew to ~mile 63.6, NRC not yet required, ~4 days to threshold | 20–35 s |
| 3 | `Investigate the alarm at ST-02 on Dec 11 around 5am` | Finds FP-003: **FALSE POSITIVE** — overnight cold shrank the gas (line pack), no sustained mass-balance deficit, no action | 10–20 s |
| 4 (optional) | `What about the near-rupture on SEG-01 on Feb 23?` | LK-005: LEAK, isolation + reporting | 20–35 s |

Talking points while it runs (15–35 s is normal; it's a real multi-step investigation, not a canned answer):
- Quick is the front door; **MCP** is the connection; the investigation runs in **Minfy's agent on Amazon Bedrock
  AgentCore** (Claude on Bedrock, 6 tools over SCADA, weather, valve, inspection and PHMSA data).
- The agent separates real leaks from false alarms (compressor starts, valve changes, cold weather) and cites the
  data and procedure for every claim. Operators stay in control; it recommends, it doesn't act.

## 4. Proving Quick is really calling our app

1. **On screen in Quick:** every answer ends with
   `Investigated live by the Minfy pipeline agent on Amazon Bedrock AgentCore · run 98842963 · 12.4 s · <UTC time>`.
   Expand "used N tools" above the answer to show **Minfy pipeline intelligence → investigate pipeline event**.
2. **On our side (Naitik's laptop, second screen):**
   `AWS_PROFILE=minfy-rnd agentcore-deploy/quick/show-quick-calls.sh --follow`
   prints each call as it arrives — same **run ID**, station, event, verdict and seconds. Match the ID live.
3. **AWS console alternative:** CloudWatch → Log groups → `/aws/bedrock-agentcore/runtimes/pipelineleakagent_pipeline_leak_mcp_quick-…`
   → search `MINFY_MCP`.

## 5. Things to be aware of

- **Avoid FP-001 if AWS will probe the cause.** Its label says "compressor start", but the SCADA data shows no
  compressor activity and the agent (correctly) attributes it to cold weather. Use FP-003 instead.
- **LK-003 severity wording:** the agent says "significant" while one supporting line mentions the 0.8 MMSCFD
  band. Both are above the isolation threshold; if asked, say severity is graded on the agent's thresholds and the
  isolation decision is unaffected.
- **Speed:** 10–35 s per investigation. Ask the next question only after the answer appears. If it ever errors,
  just ask again ("retry") — every run is independent.
- **Don't** open Customize/Connectors during the demo; nothing needs configuring.
- Quick is on a **30-day free trial that ends ~Dec 23**; it must be cancelled after the demo (Naitik).

## 6. If something breaks

| Symptom | Fix |
|---|---|
| Can't sign in (MFA / password) | Naitik: admin MFA registration + one-time password (section 1) |
| Pipeline Ops not in the agent picker | Naitik re-shares it: Quick → Customize → Agents → Pipeline Ops → Share → jaideep (Viewer) |
| Tool approval prompt | Click Always allow |
| "Tool call failed" | Retry once; Naitik runs `show-quick-calls.sh` to see if the call arrived |
| Answer without the "Investigated live…" line | Ask "show the full tool response including the run line" |
