#!/usr/bin/env bash
# Rollback for commands.sh: removes budget action, budget, Budgets role, deny policy.
# Safe to re-run; each step ignores "not found".
set -uo pipefail
export AWS_PROFILE=minfy-rnd
ACCT=$(aws sts get-caller-identity --query Account --output text)
BUDGET_NAME="pipeline-leak-agent-bedrock-300"
DENY_POLICY_NAME="PipelineLeakAgent-DenyBedrockInvoke-BudgetCap"
BUDGETS_ROLE_NAME="PipelineLeakAgent-BudgetsActionRole"
DENY_ARN="arn:aws:iam::${ACCT}:policy/${DENY_POLICY_NAME}"
ROLES=(
  "AgentCore-pipelineleakage-ApplicationAgentPipelineL-8uh7pUixD46A"
  "AgentCore-pipelineleakage-ApplicationAgentPipelineL-rHS8pHWIHUdx"
  "AgentCore-pipelineleakage-ApplicationAgentPipelineL-KbsP5U7dXRoD"
)

# 1. Make sure the agent is unblocked (detach deny policy from the 3 roles if attached).
for r in "${ROLES[@]}"; do
  aws iam detach-role-policy --role-name "$r" --policy-arn "$DENY_ARN" 2>/dev/null && echo "detached from $r"
done

# 2. Delete budget actions, then the budget (deletes its notifications/subscribers too).
for id in $(aws budgets describe-budget-actions-for-budget --account-id "$ACCT" \
              --budget-name "$BUDGET_NAME" --query 'Actions[].ActionId' --output text 2>/dev/null); do
  aws budgets delete-budget-action --account-id "$ACCT" --budget-name "$BUDGET_NAME" --action-id "$id"
done
aws budgets delete-budget --account-id "$ACCT" --budget-name "$BUDGET_NAME" 2>/dev/null

# 3. Budgets execution role.
aws iam delete-role-policy --role-name "$BUDGETS_ROLE_NAME" --policy-name BudgetsApplyDenyPolicy 2>/dev/null
aws iam delete-role --role-name "$BUDGETS_ROLE_NAME" 2>/dev/null

# 4. Deny policy (must be detached everywhere first; delete non-default versions if any).
for v in $(aws iam list-policy-versions --policy-arn "$DENY_ARN" \
             --query 'Versions[?!IsDefaultVersion].VersionId' --output text 2>/dev/null); do
  aws iam delete-policy-version --policy-arn "$DENY_ARN" --version-id "$v"
done
aws iam delete-policy --policy-arn "$DENY_ARN" 2>/dev/null

# 5. (Optional) deactivate the cost allocation tag - harmless to leave active.
# aws ce update-cost-allocation-tags-status \
#   --cost-allocation-tags-status "TagKey=iamPrincipal/agentcore:project-name,Status=Inactive"
echo "rollback complete"
