#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 91-destroy-workloads.sh -- STEP 1 OF TEARDOWN, AND THE ONE PEOPLE SKIP.
#
# Kubernetes objects can create real AWS resources. A Service of type
# LoadBalancer makes an ELB and an ENI inside your subnet. Terraform and the
# AWS CLI did not create those, so they cannot delete them - and an ENI in a
# subnet blocks the subnet, which blocks the VPC.
#
# The symptom if you skip this: `DependencyViolation` on the VPC, twenty
# minutes into a destroy, with no clue why.
#
# So: delete the KUBERNETES objects and let the controllers clean up AWS.
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

kubectl cluster-info >/dev/null 2>&1 || {
  warn "No reachable cluster - nothing to do here. Skipping."; exit 0; }

confirm "Delete ALL LoadBalancer Services, Ingresses and PVCs in cluster '$CLUSTER_NAME'?"

log "Deleting LoadBalancer Services (this removes the AWS load balancers)..."
run kubectl delete svc --all-namespaces \
  --field-selector spec.type=LoadBalancer --ignore-not-found

log "Deleting Ingresses (this removes the ALBs)..."
run kubectl delete ingress --all --all-namespaces --ignore-not-found

log "Deleting PersistentVolumeClaims (this releases the EBS volumes)..."
# StatefulSet PVCs are never removed automatically - by design, so you do not
# lose data. Which is exactly why they pile up on your bill.
run kubectl delete pvc --all --all-namespaces --ignore-not-found

if [ "$DRY_RUN" != "1" ]; then
  log "Waiting for the AWS controllers to actually finish (up to 3 min)..."
  for i in $(seq 1 36); do
    LB=$(aws elbv2 describe-load-balancers --region "$AWS_REGION" \
         --query 'length(LoadBalancers)' --output text 2>/dev/null || echo 0)
    VOL=$(aws ec2 describe-volumes --region "$AWS_REGION" \
          --filters Name=status,Values=available --query 'length(Volumes)' --output text 2>/dev/null || echo 0)
    printf "\r  load balancers remaining: %-4s  detached volumes: %-4s" "$LB" "$VOL"
    [ "$LB" = "0" ] && break
    sleep 5
  done
  echo
fi

log "VERIFY: anything left that creates AWS resources?"
kubectl get svc -A --field-selector spec.type=LoadBalancer 2>/dev/null | tail -n +1
kubectl get ingress -A 2>/dev/null | tail -n +1
kubectl get pvc -A 2>/dev/null | tail -n +1

ok "Workload cleanup done. Safe to proceed to 92-destroy-observability.sh"
