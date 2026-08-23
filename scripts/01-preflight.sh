#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 01-preflight.sh -- check tools and permissions BEFORE spending money
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

log "Checking required tools..."
for t in aws kubectl helm jq git; do need "$t"; done
ok "All tools present."

log "AWS CLI version:"
aws --version

# AWS CLI v1 cannot do `aws eks create-access-entry`. Force v2.
if aws --version 2>&1 | grep -q "aws-cli/1\."; then
  die "You have AWS CLI v1. Upgrade to v2: https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
fi

log "Who am I?"
aws sts get-caller-identity --output table

log "kubectl client version (must be within 1 minor of the cluster):"
kubectl version --client -o json | jq -r '.clientVersion.gitVersion'

log "Checking service quotas that commonly bite people..."
# 5 VPCs per region is the default. Elastic IPs default to 5.
VPC_COUNT=$(aws ec2 describe-vpcs --region "$AWS_REGION" --query 'length(Vpcs)' --output text)
EIP_COUNT=$(aws ec2 describe-addresses --region "$AWS_REGION" --query 'length(Addresses)' --output text)
log "VPCs in use: $VPC_COUNT   Elastic IPs in use: $EIP_COUNT"
[ "$VPC_COUNT" -ge 5 ] && warn "You are at/near the default VPC limit of 5. Delete one or raise the quota."
[ "$EIP_COUNT" -ge 5 ] && warn "You are at/near the default Elastic IP limit of 5. NAT Gateways need one each."

log "EKS versions currently offered in $AWS_REGION:"
aws eks describe-addon-versions --region "$AWS_REGION" \
  --addon-name vpc-cni \
  --query 'addons[0].addonVersions[0].compatibilities[].clusterVersion' \
  --output text | tr '\t' '\n' | sort -Vru | head -6

ok "Preflight complete."
