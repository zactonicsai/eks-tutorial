#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 90-destroy-orphans.sh -- delete ONLY resources nothing is using.
#
# This is the safe one. It never touches a running cluster, an attached
# volume, or an in-use IP. Run it monthly on any AWS account.
#
#   DRY_RUN=1 ./90-destroy-orphans.sh    show what it would delete
#   ./90-destroy-orphans.sh              delete after confirmation
#   FORCE=1  ./90-destroy-orphans.sh     no prompt (CI)
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

log "Scanning $AWS_REGION for orphaned resources..."

# ---- 1. EBS volumes in state "available" = attached to nothing ----
# These are almost always left behind by deleted StatefulSets, because
# Kubernetes deliberately never deletes a StatefulSet's PVCs for you.
VOLS=$(aws ec2 describe-volumes --region "$AWS_REGION" \
  --filters Name=status,Values=available \
  --query 'Volumes[].[VolumeId,Size,VolumeType]' --output text)

if [ -n "$VOLS" ]; then
  echo "$VOLS" | while read -r ID SIZE TYPE; do
    warn "orphaned volume $ID (${SIZE}GB $TYPE)"
  done
  confirm "Delete the unattached EBS volumes listed above?"
  echo "$VOLS" | awk '{print $1}' | while read -r ID; do
    run aws ec2 delete-volume --region "$AWS_REGION" --volume-id "$ID"
    ok "deleted $ID"
  done
else
  ok "No unattached EBS volumes."
fi

# ---- 2. Elastic IPs with no association ----
EIPS=$(aws ec2 describe-addresses --region "$AWS_REGION" \
  --query 'Addresses[?AssociationId==null].[AllocationId,PublicIp]' --output text)

if [ -n "$EIPS" ]; then
  echo "$EIPS" | while read -r ALLOC IP; do warn "unattached Elastic IP $IP ($ALLOC)"; done
  confirm "Release the unattached Elastic IPs above?"
  echo "$EIPS" | awk '{print $1}' | while read -r ALLOC; do
    run aws ec2 release-address --region "$AWS_REGION" --allocation-id "$ALLOC"
    ok "released $ALLOC"
  done
else
  ok "No unattached Elastic IPs."
fi

# ---- 3. Load balancers with no target groups ----
# Usually left behind when a Service or Ingress was deleted while the
# controller was already gone, so nothing cleaned up the AWS side.
LBS=$(aws elbv2 describe-load-balancers --region "$AWS_REGION" \
  --query 'LoadBalancers[].[LoadBalancerArn,LoadBalancerName]' --output text)

if [ -n "$LBS" ]; then
  echo "$LBS" | while read -r ARN NAME; do
    TG=$(aws elbv2 describe-target-groups --region "$AWS_REGION" \
         --load-balancer-arn "$ARN" --query 'length(TargetGroups)' --output text 2>/dev/null || echo 0)
    if [ "$TG" = "0" ]; then
      warn "load balancer $NAME has no target groups"
      echo "$ARN" >> /tmp/.orphan_lbs_$$
    fi
  done
  if [ -f /tmp/.orphan_lbs_$$ ]; then
    confirm "Delete the load balancers above?"
    while read -r ARN; do
      run aws elbv2 delete-load-balancer --region "$AWS_REGION" --load-balancer-arn "$ARN"
      ok "deleted $(basename "$ARN")"
    done < /tmp/.orphan_lbs_$$
    rm -f /tmp/.orphan_lbs_$$
  else
    ok "No orphaned load balancers."
  fi
fi

# ---- 4. Target groups pointing at nothing ----
ORPHAN_TGS=$(aws elbv2 describe-target-groups --region "$AWS_REGION" \
  --query 'TargetGroups[?length(LoadBalancerArns)==`0`].[TargetGroupArn,TargetGroupName]' \
  --output text 2>/dev/null)
if [ -n "$ORPHAN_TGS" ]; then
  echo "$ORPHAN_TGS" | while read -r ARN NAME; do warn "target group $NAME has no load balancer"; done
  confirm "Delete the target groups above?"
  echo "$ORPHAN_TGS" | awk '{print $1}' | while read -r ARN; do
    run aws elbv2 delete-target-group --region "$AWS_REGION" --target-group-arn "$ARN"
  done
fi

# ---- 5. Network interfaces in state "available" ----
# These are what block a VPC from deleting. See 95-destroy-network.sh.
ENIS=$(aws ec2 describe-network-interfaces --region "$AWS_REGION" \
  --filters Name=status,Values=available \
  --query 'NetworkInterfaces[].[NetworkInterfaceId,Description]' --output text)
if [ -n "$ENIS" ]; then
  echo "$ENIS" | while read -r ID DESC; do warn "detached ENI $ID  ($DESC)"; done
  confirm "Delete the detached network interfaces above?"
  echo "$ENIS" | awk '{print $1}' | while read -r ID; do
    run aws ec2 delete-network-interface --region "$AWS_REGION" --network-interface-id "$ID"
  done
fi

# ---- 6. Log groups that never expire ----
# Not deleted - just reported and fixed, because deleting logs is destructive
# and 30-day retention solves the cost problem anyway.
NOEXP=$(aws logs describe-log-groups --region "$AWS_REGION" \
  --query 'logGroups[?retentionInDays==null].logGroupName' --output text)
if [ -n "$NOEXP" ] && [ "$NOEXP" != "None" ]; then
  warn "Log groups with NO retention policy (they grow forever):"
  for LG in $NOEXP; do echo "    $LG"; done
  confirm "Set 30-day retention on these? (keeps the logs, caps the bill)"
  for LG in $NOEXP; do
    run aws logs put-retention-policy --region "$AWS_REGION" \
      --log-group-name "$LG" --retention-in-days 30
    ok "30-day retention set on $LG"
  done
fi

ok "Orphan sweep complete. Re-run ./11-cost-audit.sh to confirm."
