#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 93-destroy-nodegroups.sh -- delete every managed node group
#
# Node groups must go BEFORE the cluster. Deleting a cluster with live node
# groups leaves orphaned Auto Scaling Groups and EC2 instances that keep
# billing and are awkward to find afterwards.
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

aws eks describe-cluster --region "$AWS_REGION" --name "$CLUSTER_NAME" >/dev/null 2>&1 || {
  warn "Cluster '$CLUSTER_NAME' not found. Nothing to do."; exit 0; }

NGS=$(aws eks list-nodegroups --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" \
      --query 'nodegroups[]' --output text)

if [ -z "$NGS" ] || [ "$NGS" = "None" ]; then
  ok "No managed node groups."
else
  log "Node groups to delete: $NGS"
  for NG in $NGS; do
    aws eks describe-nodegroup --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" \
      --nodegroup-name "$NG" \
      --query 'nodegroup.{name:nodegroupName,type:capacityType,size:scalingConfig.desiredSize,instances:instanceTypes}' \
      --output table
  done

  confirm "Delete ALL node groups above? Every pod on them dies."

  # Fire off all the deletes first, THEN wait. Deleting three node groups in
  # parallel takes 5 minutes; doing them one at a time takes 15.
  for NG in $NGS; do
    log "Deleting node group $NG..."
    run aws eks delete-nodegroup --region "$AWS_REGION" \
      --cluster-name "$CLUSTER_NAME" --nodegroup-name "$NG"
  done

  if [ "$DRY_RUN" != "1" ]; then
    for NG in $NGS; do
      log "Waiting for $NG to finish deleting..."
      aws eks wait nodegroup-deleted --region "$AWS_REGION" \
        --cluster-name "$CLUSTER_NAME" --nodegroup-name "$NG" 2>/dev/null || true
      ok "$NG deleted."
    done
  fi
fi

# Self-managed node groups do not appear in `list-nodegroups`. Find any ASG
# tagged for this cluster and warn - we do not auto-delete someone else's ASG.
ASGS=$(aws autoscaling describe-auto-scaling-groups --region "$AWS_REGION" \
  --query "AutoScalingGroups[?contains(to_string(Tags[?Key=='kubernetes.io/cluster/${CLUSTER_NAME}'].Value), 'owned')].AutoScalingGroupName" \
  --output text 2>/dev/null)
if [ -n "$ASGS" ] && [ "$ASGS" != "None" ]; then
  warn "Self-managed Auto Scaling Groups still tagged for this cluster:"
  for A in $ASGS; do echo "    $A"; done
  warn "Delete these yourself: aws autoscaling delete-auto-scaling-group --force-delete --auto-scaling-group-name <name>"
fi

log "VERIFY: any EC2 instances left for this cluster?"
aws ec2 describe-instances --region "$AWS_REGION" \
  --filters "Name=tag:eks:cluster-name,Values=${CLUSTER_NAME}" \
            Name=instance-state-name,Values=running,pending \
  --query 'Reservations[].Instances[].[InstanceId,InstanceType,State.Name]' --output table

ok "Node groups gone. Next: 94-destroy-cluster.sh"
