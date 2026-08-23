#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 94-destroy-cluster.sh -- delete add-ons, the control plane, and the OIDC
#                          provider. Stops the $73/month charge.
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

aws eks describe-cluster --region "$AWS_REGION" --name "$CLUSTER_NAME" >/dev/null 2>&1 || {
  warn "Cluster '$CLUSTER_NAME' not found. Skipping to OIDC cleanup."; }

if aws eks describe-cluster --region "$AWS_REGION" --name "$CLUSTER_NAME" >/dev/null 2>&1; then

  # Safety: refuse to proceed while node groups exist, or we orphan EC2.
  REMAINING=$(aws eks list-nodegroups --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" \
              --query 'length(nodegroups)' --output text)
  if [ "$REMAINING" != "0" ]; then
    die "Node groups still exist. Run ./93-destroy-nodegroups.sh first."
  fi

  confirm "Delete the EKS cluster '$CLUSTER_NAME'? This is irreversible."

  # Add-ons go first. `delete-addon` without --preserve removes the Kubernetes
  # objects too, which is what we want on a full teardown.
  ADDONS=$(aws eks list-addons --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" \
           --query 'addons[]' --output text)
  for A in $ADDONS; do
    [ "$A" = "None" ] && continue
    log "Deleting add-on $A"
    run aws eks delete-addon --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" --addon-name "$A"
  done

  log "Deleting the control plane (takes 5-10 minutes)..."
  run aws eks delete-cluster --region "$AWS_REGION" --name "$CLUSTER_NAME"

  if [ "$DRY_RUN" != "1" ]; then
    aws eks wait cluster-deleted --region "$AWS_REGION" --name "$CLUSTER_NAME" 2>/dev/null || true
    ok "Cluster deleted. The \$0.10/hour charge has stopped."
  fi
fi

# ---- OIDC provider ----
# An IAM OIDC provider costs nothing, but leaving one per dead cluster makes
# the IAM console unreadable within a year.
if [ -n "${OIDC_URL:-}" ]; then
  OIDC_ID="${OIDC_URL##*/}"
  ARN=$(aws iam list-open-id-connect-providers \
        --query "OpenIDConnectProviderList[?contains(Arn, '${OIDC_ID}')].Arn" --output text 2>/dev/null)
  if [ -n "$ARN" ] && [ "$ARN" != "None" ]; then
    log "Deleting OIDC provider for this cluster"
    run aws iam delete-open-id-connect-provider --open-id-connect-provider-arn "$ARN"
  fi
fi

# ---- kubeconfig hygiene ----
CTX="arn:aws:eks:${AWS_REGION}:${ACCOUNT_ID}:cluster/${CLUSTER_NAME}"
run kubectl config delete-context "$CTX" 2>/dev/null
run kubectl config delete-cluster "$CTX" 2>/dev/null
run kubectl config unset "users.${CTX}" 2>/dev/null

log "VERIFY:"
aws eks list-clusters --region "$AWS_REGION" --output table
ok "Control plane gone. Next: 95-destroy-network.sh"
