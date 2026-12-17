#!/usr/bin/env bash
# $300/month HARD cap on Bedrock spend for the Minfy pipeline-leak agent ONLY.
# APPLIED 2026-12-17 (budget pipeline-leak-agent-bedrock-300). Re-run only to recreate after rollback.
# Mechanism: classic AWS Budgets COST budget filtered on the IAM-principal cost
# allocation tag of the 3 AgentCore execution roles + APPLY_IAM_POLICY action
# that attaches a Deny-Bedrock-invoke managed policy to those 3 roles only.
set -euo pipefail
export AWS_PROFILE=minfy-rnd
export AWS_REGION=us-east-1   # Budgets/CE/IAM are global; us-east-1 endpoint

ACCT=$(aws sts get-caller-identity --query Account --output text)
EMAIL="${BUDGET_ALERT_EMAIL:?set BUDGET_ALERT_EMAIL to the alert address}"
BUDGET_NAME="pipeline-leak-agent-bedrock-300"
DENY_POLICY_NAME="PipelineLeakAgent-DenyBedrockInvoke-BudgetCap"
BUDGETS_ROLE_NAME="PipelineLeakAgent-BudgetsActionRole"

# The 3 AgentCore runtime execution roles (CFN stack AgentCore-pipelineleakagent-default).
# CHECK THESE AFTER EVERY `agentcore deploy` - if CFN ever replaces a role, the name changes
# and the budget action must be updated (aws budgets update-budget-action).
ROLES=(
  "AgentCore-pipelineleakage-ApplicationAgentPipelineL-8uh7pUixD46A"   # pipeline_leak_agent
  "AgentCore-pipelineleakage-ApplicationAgentPipelineL-rHS8pHWIHUdx"   # pipeline_leak_mcp
  "AgentCore-pipelineleakage-ApplicationAgentPipelineL-KbsP5U7dXRoD"   # pipeline_leak_mcp_quick
)

# Cost-attribution filter. The roles already carry tag agentcore:project-name=pipelineleakagent
# (set by agentcore-cli) and Bedrock already reports it as an IAM-principal tag key
# "iamPrincipal/agentcore:project-name" (status Inactive as of 2026-12-16).
TAG_KEY="iamPrincipal/agentcore:project-name"
TAG_VALUE="pipelineleakagent"

WORK=$(mktemp -d)
# NOTE: the budget filter below is the Sonnet 4.5 SERVICE filter (works immediately, counts all
# Sonnet 4.5 use in this account). Switch to the iamPrincipal tag filter once the tag shows data.

# ---------------------------------------------------------------------------
# STEP 0 (do first, then wait up to 24h): activate the IAM-principal cost allocation tag.
# This account is the Organizations management account, so activation works here.
# Not retroactive: only cost incurred after activation is tagged.
# ---------------------------------------------------------------------------
aws ce update-cost-allocation-tags-status \
  --cost-allocation-tags-status "TagKey=${TAG_KEY},Status=Active"

# After ~24h, verify CE sees the tag value (1 CE call, $0.01):
#   aws ce get-tags --time-period Start=$(date -u +%Y-%m-01),End=$(date -u -d tomorrow +%F) \
#     --tag-key "$TAG_KEY"
# Expect "pipelineleakagent" in Tags. If it never appears, use the FALLBACK filter below.

# ---------------------------------------------------------------------------
# STEP 1: customer-managed deny policy (not attached to anything yet).
# Converse/ConverseStream are authorized as bedrock:InvokeModel / InvokeModelWithResponseStream,
# so bedrock:InvokeModel* covers InvokeModel, InvokeModelWithResponseStream, Converse,
# ConverseStream and InvokeModelWithBidirectionalStream. There is no separate bedrock:Converse action.
# ---------------------------------------------------------------------------
cat > "$WORK/deny.json" <<'JSON'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "PipelineLeakBedrockBudgetCapReached",
      "Effect": "Deny",
      "Action": [
        "bedrock:InvokeModel*",
        "bedrock:CreateModelInvocationJob",
        "bedrock-mantle:CreateInference"
      ],
      "Resource": "*"
    }
  ]
}
JSON
DENY_ARN=$(aws iam create-policy --policy-name "$DENY_POLICY_NAME" \
  --description "Attached by AWS Budgets when pipeline-leak agent Bedrock spend hits \$300/month" \
  --policy-document "file://$WORK/deny.json" --query Policy.Arn --output text)
