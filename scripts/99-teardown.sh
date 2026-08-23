#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 99-teardown.sh -- DELETE EVERYTHING. Order matters or you get stuck.
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

read -rp "Really destroy cluster '$CLUSTER_NAME' in $AWS_REGION? type DELETE: " ANS
[ "$ANS" = "DELETE" ] || die "Aborted."

# ------------------------------------------------------------------
# STEP 1 - THE STEP EVERYONE FORGETS
# A Service of type LoadBalancer creates a real AWS load balancer and an ENI
# inside your subnet. Terraform/CLI cannot delete the VPC while that ENI
# exists, and the error message ("DependencyViolation") does not tell you why.
# Delete Kubernetes objects FIRST and let the controllers clean up AWS.
# ------------------------------------------------------------------
log "Deleting all LoadBalancer Services and Ingresses..."
kubectl delete svc --all-namespaces --field-selector spec.type=LoadBalancer --ignore-not-found 2>/dev/null || true
kubectl delete ingress --all --all-namespaces --ignore-not-found 2>/dev/null || true

log "Deleting PVCs (releases the EBS volumes)..."
kubectl delete pvc --all --all-namespaces --ignore-not-found 2>/dev/null || true

log "Waiting 60s for AWS controllers to actually remove the LBs and volumes..."
sleep 60

# STEP 2 - node groups before the cluster
log "Deleting node groups..."
for NG in $(aws eks list-nodegroups --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" --query 'nodegroups[]' --output text 2>/dev/null); do
  aws eks delete-nodegroup --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" --nodegroup-name "$NG"
  aws eks wait nodegroup-deleted --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" --nodegroup-name "$NG"
  ok "Deleted node group $NG"
done

# STEP 3 - the cluster
log "Deleting the cluster..."
aws eks delete-cluster --region "$AWS_REGION" --name "$CLUSTER_NAME" 2>/dev/null || true
aws eks wait cluster-deleted --region "$AWS_REGION" --name "$CLUSTER_NAME" 2>/dev/null || true

# STEP 4 - networking (NAT first; it holds the Elastic IP)
if [ -n "${NAT_ID:-}" ]; then
  aws ec2 delete-nat-gateway --region "$AWS_REGION" --nat-gateway-id "$NAT_ID" || true
  log "Waiting for NAT deletion (~2 min)..."
  aws ec2 wait nat-gateway-deleted --region "$AWS_REGION" --nat-gateway-ids "$NAT_ID" || true
fi
[ -n "${EIP_ALLOC:-}" ] && aws ec2 release-address --region "$AWS_REGION" --allocation-id "$EIP_ALLOC" || true

for S in "${PRIV_SUBNET_1:-}" "${PRIV_SUBNET_2:-}" "${PUB_SUBNET_1:-}" "${PUB_SUBNET_2:-}"; do
  [ -n "$S" ] && aws ec2 delete-subnet --region "$AWS_REGION" --subnet-id "$S" 2>/dev/null || true
done
for RT in "${RT_PUBLIC:-}" "${RT_PRIVATE:-}"; do
  [ -n "$RT" ] && aws ec2 delete-route-table --region "$AWS_REGION" --route-table-id "$RT" 2>/dev/null || true
done
if [ -n "${IGW_ID:-}" ]; then
  aws ec2 detach-internet-gateway --region "$AWS_REGION" --internet-gateway-id "$IGW_ID" --vpc-id "$VPC_ID" 2>/dev/null || true
  aws ec2 delete-internet-gateway --region "$AWS_REGION" --internet-gateway-id "$IGW_ID" 2>/dev/null || true
fi
[ -n "${VPC_ID:-}" ] && aws ec2 delete-vpc --region "$AWS_REGION" --vpc-id "$VPC_ID" 2>/dev/null || true

# STEP 5 - IAM
for R in "${CLUSTER_NAME}-cluster-role" "${CLUSTER_NAME}-node-role" "${CLUSTER_NAME}-ebs-csi-role"; do
  for P in $(aws iam list-attached-role-policies --role-name "$R" --query 'AttachedPolicies[].PolicyArn' --output text 2>/dev/null); do
    aws iam detach-role-policy --role-name "$R" --policy-arn "$P" || true
  done
  aws iam delete-role --role-name "$R" 2>/dev/null || true
done

rm -f "$STATE_FILE"
ok "Teardown complete. Check the AWS console billing page tomorrow to confirm."
