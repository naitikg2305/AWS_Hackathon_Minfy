# AWS Quick per-user sign-in (OAuth authorization code) — setup and runbook

Last verified: 2026-12-17 (end to end inside AWS Quick, us-east-1).

Why: AWS (Quick for Industries ISV listing) wants each Quick user to sign in, so the built-in connector
can be "one click". The older connector ("Minfy pipeline intelligence") uses service-to-service
(client credentials) and keeps working unchanged.

## What exists (all in Minfy R&D, us-east-1)

| Piece | Value |
|---|---|
| Cognito user pool | `us-east-1_KZei6Y5NA` (`pipeline-leak-mcp-quick`), admin-create-only users, deletion protection ON |
| Hosted login domain | `https://pipeline-leak-mcp-kzei6y5na.auth.us-east-1.amazoncognito.com` (managed login v2, Minfy branding) |
| Authorization URL | `<domain>/oauth2/authorize` |
| Token URL | `<domain>/oauth2/token` |
| Per-user app client | `amazon-quick-user-auth` = `6ut2enhmq38pav0juv8m3surrn` (confidential, code grant, scopes `openid email profile`) |
| Callback URLs | the 10 AWS Quick URLs from the ISV form (8 regional `*.quicksight.aws.amazon.com/sn/oauthcallback` + spaceneedle-alpha/beta) + `http://localhost:8889/callback` for our local test |
| Machine client (unchanged) | `amazon-quick` = `6qim6vgrdle30pjum5sidkv16b` (client credentials, scope `pipeline-leak-mcp/invoke`) |
| Resource servers | `pipeline-leak-mcp` (scope `invoke`, for the machine client) and `quick-runtime-resource` whose identifier is the runtime's MCP URL (see gotcha 1) |
| Runtime | `pipeline_leak_mcp_quick` CUSTOM_JWT `allowedClients` = both client IDs (`agentcore/agentcore.json`) |
| Test user | `aws-quick-qa` (for AWS's testers) |
| Secrets | Secrets Manager `pipeline-leak-mcp/quick-user-auth`: client_id, client_secret, username, password, authorization_url, token_url. Never paste these into chat or email. |

## Gotchas

1. **`resource` must be a registered resource server.** Quick reads the runtime's protected-resource
   metadata (RFC 9728) and sends that URL as RFC 8707 `resource` on authorize and token. Cognito issues the
   code but the token call fails with `invalid_grant` unless a resource server's identifier equals that exact
   URL (`https://bedrock-agentcore.us-east-1.amazonaws.com/runtimes/<url-encoded ARN>/invocations?qualifier=DEFAULT`).
   Fixed 2026-12-17 by creating resource server `quick-runtime-resource`. If the runtime ARN ever changes,
   create a new one. The token then carries `aud` = that URL.
2. Do NOT add `allowedAudience` to the runtime authorizer: machine-client tokens have no `aud`.
3. Quick's create-connector screen auto-fills Token and Authorization URLs from discovery; only Client ID
   and Client secret are typed. Redirect URL shown for us-east-1 is `https://us-east-1.quicksight.aws.amazon.com/sn/oauthcallback`.
4. Quick warns "You already have a Model Context Protocol connector": choose **Create new anyway**.
   Never the bin icon (deletes the demo connector).
5. Signing in to the Quick app from a browser that also has an AWS console (IAM) session lands on the
   admin page ("signed in with IAM permissions"). Use an incognito window → Identity Center portal → minfy-rnd-quick.
6. In the new connector, both tools show as **Read tools**, default **Always allow**.
7. Logs don't say which client called (Authorization header isn't forwarded to the container).

## Test it

- Local (no Quick): `AWS_PROFILE=minfy-rnd .venv/bin/python agentcore-deploy/quick/test_user_auth.py <quick runtime ARN>`,
  open the printed URL, sign in as `aws-quick-qa`. Expect `token ok`, `aud` = runtime URL, tools listed, alarms returned.
- Machine client still fine: `AWS_PROFILE=minfy-rnd .venv/bin/python src/tests/e2e_mcp_oauth.py --quick-only`.
- In Quick: Customize → Connectors → Create → Cloud connector → Model Context Protocol, then the values above.
  Our test copy is named "Minfy pipeline user login test" (owner only; delete once AWS's built-in connector is live).

## Bedrock spend cap ($300/month, hard)

- Budget `pipeline-leak-agent-bedrock-300` (UnblendedCost, monthly). Emails Naitik (work email) at $100, $200, $250.
- At $300 an AUTOMATIC budget action attaches IAM policy `PipelineLeakAgent-DenyBedrockInvoke-BudgetCap` to the
  3 runtime roles (Streamlit agent, IAM MCP, Quick MCP all stop answering) and emails. Executed by role
  `PipelineLeakAgent-BudgetsActionRole` (can only attach/detach that policy on those 3 roles).
- Filter today: service "Claude Sonnet 4.5 (Amazon Bedrock Edition)" + this account (counts ALL Sonnet 4.5 use here).
  Cost allocation tag `iamPrincipal/agentcore:project-name` activated 2026-12-17; once it shows data, switch the
  filter to that tag = `pipelineleakagent`.
- Billing data lags ~8-12 h, so the block can land a little after $300.
- Lift the block: Budgets console → the budget → Actions → reverse, or
  `aws budgets execute-budget-action ... --execution-type REVERSE_BUDGET_ACTION`. Expected to reset each month (check on the 1st).
- If `agentcore deploy` ever replaces a runtime role (new name), update the action's role list.
- Recreate / remove: `agentcore-deploy/quick/bedrock-budget-cap.sh` / `bedrock-budget-cap-rollback.sh`.
