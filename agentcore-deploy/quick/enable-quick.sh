#!/bin/bash
# One-time: give Naitik and Jaideep Amazon Quick in the Minfy R&D account.
#   1. Identity Center (account instance owned by this account): group quick-admin-pro, a user for Naitik,
#      Naitik + Jaideep in the group.
#   2. Quick subscription: ENTERPRISE edition, IAM Identity Center auth, quick-admin-pro = Admin Pro.
# Starts the 30-day Enterprise trial (≤25 users). It CONVERTS TO PAID (~$250/account/mo + per-user) on day 31:
# unsubscribe before then (Quick console → Manage account → Account settings → Unsubscribe).
#
# Usage: AWS_PROFILE=minfy-rnd ./enable-quick.sh
set -euo pipefail
: "${AWS_PROFILE:?set AWS_PROFILE=minfy-rnd}"
export AWS_REGION=us-east-1 AWS_PAGER=""
ACCT=$(aws sts get-caller-identity --query Account --output text)
echo "identity: $(aws sts get-caller-identity --query Arn --output text)"
INSTANCE=$(aws sso-admin list-instances --query "Instances[0].InstanceArn" --output text)
ISID=$(aws sso-admin list-instances --query "Instances[0].IdentityStoreId" --output text)

GID=$(aws identitystore list-groups --identity-store-id "$ISID" --query "Groups[?DisplayName=='quick-admin-pro'].GroupId|[0]" --output text)
if [ "$GID" = "None" ]; then
  GID=$(aws identitystore create-group --identity-store-id "$ISID" --display-name quick-admin-pro \
        --description "Amazon Quick Admin Pro (pipeline leak demo)" --query GroupId --output text)
  echo "created group quick-admin-pro"
fi
uid() { aws identitystore list-users --identity-store-id "$ISID" --query "Users[?UserName=='$1'].UserId|[0]" --output text; }
NID=$(uid naitik.g@minfytech.com)
if [ "$NID" = "None" ]; then
  NID=$(aws identitystore create-user --identity-store-id "$ISID" --user-name naitik.g@minfytech.com \
        --display-name "Naitik G" --name GivenName=Naitik,FamilyName=G \
        --emails Value=naitik.g@minfytech.com,Type=work,Primary=true --query UserId --output text)
  echo "created Identity Center user naitik.g@minfytech.com"
fi
JID=$(uid jaideep@minfytech.com)
for U in "$NID" "$JID"; do
  aws identitystore create-group-membership --identity-store-id "$ISID" --group-id "$GID" \
    --member-id UserId="$U" >/dev/null 2>&1 && echo "added $U to quick-admin-pro" || echo "$U already in group"
done

if aws quicksight describe-account-subscription --aws-account-id "$ACCT" >/dev/null 2>&1; then
  echo "Quick subscription already exists"
else
  aws quicksight create-account-subscription --aws-account-id "$ACCT" \
    --edition ENTERPRISE --authentication-method IAM_IDENTITY_CENTER \
    --iam-identity-center-instance-arn "$INSTANCE" \
    --account-name "minfy-rnd-quick" --notification-email naitik.g@minfytech.com \
    --admin-pro-group quick-admin-pro >/dev/null
  echo "Quick subscription requested"
fi
for i in $(seq 1 30); do
  S=$(aws quicksight describe-account-subscription --aws-account-id "$ACCT" \
      --query "AccountInfo.AccountSubscriptionStatus" --output text 2>/dev/null || echo PENDING)
  echo "  subscription: $S"; [ "$S" = "ACCOUNT_CREATED" ] && break; sleep 10
done
echo
echo "Next:"
echo " - Naitik: set an Identity Center password (console: IAM Identity Center → Users → naitik.g@minfytech.com → Reset password → send email)."
echo " - Sign in via the AWS access portal: https://$ISID.awsapps.com/start → Amazon Quick."
echo " - Then follow docs/quick-mcp-integration.md §'Connect Quick' to add the MCP action and chat agent."
