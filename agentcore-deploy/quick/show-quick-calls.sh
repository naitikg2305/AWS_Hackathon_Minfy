#!/bin/bash
# Proof that Amazon Quick is invoking OUR app: prints every MCP tool call the Quick-facing AgentCore runtime received,
# with the same run ID that Pipeline Ops shows at the bottom of each answer
# ("Investigated live by the Minfy pipeline agent ... run <id> ...").
#
#   AWS_PROFILE=minfy-rnd ./show-quick-calls.sh            # last 60 minutes
#   AWS_PROFILE=minfy-rnd ./show-quick-calls.sh 1440       # last 24 hours
#   AWS_PROFILE=minfy-rnd ./show-quick-calls.sh --follow   # live, for the demo screen
#
# Console equivalent: CloudWatch → Log groups → /aws/bedrock-agentcore/runtimes/pipelineleakagent_pipeline_leak_mcp_quick-*
#                     → Search log group → filter "MINFY_MCP".
set -euo pipefail
: "${AWS_PROFILE:?set AWS_PROFILE=minfy-rnd}"
export AWS_REGION=us-east-1 AWS_PAGER=""
LG=$(aws logs describe-log-groups --log-group-name-prefix /aws/bedrock-agentcore/runtimes/pipelineleakagent_pipeline_leak_mcp_quick \
       --query "logGroups[0].logGroupName" --output text)
HERE=$(cd "$(dirname "$0")" && pwd)
fmt() { python3 -I "$HERE/format_quick_calls.py"; }
if [ "${1:-}" = "--follow" ]; then
  echo "Watching $LG (Ctrl+C to stop)…"
  aws logs tail "$LG" --follow --since 5m --format short --filter-pattern '"MINFY_MCP"' | fmt
else
  MIN=${1:-60}
  aws logs filter-log-events --log-group-name "$LG" --start-time $(( ($(date +%s) - MIN*60) * 1000 )) \
    --filter-pattern '"MINFY_MCP"' --query "events[].message" --output text | tr '\t' '\n' | fmt
fi
