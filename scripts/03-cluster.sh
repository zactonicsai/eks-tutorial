#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 03-cluster.sh -- PHASE 3: IAM role + EKS control plane
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"
: "${VPC_ID:?Run 02-network.sh first}"

CLUSTER_ROLE="${CLUSTER_NAME}-cluster-role"

# ---------- Trust policy: only the EKS service may assume this role ----------
cat > /tmp/eks-cluster-trust.json <<'JSON'
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Service": "eks.amazonaws.com" },
    "Action": "sts:AssumeRole"
  }]
}
JSON

# `|| true` plus a grep: create it if missing, ignore "already exists".
if ! aws iam get-role --role-name "$CLUSTER_ROLE" >/dev/null 2>&1; then
  aws iam create-role --role-name "$CLUSTER_ROLE" \
    --assume-role-policy-document file:///tmp/eks-cluster-trust.json >/dev/null
  aws iam attach-role-policy --role-name "$CLUSTER_ROLE" \
    --policy-arn arn:aws:iam::aws:policy/AmazonEKSClusterPolicy
  log "Waiting 10s for IAM to propagate (IAM is eventually consistent - this WILL bite you)..."
  sleep 10
fi
CLUSTER_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/${CLUSTER_ROLE}"
save CLUSTER_ROLE_ARN "$CLUSTER_ROLE_ARN"
ok "Cluster role: $CLUSTER_ROLE_ARN"

# ---------- Create the cluster ----------
if ! aws eks describe-cluster --region "$AWS_REGION" --name "$CLUSTER_NAME" >/dev/null 2>&1; then
  log "Creating EKS cluster '$CLUSTER_NAME'. This takes 10-15 minutes. Go get a snack."

  aws eks create-cluster \
    --region "$AWS_REGION" \
    --name "$CLUSTER_NAME" \
    --kubernetes-version "$K8S_VERSION" \
    --role-arn "$CLUSTER_ROLE_ARN" \
    --resources-vpc-config "subnetIds=${PRIV_SUBNET_1},${PRIV_SUBNET_2},${PUB_SUBNET_1},${PUB_SUBNET_2},endpointPublicAccess=true,endpointPrivateAccess=true" \
    --access-config "authenticationMode=API,bootstrapClusterCreatorAdminPermissions=true" \
    --logging '{"clusterLogging":[{"types":["api","audit","authenticator"],"enabled":true}]}' \
    --tags "Project=${CLUSTER_NAME}" >/dev/null
fi

log "Waiting for the control plane to become ACTIVE..."
aws eks wait cluster-active --region "$AWS_REGION" --name "$CLUSTER_NAME"
ok "Cluster is ACTIVE."

# ---------- Create the OIDC provider (needed by many Helm charts) ----------
OIDC_URL=$(aws eks describe-cluster --region "$AWS_REGION" --name "$CLUSTER_NAME" \
  --query 'cluster.identity.oidc.issuer' --output text)
OIDC_ID="${OIDC_URL##*/}"   # ${var##*/} = strip everything up to the last slash
save OIDC_URL "$OIDC_URL"

if ! aws iam list-open-id-connect-providers | grep -q "$OIDC_ID"; then
  aws iam create-open-id-connect-provider \
    --url "$OIDC_URL" \
    --client-id-list sts.amazonaws.com \
    --thumbprint-list "$(echo | openssl s_client -servername oidc.eks.${AWS_REGION}.amazonaws.com \
        -connect oidc.eks.${AWS_REGION}.amazonaws.com:443 2>/dev/null \
      | openssl x509 -fingerprint -sha1 -noout | cut -d= -f2 | tr -d ':' | tr 'A-F' 'a-f')" >/dev/null
fi
ok "OIDC provider ready: $OIDC_URL"

# ---------- Write kubeconfig ----------
aws eks update-kubeconfig --region "$AWS_REGION" --name "$CLUSTER_NAME"

# ---------- VERIFY ----------
log "VERIFY: can we talk to the API server?"
kubectl cluster-info
kubectl get nodes || warn "No nodes yet - that is expected, run 04-nodegroup.sh next."
ok "PHASE 3 COMPLETE."
