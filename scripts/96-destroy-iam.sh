#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 96-destroy-iam.sh -- roles, KMS key, CloudWatch log groups
#
# IAM roles are free, so this is about hygiene rather than cost. The log
# groups and KMS key DO cost money.
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

confirm "Delete the IAM roles, KMS key and log groups for '$CLUSTER_NAME'?"

# ---- 1. IAM roles ----
# A role cannot be deleted while policies are attached or inline policies or
# instance profiles exist. Detach everything first.
for ROLE in "${CLUSTER_NAME}-cluster-role" \
            "${CLUSTER_NAME}-node-role" \
            "${CLUSTER_NAME}-ebs-csi-role" \
            "${CLUSTER_NAME}-vpc-cni-role"; do

  aws iam get-role --role-name "$ROLE" >/dev/null 2>&1 || continue
  log "Cleaning up role $ROLE"

  for P in $(aws iam list-attached-role-policies --role-name "$ROLE" \
             --query 'AttachedPolicies[].PolicyArn' --output text); do
    run aws iam detach-role-policy --role-name "$ROLE" --policy-arn "$P"
  done

  for P in $(aws iam list-role-policies --role-name "$ROLE" \
             --query 'PolicyNames[]' --output text); do
    run aws iam delete-role-policy --role-name "$ROLE" --policy-name "$P"
  done

  for IP in $(aws iam list-instance-profiles-for-role --role-name "$ROLE" \
              --query 'InstanceProfiles[].InstanceProfileName' --output text); do
    run aws iam remove-role-from-instance-profile --role-name "$ROLE" --instance-profile-name "$IP"
    run aws iam delete-instance-profile --instance-profile-name "$IP"
  done

  run aws iam delete-role --role-name "$ROLE"
  ok "deleted role $ROLE"
done

# ---- 2. CloudWatch log groups ----
for LG in $(aws logs describe-log-groups --region "$AWS_REGION" \
  --log-group-name-prefix "/aws/eks/${CLUSTER_NAME}" \
  --query 'logGroups[].logGroupName' --output text); do
  log "Deleting log group $LG"
  run aws logs delete-log-group --region "$AWS_REGION" --log-group-name "$LG"
done

# ---- 3. KMS key ----
# ⚠️ You cannot delete a KMS key immediately. AWS schedules it 7-30 days out,
# and it keeps costing $1/month until then. That waiting period is deliberate:
# deleting a key destroys every secret encrypted with it, permanently.
ALIAS="alias/${CLUSTER_NAME}-eks"
KEY_ID=$(aws kms describe-key --region "$AWS_REGION" --key-id "$ALIAS" \
         --query 'KeyMetadata.KeyId' --output text 2>/dev/null)
if [ -n "$KEY_ID" ] && [ "$KEY_ID" != "None" ]; then
  run aws kms delete-alias --region "$AWS_REGION" --alias-name "$ALIAS"
  log "Scheduling KMS key $KEY_ID for deletion in 7 days (the minimum)"
  run aws kms schedule-key-deletion --region "$AWS_REGION" \
    --key-id "$KEY_ID" --pending-window-in-days 7
  warn "The key bills \$1/month until deletion completes. This is unavoidable."
fi

# ---- 4. Local state ----
if [ "$DRY_RUN" != "1" ] && [ -f "$STATE_FILE" ]; then
  rm -f "$STATE_FILE"
  ok "Removed local state file $STATE_FILE"
fi

ok "IAM teardown complete. Run ./11-cost-audit.sh to confirm nothing is left."