echo "deny policy: $DENY_ARN"

# ---------------------------------------------------------------------------
# STEP 2: role that AWS Budgets assumes to attach/detach that policy.
# Least privilege: only Attach/DetachRolePolicy, only on our 3 roles, only for the deny policy.
# ---------------------------------------------------------------------------
cat > "$WORK/trust.json" <<JSON
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Service": "budgets.amazonaws.com" },
      "Action": "sts:AssumeRole",
      "Condition": {
        "StringEquals": { "aws:SourceAccount": "${ACCT}" },
        "ArnLike": { "aws:SourceArn": "arn:aws:budgets::${ACCT}:budget/*" }
      }
    }
  ]
}
JSON
ROLE_ARNS_JSON=$(for r in "${ROLES[@]}"; do printf '"arn:aws:iam::%s:role/%s",' "$ACCT" "$r"; done | sed 's/,$//')
cat > "$WORK/budgets-perms.json" <<JSON
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "AttachDetachOnlyTheDenyPolicyOnlyOnAgentRoles",
      "Effect": "Allow",
      "Action": ["iam:AttachRolePolicy", "iam:DetachRolePolicy"],
      "Resource": [ ${ROLE_ARNS_JSON} ],
      "Condition": { "ArnEquals": { "iam:PolicyARN": "${DENY_ARN}" } }
    }
  ]
}
JSON
BUDGETS_ROLE_ARN=$(aws iam create-role --role-name "$BUDGETS_ROLE_NAME" \
  --description "Assumed by AWS Budgets to apply the pipeline-leak Bedrock deny policy" \
  --assume-role-policy-document "file://$WORK/trust.json" --query Role.Arn --output text)
aws iam put-role-policy --role-name "$BUDGETS_ROLE_NAME" \
  --policy-name BudgetsApplyDenyPolicy --policy-document "file://$WORK/budgets-perms.json"
# (If Budgets rejects the scoped policy at action-creation time, broaden Resource to "*"
#  as in the AWS example policy; keep the iam:PolicyARN condition.)

# ---------------------------------------------------------------------------
# STEP 3: the budget ($300/month, UnblendedCost) + email notifications at $100/$200/$250.
# The $300 notification is created by the budget action in STEP 4 (avoids a duplicate
# notification at the same threshold).
# ---------------------------------------------------------------------------
cat > "$WORK/budget.json" <<JSON
{
  "BudgetName": "${BUDGET_NAME}",
  "BudgetType": "COST",
  "TimeUnit": "MONTHLY",
  "BudgetLimit": { "Amount": "300", "Unit": "USD" },
  "Metrics": ["UnblendedCost"],
  "FilterExpression": { "And": [
    { "Dimensions": { "Key": "SERVICE", "Values": ["Claude Sonnet 4.5 (Amazon Bedrock Edition)"], "MatchOptions": ["EQUALS"] } },
    { "Dimensions": { "Key": "LINKED_ACCOUNT", "Values": ["${ACCT}"], "MatchOptions": ["EQUALS"] } } ] }
}
JSON
# FALLBACK filter (works immediately, no tag activation; counts ALL Sonnet 4.5 usage in this
# account, incl. other teams / local dev - only our roles get denied, so it fails toward
# blocking us early, never them). Replace FilterExpression above with:
#   "FilterExpression": { "And": [
#     { "Dimensions": { "Key": "SERVICE", "Values": ["Claude Sonnet 4.5 (Amazon Bedrock Edition)"], "MatchOptions": ["EQUALS"] } },
#     { "Dimensions": { "Key": "LINKED_ACCOUNT", "Values": ["${ACCT}"], "MatchOptions": ["EQUALS"] } } ] }

