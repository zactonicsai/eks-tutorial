#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 99-teardown.sh -- FULL TEARDOWN. Runs 91 through 96 in the only order that
#                   actually works, then audits what is left.
#
#   DRY_RUN=1 ./99-teardown.sh    show every step, delete nothing
#   ./99-teardown.sh              confirm once, then run it all
#   ./99-teardown.sh --from 93    resume from a specific step
#
# THE ORDER, AND WHY:
#   91 workloads   Kubernetes objects that own AWS resources (LBs, volumes).
#                  Must be first, or their ENIs block the VPC at step 95.
#   92 helm        Argo CD first, or selfHeal reinstalls what you delete.
#   93 nodegroups  Before the cluster, or EC2 instances are orphaned.
#   94 cluster     Stops the $73/month. Add-ons go with it.
#   95 network     ENIs -> NAT -> EIP -> subnets -> routes -> IGW -> VPC.
#   96 iam         Roles, log groups, KMS.
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

DIR="$(cd "$(dirname "$0")" && pwd)"
START=91
[ "${1:-}" = "--from" ] && START="${2:?--from needs a step number}"

cat <<BANNER

  ┌──────────────────────────────────────────────────────────────┐
  │  FULL TEARDOWN                                               │
  │                                                              │
  │  Cluster : ${CLUSTER_NAME}
  │  Region  : ${AWS_REGION}
  │  Account : ${ACCOUNT_ID}
  │                                                              │
  │  This deletes the cluster, its nodes, its data, and its VPC.  │
  │  EBS volumes are destroyed. There is no undo.                │
  └──────────────────────────────────────────────────────────────┘

BANNER

[ "$DRY_RUN" = "1" ] && warn "DRY RUN - nothing will actually be deleted."

log "What you have right now:"
"$DIR/11-cost-audit.sh" 2>/dev/null | sed -n '/SUMMARY BY SERVICE/,/day/p' || true

confirm "Proceed with FULL teardown of '${CLUSTER_NAME}'?"

# Each sub-script would otherwise prompt again. One confirmation is enough.
export FORCE=1
export DRY_RUN

declare -a STEPS=(
  "91:91-destroy-workloads.sh:Kubernetes objects that own AWS resources"
  "92:92-destroy-observability.sh:Argo CD, Prometheus, Grafana"
  "93:93-destroy-nodegroups.sh:managed node groups"
  "94:94-destroy-cluster.sh:add-ons and the control plane"
  "95:95-destroy-network.sh:NAT, subnets, VPC"
  "96:96-destroy-iam.sh:IAM roles, logs, KMS"
)

for S in "${STEPS[@]}"; do
  NUM="${S%%:*}"; REST="${S#*:}"; SCRIPT="${REST%%:*}"; DESC="${REST#*:}"
  [ "$NUM" -lt "$START" ] && { log "skipping step $NUM"; continue; }

  printf "\n\033[1;36m━━━ STEP %s: %s ━━━\033[0m\n" "$NUM" "$DESC"
  if ! "$DIR/$SCRIPT"; then
    warn "Step $NUM reported a problem."
    read -rp "Continue anyway? [y/N] " GO
    [ "$GO" = "y" ] || die "Stopped at step $NUM. Resume with: ./99-teardown.sh --from $NUM"
  fi
done

printf "\n\033[1;36m━━━ FINAL AUDIT ━━━\033[0m\n"
"$DIR/11-cost-audit.sh"

cat <<'MSG'

--------------------------------------------------------------------
DONE. Two last things:

  1. A scheduled KMS key deletion still bills ~$1/month for 7 days.
     That waiting period cannot be skipped.

  2. AWS billing lags ~24 hours. Check tomorrow:
       aws ce get-cost-and-usage \
         --time-period Start=$(date -u -d '2 days ago' +%Y-%m-%d),End=$(date -u +%Y-%m-%d) \
         --granularity DAILY --metrics UnblendedCost

  And if you built with Terraform, use `terraform destroy` instead of these
  scripts - but STILL run ./91-destroy-workloads.sh first.
--------------------------------------------------------------------
MSG
