#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 04-nodegroup.sh -- PHASE 4: worker nodes
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"
: "${CLUSTER_NAME:?}"

NODE_ROLE="${CLUSTER_NAME}-node-role"

cat > /tmp/eks-node-trust.json <<'JSON'
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Service": "ec2.amazonaws.com" },
    "Action": "sts:AssumeRole"
  }]
}
JSON

if ! aws iam get-role --role-name "$NODE_ROLE" >/dev/null 2>&1; then
  aws iam create-role --role-name "$NODE_ROLE" \
    --assume-role-policy-document file:///tmp/eks-node-trust.json >/dev/null

  for P in AmazonEKSWorkerNodePolicy \
           AmazonEC2ContainerRegistryPullOnly \
           AmazonSSMManagedInstanceCore; do
    aws iam attach-role-policy --role-name "$NODE_ROLE" \
      --policy-arn "arn:aws:iam::aws:policy/${P}"
  done
  sleep 10
fi
NODE_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/${NODE_ROLE}"
save NODE_ROLE_ARN "$NODE_ROLE_ARN"
ok "Node role: $NODE_ROLE_ARN"

if ! aws eks describe-nodegroup --region "$AWS_REGION" \
      --cluster-name "$CLUSTER_NAME" --nodegroup-name default >/dev/null 2>&1; then

  log "Creating managed node group (5-8 minutes)..."
  aws eks create-nodegroup \
    --region "$AWS_REGION" \
    --cluster-name "$CLUSTER_NAME" \
    --nodegroup-name default \
    --node-role "$NODE_ROLE_ARN" \
    --subnets "$PRIV_SUBNET_1" "$PRIV_SUBNET_2" \
    --instance-types "$NODE_INSTANCE_TYPE" \
    --ami-type AL2023_x86_64_STANDARD \
    --capacity-type ON_DEMAND \
    --disk-size 50 \
    --scaling-config "minSize=2,maxSize=4,desiredSize=${NODE_DESIRED}" \
    --update-config "maxUnavailable=1" \
    --labels "workload-type=general" >/dev/null
fi

log "Waiting for nodes to join..."
aws eks wait nodegroup-active --region "$AWS_REGION" \
  --cluster-name "$CLUSTER_NAME" --nodegroup-name default

# ---------- VERIFY ----------
log "VERIFY: nodes should be Ready within ~60s"
kubectl wait --for=condition=Ready nodes --all --timeout=300s
kubectl get nodes -o wide
ok "PHASE 4 COMPLETE."
