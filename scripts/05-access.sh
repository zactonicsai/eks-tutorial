#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 05-access.sh -- PHASE 5: give a teammate access with EKS Access Entries
# Usage: ./05-access.sh arn:aws:iam::111122223333:role/Dev  view
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

PRINCIPAL_ARN="${1:?Usage: $0 <iam-role-or-user-arn> <admin|edit|view>}"
LEVEL="${2:-view}"

case "$LEVEL" in
  admin) POLICY="arn:aws:iam::aws:policy/AmazonEKSClusterAdminPolicy" ;;
  edit)  POLICY="arn:aws:iam::aws:policy/AmazonEKSEditPolicy" ;;
  view)  POLICY="arn:aws:iam::aws:policy/AmazonEKSViewPolicy" ;;
  *) die "level must be admin, edit, or view" ;;
esac

# Step 1: register the identity with the cluster.
aws eks create-access-entry \
  --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" \
  --principal-arn "$PRINCIPAL_ARN" --type STANDARD 2>/dev/null \
  || log "Access entry already exists, continuing."

# Step 2: say what it is allowed to do.
aws eks associate-access-policy \
  --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" \
  --principal-arn "$PRINCIPAL_ARN" \
  --policy-arn "$POLICY" \
  --access-scope type=cluster >/dev/null

ok "Granted ${LEVEL} on ${CLUSTER_NAME} to ${PRINCIPAL_ARN}"

log "VERIFY: all access entries on this cluster"
aws eks list-access-entries --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" --output table

log "VERIFY: what can *I* do right now?"
kubectl auth can-i --list | head -15