cat > "$WORK/notifs.json" <<JSON
[
  {"Notification":{"NotificationType":"ACTUAL","ComparisonOperator":"GREATER_THAN","Threshold":100,"ThresholdType":"ABSOLUTE_VALUE"},
   "Subscribers":[{"SubscriptionType":"EMAIL","Address":"${EMAIL}"}]},
  {"Notification":{"NotificationType":"ACTUAL","ComparisonOperator":"GREATER_THAN","Threshold":200,"ThresholdType":"ABSOLUTE_VALUE"},
   "Subscribers":[{"SubscriptionType":"EMAIL","Address":"${EMAIL}"}]},
  {"Notification":{"NotificationType":"ACTUAL","ComparisonOperator":"GREATER_THAN","Threshold":250,"ThresholdType":"ABSOLUTE_VALUE"},
   "Subscribers":[{"SubscriptionType":"EMAIL","Address":"${EMAIL}"}]}
]
JSON
aws budgets create-budget --account-id "$ACCT" \
  --budget "file://$WORK/budget.json" \
  --notifications-with-subscribers "file://$WORK/notifs.json"

# ---------------------------------------------------------------------------
# STEP 4: budget action - at ACTUAL >= $300 attach the deny policy to the 3 roles, automatically.
# Also emails at $300 (action-run notification).
# ---------------------------------------------------------------------------
ROLES_JSON=$(printf '"%s",' "${ROLES[@]}" | sed 's/,$//')
cat > "$WORK/action-def.json" <<JSON
{ "IamActionDefinition": { "PolicyArn": "${DENY_ARN}", "Roles": [ ${ROLES_JSON} ] } }
JSON
aws budgets create-budget-action --account-id "$ACCT" \
  --budget-name "$BUDGET_NAME" \
  --notification-type ACTUAL \
  --action-type APPLY_IAM_POLICY \
  --action-threshold ActionThresholdValue=300,ActionThresholdType=ABSOLUTE_VALUE \
  --definition "file://$WORK/action-def.json" \
  --execution-role-arn "$BUDGETS_ROLE_ARN" \
  --approval-model AUTOMATIC \
  --subscribers "SubscriptionType=EMAIL,Address=${EMAIL}"

# ---------------------------------------------------------------------------
# VERIFY
# ---------------------------------------------------------------------------
aws budgets describe-budget --account-id "$ACCT" --budget-name "$BUDGET_NAME"
aws budgets describe-notifications-for-budget --account-id "$ACCT" --budget-name "$BUDGET_NAME"
aws budgets describe-budget-actions-for-budget --account-id "$ACCT" --budget-name "$BUDGET_NAME"
# Simulate the block without spending (does the deny win?):
#   aws iam simulate-principal-policy --policy-source-arn arn:aws:iam::$ACCT:role/${ROLES[0]} \
#     --action-names bedrock:InvokeModel --policy-input-list file://$WORK/deny.json

# ---------------------------------------------------------------------------
# OPERATIONS
# Lift the block mid-month (after raising the limit or deciding to continue):
#   ACTION_ID=$(aws budgets describe-budget-actions-for-budget --account-id $ACCT \
#     --budget-name $BUDGET_NAME --query 'Actions[0].ActionId' --output text)
#   aws budgets execute-budget-action --account-id $ACCT --budget-name $BUDGET_NAME \
#     --action-id $ACTION_ID --execution-type REVERSE_BUDGET_ACTION
#   # REVERSE = detach policy; action is then not re-evaluated for the rest of the period.
#   # To re-arm it in the same period (e.g. after raising the limit to $400):
#   aws budgets execute-budget-action ... --execution-type RESET_BUDGET_ACTION
# Emergency manual unblock (bypasses Budgets):
#   for r in "${ROLES[@]}"; do aws iam detach-role-policy --role-name $r --policy-arn $DENY_ARN; done
# Month start: IAM/SCP-policy actions reset at the start of each budget period (policy detached,
# action back to STANDBY). Confirm on 1st of month with describe-budget-action-histories.
# ---------------------------------------------------------------------------
echo "done; temp files in $WORK"
