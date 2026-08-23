#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 95-destroy-network.sh -- NAT, EIPs, endpoints, subnets, route tables,
#                          internet gateway, security groups, VPC.
#
# THE ORDER IN THIS FILE IS THE WHOLE POINT. AWS refuses to delete anything
# that something else still depends on, and the error message
# ("DependencyViolation") never says WHAT depends on it.
#
#   ENIs -> NAT -> EIP -> endpoints -> subnets -> route tables -> IGW -> SGs -> VPC
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

VPC="${VPC_ID:-}"
if [ -z "$VPC" ]; then
  VPC=$(aws ec2 describe-vpcs --region "$AWS_REGION" \
        --filters "Name=tag:Name,Values=${CLUSTER_NAME}-vpc" \
        --query 'Vpcs[0].VpcId' --output text 2>/dev/null)
fi
[ -z "$VPC" ] || [ "$VPC" = "None" ] && { warn "No VPC found for this lab. Nothing to do."; exit 0; }

log "Target VPC: $VPC"
aws ec2 describe-vpcs --region "$AWS_REGION" --vpc-ids "$VPC" \
  --query 'Vpcs[0].{ID:VpcId,CIDR:CidrBlock,Name:Tags[?Key==`Name`]|[0].Value}' --output table

confirm "Delete VPC $VPC and everything inside it?"

# ---- 0. Detached ENIs. These are what actually block subnet deletion. ----
log "Deleting leftover network interfaces..."
for ENI in $(aws ec2 describe-network-interfaces --region "$AWS_REGION" \
  --filters "Name=vpc-id,Values=$VPC" Name=status,Values=available \
  --query 'NetworkInterfaces[].NetworkInterfaceId' --output text); do
  run aws ec2 delete-network-interface --region "$AWS_REGION" --network-interface-id "$ENI"
done

# Report any still attached - these mean something is still running.
STUCK=$(aws ec2 describe-network-interfaces --region "$AWS_REGION" \
  --filters "Name=vpc-id,Values=$VPC" Name=status,Values=in-use \
  --query 'NetworkInterfaces[].[NetworkInterfaceId,Description]' --output text)
if [ -n "$STUCK" ]; then
  warn "ENIs still IN USE - something is alive in this VPC:"
  echo "$STUCK" | while read -r I D; do echo "    $I  $D"; done
  warn "If these say 'ELB' you skipped 91-destroy-workloads.sh."
fi

# ---- 1. NAT gateways. Must go before their subnets and their EIPs. ----
for NAT in $(aws ec2 describe-nat-gateways --region "$AWS_REGION" \
  --filter "Name=vpc-id,Values=$VPC" Name=state,Values=available,pending \
  --query 'NatGateways[].NatGatewayId' --output text); do
  log "Deleting NAT gateway $NAT"
  run aws ec2 delete-nat-gateway --region "$AWS_REGION" --nat-gateway-id "$NAT"
  if [ "$DRY_RUN" != "1" ]; then
    log "Waiting for $NAT (~2 min - it holds the subnet hostage until gone)"
    aws ec2 wait nat-gateway-deleted --region "$AWS_REGION" --nat-gateway-ids "$NAT" 2>/dev/null || true
  fi
done

# ---- 2. Elastic IPs freed by those NATs ----
for ALLOC in $(aws ec2 describe-addresses --region "$AWS_REGION" \
  --query 'Addresses[?AssociationId==null].AllocationId' --output text); do
  log "Releasing Elastic IP $ALLOC"
  run aws ec2 release-address --region "$AWS_REGION" --allocation-id "$ALLOC"
done

# ---- 3. VPC endpoints ----
EPS=$(aws ec2 describe-vpc-endpoints --region "$AWS_REGION" \
  --filters "Name=vpc-id,Values=$VPC" --query 'VpcEndpoints[].VpcEndpointId' --output text)
if [ -n "$EPS" ] && [ "$EPS" != "None" ]; then
  log "Deleting VPC endpoints: $EPS"
  run aws ec2 delete-vpc-endpoints --region "$AWS_REGION" --vpc-endpoint-ids $EPS
fi

# ---- 4. Subnets ----
for SUB in $(aws ec2 describe-subnets --region "$AWS_REGION" \
  --filters "Name=vpc-id,Values=$VPC" --query 'Subnets[].SubnetId' --output text); do
  log "Deleting subnet $SUB"
  run aws ec2 delete-subnet --region "$AWS_REGION" --subnet-id "$SUB"
done

# ---- 5. Route tables (never the main one - AWS deletes it with the VPC) ----
for RT in $(aws ec2 describe-route-tables --region "$AWS_REGION" \
  --filters "Name=vpc-id,Values=$VPC" \
  --query 'RouteTables[?length(Associations[?Main==`true`])==`0`].RouteTableId' --output text); do
  log "Deleting route table $RT"
  run aws ec2 delete-route-table --region "$AWS_REGION" --route-table-id "$RT"
done

# ---- 6. Internet gateway: detach, then delete ----
for IGW in $(aws ec2 describe-internet-gateways --region "$AWS_REGION" \
  --filters "Name=attachment.vpc-id,Values=$VPC" \
  --query 'InternetGateways[].InternetGatewayId' --output text); do
  log "Detaching and deleting $IGW"
  run aws ec2 detach-internet-gateway --region "$AWS_REGION" --internet-gateway-id "$IGW" --vpc-id "$VPC"
  run aws ec2 delete-internet-gateway --region "$AWS_REGION" --internet-gateway-id "$IGW"
done

# ---- 7. Security groups (not "default" - it cannot be deleted) ----
# Do two passes: SGs often reference each other, and the first delete fails
# until the referencing rule is gone.
for PASS in 1 2; do
  for SG in $(aws ec2 describe-security-groups --region "$AWS_REGION" \
    --filters "Name=vpc-id,Values=$VPC" \
    --query "SecurityGroups[?GroupName!='default'].GroupId" --output text); do
    aws ec2 delete-security-group --region "$AWS_REGION" --group-id "$SG" 2>/dev/null \
      && ok "deleted security group $SG" || true
  done
done

# ---- 8. The VPC itself ----
log "Deleting VPC $VPC"
if [ "$DRY_RUN" = "1" ]; then
  echo "[dry-run] aws ec2 delete-vpc --vpc-id $VPC"
elif aws ec2 delete-vpc --region "$AWS_REGION" --vpc-id "$VPC" 2>/dev/null; then
  ok "VPC deleted."
else
  warn "VPC deletion failed - something still depends on it. Investigate with:"
  echo "  aws ec2 describe-network-interfaces --region $AWS_REGION --filters Name=vpc-id,Values=$VPC \\"
  echo "    --query 'NetworkInterfaces[].{ID:NetworkInterfaceId,Desc:Description,Status:Status}' --output table"
fi

ok "Network teardown complete. Next: 96-destroy-iam.sh"
